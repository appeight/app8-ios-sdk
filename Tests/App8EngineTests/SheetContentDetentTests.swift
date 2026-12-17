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
}
