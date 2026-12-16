import XCTest
import UIKit
@testable import App8Engine

/// Second batch of 0.7.27: scroll to an item, popup height from its content,
/// dimming as a material, the page control look, live constraint constants,
/// permissions, the web flow with a return and live sources, and the fixes
/// that came with them.
@MainActor
final class Batch2Tests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func render(_ json: String, store: VariableStore, harness: RenderHarness) throws {
        let component = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
        harness.service.renderComponent(component, superview: harness.superview, parentPath: nil, parentVariableStore: store)
        harness.superview.layoutIfNeeded()
    }

    private func labelFrame(_ text: String, in harness: RenderHarness) -> CGRect? {
        all(harness.superview).compactMap { $0 as? UILabel }
            .first { $0.text == text && $0.window != nil }
            .map { $0.convert($0.bounds, to: harness.superview) }
    }

    // MARK: - 1. Scroll to an item

    private static func list(horizontal: Bool, count: Int, scroll: String) -> String {
        let layout = horizontal
            ? #""layout": { "type": "horizontal", "itemWidth": 80, "itemHeight": 36, "itemSpacing": 8, "contentInsets": { "left": 16, "right": 16 } }"#
            : #""layout": { "type": "vertical", "itemHeight": 50, "contentInsets": { "top": 10, "bottom": 10 } }"#
        return """
        { "type": "view", "id": "railRoot", "content": { "layout": { "width": 390, "height": 844 }, "children": [{
          "type": "collection", "id": "rail",
          "content": {
            "properties": { "data": "{{items}}", \(layout), "scrollToItem": \(scroll) },
            "layout": { "top": 0, "leading": 0, "width": 390, "height": \(horizontal ? 36 : 400) },
            "template": { "id": "cell", "type": "view", "content": { "children": [
              { "type": "label", "id": "name", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } }
            ] } }
          }
        }] } }
        """
    }

    private func store(count: Int, prefix: String, selected: String) throws -> VariableStore {
        let store = VariableStore()
        let items = (0..<count).map { ["id": "\(prefix)\($0)"] }
        try store.defineVariable(name: "items", definition: VariableDefinition(type: .array, initialValue: items))
        try store.defineVariable(name: "sel", definition: VariableDefinition(type: .string, initialValue: selected))
        return store
    }

    func testScrollToItemCentresTheItemOnFirstLayoutAndFollowsChanges() throws {
        let harness = RenderHarness()
        let store = try store(count: 12, prefix: "d", selected: "d6")
        try render(Self.list(horizontal: true, count: 12, scroll: #"{ "id": "{{sel}}" }"#), store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        let six = try XCTUnwrap(labelFrame("d6", in: harness), "item 6 is on screen")
        XCTAssertEqual(six.minX, 195 - 40, accuracy: 1, "the item's middle (80 wide) at the rail's middle")
        try store.setValue(name: "sel", value: "d0")
        harness.drain(0.8)
        let zero = try XCTUnwrap(labelFrame("d0", in: harness))
        XCTAssertEqual(zero.minX, 16, accuracy: 1, "the first item cannot be centred: the rail rests at its start")
        try store.setValue(name: "sel", value: "d11")
        harness.drain(0.8)
        let last = try XCTUnwrap(labelFrame("d11", in: harness))
        XCTAssertEqual(last.minX + 80, 390 - 16, accuracy: 1, "the last one rests at the end inset")
        try store.setValue(name: "sel", value: "nope")
        harness.drain(0.5)
        XCTAssertNotNil(labelFrame("d11", in: harness), "an id that matches nothing does nothing")
    }

    func testScrollToItemOnAVerticalListAtStartAndVisible() throws {
        let harness = RenderHarness()
        let store = try store(count: 30, prefix: "r", selected: "r20")
        try render(Self.list(horizontal: false, count: 30, scroll: #"{ "id": "{{sel}}", "position": "start", "animated": false }"#), store: store, harness: harness)
        harness.drain(0.3)
        let top = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first).adjustedContentInset.top
        let row = try XCTUnwrap(labelFrame("r20", in: harness))
        XCTAssertEqual(row.minY, top, accuracy: 1, "at the top inset (the safe area and the content inset)")
        try store.setValue(name: "sel", value: "r22")
        harness.drain(0.3)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r22", in: harness)).minY, top, accuracy: 1)
    }

    func testScrollToItemVisibleMovesTheLeast() throws {
        let harness = RenderHarness()
        let store = try store(count: 30, prefix: "r", selected: "r2")
        try render(Self.list(horizontal: false, count: 30, scroll: #"{ "id": "{{sel}}", "position": "visible", "animated": false }"#), store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r0", in: harness)).minY, cv.adjustedContentInset.top, accuracy: 1, "already shown: no scroll")
        try store.setValue(name: "sel", value: "r15")
        harness.drain(0.3)
        XCTAssertEqual(try XCTUnwrap(labelFrame("r15", in: harness)).minY + 50, 400 - cv.adjustedContentInset.bottom, accuracy: 1, "brought in at the bottom inset")
    }

    func testScrollToItemSectionPutsTheSectionAtTheTop() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        try store.defineVariable(name: "early", definition: VariableDefinition(type: .array, initialValue: (0..<20).map { ["id": "e\($0)"] }))
        try store.defineVariable(name: "late", definition: VariableDefinition(type: .array, initialValue: (0..<10).map { ["id": "l\($0)"] }))
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [{
          "type": "collection", "id": "agenda",
          "content": {
            "properties": {
              "sectionDefinitions": [{ "key": "early", "data": "{{early}}" }, { "key": "late", "data": "{{late}}" }],
              "layout": { "type": "vertical", "itemHeight": 50 },
              "scrollToItem": { "section": "late", "position": "start" }
            },
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 400 },
            "template": { "id": "cell", "type": "view", "content": { "children": [
              { "type": "label", "id": "name", "content": { "properties": { "text": "{{item.id}}" }, "layout": { "top": 0, "leading": 0 } } }
            ] } }
          }
        }] } }
        """
        try render(json, store: store, harness: harness)
        harness.drain(0.3)
        let cv = try XCTUnwrap(all(harness.superview).compactMap { $0 as? UICollectionView }.first)
        XCTAssertEqual(try XCTUnwrap(labelFrame("l0", in: harness)).minY, cv.adjustedContentInset.top, accuracy: 1, "the section's first row at the top")
    }

    func testScrollToItemOffsetAndLenientDecoding() throws {
        typealias C = CCollectionView
        XCTAssertEqual(C.scrollToItemOffset(start: 456, end: 536, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .center), 301)
        XCTAssertEqual(C.scrollToItemOffset(start: 16, end: 96, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .center), 0)
        XCTAssertEqual(C.scrollToItemOffset(start: 456, end: 536, current: 0, view: 390, before: 16, after: 16, lowest: 0, highest: 520, position: .start), 440)
        let spec = try JSONDecoder().decode(DSL.Model.Component.Collection.ScrollToItem.self, from: Data(#"{ "id": 7, "position": "middle", "animated": "x" }"#.utf8))
        XCTAssertEqual(spec.id, "7")
        XCTAssertEqual(spec.position, .center)
        XCTAssertTrue(spec.animated)
        let wrong = try JSONDecoder().decode(DSL.Model.Component.Collection.ScrollToItem.self, from: Data(#""d1""#.utf8))
        XCTAssertNil(wrong.id)
    }

    // MARK: - App harness (a window in a scene, as ShellTests)

    private var window: UIWindow!
    private var instance: App8.Instance!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window = nil
        instance = nil
    }

    private static func screen(_ id: String, children: [Any] = [], extra: [String: Any] = [:]) -> [String: Any] {
        var content: [String: Any] = ["navigationBar": ["hidden": true], "children": children]
        content.merge(extra) { $1 }
        return ["type": "screen", "id": id, "content": content]
    }

    private static func envelope(screens: [String: Any], app: [String: Any] = [:]) -> [String: Any] {
        var appJSON: [String: Any] = ["title": "Batch", "defaultUserInterfaceStyle": "light",
                                      "navigation": ["startFlow": "f", "flows": [["id": "f", "startScreen": "home"]]]]
        appJSON.merge(app) { $1 }
        return ["bundle": ["app": appJSON, "styles": [[Any]()], "components": [Any](), "screens": screens] as [String: Any]]
    }

    private func start(_ envelope: [String: Any]) async throws {
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        }
        window.makeKeyAndVisible()
        instance = App8.instance(dataSource: try ShellTests.DS(envelope: envelope))
        window.rootViewController = try await instance.startApp()
        window.layoutIfNeeded()
        try await wait(0.8)
    }

    private func wait(_ seconds: Double = 0.5) async throws {
        for _ in 0..<Int(seconds * 20) { try await Task.sleep(nanoseconds: 50_000_000) }
        window?.layoutIfNeeded()
    }

    private func find<T>(_ type: T.Type, in vc: UIViewController?) -> T? {
        guard let vc else { return nil }
        if let hit = vc as? T { return hit }
        for child in vc.children { if let hit = find(type, in: child) { return hit } }
        if let presented = vc.presentedViewController, presented !== vc { return find(type, in: presented) }
        return nil
    }

    private func tap(_ id: String) throws {
        let view = try XCTUnwrap(all(window).first { $0.accessibilityIdentifier == id && $0 is AnchorTapForwarding } as? AnchorTapForwarding, "view \(id)")
        view.forwardTap()
    }

    private var appStore: VariableStore? { (instance as? A8)?.appService?.appVariableStore }

    // MARK: - 2. Popup height from its content, 3. dimming as a material

    private static func box(_ id: String, _ constraints: [[String: Any]], hidden: String? = nil) -> [String: Any] {
        var content: [String: Any] = ["layout": ["constraints": constraints], "style": ["backgroundColor": "#CCCCCC"]]
        if let hidden { content["properties"] = ["isHidden": hidden] }
        return ["type": "view", "id": id, "content": content]
    }

    private static func popupApp(presentation: [String: Any], dimming: [String: Any]? = nil) -> [String: Any] {
        var transition: [String: Any] = ["preset": "popup", "presentation": presentation]
        if let dimming { transition["dimming"] = dimming }
        let open: [String: Any] = ["type": "view", "id": "open", "content": [
            "layout": ["top": 300, "leading": 40, "width": 120, "height": 44],
            "style": ["backgroundColor": "#3366FF"],
            "actions": ["tap": [["type": "navigation", "nextScreen": "card", "transition": transition]]],
        ] as [String: Any]]
        let card = screen("card", children: [
            box("first", [["type": "top", "target": "superview", "constant": 20], ["type": "leading", "target": "superview"],
                          ["type": "trailing", "target": "superview"], ["type": "height", "constant": 100]]),
            ["type": "label", "id": "extra", "content": [
                "properties": ["text": "{{more ? 'One line of text that goes on. A second line of text that goes on. A third line of text that goes on and on.' : 'Short'}}", "numberOfLines": 0],
                "layout": ["constraints": [["type": "top", "target": "first", "attribute": "bottom", "constant": 10], ["type": "leading", "target": "superview", "constant": 16],
                                           ["type": "trailing", "target": "superview", "constant": -16]]],
            ] as [String: Any]],
            box("second", [["type": "top", "target": "extra", "attribute": "bottom", "constant": 10], ["type": "leading", "target": "superview"],
                           ["type": "trailing", "target": "superview"], ["type": "height", "constant": 50],
                           ["type": "bottom", "target": "superview", "constant": -16]]),
        ], extra: ["style": ["backgroundColor": "#FFFFFF"]])
        return envelope(screens: ["home": screen("home", children: [open]), "card": card],
                        app: ["variables": ["more": ["type": "boolean", "initialValue": false]]])
    }

    func testPopupHeightFollowsItsContent() async throws {
        try await start(Self.popupApp(presentation: ["width": 300, "height": "content"]))
        try tap("open")
        try await wait(1.0)
        let modal = try XCTUnwrap(find(ModalViewController.self, in: window.rootViewController), "the popup opened")
        guard modal.presentationController?.containerView != nil else { return }
        let first = modal.view.convert(modal.view.bounds, to: nil)
        XCTAssertEqual(first.width, 300, accuracy: 0.5)
        let measured = try XCTUnwrap(modal.transitionManager?.presentationController?.presentation?.contentHeight)
        XCTAssertEqual(first.height, measured, accuracy: 0.5)
        XCTAssertEqual(first.midY, 874 / 2 + (window.safeAreaInsets.top - window.safeAreaInsets.bottom) / 2, accuracy: 1, "centred")
        let second = try XCTUnwrap(all(modal.view).first { $0.accessibilityIdentifier == "second" })
        XCTAssertEqual(modal.view.convert(second.frame, from: second.superview).maxY, first.height - 16, accuracy: 1, "the bottom child 16 above the card's bottom")
        // The card follows a change of its content.
        let before = first.height
        try appStore?.setValue(name: "more", value: true)
        try await wait(1.0)
        let grown = modal.view.convert(modal.view.bounds, to: nil)
        XCTAssertGreaterThan(grown.height, before + 20, "the longer text made it taller")
        XCTAssertEqual(grown.height, modal.transitionManager?.presentationController?.presentation?.contentHeight ?? 0, accuracy: 0.5)
    }

    func testPopupHeightStopsAtMaxHeight() async throws {
        try await start(Self.popupApp(presentation: ["width": 300, "height": "content", "maxHeight": 120]))
        try tap("open")
        try await wait(1.0)
        let modal = try XCTUnwrap(find(ModalViewController.self, in: window.rootViewController))
        guard modal.presentationController?.containerView != nil else { return }
        XCTAssertEqual(modal.view.bounds.height, 120, accuracy: 0.5)
    }

    func testDimmingDrawsItsMaterial() async throws {
        let material: [[String: Any]] = [["id": "shade", "type": "fill", "content": ["gradient": [
            "start": ["x": 0.5, "y": 0, "color": "#00000000"], "end": ["x": 0.5, "y": 1, "color": "#000000AA"]]]]]
        try await start(Self.popupApp(presentation: ["width": 300, "height": 200], dimming: ["opacity": 1, "material": material]))
        try tap("open")
        try await wait(1.0)
        let modal = try XCTUnwrap(find(ModalViewController.self, in: window.rootViewController))
        guard let container = modal.presentationController?.containerView else { return }
        let dim = try XCTUnwrap(all(container).first { $0.accessibilityIdentifier == "app8.dimming" })
        XCTAssertEqual(dim.alpha, 1, accuracy: 0.01, "faded in to opacity")
        XCTAssertNotNil(all(dim).first { $0 is MaterialView }, "the material draws")
        XCTAssertNil(dim.backgroundColor, "instead of the colour")
    }

    func testModalContentHeightAndDimmingMaterialDecode() throws {
        let p = try JSONDecoder().decode(DSL.Model.ScreenTransition.ModalPresentation.self,
                                         from: Data(#"{ "height": "content", "maxHeight": "50%" }"#.utf8))
        XCTAssertEqual(p.height, .content)
        XCTAssertEqual(p.maxHeight, .fraction(0.5))
        let lenient = try JSONDecoder().decode(DSL.Model.ScreenTransition.ModalPresentation.self, from: Data(#"{ "maxHeight": true }"#.utf8))
        XCTAssertNil(lenient.maxHeight)
        let d = try JSONDecoder().decode(DSL.Model.ScreenTransition.Dimming.self, from: Data(##"{ "material": "x", "color": "#112233" }"##.utf8))
        XCTAssertNil(d.material, "a material that is not a list is left out")
        var r = DSL.Model.ScreenTransition.ResolvedModalPresentation(
            width: .points(300), height: .content, maxHeight: .points(150), align: .center, margin: .zero,
            corner: nil, shadow: nil, ignoresSafeArea: false, avoidsKeyboard: true)
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        XCTAssertEqual(r.size(in: bounds, safeArea: .zero).height, 150, "unmeasured: the most it may be")
        r.contentHeight = 96
        XCTAssertEqual(r.size(in: bounds, safeArea: .zero).height, 96)
        XCTAssertEqual(r.size(in: bounds, safeArea: .zero).width, 300, "the width is never the content's")
    }
}
