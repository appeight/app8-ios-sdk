import Foundation

/// Builds and sends the calls of `app.operations`. Expressions in an operation read
/// `params`, `page`, `response` and the app's variables, never a screen's.
@MainActor
final class OperationRunner {

    struct Page {
        var cursor: Any = NSNull()
        var index = 0
    }

    struct Answer {
        let response: ActionHTTPRequest.Response
        /// The operation's `result`; NSNull when the call failed.
        let result: Any
        /// The next page's cursor, nil when this was the last one.
        let next: Any?
    }

    unowned let service: ComponentService
    private(set) var operations: [String: DSL.Model.Operation] = [:]
    private let resolver = PropertyResolver()

    init(service: ComponentService) { self.service = service }

    func define(_ operations: [String: DSL.Model.Operation]) { self.operations = operations }

    func run(_ name: String, params: [String: Any], page: Page = Page()) async -> Answer {
        guard let operation = operations[name] else {
            service.context.logger.warning("operation.unknown: '\(name)' is not in app.operations")
            return Answer(response: .init(status: 0, body: NSNull(), headers: [:]), result: NSNull(), next: nil)
        }
        if operation.live == true {
            service.context.logger.warning("operation.live: '\(name)' is a live source; runOperation and paging do not apply")
            return Answer(response: .init(status: 0, body: NSNull(), headers: [:]), result: NSNull(), next: nil)
        }
        var context = VariableContext(store: service.appVariableStore).overlaying("params", value: params)
        if let paging = operation.paging {
            context = context.overlaying("page", value: ["cursor": page.cursor, "size": paging.size ?? 20, "index": page.index])
        }
        let dataSource = service.dataSource, logger = service.context.logger, bound = operation.session != "none"
        let response = await ActionHTTPRequest.send(
            method: operation.method,
            url: "\(value(operation.url ?? "", context))",
            headers: (operation.headers ?? [:]).mapValues { "\(value($0, context))" },
            body: operation.body.map { value($0.value, context) },
            appId: service.context.persistenceId,
            session: service.context.urlSession,
            onFailure: { logger.warning("operation '\(name)': \($0)") }
        ) { request in
            let mine = await App8Session.enter(bound: bound)
            let prepared = try await dataSource.prepareRequest(request)
            try await App8Session.check(mine, bound: bound)
            try Task.checkCancellation()
            return prepared
        }
        guard response.isSuccess else { return Answer(response: response, result: NSNull(), next: nil) }
        let answered = context.overlaying("response", value: response.dictionary)
        let next = operation.paging?.next.map { value($0, answered) }
        return Answer(
            response: response,
            result: operation.result.map { value($0, answered) } ?? response.body,
            next: next.flatMap { $0 is NSNull || ($0 as? String)?.isEmpty == true ? nil : $0 }
        )
    }

    /// Resolves expressions at any depth. One that has no value (a missing key) is null, not its own text.
    func value(_ raw: Any, _ context: VariableContext) -> Any {
        if let string = raw as? String {
            guard string.contains("{{") else { return string }
            return (try? resolver.resolve(string, context: context)) ?? NSNull()
        }
        if let dict = raw as? [String: Any] { return dict.mapValues { value($0, context) } }
        if let array = raw as? [Any] { return array.map { value($0, context) } }
        return raw
    }
}
