import XCTest
@testable import App8Engine

/// `contextMenu.trigger: "tap"` and item `selected` (context-menu.md, Menu on tap).
@MainActor
final class MenuOnTapTests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    func testTapTriggerInstallsTheButtonMenuWithTheCheckmark() throws {
        let harness = RenderHarness()
        let store = VariableStore()
        try store.defineVariable(name: "sort", definition: VariableDefinition(type: .string, initialValue: "date"))
        let json = """
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "button", "id": "sortButton", "content": {
            "properties": { "text": "Sort" },
            "layout": { "top": 100, "leading": 20, "width": 120, "height": 44 },
            "contextMenu": { "trigger": "tap", "items": [
              { "id": "name", "title": "Name", "selected": "{{sort == 'name'}}", "actions": [ { "type": "updateVariable", "variableName": "sort", "value": "name" } ] },
              { "id": "date", "title": "Date", "selected": "{{sort == 'date'}}", "actions": [ { "type": "updateVariable", "variableName": "sort", "value": "date" } ] }
            ] } } }
        ] } }
        """
        let component = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
        harness.service.renderComponent(component, superview: harness.superview, parentPath: nil, parentVariableStore: store)
        harness.superview.layoutIfNeeded()
        harness.drain(0.2)
        let tapButton = try XCTUnwrap(all(harness.superview).compactMap { $0 as? MenuTapButton }.first, "a tap trigger installs the button menu")
        XCTAssertTrue(tapButton.showsMenuAsPrimaryAction)
        XCTAssertNotNil(tapButton.menu)
        let host = try XCTUnwrap(tapButton.superview)
        XCTAssertTrue(host.interactions.filter { $0 is UIContextMenuInteraction }.isEmpty, "no long-press context menu")
        XCTAssertEqual(tapButton.frame.size, host.bounds.size)
        let menu = try XCTUnwrap(ContextMenuBinder.binder(of: host)?.makeMenu(immediate: true))
        let rows = menu.children.compactMap { $0 as? UIAction }
        XCTAssertEqual(rows.map(\.title), ["Name", "Date"])
        XCTAssertEqual(rows.map(\.state), [.off, .on])
    }

    func testLongPressStaysTheDefault() throws {
        let menu = try JSONDecoder().decode(DSL.Model.ContextMenu.self, from: Data(#"{ "items": [ { "id": "a", "title": "A", "actions": [] } ] }"#.utf8))
        XCTAssertFalse(menu.opensOnTap)
        XCTAssertNil(menu.items.first?.selected)
    }
}
