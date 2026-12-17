import XCTest
import UIKit
@testable import App8Engine

/// app.json `background` (navigation.md, "App background"), since 0.7.26: drawn
/// once behind every screen, still while screens move; a screen without its own
/// background shows it, one with its own covers it.
@MainActor
final class AppBackgroundTests: XCTestCase {
    private typealias DS = SearchFillsBarTests.BundleDataSource

    private static let appColor = "#D9C8A9"
    private static let ownColor = "#2B4F81"

    private static func fill(_ id: String, _ color: String) -> [String: Any] {
        ["id": id, "type": "fill", "content": ["solid": color]]
    }

    private static func screen(_ id: String, own: Bool = false) -> [String: Any] {
        var content: [String: Any] = ["navigationBar": ["hidden": true], "children": [] as [Any]]
        if own { content["style"] = ["material": [fill("\(id)Fill", ownColor)]] }
        return ["type": "screen", "id": id, "content": content]
    }

    private static func envelope(background: Bool, start: String = "home", initialTab: String = "a") -> [String: Any] {
        var app: [String: Any] = ["title": "T", "defaultUserInterfaceStyle": "light",
                                  "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": start]]]]
        // The material as a pointer to a shared material, the way bundles share it.
        if background { app["background"] = ["style": ["material": ["id": "appMaterial"]]] }
        let tabs: [String: Any] = ["type": "tabBarScreen", "id": "tabs", "content": ["initialTab": initialTab, "tabs": [
            ["id": "a", "label": "A", "icon": "house", "screen": "home"],
            ["id": "b", "label": "B", "icon": "star", "screen": "covered"]
        ]]]
        return ["bundle": [
            "app": app,
            // One styles file: a list of style entities.
            "styles": [[["id": "appMaterial", "type": "material", "content": [fill("appFill", appColor)]]]], "components": [],
            "screens": ["home": screen("home"), "other": screen("other"), "covered": screen("covered", own: true), "tabs": tabs]
        ] as [String: Any]]
    }

    private func start(_ env: [String: Any]) async throws -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.makeKeyAndVisible()
        let instance = App8.instance(dataSource: try DS(envelope: env))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        for _ in 0..<6 { try await Task.sleep(nanoseconds: 100_000_000) }
        return window
    }

    private func views(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(views) }

    /// The colour drawn at a point of the window.
    private func color(at point: CGPoint, in window: UIWindow) -> String {
        window.layoutIfNeeded()
        var px = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // UIKit's flipped coordinates, moved so the point lands on the one pixel.
            ctx.translateBy(x: 0, y: 1); ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -point.x, y: -point.y)
            window.layer.render(in: ctx)
        }
        return String(format: "#%02X%02X%02X", px[0], px[1], px[2])
    }

    private func settle(_ nav: UINavigationController?, count: Int) async throws {
        for _ in 0..<40 {
            if let nav, nav.viewControllers.count == count, nav.transitionCoordinator == nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
    }

    private let probe = CGPoint(x: 200, y: 500)

    func testDrawnOnceBehindPushedScreensAndStill() async throws {
        let window = try await start(Self.envelope(background: true))
        defer { window.rootViewController = nil }
        let root = try XCTUnwrap(window.rootViewController)
        let background = try XCTUnwrap(root.view.subviews.first as? AppBackgroundView, "behind the flows")
        XCTAssertEqual(background.frame, root.view.bounds)
        XCTAssertEqual(color(at: probe, in: window), Self.appColor, "a screen without its own background is clear")

        let home = try XCTUnwrap(views(window).compactMap { $0.next as? ScreenViewController }.first)
        let nav = home.navigationController
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .push(screenId: "other", params: [:])))
        try await settle(nav, count: 2)
        XCTAssertEqual(nav?.viewControllers.count, 2)
        XCTAssertTrue(root.view.subviews.first === background, "the same view, not moved with the screens")
        XCTAssertEqual(background.frame, root.view.bounds)
        XCTAssertEqual(views(window).filter { $0 is AppBackgroundView }.count, 1, "drawn once")
        XCTAssertEqual(color(at: probe, in: window), Self.appColor)

        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .push(screenId: "covered", params: [:])))
        try await settle(nav, count: 3)
        XCTAssertEqual(color(at: probe, in: window), Self.ownColor, "a screen with its own background covers it")
    }

    func testShowsBehindTabsAndInAModal() async throws {
        let window = try await start(Self.envelope(background: true, start: "tabs"))
        defer { window.rootViewController = nil }
        XCTAssertEqual(color(at: probe, in: window), Self.appColor, "first tab")
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .presentModal(screenId: "other", params: [:], style: .fullScreen, detents: nil, grabber: nil)))
        try await settle(nil, count: 0)
        XCTAssertNotNil(window.rootViewController?.presentedViewController)
        XCTAssertEqual(color(at: probe, in: window), Self.appColor, "a full-screen modal shows it too")
    }

    /// `appBackground: false` on a sheet: no copy of the app background behind its
    /// screens, and a clear modal view, so the system's sheet material shows.
    func testSheetWithoutAppBackground() async throws {
        let window = try await start(Self.envelope(background: true, start: "tabs"))
        defer { window.rootViewController = nil }
        var request = NavigationRequest(type: .presentModal(screenId: "other", params: [:], style: .sheet, detents: nil, grabber: nil))
        request.appBackground = false
        NotificationCenter.default.post(name: .app8NavigationRequest, object: request)
        try await settle(nil, count: 0)
        let modal = try XCTUnwrap(window.rootViewController?.presentedViewController as? ModalViewController)
        XCTAssertFalse(modal.drawsAppBackground)
        XCTAssertFalse(views(modal.view).contains { $0.accessibilityIdentifier == "app8.appBackground" }, "no copy of the app background")
        XCTAssertEqual(modal.view.backgroundColor, .clear)
        // The default keeps the copy (a fresh app: a sheet does not go away in a logic test).
        window.rootViewController = nil
        let second = try await start(Self.envelope(background: true, start: "tabs"))
        defer { second.rootViewController = nil }
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .presentModal(screenId: "other", params: [:], style: .sheet, detents: nil, grabber: nil)))
        try await settle(nil, count: 0)
        let plain = try XCTUnwrap(second.rootViewController?.presentedViewController as? ModalViewController)
        XCTAssertTrue(plain !== modal && plain.drawsAppBackground)
        XCTAssertTrue(views(plain.view).contains { $0.accessibilityIdentifier == "app8.appBackground" })
    }

    func testAppBackgroundFalseDecodes() throws {
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "navigation", "nextScreen": "x", "presentation": "sheet", "appBackground": false }"#.utf8))
        XCTAssertEqual(action.appBackground, false)
    }

    func testATabWithItsOwnBackgroundCoversIt() async throws {
        let window = try await start(Self.envelope(background: true, start: "tabs", initialTab: "b"))
        defer { window.rootViewController = nil }
        XCTAssertEqual(color(at: probe, in: window), Self.ownColor)
        XCTAssertEqual(views(window).filter { $0 is AppBackgroundView }.count, 1)
    }

    func testWithoutItNothingChanges() async throws {
        let window = try await start(Self.envelope(background: false))
        defer { window.rootViewController = nil }
        XCTAssertTrue(views(window).allSatisfy { !($0 is AppBackgroundView) })
        let root = try XCTUnwrap(window.rootViewController)
        XCTAssertNil(root.view.backgroundColor)
    }

    func testDecodesTheSectionBackgroundShape() throws {
        let app = try JSONDecoder().decode(DSL.Model.App.self, from: Data(##"{ "background": { "style": { "material": [ { "id": "f", "type": "fill", "content": { "solid": "#FF0000" } } ], "alpha": 0.5 } } }"##.utf8))
        XCTAssertNotNil(app.background?.style?.material)
        XCTAssertEqual(app.background?.style?.alpha, 0.5)
        XCTAssertNil(AppBackgroundView.resolve(.init(style: nil), resolver: nil), "nothing to draw")
    }
}
