import XCTest
@testable import App8Engine

/// `showAlert` `"style": "actionSheet"` with `anchor` (actions.md, Action sheet).
@MainActor
final class ActionSheetTests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    func testStyleAndAnchorDecode() throws {
        let sheet = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "showAlert", "style": "actionSheet", "anchor": { "component": "title" }, "alertActions": [ { "title": "A" } ] }"#.utf8))
        XCTAssertEqual(sheet.style?.value, "actionSheet")
        XCTAssertEqual(sheet.anchor?.component, "title")
        let plain = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "showAlert", "style": 3, "anchor": "x" }"#.utf8))
        XCTAssertNil(plain.style?.value, "a style that is not text is no style")
        XCTAssertNil(plain.anchor?.component)
    }

    func testTheSheetPointsAtTheAnchorOrAtTheComponentThatRanIt() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "heading", "content": { "properties": { "text": "Heading" }, "layout": { "top": 60, "leading": 20 } } },
          { "type": "button", "id": "more", "content": {
            "properties": { "text": "More" },
            "layout": { "top": 700, "leading": 250, "width": 120, "height": 44 },
            "actions": { "tap": [ { "type": "showAlert", "style": "actionSheet", "alertActions": [ { "title": "A" } ] } ] } } }
        ] } }
        """)
        harness.drain(0.2)
        let button = try XCTUnwrap(all(harness.superview).compactMap { $0 as? CButtonView }.first)
        let model = try XCTUnwrap(button.contextMenuViewModel as? CButtonViewModel)
        let root = try XCTUnwrap(harness.window)
        let ctx = model.getVariableContext()
        XCTAssertTrue(model.actionSheetSource(nil, context: ctx, in: root) === button, "no anchor: the component that ran the action")
        let heading = try XCTUnwrap(model.actionSheetSource("heading", context: ctx, in: root))
        XCTAssertEqual(heading.accessibilityIdentifier, "heading")
        XCTAssertNil(model.actionSheetSource("missing", context: ctx, in: root), "an anchor not on screen: from the bottom")
    }
}
