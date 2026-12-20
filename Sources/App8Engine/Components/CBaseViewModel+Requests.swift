//
//  CBaseViewModel+Requests.swift
//  App8Engine
//
//  The `request` action (actions.md, "request"): an HTTP call through the host's
//  `prepareRequest` hook. The rest of the action list does not wait for it. On
//  completion `resultVariable` is written, then `onSuccess` (2xx) or `onError`
//  run with `response` in scope.
//
//  - scope "screen" (default): when this component is gone by then, the
//    callbacks are dropped; an app-scope `resultVariable` is still written.
//  - scope "app": the call keeps this view model alive and runs its callbacks
//    when the screen is gone.
//  - `progressVariable`: 0 at the start, the share of the body sent, 1 when the
//    answer arrived.
//  - `id`: `cancelRequest` stops it; a cancelled call writes and runs nothing.
//  - Every call ends at the end of the app's session (`App8Session`): nothing
//    is written after it. Between `App8.endSession()` and `startSession()` a
//    call waits; `"session": "none"` sends it anyway (sign-in).
//

import Foundation

extension CBaseViewModel {

    func runRequest(_ action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?) {
        guard let rawURL = action.url else {
            service.context.logger.warning("request without 'url' — ignored. componentPath='\(componentPath)'")
            return
        }
        let urlString = "\(resolveActionValue(rawURL, context: context))"
        let headers = (action.headers ?? [:]).mapValues { "\(resolveActionValue($0, context: context))" }
        let body = action.body.map { resolveActionValue($0.value, context: context) }
        if ActionHTTPRequest.make(method: action.method, url: urlString, headers: [:], body: nil) == nil {
            service.context.logger.warning("request: '\(urlString)' is not an absolute http(s) URL. componentPath='\(componentPath)'")
        }
        let call = RequestCall(
            action: action, context: context, store: store, owner: self, keep: action.scope == .app,
            ownStore: { [weak self] in self?.variableStore },
            execute: { [weak self] in self?.executeAction($0, context: $1, store: $2) },
            appStore: service.appVariableStore, logger: service.context.logger, path: componentPath
        )
        let id = action.id.map { "\(resolveActionValue($0, context: context))" }
        let request = (method: action.method, url: urlString, headers: headers, body: SendableValue(body))
        let dataSource = service.dataSource, session = service.context.urlSession, appId = service.context.persistenceId
        let logger = service.context.logger, path = componentPath, bound = action.session != "none"
        RequestRegistry.of(service.context).start(id: id) {
            call.progress(0)
            let delegate = call.progressVariable == nil ? nil : UploadProgressDelegate { sent in
                Task { @MainActor in call.progress(min(sent, 0.999)) }
            }
            let response = await ActionHTTPRequest.send(
                method: request.method, url: request.url, headers: request.headers, body: request.body.value, appId: appId,
                session: session, delegate: delegate,
                onFailure: { logger.warning("\($0). componentPath='\(path)'") }
            ) { request in
                let mine = await App8Session.enter(bound: bound)
                let prepared = try await dataSource.prepareRequest(request)
                try await App8Session.check(mine, bound: bound)
                try Task.checkCancellation()
                return prepared
            }
            // Cancelled (cancelRequest, a newer call with the same id, the session ended): nothing more.
            guard !Task.isCancelled else { return }
            call.finish(response)
        }
    }
}

/// A value carried into the call's task; read only on the main actor.
struct SendableValue: @unchecked Sendable {
    let value: Any?
    init(_ value: Any?) { self.value = value }
}

/// What a running `request` writes and runs when it ends.
@MainActor
final class RequestCall {
    let progressVariable: String?
    private let resultVariable: String?
    private let onSuccess: [DSL.Model.Action]
    private let onError: [DSL.Model.Action]
    private let context: VariableContext
    private let store: VariableStoreProtocol?
    private weak var weakOwner: AnyObject?
    /// App scope: held, so the callbacks run when the screen is gone.
    private let keptOwner: AnyObject?
    private let ownStore: () -> VariableStoreProtocol?
    private let execute: (DSL.Model.Action, VariableContext, VariableStoreProtocol?) -> Void
    private let appStore: VariableStore
    private let logger: A8Log
    private let path: String
    private let generation = App8Session.generation
    private var lastProgress = -1.0

    init(action: DSL.Model.Action, context: VariableContext, store: VariableStoreProtocol?, owner: AnyObject, keep: Bool,
         ownStore: @escaping () -> VariableStoreProtocol?,
         execute: @escaping (DSL.Model.Action, VariableContext, VariableStoreProtocol?) -> Void,
         appStore: VariableStore, logger: A8Log, path: String) {
        progressVariable = action.progressVariable.flatMap { $0.isEmpty ? nil : $0 }
        resultVariable = action.resultVariable.flatMap { $0.isEmpty ? nil : $0 }
        onSuccess = action.onSuccess?.actions ?? []
        onError = action.onError?.actions ?? []
        self.context = context
        self.store = store
        weakOwner = owner
        keptOwner = keep ? owner : nil
        self.ownStore = ownStore
        self.execute = execute
        self.appStore = appStore
        self.logger = logger
        self.path = path
    }

    private var sessionAlive: Bool { App8Session.generation == generation }

    /// The live owner of the callbacks: nil when the screen is gone (screen scope) or the session ended.
    private var owner: AnyObject? { sessionAlive ? (keptOwner ?? weakOwner) : nil }

    /// Writes `name` as `updateVariable` would; with the owner gone, only an app variable.
    private func write(_ name: String, _ value: Any) {
        guard sessionAlive else { return }
        if owner != nil, let target = store ?? ownStore() {
            do { try target.setValue(name: name, value: value) } catch {
                logger.error("request: could not write '\(name)': \(error). componentPath='\(path)'")
            }
        } else if appStore.hasVariable(name: name) {
            try? appStore.setValue(name: name, value: value)
        }
    }

    func progress(_ value: Double) {
        guard let progressVariable, value >= 1 || value - lastProgress >= 0.01 else { return }
        lastProgress = value
        write(progressVariable, value)
    }

    func finish(_ response: ActionHTTPRequest.Response) {
        guard sessionAlive else { return }
        progress(1)
        let value = response.dictionary
        if let resultVariable { write(resultVariable, value) }
        guard owner != nil else { return }
        let scoped = context.overlaying("response", value: value)
        for child in response.isSuccess ? onSuccess : onError {
            execute(child, scoped, store)
        }
    }
}
