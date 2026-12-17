//
//  WebViewTests.swift
//  App8EngineTests
//
//  `webView` (components/web-view.md, 0.7.27).
//

import XCTest
import WebKit
@testable import App8Engine

@MainActor
final class WebViewTests: XCTestCase {

    typealias Rules = DSL.Model.Component.WebView.Rules

    func testAddressRules() {
        XCTAssertTrue(Rules.loadable(URL(string: "https://example.com/a")!, debug: false))
        XCTAssertFalse(Rules.loadable(URL(string: "http://example.com/a")!, debug: true), "http only for local hosts")
        XCTAssertTrue(Rules.loadable(URL(string: "http://localhost:3000/")!, debug: true))
        XCTAssertFalse(Rules.loadable(URL(string: "http://localhost:3000/")!, debug: false), "not in release builds")
        XCTAssertFalse(Rules.loadable(URL(string: "file:///etc/hosts")!, debug: true))
        XCTAssertTrue(Rules.hostAllowed("help.example.com", patterns: ["*.example.com"]))
        XCTAssertTrue(Rules.hostAllowed("example.com", patterns: ["*.example.com"]))
        XCTAssertFalse(Rules.hostAllowed("example.com.other.org", patterns: ["*.example.com"]))
        XCTAssertTrue(Rules.hostAllowed("Example.com", patterns: ["example.com"]))
        XCTAssertTrue(Rules.matches("https://example.com/done?code=1", pattern: "https://example.com/done*"))
        XCTAssertFalse(Rules.matches("https://example.com/donate", pattern: "https://example.com/done?*"))
    }

    private func page(_ props: String, actions: String = "{}") -> String {
        """
        { "type": "view", "id": "page", "content": {
          "variables": { "site": { "type": "string", "initialValue": "https://example.com/help" },
                         "visited": { "type": "string", "initialValue": "" }, "closed": { "type": "boolean", "initialValue": false },
                         "failure": { "type": "string", "initialValue": "" } },
          "layout": { "width": 390, "height": 844 },
          "children": [ { "type": "webView", "id": "web", "content": {
            "properties": { \(props) },
            "layout": { "constraints": [ { "type": "top", "target": "superview" }, { "type": "bottom", "target": "superview" },
              { "type": "leading", "target": "superview" }, { "type": "trailing", "target": "superview" } ] },
            "actions": \(actions) } } ] } }
        """
    }

    func testLoadsTheURLWithItsOwnDataStoreAndDecidesNavigations() throws {
        let h = RenderHarness()
        try h.render(page(#""url": "{{site}}", "allowedHosts": ["*.example.com"], "prevent": ["https://example.com/done*"]"#,
                          actions: #"{ "onNavigate": [ { "type": "updateVariable", "variableName": "visited", "value": "{{navigation.url}}" },"# +
                                   #" { "type": "if", "condition": "{{navigation.prevented}}", "then": [ { "type": "updateVariable", "variableName": "closed", "value": true } ] } ] }"#))
        let view = try XCTUnwrap(h.find(CWebView.self))
        XCTAssertEqual(view.requestedURL?.absoluteString, "https://example.com/help")
        let web = try XCTUnwrap(view.webView)
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent, "own data store by default")
        XCTAssertTrue(web.configuration.userContentController.userScripts.isEmpty, "no script bridge")

        XCTAssertEqual(view.policy(for: URL(string: "https://docs.example.com/a")!), .allow)
        XCTAssertEqual(view.policy(for: URL(string: "https://other.org/")!), .inAppBrowser)
        XCTAssertEqual(view.policy(for: URL(string: "mailto:help@example.com")!), .system)
        XCTAssertEqual(view.policy(for: URL(string: "https://example.com/done?ok=1")!), .prevented)

        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        XCTAssertTrue(view.navigate(to: URL(string: "https://docs.example.com/a")!))
        XCTAssertEqual(vm.variableStore.getValue(name: "visited") as? String, "https://docs.example.com/a")
        XCTAssertFalse(view.navigate(to: URL(string: "https://example.com/done?ok=1")!))
        XCTAssertEqual(vm.variableStore.getValue(name: "closed") as? Bool, true, "a prevented return link runs onNavigate")
    }

    func testSharedUsesTheDefaultStoreAndPlainHttpIsRefused() throws {
        let h = RenderHarness()
        try h.render(page(#""url": "http://example.com/", "shared": true"#,
                          actions: #"{ "onError": [ { "type": "updateVariable", "variableName": "failure", "value": "{{error.message}}" } ] }"#))
        let view = try XCTUnwrap(h.find(CWebView.self))
        XCTAssertTrue(try XCTUnwrap(view.webView).configuration.websiteDataStore.isPersistent)
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        XCTAssertEqual(vm.variableStore.getValue(name: "failure") as? String, "Only https addresses load")
    }
}
