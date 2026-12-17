//
//  SheetContentDetentTests.swift
//  App8EngineTests
//
//  Sheet detent "content" (navigation.md, Sheet as tall as its content): the
//  sheet is as tall as its screen's content.
//

import XCTest
@testable import App8Engine

@MainActor
private final class ContentSheetLoader: ScreenLoaderProtocol {
    func loadScreen(id: String) async throws -> DSL.Model.Component.`Any` {
        // A 180 pt box 20 pt below the top and 20 pt above the bottom: 220 pt of content.
        let json = ##"""
        { "id": "\##(id)", "type": "screen", "content": { "properties": { "backgroundColor": "#FFFFFF" }, "children": [
          { "type": "view", "id": "box", "content": { "layout": { "height": 180, "constraints": [
            { "type": "top", "target": "superview", "constant": 20 },
            { "type": "leading", "target": "superview", "constant": 16 },
            { "type": "trailing", "target": "superview", "constant": -16 },
            { "type": "bottom", "target": "superview", "constant": -20 } ] } } } ] } }
        """##
        return try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
    }
}

/// A sheet with a consent row and a button pinned to the bottom safe area,
/// placed below the row by prioritised tops (the row's inner text is a label
/// or a text view that does not scroll).
@MainActor
private final class ConsentSheetLoader: ScreenLoaderProtocol {
    let inner: String
    init(inner: String) { self.inner = inner }
    func loadScreen(id: String) async throws -> DSL.Model.Component.`Any` {
        let json = ##"""
        { "id": "\##(id)", "type": "screen", "content": { "properties": { "backgroundColor": "#FFFFFF" },
          "variables": { "terms": { "type": "string", "initialValue": "" } }, "children": [
          { "type": "label", "id": "title", "content": { "properties": { "text": "Title" }, "style": { "text": { "fontSize": 17 } }, "layout": { "constraints": [
            { "type": "top", "target": "superview", "constant": 60 }, { "type": "leading", "target": "superview", "constant": 25 }, { "type": "trailing", "target": "superview", "constant": -25 } ] } } },
          { "type": "view", "id": "consent", "content": { "layout": { "constraints": [
            { "type": "top", "target": "sibling(title)", "attribute": "bottom", "constant": 38 },
            { "type": "leading", "target": "superview" }, { "type": "trailing", "target": "superview" } ] },
            "children": [ \##(inner) ] } },
          { "type": "view", "id": "go", "content": { "layout": { "height": 57, "constraints": [
            { "type": "leading", "target": "superview", "constant": 25 }, { "type": "trailing", "target": "superview", "constant": -25 },
            { "type": "top", "target": "sibling(consent)", "attribute": "bottom", "constant": 12, "priority": 999 },
            { "type": "top", "target": "sibling(title)", "attribute": "bottom", "constant": 45, "op": ">=", "priority": "defaultHigh" },
            { "type": "bottom", "target": "safeArea", "constant": -6 } ] } } } ] } }
        """##
        return try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
    }
}

private final class ContentSheetDataSource: App8DataSource, @unchecked Sendable {
    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }
}

@MainActor
final class SheetContentDetentTests: XCTestCase {

    /// A view pinned only to the bottom counts in the measured height, below the others.
    func testBottomPinnedViewCounts() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 1))
        let top = UIView(), bottom = UIView()
        for v in [top, bottom] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), top.heightAnchor.constraint(equalToConstant: 40),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor), top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16), bottom.heightAnchor.constraint(equalToConstant: 50),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor), bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        func fit() -> CGFloat {
            root.systemLayoutSizeFitting(CGSize(width: 390, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        }
        XCTAssertLessThan(fit(), 70, "without help the bottom view hangs over the top one")
        let stacking = SheetContentDetent.bottomPinnedStacking(in: root)
        NSLayoutConstraint.activate(stacking)
        XCTAssertEqual(fit(), 20 + 40 + 50 + 16, accuracy: 0.5)
        NSLayoutConstraint.deactivate(stacking)
    }

    /// A button pinned to the bottom safe area with prioritised tops (an
    /// equal one and a minimum below the view above it) counts in full.
    func testBottomButtonWithPrioritisedTopsCounts() {
        for variant in 0..<3 {
            let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 1))
            let top = UIView(), button = UIView()
            for v in [top, button] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
            NSLayoutConstraint.activate([
                top.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), top.heightAnchor.constraint(equalToConstant: 40),
                top.leadingAnchor.constraint(equalTo: root.leadingAnchor), top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                button.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -16), button.heightAnchor.constraint(equalToConstant: 50),
                button.leadingAnchor.constraint(equalTo: root.leadingAnchor), button.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
            let equal = button.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 24)
            let least = button.topAnchor.constraint(greaterThanOrEqualTo: top.bottomAnchor, constant: 24)
            let fromTop = button.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: 84)
            switch variant {
            case 0: equal.priority = .defaultHigh; least.priority = UILayoutPriority(999); NSLayoutConstraint.activate([equal, least])
            case 1: equal.priority = .defaultLow; least.priority = .defaultHigh; NSLayoutConstraint.activate([equal, least])
            default: equal.priority = .defaultLow; fromTop.priority = .defaultHigh; NSLayoutConstraint.activate([equal, fromTop])
            }
            let stacking = SheetContentDetent.bottomPinnedStacking(in: root)
            NSLayoutConstraint.activate(stacking)
            let fit = root.systemLayoutSizeFitting(CGSize(width: 390, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            NSLayoutConstraint.deactivate(stacking)
            XCTAssertEqual(fit, 20 + 40 + 24 + 50 + 16, accuracy: 0.5, "variant \(variant)")
        }
    }

    func testContentDecodes() throws {
        let list = try JSONDecoder().decode([DSL.Model.Action.SheetDetent].self, from: Data(#"["content", 250, "60%", "large"]"#.utf8))
        XCTAssertEqual(list, [.content, .fixed(250), .fraction(0.6), .large])
    }

    func testTheSheetMeasuresItsScreen() async throws {
        let context = App8Context()
        let service = App8Service(publicDataSource: ContentSheetDataSource(), context: context)
        let app = try JSONDecoder().decode(DSL.Model.App.self, from: Data("""
        { "id": "content-sheet", "navigation": { "startFlow": "main", "flows": [ { "id": "main", "startScreen": "home" } ] } }
        """.utf8))
        let coordinator = FlowCoordinator(app: app, screenLoader: ContentSheetLoader(), appService: service, context: context)
        defer { coordinator.stop() }
        let rootVC = try await coordinator.start()
        let flowVC = try XCTUnwrap(coordinator.currentFlowViewController)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .presentModal(
            screenId: "card", params: [:], style: .sheet, detents: [.content], grabber: nil)))
        let deadline = Date().addingTimeInterval(5)
        while flowVC.modals.isEmpty && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        let modal = try XCTUnwrap(flowVC.presentedModal)
        let sizer = try XCTUnwrap(modal.contentDetent, "a content detent measures the screen")
        let height = try XCTUnwrap(sizer.height)
        // 220 pt of content, less the bottom safe area the sheet adds below when on screen.
        XCTAssertLessThanOrEqual(height, 220.5)
        XCTAssertGreaterThan(height, 180)
        let ids = modal.sheetPresentationController?.detents.map(\.identifier) ?? []
        XCTAssertEqual(ids, [SheetContentDetent.identifier])
    }

    private func sheetHeight(loader: ScreenLoaderProtocol, later: (@MainActor (ModalViewController) throws -> Void)? = nil) async throws -> (CGFloat, CGFloat) {
        let context = App8Context()
        let service = App8Service(publicDataSource: ContentSheetDataSource(), context: context)
        let app = try JSONDecoder().decode(DSL.Model.App.self, from: Data("""
        { "id": "content-sheet", "navigation": { "startFlow": "main", "flows": [ { "id": "main", "startScreen": "home" } ] } }
        """.utf8))
        let coordinator = FlowCoordinator(app: app, screenLoader: loader, appService: service, context: context)
        defer { coordinator.stop() }
        let rootVC = try await coordinator.start()
        let flowVC = try XCTUnwrap(coordinator.currentFlowViewController)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .presentModal(
            screenId: "card", params: [:], style: .sheet, detents: [.content], grabber: nil)))
        let deadline = Date().addingTimeInterval(5)
        while flowVC.modals.isEmpty && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        try? await Task.sleep(nanoseconds: 600_000_000)
        let modal = try XCTUnwrap(flowVC.presentedModal)
        let first = try XCTUnwrap(modal.contentDetent?.height)
        guard let later else { return (first, first) }
        try later(modal)
        try? await Task.sleep(nanoseconds: 600_000_000)
        // A unit-test sheet is not in a window, so the re-measure that
        // viewDidLayoutSubviews schedules does not run here; measure as it would
        // (the LateText fixture shows the sheet growing on a device).
        modal.contentDetent?.measureNow(width: modal.view.bounds.width)
        return (first, try XCTUnwrap(modal.contentDetent?.height))
    }

    /// The consent row counts: the button sits below it by a prioritised top.
    func testAButtonBelowARowByPrioritisedTopsCounts() async throws {
        let row = #"{ "type": "%@", "id": "terms", "content": { "properties": { "text": "I agree to the terms of the service and the privacy rules of this app.", "scrollEnabled": false, "isEnabled": false }, "style": { "text": { "fontSize": 15 } }, "layout": { "constraints": [ { "type": "top", "target": "superview", "constant": 12 }, { "type": "bottom", "target": "superview", "constant": -12 }, { "type": "leading", "target": "superview", "constant": 56 }, { "type": "trailing", "target": "superview", "constant": -25 } ] } } }"#
        for kind in ["label", "textView"] {
            let (height, _) = try await sheetHeight(loader: ConsentSheetLoader(inner: String(format: row, kind)))
            // Without the row: 60 + ~20 + 45 + 57 + 6 = ~188 (less the safe area). With it: 60 + ~20 + 38 + 24 + text + 12 + 57 + 6.
            XCTAssertGreaterThan(height, 60 + 18 + 38 + 24 + 30 + 12 + 57 + 6 - 34 - 2, kind)
        }
    }

    /// A text view whose text arrives after the sheet opened (loaded data):
    /// the text shows and the sheet grows with it.
    func testTheSheetGrowsWithATextThatArrivesLater() async throws {
        let row = #"{ "type": "textView", "id": "terms", "content": { "properties": { "text": "{{terms}}", "scrollEnabled": false, "isEnabled": false }, "style": { "text": { "fontSize": 15 } }, "layout": { "constraints": [ { "type": "top", "target": "superview", "constant": 12 }, { "type": "bottom", "target": "superview", "constant": -12 }, { "type": "leading", "target": "superview", "constant": 56 }, { "type": "trailing", "target": "superview", "constant": -25 } ] } } }"#
        let (first, grown) = try await sheetHeight(loader: ConsentSheetLoader(inner: row)) { modal in
            let store = try XCTUnwrap(modal.topScreenViewController?.screenVariableStore)
            try store.setValue(name: "terms", value: "I agree to the terms of the service and to the privacy rules of this app, which apply to every order and every payment.")
        }
        XCTAssertGreaterThan(grown, first + 30)
    }

    private func textViews(in view: UIView) -> [UITextView] {
        view.subviews.flatMap { ($0 as? UITextView).map { [$0] } ?? textViews(in: $0) }
    }
}
