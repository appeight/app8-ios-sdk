//
//  RequestRegistry.swift
//  App8Engine
//
//  Running `request` calls of one app instance (actions.md, "request"): an `id`
//  names one for `cancelRequest`, and every call ends when the app's session
//  ends (`App8.clearPersistedData()` at an account change), so a call started
//  for one account never writes into the next account's variables.
//

import Foundation

/// The app's session: the signed-in account's time in the app. An account change has two steps
/// (host-integration.md, "Account change"): `App8.endSession()` ends it, `App8.startSession()`
/// opens the next one once the host has the new credentials.
///
/// - Work started in one session (calls, app-scope requests, live subscriptions, query loads)
///   stops at its end and writes nothing after it.
/// - Between the two steps the session is closed: calls wait and go out when it opens, so none
///   goes out with the old account's credentials. A call with `"session": "none"` (sign-in)
///   does not wait.
@MainActor
enum App8Session {
    private(set) static var generation = 0
    private(set) static var isOpen = true
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    static func end() {
        generation += 1
        isOpen = false
        NotificationCenter.default.post(name: .app8SessionEnded, object: nil)
    }

    static func start() {
        guard !isOpen else { return }
        isOpen = true
        let resumed = waiting
        waiting = []
        resumed.forEach { $0.resume() }
        NotificationCenter.default.post(name: .app8SessionStarted, object: nil)
    }

    /// Returns when the session is open.
    static func opened() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Before the host's `prepareRequest`: waits for an open session (unless `bound` is false) and
    /// returns the session the call belongs to.
    static func enter(bound: Bool) async -> Int {
        if bound { await opened() }
        return generation
    }

    /// After the host's `prepareRequest`: throws when the session `mine` ended while the host
    /// prepared the call, so a request it signed for the old account never goes out.
    static func check(_ mine: Int, bound: Bool) throws {
        guard !bound || (generation == mine && isOpen) else { throw CancellationError() }
    }
}

extension Notification.Name {
    /// `App8Session.end()`: the signed-in account changed.
    static let app8SessionEnded = Notification.Name("app8.session.ended")
    /// `App8Session.start()`: the next account's session is open.
    static let app8SessionStarted = Notification.Name("app8.session.started")
}

@MainActor
final class RequestRegistry {

    private static let registries = NSMapTable<App8Context, RequestRegistry>.weakToStrongObjects()

    /// The registry of one app instance.
    static func of(_ context: App8Context) -> RequestRegistry {
        if let hit = registries.object(forKey: context) { return hit }
        let made = RequestRegistry()
        registries.setObject(made, forKey: context)
        return made
    }

    nonisolated(unsafe) private var tasks: [UUID: Task<Void, Never>] = [:]
    private var named: [String: UUID] = [:]
    nonisolated(unsafe) private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .app8SessionEnded, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelAll() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        for task in tasks.values { task.cancel() }
    }

    var runningCount: Int { tasks.count }

    /// Runs `work` as a call. A running call with the same `id` is cancelled first.
    @discardableResult
    func start(id: String?, _ work: @escaping @MainActor @Sendable () async -> Void) -> UUID {
        if let id, !id.isEmpty { cancel(id: id) }
        let key = UUID()
        tasks[key] = Task { @MainActor [weak self] in
            await work()
            self?.finished(key)
        }
        if let id, !id.isEmpty { named[id] = key }
        return key
    }

    func cancel(id: String) {
        guard let key = named.removeValue(forKey: id) else { return }
        tasks.removeValue(forKey: key)?.cancel()
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        named.removeAll()
    }

    private func finished(_ key: UUID) {
        tasks.removeValue(forKey: key)
        if let id = named.first(where: { $0.value == key })?.key { named.removeValue(forKey: id) }
    }
}

/// Reports how much of a body has been sent.
final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void

    init(report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(min(1, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend))))
    }
}
