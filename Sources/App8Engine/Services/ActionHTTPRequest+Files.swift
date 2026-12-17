//
//  ActionHTTPRequest+Files.swift
//  App8Engine
//
//  One call whose body may be a file or a form (operations.md, "Sending files"),
//  for `request` and for operations. The file is read and scaled off the main
//  thread; a file value that is not a reference made by the engine is never read
//  and the call is not sent (status 0).
//

import Foundation

private struct SendableBox<T>: @unchecked Sendable { let value: T }

extension ActionHTTPRequest {

    /// Builds and sends the call. `onFailure` receives the message of a refused file value.
    static func send(
        method: String?,
        url: String,
        headers: [String: String],
        body: Any?,
        appId: String,
        session: URLSession,
        delegate: URLSessionTaskDelegate? = nil,
        onFailure: (String) -> Void,
        prepare: (URLRequest) async throws -> URLRequest
    ) async -> Response {
        var file: RequestBody.Encoded?
        let upper = (method ?? "GET").uppercased()
        if RequestBody.isFileOrForm(body), upper != "GET" {
            let box = SendableBox(value: body)
            let result = await Task.detached(priority: .userInitiated) { () -> Result<SendableBox<RequestBody.Encoded?>, RequestBody.Failure> in
                do { return .success(SendableBox(value: try await RequestBody.encode(box.value, appId: appId))) }
                catch let failure as RequestBody.Failure { return .failure(failure) }
                catch { return .failure(.unreadable("\(error)")) }
            }.value
            switch result {
            case .success(let encoded): file = encoded.value
            case .failure(let failure):
                onFailure(failure.message)
                return Response(status: 0, body: NSNull(), headers: [:])
            }
        }
        let request = make(method: method, url: url, headers: headers, body: file == nil && RequestBody.isFileOrForm(body) ? nil : body, file: file)
        return await perform(request, session: session, delegate: delegate, prepare: prepare)
    }
}
