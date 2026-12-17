//
//  DataTests.swift
//  App8EngineTests
//
//  Data features of 0.7.27 (operations.md "Sending files", actions.md
//  "request", "cancelRequest"): file and form bodies, only engine-made file
//  references, app-scope requests, progress, cancel and the end of the
//  session. The same cases as the web renderer's data.test.ts.
//

import UIKit
import XCTest
@testable import App8Engine

/// Answers when `release()` is called (or at once when `held` is false); records what was sent.
final class HeldURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var held = false
    nonisolated(unsafe) static var answer: (Int, Data) = (200, Data(#"{"ok":true}"#.utf8))
    nonisolated(unsafe) static var sent: [(request: URLRequest, body: Data)] = []
    nonisolated(unsafe) static var waiting: [HeldURLProtocol] = []
    private var stopped = false

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HeldURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func reset() { held = false; answer = (200, Data(#"{"ok":true}"#.utf8)); sent = []; waiting = [] }

    /// Answers the call that waits longest.
    static func releaseFirst() {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().respond()
    }

    /// Answers every call that is waiting.
    static func release() {
        let all = waiting
        waiting = []
        for p in all { p.respond() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.sent.append((request, request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()))
        if Self.held { Self.waiting.append(self) } else { respond() }
    }

    private func respond() {
        guard !stopped else { return }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.answer.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.answer.1)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { stopped = true }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

private final class PlainDataSource: App8DataSource, @unchecked Sendable {
    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }
}

@MainActor
final class DataTests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!
    private var photo = ""
    private var photoBytes = Data()
    private let appId = "data-tests"

    override func setUp() async throws {
        HeldURLProtocol.reset()
        harness = RenderHarness(dataSource: PlainDataSource())
        harness.service.context.urlSession = HeldURLProtocol.session()
        harness.service.context.persistenceId = appId
        harness.service.defineAppVariables([
            "progress": VariableDefinition(type: .number, initialValue: -1),
            "result": VariableDefinition(type: .object, initialValue: [String: Any]()),
            "done": VariableDefinition(type: .string, initialValue: ""),
        ])
        harness.service.operations.define(try JSONDecoder().decode([String: DSL.Model.Operation].self, from: Data("""
        { "upload": { "method": "PUT", "url": "https://api.example.com/p/{{params.id}}", "body": { "file": "{{params.photo}}", "contentType": "image/jpeg" } } }
        """.utf8)))
        try harness.render(#"{ "id": "root", "type": "view", "content": { "layout": { "width": 390, "height": 844 } } }"#)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { c in UIColor.systemTeal.setFill(); c.fill(CGRect(x: 0, y: 0, width: 40, height: 30)) }
        photoBytes = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        photo = PhotoStore.reference(id: try PhotoStore.save(photoBytes, appId: appId))
    }

    override func tearDown() {
        if let id = PhotoStore.photoId(photo) { PhotoStore.delete(appId: appId, id: id) }
        HeldURLProtocol.reset()
        super.tearDown()
    }

    private func run(_ json: String) throws {
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8)))
    }

    private func app(_ name: String) -> Any? { harness.service.appVariableStore.getValue(name: name) }

    private func waitFor(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), what)
    }

    private func settle(_ seconds: TimeInterval = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testFileAndFormBodiesAreToldFromJSONByTheirKeysOnly() {
        XCTAssertNotNil(RequestBody.fileSpec(["file": photo, "contentType": "image/jpeg"]))
        XCTAssertNotNil(RequestBody.fileSpec(["file": photo, "contentType": "image/jpeg", "image": ["shorterSide": 10]]))
        XCTAssertNil(RequestBody.fileSpec(["file": photo]), "contentType is needed")
        XCTAssertNil(RequestBody.fileSpec(["file": photo, "contentType": "x", "note": "a"]), "another key: a JSON body")
        XCTAssertNotNil(RequestBody.multipartSpec(["multipart": ["a": "b"]]))
        XCTAssertNil(RequestBody.multipartSpec(["multipart": ["a": "b"], "other": 1]))
        XCTAssertEqual(RequestBody.targetSize(width: 4000, height: 3000, shorterSide: 1500), CGSize(width: 2000, height: 1500))
        XCTAssertEqual(RequestBody.targetSize(width: 1000, height: 800, shorterSide: 1500), CGSize(width: 1000, height: 800), "never enlarged")
        XCTAssertNil(RequestBody.textValue(NSNull()))
        XCTAssertEqual(RequestBody.textValue(3), "3")
        XCTAssertEqual(RequestBody.textValue(["a": 1]), #"{"a":1}"#)
    }

    func testAFileBodySendsThePhotosBytesWithItsContentType() throws {
        try run(#"{ "type": "request", "method": "PUT", "url": "https://api.example.com/p", "body": { "file": "\#(photo)", "contentType": "image/jpeg" }, "resultVariable": "result" }"#)
        waitFor("answered") { (app("result") as? [String: Any])?["status"] as? Int == 200 }
        let sent = try XCTUnwrap(HeldURLProtocol.sent.first)
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(sent.body, photoBytes)
    }

    func testImageScalesTheShorterSideAndEncodesJPEG() throws {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { c in UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 400, height: 300)) }
        let data = try RequestBody.scaled(try XCTUnwrap(big.pngData()), options: ["shorterSide": 150, "quality": 0.9], name: "x")
        let out = try XCTUnwrap(UIImage(data: data))
        XCTAssertEqual(out.size.width * out.scale, 200)
        XCTAssertEqual(out.size.height * out.scale, 150)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG")
    }

    func testAFormSendsTextAndFilePartsSortedByKey() async throws {
        let made = try await RequestBody.encode(["multipart": [
            "picture": ["file": photo, "contentType": "image/jpeg", "name": "p.jpg"], "caption": "Hi {{x}}", "count": 2, "gone": NSNull(),
        ]], appId: appId, boundary: "B")
        let encoded = try XCTUnwrap(made)
        XCTAssertEqual(encoded.contentType, "multipart/form-data; boundary=B")
        let text = String(decoding: encoded.data, as: UTF8.self)
        let caption = try XCTUnwrap(text.range(of: #"name="caption""#)), count = try XCTUnwrap(text.range(of: #"name="count""#)), picture = try XCTUnwrap(text.range(of: #"name="picture""#))
        XCTAssertTrue(caption.lowerBound < count.lowerBound && count.lowerBound < picture.lowerBound)
        XCTAssertNotNil(encoded.data.range(of: Data("name=\"caption\"\r\n\r\nHi {{x}}\r\n".utf8)), "text as written, never evaluated")
        XCTAssertNotNil(encoded.data.range(of: Data("filename=\"p.jpg\"\r\nContent-Type: image/jpeg".utf8)), String(text.prefix(500)).debugDescription)
        XCTAssertFalse(text.contains("gone"))
        XCTAssertTrue(encoded.data.range(of: photoBytes) != nil, "the photo's bytes are a part")
        XCTAssertEqual(encoded.data.suffix(7), Data("--B--\r\n".utf8))
    }

    private func notReferences() throws -> (bad: [String], cleanup: () -> Void) {
        let other = PhotoStore.reference(id: try PhotoStore.save(photoBytes, appId: "another-app"))
        let path = PhotoStore.fileURL(appId: appId, id: PhotoStore.photoId(photo)!)!.path
        let bad: [String] = [path, "file://\(path)", "https://example.com/a.jpg", "photo://not-a-uuid", "photo://00000000-0000-4000-8000-000000000000", other, "42"]
        return (bad, { PhotoStore.photoId(other).map { PhotoStore.delete(appId: "another-app", id: $0) } })
    }

    func testAFileValueThatIsNotAnEngineReferenceIsNeverRead() async throws {
        let (bad, cleanup) = try notReferences()
        defer { cleanup() }
        for value in bad {
            await assertThrowsAsync(value) { _ = try await RequestBody.encode(["file": value, "contentType": "image/jpeg"], appId: self.appId) }
            await assertThrowsAsync(value) { _ = try await RequestBody.encode(["multipart": ["a": "x", "f": ["file": value]]], appId: self.appId) }
        }
    }

    func testAFileValueThatIsNotAnEngineReferenceIsNeverSent() throws {
        let (bad, cleanup) = try notReferences()
        defer { cleanup() }
        for value in bad {
            try run(#"{ "type": "updateVariable", "variableName": "done", "value": "" }"#)
            try run(#"{ "type": "request", "method": "POST", "url": "https://api.example.com/p", "body": { "file": "\#(value)", "contentType": "image/jpeg" }, "onError": { "type": "updateVariable", "variableName": "done", "value": "status {{response.status}}" } }"#)
            waitFor("refused \(value)") { app("done") as? String == "status 0" }
        }
        settle()
        XCTAssertTrue(HeldURLProtocol.sent.isEmpty, "nothing was sent")
    }

    func testAnOperationSendsAFileBodyAndRefusesAPath() async throws {
        let answer = await harness.service.operations.run("upload", params: ["id": "n1", "photo": photo])
        XCTAssertTrue(answer.response.isSuccess)
        XCTAssertEqual(HeldURLProtocol.sent.first?.request.url?.absoluteString, "https://api.example.com/p/n1")
        XCTAssertEqual(HeldURLProtocol.sent.first?.body, photoBytes)
        let refused = await harness.service.operations.run("upload", params: ["id": "n1", "photo": "/var/mobile/a.jpg"])
        XCTAssertEqual(refused.response.status, 0)
        XCTAssertEqual(HeldURLProtocol.sent.count, 1)
    }

    func testProgressGoesFromZeroToOne() throws {
        HeldURLProtocol.held = true
        try run(#"{ "type": "request", "method": "PUT", "url": "https://api.example.com/p", "body": { "file": "\#(photo)", "contentType": "image/jpeg" }, "progressVariable": "progress" }"#)
        waitFor("started") { HeldURLProtocol.waiting.count == 1 }
        XCTAssertLessThan((app("progress") as? NSNumber)?.doubleValue ?? -1, 1)
        XCTAssertGreaterThanOrEqual((app("progress") as? NSNumber)?.doubleValue ?? -1, 0)
        HeldURLProtocol.release()
        waitFor("answered") { (app("progress") as? NSNumber)?.doubleValue == 1 }
    }

    /// The owner (a screen's view model) goes away while the call runs.
    private func call(scope: String, owner: inout NSObject?, done: @escaping (String) -> Void) throws -> RequestCall {
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "request", "url": "https://x", "scope": "\#(scope)", "resultVariable": "result", "progressVariable": "progress", "onSuccess": { "type": "emit", "name": "ok" } }"#.utf8))
        return RequestCall(action: action, context: VariableContext(store: harness.service.appVariableStore), store: harness.service.appVariableStore,
                           owner: owner!, keep: scope == "app", ownStore: { nil }, execute: { a, _, _ in done(a.name ?? "") },
                           appStore: harness.service.appVariableStore, logger: harness.service.context.logger, path: "test")
    }

    func testAScreenScopeRequestDropsItsCallbacksWhenTheScreenIsGone() throws {
        var owner: NSObject? = NSObject()
        var ran: [String] = []
        let c = try call(scope: "screen", owner: &owner) { ran.append($0) }
        owner = nil
        c.finish(.init(status: 200, body: NSNull(), headers: [:]))
        XCTAssertEqual(ran, [], "onSuccess dropped")
        XCTAssertEqual((app("result") as? [String: Any])?["status"] as? Int, 200, "an app resultVariable is still written")
    }

    func testAnAppScopeRequestRunsItsCallbacksWhenTheScreenIsGone() throws {
        var owner: NSObject? = NSObject()
        weak var gone = owner
        var ran: [String] = []
        let c = try call(scope: "app", owner: &owner) { ran.append($0) }
        owner = nil
        XCTAssertNotNil(gone, "the call holds its owner")
        c.finish(.init(status: 200, body: NSNull(), headers: [:]))
        XCTAssertEqual(ran, ["ok"])
        XCTAssertEqual((app("progress") as? NSNumber)?.doubleValue, 1)
    }

    func testAnAppScopeRequestThroughAViewModelKeepsTheStartingValues() throws {
        HeldURLProtocol.held = true
        HeldURLProtocol.answer = (201, Data(#"{"url":"https://cdn.example.com/1.jpg"}"#.utf8))
        try run(#"{ "type": "with", "values": { "note": { "id": "n7" } }, "actions": [ { "type": "request", "scope": "app", "method": "PUT", "url": "https://api.example.com/p", "body": { "file": "\#(photo)", "contentType": "image/jpeg" }, "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "{{note.id}} {{response.body.url}}" } } ] }"#)
        waitFor("sent") { HeldURLProtocol.waiting.count == 1 }
        HeldURLProtocol.release()
        waitFor("callback ran") { app("done") as? String == "n7 https://cdn.example.com/1.jpg" }
    }

    func testCancelRequestStopsACallAndNothingIsWritten() throws {
        HeldURLProtocol.held = true
        try run(#"{ "type": "request", "id": "up", "url": "https://api.example.com/a", "resultVariable": "result", "onError": { "type": "updateVariable", "variableName": "done", "value": "error" } }"#)
        waitFor("sent") { HeldURLProtocol.waiting.count == 1 }
        try run(#"{ "type": "cancelRequest", "id": "up" }"#)
        HeldURLProtocol.release()
        settle(0.3)
        XCTAssertEqual(app("done") as? String, "")
        XCTAssertEqual((app("result") as? [String: Any])?.isEmpty, true)
        XCTAssertEqual(RequestRegistry.of(harness.service.context).runningCount, 0)
    }

    func testASecondCallWithTheSameIdCancelsTheFirst() throws {
        HeldURLProtocol.held = true
        try run(#"{ "type": "request", "id": "up", "url": "https://api.example.com/a", "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "{{done}}first " }, "onError": { "type": "updateVariable", "variableName": "done", "value": "{{done}}first-error " } }"#)
        waitFor("first sent \(HeldURLProtocol.sent.count) \(HeldURLProtocol.waiting.count)") { HeldURLProtocol.waiting.count == 1 }
        try run(#"{ "type": "request", "id": "up", "url": "https://api.example.com/b", "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "{{done}}second " } }"#)
        waitFor("second sent") { HeldURLProtocol.sent.count == 2 }
        settle()
        HeldURLProtocol.release()
        waitFor("second answered") { (app("done") as? String ?? "").contains("second") }
        settle()
        XCTAssertEqual(app("done") as? String, "second ")
    }

    func testTheEndOfTheSessionEndsCallsAndNothingReachesTheNextAccount() throws {
        HeldURLProtocol.held = true
        HeldURLProtocol.answer = (200, Data(#"{"secret":"first account"}"#.utf8))
        try run(#"{ "type": "request", "scope": "app", "url": "https://api.example.com/a", "resultVariable": "result", "progressVariable": "progress", "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "{{response.body.secret}}" }, "onError": { "type": "updateVariable", "variableName": "done", "value": "error" } }"#)
        waitFor("sent") { HeldURLProtocol.waiting.count == 1 }
        App8.clearPersistedData()
        try run(#"{ "type": "updateVariable", "variableName": "progress", "value": -1 }"#)
        HeldURLProtocol.release()
        settle(0.3)
        XCTAssertEqual(app("done") as? String, "")
        XCTAssertEqual((app("result") as? [String: Any])?.isEmpty, true)
        XCTAssertEqual((app("progress") as? NSNumber)?.doubleValue, -1)
    }

    func testAResponseIsAPlainValueNeverEvaluated() throws {
        HeldURLProtocol.answer = (200, Data(#"{"title":"{{progress}}"}"#.utf8))
        try run(#"{ "type": "request", "url": "https://api.example.com/a", "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "{{response.body.title}}" } }"#)
        waitFor("answered") { app("done") as? String != "" }
        XCTAssertEqual(app("done") as? String, "{{progress}}")
    }

    func testAnAppScopeWaitRunsWithTheStartingValuesAndEndsWithTheSession() throws {
        try run(#"{ "type": "with", "values": { "note": "n1" }, "actions": [ { "type": "wait", "seconds": 0.05, "scope": "app", "then": { "type": "updateVariable", "variableName": "done", "value": "app-{{note}}" } } ] }"#)
        waitFor("ran") { app("done") as? String == "app-n1" }
        try run(#"{ "type": "wait", "seconds": 0.05, "scope": "app", "then": { "type": "updateVariable", "variableName": "done", "value": "late" } }"#)
        App8.clearPersistedData()
        settle(0.3)
        XCTAssertEqual(app("done") as? String, "app-n1")
    }
}

/// Operations at an account change (variables.md, persisted variables: the session ends).
/// A first page, a next page or a runOperation that started before it writes and runs
/// nothing after it; a query still on screen loads again for the next account.
@MainActor
final class SessionOperationTests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!

    override func setUp() async throws {
        HeldURLProtocol.reset()
        HeldURLProtocol.held = true
        harness = RenderHarness()
        harness.service.context.urlSession = HeldURLProtocol.session()
        harness.service.defineAppVariables([
            "done": VariableDefinition(type: .string, initialValue: ""),
            "saved": VariableDefinition(type: .object, initialValue: [String: Any]()),
        ])
        harness.service.operations.define(try JSONDecoder().decode([String: DSL.Model.Operation].self, from: Data("""
        { "list": { "url": "https://api.example.com/notes?c={{page.cursor}}", "result": "{{response.body.items}}", "paging": { "size": 2, "next": "{{response.body.next}}" } },
          "save": { "method": "POST", "url": "https://api.example.com/save" } }
        """.utf8)))
        try harness.render(#"{ "id": "root", "type": "view", "content": { "variables": { "notes": { "type": "object", "query": { "operation": "list" } } }, "layout": { "width": 390, "height": 844 } } }"#)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }

    override func tearDown() {
        // XCTest keeps test case objects: a harness left here would load again at the next test's session end.
        root = nil
        harness = nil
        HeldURLProtocol.reset()
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), what)
    }
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
    private var query: [String: Any] { root.variableStore.getValue(name: "notes") as? [String: Any] ?? [:] }
    private func titles() -> [String] { (query["data"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String } }
    private func answer(_ json: String) { HeldURLProtocol.answer = (200, Data(json.utf8)) }

    func testAFirstPageOfThePreviousAccountIsNotWrittenAndTheQueryLoadsAgain() {
        waitFor("first load sent") { HeldURLProtocol.waiting.count == 1 }
        App8.clearPersistedData()
        waitFor("loads again") { HeldURLProtocol.waiting.count >= 2 }
        answer(#"{"items":[{"id":"a","title":"Previous account"}]}"#)
        HeldURLProtocol.releaseFirst()
        settle()
        XCTAssertEqual(titles(), [], "the old answer is dropped")
        XCTAssertEqual(query["status"] as? String, "loading")
        answer(#"{"items":[{"id":"b","title":"Next account"}]}"#)
        HeldURLProtocol.release()
        waitFor("loaded") { self.titles() == ["Next account"] }
    }

    func testANextPageOfThePreviousAccountIsNotWritten() {
        waitFor("first load sent") { HeldURLProtocol.waiting.count == 1 }
        answer(#"{"items":[{"id":"a","title":"One"}],"next":"c2"}"#)
        HeldURLProtocol.release()
        waitFor("loaded") { self.titles() == ["One"] }
        let q = harness.service.queries.find("notes", from: root.variableStore)
        XCTAssertEqual(q?.loadMore(), true)
        waitFor("next page sent") { HeldURLProtocol.waiting.count == 1 }
        App8.clearPersistedData()
        waitFor("loads again") { HeldURLProtocol.waiting.count >= 2 }
        answer(#"{"items":[{"id":"x","title":"Previous page two"}]}"#)
        HeldURLProtocol.releaseFirst()
        settle()
        XCTAssertFalse(titles().contains("Previous page two"))
        answer(#"{"items":[{"id":"b","title":"Next account"}]}"#)
        HeldURLProtocol.release()
        waitFor("loaded again") { self.titles() == ["Next account"] }
    }

    func testRunOperationOfThePreviousAccountWritesAndRunsNothing() throws {
        waitFor("first load sent") { HeldURLProtocol.waiting.count == 1 }
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data("""
        { "type": "runOperation", "operation": "save", "resultVariable": "saved",
          "onSuccess": { "type": "updateVariable", "variableName": "done", "value": "ran" },
          "onError": { "type": "updateVariable", "variableName": "done", "value": "ran" } }
        """.utf8)))
        waitFor("sent") { HeldURLProtocol.waiting.count == 2 }
        App8.clearPersistedData()
        answer(#"{"items":[],"secret":"previous"}"#)
        HeldURLProtocol.release()
        settle()
        XCTAssertEqual(harness.service.appVariableStore.getValue(name: "done") as? String, "")
        XCTAssertEqual((harness.service.appVariableStore.getValue(name: "saved") as? [String: Any])?.isEmpty, true)
    }
}

/// XCTAssertThrowsError for async code.
@MainActor func assertThrowsAsync(_ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
    do { try await body(); XCTFail("did not throw: \(message)", file: file, line: line) } catch {}
}
