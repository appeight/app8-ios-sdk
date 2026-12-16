import XCTest
@testable import App8Engine

/// Animated changes of a collection (collections.md, "Animated Changes").
final class CollectionChangesTests: XCTestCase {

    private typealias State = [(key: String, items: [String])]

    func testInsertsMovesAndRemovals() throws {
        let old: State = [("", ["a", "b", "c", "d"])]
        let new: State = [("", ["d", "a", "x", "c"])]
        let c = try XCTUnwrap(CollectionChanges(from: old, to: new))
        XCTAssertEqual(c.removed, [IndexPath(item: 1, section: 0)])
        XCTAssertEqual(c.added, [IndexPath(item: 2, section: 0)])
        XCTAssertEqual(c.moved, [.init(from: IndexPath(item: 3, section: 0), to: IndexPath(item: 0, section: 0))])
        XCTAssertFalse(c.replacesSections)
    }

    func testReplacedSectionsKeepTheOthers() throws {
        let c = try XCTUnwrap(CollectionChanges(from: [("tabs", ["t"]), ("list-a", ["1"])], to: [("tabs", ["t"]), ("list-b", ["1"])]))
        XCTAssertEqual(c.removedSections, [1])
        XCTAssertEqual(c.addedSections, [1])
        XCTAssertTrue(c.replacesSections)
        XCTAssertTrue(c.removed.isEmpty && c.added.isEmpty && c.moved.isEmpty)
    }

    func testReorderedOrRepeatedSectionsReload() {
        XCTAssertNil(CollectionChanges(from: [("a", []), ("b", [])], to: [("b", []), ("a", [])]))
        XCTAssertNil(CollectionChanges(from: [("a", []), ("a", [])], to: [("a", [])]))
        XCTAssertEqual(CollectionChanges(from: [("a", ["1"])], to: [("a", ["1"])])?.isEmpty, true)
    }

    func testIdentitiesAreUnique() {
        XCTAssertEqual(CollectionChanges.identities(["x", nil, "x", "y"]), ["x", "@1", "x#1", "y"])
    }

    /// Random edits, as UIKit applies them: any wrong index path makes it throw.
    @MainActor
    func testRandomChangesApplyOnScreenAndKeepCellsByIdentity() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "id": "root", "type": "view", "content": {
            "variables": { "tab": { "type": "number", "initialValue": 0 }, "rows": { "type": "array", "initialValue": [ { "id": "a" }, { "id": "b" } ] } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "list", "type": "collection", "content": {
              "properties": { "changes": { "itemId": "id", "position": "{{tab}}" }, "sectionDefinitions": [
                { "key": "head", "data": "{{[{'id': 'head'}]}}", "templateName": "row" },
                { "key": "rows-{{tab}}", "data": "{{rows}}", "templateName": "row" } ] },
              "layout": { "type": "vertical", "leading": 0, "trailing": 0, "top": 0, "bottom": 0 },
              "templates": { "row": { "type": "label", "id": "row", "content": { "properties": { "text": "{{item.id}}" } } } }
            } } ] } }
        """)
        let root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
        let list = try XCTUnwrap(harness.viewModel("root.list", as: CCollectionViewModel.self))
        let view = try XCTUnwrap(Self.find(UICollectionView.self, in: XCTUnwrap(harness.window)))
        func settle(_ t: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        settle()
        XCTAssertEqual(list.currentSections.map(\.key), ["head", "rows-0"])
        var random = SystemRandomNumberGenerator()
        for step in 0..<41 {
            let ids = step == 40 ? ["i3", "i1", "i2"] : (0..<12).shuffled(using: &random).prefix(Int.random(in: 0...12, using: &random)).map { "i\($0)" }
            if step % 7 == 6 { try root.variableStore.setValue(name: "tab", value: step % 2) }
            try root.variableStore.setValue(name: "rows", value: ids.map { ["id": $0] })
            settle(0.02)
            XCTAssertEqual(view.numberOfItems(inSection: 1), ids.count)
        }
        settle(0.6)
        let shown = view.indexPathsForVisibleItems.sorted().filter { $0.section == 1 }.compactMap { view.cellForItem(at: $0).flatMap { Self.find(UILabel.self, in: $0) }?.text }
        let expected = (root.variableStore.getValue(name: "rows") as? [[String: Any]])?.compactMap { $0["id"] as? String }
        XCTAssertEqual(shown, expected)
        XCTAssertFalse(expected?.isEmpty ?? true)
    }

    @MainActor
    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let hit = view as? T { return hit }
        for sub in view.subviews { if let hit = find(type, in: sub) { return hit } }
        return nil
    }
}
