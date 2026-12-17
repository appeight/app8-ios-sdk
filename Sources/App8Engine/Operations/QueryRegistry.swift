import Combine
import Foundation

/// The value of a `query` variable (operations.md, "Queries").
enum QueryValue {
    static var idle: [String: Any] { make(status: "idle") }

    static func make(data: Any = NSNull(), status: String, refreshing: Bool = false, loadingMore: Bool = false, hasMore: Bool = false, error: Any = NSNull()) -> [String: Any] {
        ["data": data, "status": status, "isLoading": status == "loading", "isRefreshing": refreshing,
         "isLoadingMore": loadingMore, "hasMore": hasMore, "error": error]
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
    private let finished = PassthroughSubject<Void, Never>()
    /// Fires when a first-page load or refresh ends, for the refresh control.
    var didFinishLoading: AnyPublisher<Void, Never> { finished.eraseToAnyPublisher() }

    init(name: String, definition: VariableQuery, store: any VariableStoreProtocol, runner: OperationRunner) {
        self.name = name; self.definition = definition; self.store = store; self.runner = runner
        params = resolveParams()
        // The session's end (account change): no answer of a load started before it is written;
        // the query starts over for the next account (a manual one goes back to idle).
        sessionEnd = NotificationCenter.default.publisher(for: .app8SessionEnded)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sessionEnded() } }
        guard !definition.isManual else { return }
        let reads = ExpressionDependencies.names(in: Self.strings(in: definition.params ?? [:]))
        if reads?.isEmpty != true {
            changes = store.anyVariableChanged
                .filter { $0.isEmpty || (reads?.contains($0) ?? true) }
                .sink { [weak self] _ in self?.paramsMayHaveChanged() }
        }
        load(keepingData: false)
    }

    private var current: [String: Any] { store?.getValue(name: name) as? [String: Any] ?? QueryValue.idle }

    private func update(_ fields: [String: Any]) {
        guard let store else { return }
        try? store.setValue(name: name, value: current.merging(fields) { $1 })
    }

    /// A param change waiting out `debounce` (operations.md, "Queries").
    private var debounced: DispatchWorkItem?

    private func paramsMayHaveChanged() {
        let now = resolveParams()
        guard let wait = definition.debounceSeconds else {
            guard !(now as NSDictionary).isEqual(to: params) else { return }
            params = now
            load(keepingData: false)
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
                self.load(keepingData: false)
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
            try? store?.setValue(name: name, value: QueryValue.idle)
        } else {
            params = resolveParams()
            load(keepingData: false)
        }
    }

    func reload() {
        debounced?.cancel()
        debounced = nil
        params = resolveParams()
        load(keepingData: true)
    }

    private func load(keepingData: Bool) {
        if runner.isLive(definition.operation) { return subscribe(keepingData: keepingData) }
        generation += 1
        let mine = generation
        loadingMore = false
        let hasData = keepingData && !(current["data"] is NSNull) && current["data"] != nil
        if hasData {
            update(["isRefreshing": true, "isLoadingMore": false])
        } else {
            next = nil; pageIndex = 0
            try? store?.setValue(name: name, value: QueryValue.make(status: "loading"))
        }
        let params = self.params, session = App8Session.generation
        Task { @MainActor [weak self, runner, definition] in
            let answer = await runner.run(definition.operation, params: params)
            guard let self, self.generation == mine, App8Session.generation == session else { return }
            if answer.response.isSuccess {
                self.next = answer.next; self.pageIndex = 0
                try? self.store?.setValue(name: self.name, value: QueryValue.make(data: self.unique(answer.result, after: []), status: "loaded", hasMore: answer.next != nil))
            } else if hasData {
                self.update(["isRefreshing": false, "error": Self.error(answer)])
            } else {
                try? self.store?.setValue(name: self.name, value: QueryValue.make(status: "failed", error: Self.error(answer)))
            }
            self.finished.send()
        }
    }

    /// A live operation (operations.md, "Live sources"): every value replaces `data`. The
    /// subscription before is cancelled; it also ends with the store and the session.
    private func subscribe(keepingData: Bool) {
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
            self.finished.send()
        }
        if let task, let store { LiveSubscriptionEnd.tie(task, to: store, name: name) }
    }

    /// False when there is nothing to load now.
    @discardableResult
    func loadMore() -> Bool {
        let now = current
        guard !runner.isLive(definition.operation), let cursor = next, !loadingMore, now["status"] as? String == "loaded", now["isRefreshing"] as? Bool != true else { return false }
        loadingMore = true
        let mine = generation, params = self.params, session = App8Session.generation
        update(["isLoadingMore": true])
        Task { @MainActor [weak self, runner, definition, pageIndex] in
            let answer = await runner.run(definition.operation, params: params, page: .init(cursor: cursor, index: pageIndex + 1))
            guard let self, self.generation == mine, App8Session.generation == session else { return }
            self.loadingMore = false
            guard answer.response.isSuccess else { return self.update(["isLoadingMore": false, "error": Self.error(answer)]) }
            self.next = answer.next; self.pageIndex += 1
            let shown = self.current["data"] as? [Any] ?? []
            let added = self.unique(answer.result, after: shown) as? [Any] ?? []
            self.update(["data": shown + added, "isLoadingMore": false, "hasMore": answer.next != nil, "error": NSNull()])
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

    func start(name: String, definition: VariableQuery, store: any VariableStoreProtocol) {
        queries.removeAll { $0.store == nil || ($0.store === store && $0.name == name) }
        queries.append(Query(name: name, definition: definition, store: store, runner: runner))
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
