import Combine
import Foundation

/// The value of a `query` variable (operations.md, "Queries").
enum QueryValue {
    static var idle: [String: Any] { make(status: "idle") }

    static func make(data: Any = NSNull(), status: String, refreshing: Bool = false, loadingMore: Bool = false, hasMore: Bool = false, error: Any = NSNull()) -> [String: Any] {
        ["data": data, "status": status, "isLoading": status == "loading", "isRefreshing": refreshing,
         "isLoadingMore": loadingMore, "hasMore": hasMore, "error": error]
    }

    /// One page of a paged query (operations.md, "Pages").
    static func page(_ items: Any, index: Int, isLast: Bool) -> [String: Any] {
        ["items": items, "index": index, "isLast": isLast]
    }

    /// `pages` after the joined `data` changed to `data` (an array action): every item stays on
    /// the page it came with, found by its `key` field, or as the same value when it has none;
    /// an item that is new goes on the page of the item before it (the first page at the start).
    static func repage(_ pages: [[String: Any]], data: [Any], key: String = "id") -> [[String: Any]] {
        guard !pages.isEmpty else { return pages }
        func id(_ item: Any) -> AnyHashable? { (item as? [String: Any])?[key] as? AnyHashable }
        var home: [AnyHashable: Int] = [:]
        var plain: [(NSObject, Int)] = []
        for (i, page) in pages.enumerated() {
            for item in page["items"] as? [Any] ?? [] {
                if let id = id(item) { if home[id] == nil { home[id] = i } } else if let object = item as? NSObject { plain.append((object, i)) }
            }
        }
        var buckets = Array(repeating: [Any](), count: pages.count)
        var last = 0
        for item in data {
            if let id = id(item) {
                if let page = home[id] { last = page }
            } else if let object = item as? NSObject, let at = plain.firstIndex(where: { $0.0.isEqual(object) }) {
                last = plain[at].1
                plain.remove(at: at)
            }
            buckets[last].append(item)
        }
        return pages.enumerated().map { i, page in page.merging(["items": buckets[i]]) { $1 } }
    }

    static func isQuery(_ value: Any?) -> Bool {
        guard let dict = value as? [String: Any] else { return false }
        return dict["isLoadingMore"] != nil && dict["hasMore"] != nil && dict["status"] != nil
    }
}

/// One live query. Its variable is the only copy of the data, so actions that change items and
/// later pages work on the same list.
@MainActor
final class Query {
    let name: String
    private(set) weak var store: (any VariableStoreProtocol)?
    private let definition: VariableQuery
    private let runner: OperationRunner
    private var params: [String: Any] = [:]
    private var next: Any?
    private var pageIndex = 0
    /// Grows with every first-page load: an answer of an older load is dropped.
    private var generation = 0
    private var loadingMore = false
    private var changes: AnyCancellable?
    private var sessionEnd: AnyCancellable?
    private var sessionStart: AnyCancellable?
    /// Ended with the session: loads again when the next one opens.
    private var waitingForSession = false
    private let finished = PassthroughSubject<Void, Never>()
    /// Runs the query's `onSuccess` / `onError` with the given names in scope; set by the
    /// view model that owns the scope (operations.md, "Query callbacks").
    var runCallbacks: ((_ actions: [DSL.Model.Action], _ names: [String: Any]) -> Void)?
    var log: ((String) -> Void)?
    private var answered = false
    /// True while this query's own callbacks run: a reload or loadMore from there is refused.
    private var inCallbacks = false
    /// Fires when a first-page load or refresh ends, for the refresh control.
    var didFinishLoading: AnyPublisher<Void, Never> { finished.eraseToAnyPublisher() }

    init(name: String, definition: VariableQuery, store: any VariableStoreProtocol, runner: OperationRunner) {
        self.name = name; self.definition = definition; self.store = store; self.runner = runner
        params = resolveParams()
        // The session's end (account change): no answer of a load started before it is written,
        // the data is gone and nothing is sent; the query loads again when the next session opens
        // (a manual one goes back to idle).
        sessionEnd = NotificationCenter.default.publisher(for: .app8SessionEnded)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sessionEnded() } }
        sessionStart = NotificationCenter.default.publisher(for: .app8SessionStarted)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sessionStarted() } }
        guard !definition.isManual else { return }
        let reads = ExpressionDependencies.names(in: Self.strings(in: definition.params ?? [:]))
        if reads?.isEmpty != true {
            changes = store.anyVariableChanged
                .filter { $0.isEmpty || (reads?.contains($0) ?? true) }
                .sink { [weak self] _ in self?.paramsMayHaveChanged() }
        }
        load(keepingData: false, reason: "load")
    }

    private var current: [String: Any] { store?.getValue(name: name) as? [String: Any] ?? QueryValue.idle }

    /// A paged operation's query also has `pages` (operations.md, "Pages").
    private var isPaged: Bool { runner.operations[definition.operation]?.paging != nil && !runner.isLive(definition.operation) }

    /// A whole new value, with `pages` (empty when there is no data) for a paged operation.
    private func write(_ value: [String: Any], pages: [[String: Any]] = []) {
        var value = value
        if isPaged { value["pages"] = pages }
        try? store?.setValue(name: name, value: value)
    }

    private func update(_ fields: [String: Any]) {
        guard let store else { return }
        try? store.setValue(name: name, value: current.merging(fields) { $1 })
    }

    /// A param change waiting out `debounce` (operations.md, "Queries").
    private var debounced: DispatchWorkItem?

    private func paramsMayHaveChanged() {
        guard !waitingForSession else { return }
        let now = resolveParams()
        guard let wait = definition.debounceSeconds else {
            guard !(now as NSDictionary).isEqual(to: params) else { return }
            params = now
            load(keepingData: false, reason: "params")
            return
        }
        // The last change counts: each one starts the wait again; back to the
        // loaded params, nothing is waited for. Nothing changes until the call.
        debounced?.cancel()
        debounced = nil
        guard !(now as NSDictionary).isEqual(to: params) else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.debounced = nil
                let latest = self.resolveParams()
                guard !(latest as NSDictionary).isEqual(to: self.params) else { return }
                self.params = latest
                self.load(keepingData: false, reason: "params")
            }
        }
        debounced = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func sessionEnded() {
        debounced?.cancel()
        debounced = nil
        generation += 1
        loadingMore = false
        next = nil; pageIndex = 0
        if definition.isManual {
            write(QueryValue.idle)
        } else {
            write(QueryValue.make(status: "loading"))
            waitingForSession = true
            if App8Session.isOpen { sessionStarted() }
        }
    }

    private func sessionStarted() {
        // A query whose scope is gone (its screen closed) loads nothing.
        guard waitingForSession, App8Session.isOpen, store != nil else { return }
        waitingForSession = false
        params = resolveParams()
        load(keepingData: false, reason: "load")
    }

    func reload() {
        guard !refusedFromCallbacks("reloadQuery") else { return }
        debounced?.cancel()
        debounced = nil
        params = resolveParams()
        load(keepingData: true, reason: "refresh")
    }

    /// operations.md, "Query callbacks": an action that loads this query again from its own
    /// callbacks would loop; it is refused with a log line.
    private func refusedFromCallbacks(_ what: String) -> Bool {
        guard inCallbacks else { return false }
        log?("\(what) on '\(name)' from its own onSuccess / onError is refused: it would load in a loop")
        return true
    }

    /// Runs `onSuccess` or `onError` once the variable holds the answer.
    private func answer(ok: Bool, reason: String, result: Any, response: OperationRunner.Answer?) {
        let first = !answered
        answered = true
        guard let actions = (ok ? definition.onSuccess : definition.onError)?.actions, !actions.isEmpty,
              let runCallbacks, store != nil else { return }
        var names: [String: Any] = ["result": result, "isFirst": first, "reason": reason]
        if let response { names["response"] = response.response.dictionary }
        inCallbacks = true
        defer { inCallbacks = false }
        runCallbacks(actions, names)
    }

    private func load(keepingData: Bool, reason: String) {
        waitingForSession = false
        if runner.isLive(definition.operation) { return subscribe(keepingData: keepingData, reason: reason) }
        generation += 1
        let mine = generation
        loadingMore = false
        let hasData = keepingData && !(current["data"] is NSNull) && current["data"] != nil
        if hasData {
            update(["isRefreshing": true, "isLoadingMore": false])
        } else {
            next = nil; pageIndex = 0
            write(QueryValue.make(status: "loading"))
        }
        let params = self.params, session = App8Session.generation
        Task { @MainActor [weak self, runner, definition] in
            let answer = await runner.run(definition.operation, params: params)
            guard let self, self.generation == mine, App8Session.generation == session else { return }
            if answer.response.isSuccess {
                self.next = answer.next; self.pageIndex = 0
                let items = self.unique(answer.result, after: [])
                self.write(QueryValue.make(data: items, status: "loaded", hasMore: answer.next != nil),
                           pages: [QueryValue.page(items, index: 0, isLast: answer.next == nil)])
            } else if hasData {
                self.update(["isRefreshing": false, "error": Self.error(answer)])
            } else {
                self.write(QueryValue.make(status: "failed", error: Self.error(answer)))
            }
            self.answer(ok: answer.response.isSuccess, reason: reason, result: answer.result, response: answer)
            self.finished.send()
        }
    }

    /// A live operation (operations.md, "Live sources"): every value replaces `data`. The
    /// subscription before is cancelled; it also ends with the store and the session.
    private func subscribe(keepingData: Bool, reason: String) {
        generation += 1
        let mine = generation
        let hasData = keepingData && !(current["data"] is NSNull) && current["data"] != nil
        if hasData { update(["isRefreshing": true]) } else { try? store?.setValue(name: name, value: QueryValue.make(status: "loading")) }
        let task = runner.subscribe(definition.operation, params: params) { [weak self] answer in
            guard let self, self.generation == mine else { return }
            let had = !(self.current["data"] is NSNull) && self.current["data"] != nil
            if answer.response.isSuccess {
                try? self.store?.setValue(name: self.name, value: QueryValue.make(data: self.unique(answer.result, after: []), status: "loaded"))
            } else if had {
                self.update(["isRefreshing": false, "error": Self.error(answer)])
            } else {
                try? self.store?.setValue(name: self.name, value: QueryValue.make(status: "failed", error: Self.error(answer)))
            }
            self.answer(ok: answer.response.isSuccess, reason: reason, result: answer.result, response: answer)
            self.finished.send()
        }
        if let task, let store { LiveSubscriptionEnd.tie(task, to: store, name: name) }
    }

    /// False when there is nothing to load now.
    @discardableResult
    func loadMore() -> Bool {
        guard !refusedFromCallbacks("loadMore") else { return false }
        let now = current
        guard !runner.isLive(definition.operation), let cursor = next, !loadingMore, now["status"] as? String == "loaded", now["isRefreshing"] as? Bool != true else { return false }
        loadingMore = true
        let mine = generation, params = self.params, session = App8Session.generation
        update(["isLoadingMore": true])
        Task { @MainActor [weak self, runner, definition, pageIndex] in
            let answer = await runner.run(definition.operation, params: params, page: .init(cursor: cursor, index: pageIndex + 1))
            guard let self, self.generation == mine, App8Session.generation == session else { return }
            self.loadingMore = false
            guard answer.response.isSuccess else {
                self.update(["isLoadingMore": false, "error": Self.error(answer)])
                return self.answer(ok: false, reason: "page", result: answer.result, response: answer)
            }
            self.next = answer.next; self.pageIndex += 1
            let shown = self.current["data"] as? [Any] ?? []
            let added = self.unique(answer.result, after: shown) as? [Any] ?? []
            var fields: [String: Any] = ["data": shown + added, "isLoadingMore": false, "hasMore": answer.next != nil, "error": NSNull()]
            if self.isPaged {
                let pages = self.current["pages"] as? [[String: Any]] ?? []
                fields["pages"] = pages + [QueryValue.page(added, index: self.pageIndex, isLast: answer.next == nil)]
            }
            self.update(fields)
            self.answer(ok: true, reason: "page", result: answer.result, response: answer)
        }
        return true
    }

    /// The items of `result` that are not in `shown` yet; a result that is not an array as it is.
    private func unique(_ result: Any, after shown: [Any]) -> Any {
        guard let items = result as? [Any] else { return result }
        let key = runner.operations[definition.operation]?.itemId ?? "id"
        func id(_ item: Any) -> AnyHashable? { (item as? [String: Any])?[key] as? AnyHashable }
        var seen = Set(shown.compactMap(id))
        return items.filter { item in id(item).map { seen.insert($0).inserted } ?? true }
    }

    private static func error(_ answer: OperationRunner.Answer) -> Any {
        ["status": answer.response.status, "body": answer.response.body] as [String: Any]
    }

    private func resolveParams() -> [String: Any] {
        guard let store else { return [:] }
        let context = VariableContext(store: store), resolver = PropertyResolver()
        func value(_ raw: Any) -> Any {
            if let s = raw as? String { return s.contains("{{") ? (try? resolver.resolve(s, context: context)) ?? NSNull() : s }
            if let d = raw as? [String: Any] { return d.mapValues(value) }
            if let a = raw as? [Any] { return a.map(value) }
            return raw
        }
        return (definition.params ?? [:]).mapValues { value($0.value) }
    }

    private static func strings(in raw: Any) -> [String?] {
        if let wrapped = raw as? AnyCodableValue { return strings(in: wrapped.value) }
        if let s = raw as? String { return [s] }
        if let d = raw as? [String: Any] { return d.values.flatMap(strings) }
        if let a = raw as? [Any] { return a.flatMap(strings) }
        return []
    }
}

/// The app's live queries, found by variable name from any scope below them.
@MainActor
final class QueryRegistry {
    private var queries: [Query] = []
    private let runner: OperationRunner

    init(runner: OperationRunner) { self.runner = runner }

    @discardableResult
    func start(name: String, definition: VariableQuery, store: any VariableStoreProtocol,
               runCallbacks: ((_ actions: [DSL.Model.Action], _ names: [String: Any]) -> Void)? = nil,
               log: ((String) -> Void)? = nil) -> Query {
        queries.removeAll { $0.store == nil || ($0.store === store && $0.name == name) }
        let query = Query(name: name, definition: definition, store: store, runner: runner)
        query.runCallbacks = runCallbacks
        query.log = log
        queries.append(query)
        return query
    }

    func find(_ name: String, from store: any VariableStoreProtocol) -> Query? {
        var scope: (any VariableStoreProtocol)? = store
        while let here = scope {
            if let hit = queries.first(where: { $0.store === here && $0.name == name }) { return hit }
            scope = here.getParentStore()
        }
        return nil
    }
}
