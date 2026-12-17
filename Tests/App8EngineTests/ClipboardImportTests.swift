//
//  ClipboardImportTests.swift
//  App8EngineTests
//
//  readClipboard and importImage (actions.md, 0.7.27).
//

import XCTest
import UIKit
@testable import App8Engine

@MainActor
private final class FakeClipboard: ClipboardSource {
    var text: String?
    var url: URL?
    var image: UIImage?
    /// The person says no to the paste prompt.
    var denies = false
    private(set) var reads = 0
    var hasStrings: Bool { text != nil }
    var hasURLs: Bool { url != nil }
    var hasImages: Bool { image != nil }
    func read() -> (text: String?, url: URL?, image: UIImage?) {
        reads += 1
        return denies ? (nil, nil, nil) : (text, url, image)
    }
    func probablyWebURL(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        let found = ClipboardRead.webURL(in: text) != nil
        DispatchQueue.main.async { done(found) }
    }
}

/// Serves `StubProtocol.response` for every request.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var response: (status: Int, mime: String, body: Data) = (200, "image/png", Data())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let r = Self.response
        let http = HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": r.mime, "Content-Length": "\(r.body.count)"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: r.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class ClipboardImportTests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!
    private var fake: FakeClipboard!
    private var system: ClipboardSource!

    override func setUp() async throws {
        harness = RenderHarness()
        try harness.render("""
        { "id": "root", "type": "view", "content": {
            "variables": {
              "got": { "type": "object", "initialValue": {} },
              "err": { "type": "string", "initialValue": "" },
              "pic": { "type": "string", "initialValue": "" }
            },
            "layout": { "width": 390, "height": 844 } } }
        """)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
        fake = FakeClipboard()
        system = ClipboardRead.source
        ClipboardRead.source = fake
    }

    override func tearDown() async throws {
        ClipboardRead.source = system
    }

    private func run(_ json: String) throws {
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8)))
    }

    private func value(_ name: String) -> Any? { root.variableStore.getValue(name: name) }

    private static let read = #"""
    { "type": "readClipboard", %CHECK%
      "onSuccess": [ { "type": "updateVariable", "variableName": "got", "value": "{{clipboard}}" } ],
      "onError": [ { "type": "updateVariable", "variableName": "err", "value": "{{error.code}}" } ] }
    """#

    private func readClipboard(check: Bool = false) throws {
        try run(Self.read.replacingOccurrences(of: "%CHECK%", with: check ? #""check": true,"# : ""))
        harness.drain(0.3)
    }

    func testTextAndLink() throws {
        fake.text = "https://example.com/list/7"
        try readClipboard()
        let got = try XCTUnwrap(value("got") as? [String: Any])
        XCTAssertEqual(got["text"] as? String, "https://example.com/list/7")
        XCTAssertEqual(got["url"] as? String, "https://example.com/list/7", "a text that is one link is the url too")
        XCTAssertTrue(got["image"] == nil || got["image"] is NSNull)
    }

    func testPlainTextHasNoURL() throws {
        fake.text = "Milk and bread"
        try readClipboard()
        let got = try XCTUnwrap(value("got") as? [String: Any])
        XCTAssertEqual(got["text"] as? String, "Milk and bread")
        XCTAssertTrue(got["url"] == nil || got["url"] is NSNull)
    }

    func testEmpty() throws {
        try readClipboard()
        XCTAssertEqual(value("err") as? String, "empty")
        XCTAssertEqual(fake.reads, 0)
    }

    func testDenied() throws {
        fake.text = "secret"
        fake.denies = true
        try readClipboard()
        XCTAssertEqual(value("err") as? String, "denied")
    }

    func testCheckTellsTheKindsWithoutReading() throws {
        fake.text = "https://example.com"
        try readClipboard(check: true)
        let got = try XCTUnwrap(value("got") as? [String: Any])
        XCTAssertEqual(got["hasText"] as? Bool, true)
        XCTAssertEqual(got["hasUrl"] as? Bool, true)
        XCTAssertEqual(got["hasImage"] as? Bool, false)
        XCTAssertEqual(fake.reads, 0, "check never reads (no paste prompt)")
    }

    func testAPictureBecomesAPhotoReference() throws {
        fake.image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        try readClipboard()
        harness.drain(0.6)
        let got = try XCTUnwrap(value("got") as? [String: Any])
        let ref = try XCTUnwrap(got["image"] as? String)
        XCTAssertNotNil(PhotoStore.photoId(ref), "a photo:// reference, not the file")
    }

    // MARK: - importImage

    func testImportImageRefusesOtherSchemes() throws {
        XCTAssertNil(ImageImport.address("file:///etc/hosts"))
        XCTAssertNil(ImageImport.address("data:image/png;base64,AAAA"))
        XCTAssertNotNil(ImageImport.address("https://example.com/a.jpg"))
        try run(#"""
        { "type": "importImage", "url": "ftp://example.com/a.jpg",
          "onError": [ { "type": "updateVariable", "variableName": "err", "value": "{{error.code}}" } ] }
        """#)
        harness.drain(0.2)
        XCTAssertEqual(value("err") as? String, "invalidURL")
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    func testLoadTakesAPictureAndRefusesTheRest() async throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let url = URL(string: "https://example.com/a.png")!
        StubProtocol.response = (200, "image/png", png)
        if case .success(let data) = await ImageImport.load(url, session: stubSession()) {
            XCTAssertEqual(data, png)
        } else { XCTFail("a picture loads") }

        StubProtocol.response = (200, "text/html", Data("<html>".utf8))
        if case .failure(let f) = await ImageImport.load(url, session: stubSession()) { XCTAssertEqual(f, .notAnImage) } else { XCTFail() }

        StubProtocol.response = (404, "image/png", Data())
        if case .failure(let f) = await ImageImport.load(url, session: stubSession()) { XCTAssertEqual(f, .network) } else { XCTFail() }

        StubProtocol.response = (200, "image/jpeg", Data(count: ImageImport.maxBytes + 1))
        if case .failure(let f) = await ImageImport.load(url, session: stubSession()) { XCTAssertEqual(f, .tooLarge) } else { XCTFail() }
    }
}
