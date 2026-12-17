//
//  CollectionInteractionTests.swift
//  App8EngineTests
//
//  components.md, `interaction`: a collection reads it like every other component
//  (0.7.27; before, iOS ignored it on collections). `enabled: false` takes the list's
//  touches away (no taps in cells, no scrolling), as on web, where the list gets
//  `pointer-events: none`. An `enabled` expression on a collection inside a cell
//  follows the cell's item and leaves the outer list's selection working.
//

import XCTest
@testable import App8Engine

@MainActor
final class CollectionInteractionTests: XCTestCase {

    private func render(_ h: RenderHarness) throws -> (CViewModel, CCollectionViewModel) {
        try h.render(#"""
        { "id": "root", "type": "view", "content": {
            "variables": { "rows": { "type": "array", "initialValue": [ { "id": "a" }, { "id": "b" }, { "id": "c" } ] },
                           "chips": { "type": "array", "initialValue": [ 1, 2, 3, 4, 5, 6 ] },
                           "locked": { "type": "boolean", "initialValue": false },
                           "picked": { "type": "string", "initialValue": "" } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "list", "type": "collection", "content": {
              "interaction": { "enabled": "{{locked == false}}" },
              "properties": { "data": "{{rows}}", "selection": { "mode": "single", "binding": "{{picked}}" },
                "layout": { "type": "vertical", "itemHeight": 120 } },
              "layout": { "leading": 0, "width": 390, "top": 0, "height": 844 },
              "template": { "type": "view", "id": "row", "content": {
                "layout": { "width": 390, "height": 120 },
                "children": [ { "type": "collection", "id": "chipRow", "content": {
                  "interaction": { "enabled": "{{item.id != 'b'}}" },
                  "properties": { "data": "{{chips}}", "layout": { "type": "horizontal", "itemWidth": 80, "itemHeight": 60, "itemSpacing": 8 } },
                  "layout": { "top": 20, "leading": 0, "width": 390, "height": 60 },
                  "template": { "type": "view", "id": "chip", "content": { "layout": { "width": 80, "height": 60 } } } } } ] } }
            } } ] } }
        """#)
        h.drain()
        let list = try XCTUnwrap(h.find(App8CollectionView.self))
        list.layoutIfNeeded(); h.drain(0.05)
        return (try XCTUnwrap(h.viewModel("root", as: CViewModel.self)),
                try XCTUnwrap(h.viewModel("root.list", as: CCollectionViewModel.self)))
    }

    private func outerList(_ h: RenderHarness) throws -> App8CollectionView {
        try XCTUnwrap(h.find(App8CollectionView.self))
    }

    private func isInside(_ view: UIView?, _ ancestor: UIView) -> Bool {
        var v = view
        while let x = v { if x === ancestor { return true }; v = x.superview }
        return false
    }

    func testEnabledFalseTakesTheListsTouchesAway() throws {
        let h = RenderHarness()
        let (root, _) = try render(h)
        let list = try outerList(h)
        let wrapper = try XCTUnwrap(h.find(CCollectionView.self))
        let point = CGPoint(x: 200, y: 110)   // in row a, below its chips
        XCTAssertTrue(wrapper.isUserInteractionEnabled)
        XCTAssertTrue(isInside(h.superview.hitTest(point, with: nil), list), "enabled: the row takes the tap")

        try root.variableStore.setValue(name: "locked", value: true)
        h.drain()
        XCTAssertFalse(wrapper.isUserInteractionEnabled, "enabled false: no taps, no scrolling")
        XCTAssertFalse(isInside(h.superview.hitTest(point, with: nil), list))

        try root.variableStore.setValue(name: "locked", value: false)
        h.drain()
        XCTAssertTrue(wrapper.isUserInteractionEnabled)
    }

    func testAnEnabledExpressionInACellFollowsItsItemAndSelectionStillWorks() throws {
        let h = RenderHarness()
        let (root, vm) = try render(h)
        let list = try outerList(h)
        let cells = list.visibleCells.sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(cells.count, 3)
        let chipRows = cells.map { cell -> App8CollectionView? in h.find(App8CollectionView.self, in: cell.contentView) }
        let chipWrappers = cells.map { cell -> CCollectionView? in h.find(CCollectionView.self, in: cell.contentView) }
        XCTAssertEqual(chipWrappers.compactMap { $0?.isUserInteractionEnabled }, [true, false, true])

        // Row b: a touch on its chips reaches the row, not the chips.
        let inB = list.convert(CGPoint(x: 40, y: cells[1].frame.minY + 50), to: h.superview)
        let hit = h.superview.hitTest(inB, with: nil)
        XCTAssertTrue(isInside(hit, cells[1]))
        XCTAssertFalse(isInside(hit, try XCTUnwrap(chipRows[1])))
        // Row a: its chips take it.
        let inA = list.convert(CGPoint(x: 40, y: cells[0].frame.minY + 50), to: h.superview)
        XCTAssertTrue(isInside(h.superview.hitTest(inA, with: nil), try XCTUnwrap(chipRows[0])))

        vm.handleSelection(at: IndexPath(item: 1, section: 0))
        h.drain()
        XCTAssertEqual(root.variableStore.getValue(name: "picked") as? String, "b")
        vm.handleSelection(at: IndexPath(item: 2, section: 0))
        h.drain()
        XCTAssertEqual(root.variableStore.getValue(name: "picked") as? String, "c")
    }
}
