//
//  LiveSource.swift
//  App8Engine
//
//  Live sources (operations.md, "Live sources"): an operation with `live: true`
//  names a source the host pushes values for. A query of it holds the latest
//  value; it subscribes when it loads and unsubscribes when its params change,
//  its scope goes or the app's session ends.
//

import Foundation
import ObjectiveC

/// Adopted by the host's data source to deliver live values.
public protocol App8LiveSource: AnyObject {
    /// One JSON value per element, for as long as the engine iterates. The engine
    /// cancels the iteration to unsubscribe. A thrown error is the query's error.
    func subscribe(name: String, params: [String: Any]) -> AsyncThrowingStream<Data, Error>
}

extension OperationRunner {

    func isLive(_ name: String) -> Bool { operations[name]?.live == true }

    /// The host's live source, if its data source adopts `App8LiveSource`.
    var liveSource: App8LiveSource? {
        (service.dataSource as? A8.DataSource)?.ds as? App8LiveSource
    }

    /// Subscribes to a live operation. `onAnswer` runs on the main actor for every value
    /// (`result` applied) and for an error (status 0). Nil when there is nothing to subscribe to:
    /// `onAnswer` has had the failure.
    func subscribe(_ name: String, params: [String: Any], onAnswer: @escaping @MainActor (Answer) -> Void) -> Task<Void, Never>? {
        guard let operation = operations[name], operation.live == true, let sourceName = operation.source, !sourceName.isEmpty else {
            service.context.logger.warning("operation.live: '\(name)' is not a live operation with a source")
            onAnswer(Self.failure("not a live source"))
            return nil
        }
        guard let source = liveSource else {
            service.context.logger.warning("operation.live: the host has no App8LiveSource for '\(sourceName)'")
            onAnswer(Self.failure("no live source"))
            return nil
        }
        let context = VariableContext(store: service.appVariableStore).overlaying("params", value: params)
        let resolved = (operation.params ?? [:]).mapValues { value($0.value, context) }
        let generation = App8Session.generation
        let resultExpression = operation.result, bound = operation.session != "none"
        return Task { @MainActor [weak self] in
            // A closed session (between endSession and startSession): subscribe once it opens.
            if bound { await App8Session.opened() }
            guard !Task.isCancelled, App8Session.generation == generation else { return }
            let stream = source.subscribe(name: sourceName, params: resolved)
            do {
                for try await data in stream {
                    guard !Task.isCancelled, App8Session.generation == generation, let self else { return }
                    let response = ActionHTTPRequest.Response(status: 200, body: ActionHTTPRequest.parseBody(data), headers: [:])
                    let answered = context.overlaying("response", value: response.dictionary)
                    onAnswer(Answer(response: response, result: resultExpression.map { self.value($0, answered) } ?? response.body, next: nil))
                }
            } catch {
                guard !Task.isCancelled, App8Session.generation == generation else { return }
                onAnswer(Self.failure("\(error)"))
            }
        }
    }

    private static func failure(_ message: String) -> Answer {
        Answer(response: .init(status: 0, body: message, headers: [:]), result: NSNull(), next: nil)
    }
}

/// Cancels a live subscription when the object it is attached to (a query's store) goes away.
/// It also ends at the end of the app's session.
final class LiveSubscriptionEnd: @unchecked Sendable {
    private let task: Task<Void, Never>
    private var observer: NSObjectProtocol?
    init(_ task: Task<Void, Never>) {
        self.task = task
        observer = NotificationCenter.default.addObserver(forName: .app8SessionEnded, object: nil, queue: nil) { _ in task.cancel() }
    }
    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        task.cancel()
    }

    nonisolated(unsafe) private static var key: UInt8 = 0

    /// Ties `task` to `owner`: when `owner` is freed, the task is cancelled. Replaces the
    /// subscription tied before under the same `name`.
    static func tie(_ task: Task<Void, Never>, to owner: AnyObject, name: String) {
        let table = (objc_getAssociatedObject(owner, &key) as? NSMutableDictionary) ?? {
            let made = NSMutableDictionary()
            objc_setAssociatedObject(owner, &key, made, .OBJC_ASSOCIATION_RETAIN)
            return made
        }()
        table[name] = LiveSubscriptionEnd(task)
    }
}
