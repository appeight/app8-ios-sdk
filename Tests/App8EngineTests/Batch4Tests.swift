//
//  Batch4Tests.swift
//  App8EngineTests
//
//  0.7.27, fourth batch: masonry collections, horizontal lists as tall as
//  their tallest item.
//

import XCTest
@testable import App8Engine

@MainActor
final class Batch4Tests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    /// A collection of blocks whose heights come from the data.
    private static let fixedBlock = #"""
    { "type": "view", "id": "block", "content": {
      "layout": { "height": "{{item.h}}" },
      "style": { "material": [ { "id": "f", "type": "fill", "content": { "solid": "#88AACC" } } ] } } }
    """#

    /// A block whose height comes from its content (a child of the item's height).
    private static let contentBlock = #"""
    { "type": "view", "id": "block", "content": {
      "style": { "material": [ { "id": "f", "type": "fill", "content": { "solid": "#88AACC" } } ] },
      "children": [ { "type": "view", "id": "inner", "content": { "layout": { "top": 0, "leading": 0, "width": 20, "height": "{{item.h}}",
        "constraints": [ { "type": "bottom", "target": "superview", "constant": 0, "op": "<=" } ] } } } ] } }
    """#

    private func render(_ h: RenderHarness, layout: String, heights: [Int], variables: String = "", template: String = fixedBlock) throws -> UICollectionView {
        let rows = heights.enumerated().map { #"{ "id": "t\#($0.offset)", "h": \#($0.element) }"# }.joined(separator: ",")
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "rows": { "type": "array", "initialValue": [\(rows)] }\(variables) },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "list", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 844 },
            "properties": { "data": "{{rows}}", "layout": \(layout) },
            "template": \(template) } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.3)
        root.layoutIfNeeded()
        return try XCTUnwrap(all(root).compactMap { $0 as? UICollectionView }.first)
    }

    private func frames(_ cv: UICollectionView, section: Int = 0) -> [CGRect] {
        (0..<cv.numberOfItems(inSection: section)).compactMap { cv.layoutAttributesForItem(at: IndexPath(item: $0, section: section))?.frame }
    }

    // MARK: - 1. Masonry

    func testMasonryPlacesEachItemInTheShortestColumnAtItsOwnHeight() {
        let r = MasonryPlacement.place(count: 5, lineWidth: 350, columns: 2, itemSpacing: 10, lineSpacing: 8, byItems: false, fillSingle: false, scale: 3) { i, _ in [100, 60, 30, 50, 40][i] }
        XCTAssertEqual(r.columnWidth, 170)
        XCTAssertEqual(r.frames.map { [$0.minX, $0.minY, $0.height] }, [[0, 0, 100], [180, 0, 60], [180, 68, 30], [180, 106, 50], [0, 108, 40]])
        XCTAssertEqual(r.height, 156)
    }

    func testMasonryBalanceByItemsLeavesTheGapsOut() {
        let heights: [CGFloat] = [50, 24, 24, 5]
        let byHeight = MasonryPlacement.place(count: 4, lineWidth: 200, columns: 2, itemSpacing: 0, lineSpacing: 8, byItems: false, fillSingle: false, scale: 3) { i, _ in heights[i] }
        let byItems = MasonryPlacement.place(count: 4, lineWidth: 200, columns: 2, itemSpacing: 0, lineSpacing: 8, byItems: true, fillSingle: false, scale: 3) { i, _ in heights[i] }
        XCTAssertEqual(byHeight.frames.map(\.minX), [0, 100, 100, 0])
        XCTAssertEqual(byItems.frames.map(\.minX), [0, 100, 100, 100])
    }

    func testMasonryColumnWidthRoundsDownToTheDevicePixel() {
        XCTAssertEqual(MasonryPlacement.columnWidth(lineWidth: 343, columns: 2, itemSpacing: 11, scale: 3), 166)
        let w = MasonryPlacement.columnWidth(lineWidth: 101, columns: 3, itemSpacing: 0, scale: 3)
        XCTAssertLessThanOrEqual(w * 3, 101)
        XCTAssertEqual(w * 3, (w * 3).rounded(), accuracy: 1e-9)
    }

    func testMasonryCollectionLaysItsItemsOutInColumns() throws {
        let cv = try render(RenderHarness(), layout: #"{ "type": "masonry", "columns": 2, "itemSpacing": 10, "lineSpacing": 8, "contentInsets": { "left": 20, "right": 20 } }"#, heights: [100, 60, 30, 50, 40])
        let f = frames(cv)
        XCTAssertEqual(f.count, 5)
        XCTAssertEqual(f.map { [$0.minX, $0.minY, $0.width, $0.height] },
                       [[20, 0, 170, 100], [200, 0, 170, 60], [200, 68, 170, 30], [200, 106, 170, 50], [20, 108, 170, 40]])
    }

    func testMasonryColumnsTakeAnExpressionAndALoneItemCanFillTheLine() throws {
        let cv = try render(RenderHarness(), layout: #"{ "type": "masonry", "columns": "{{wide ? 3 : 2}}", "itemSpacing": 15 }"#, heights: [40, 40, 40],
                            variables: #", "wide": { "type": "boolean", "initialValue": true }"#)
        XCTAssertEqual(frames(cv).map(\.minX), [0, 135, 270])
        let single = try render(RenderHarness(), layout: #"{ "type": "masonry", "columns": 2, "singleItem": "fill" }"#, heights: [80])
        XCTAssertEqual(frames(single).first?.width, 390)
    }

    func testMasonryAppendedItemsDoNotMoveThePlacedOnes() throws {
        let h = RenderHarness()
        let cv = try render(h, layout: #"{ "type": "masonry", "columns": 3, "itemSpacing": 6, "lineSpacing": 6 }"#, heights: [90, 40, 70, 20])
        let before = frames(cv)
        let store = try XCTUnwrap(h.viewModel("page", as: CViewModel.self)?.variableStore)
        let more = [90, 40, 70, 20, 55, 15, 80].enumerated().map { ["id": "t\($0.offset)", "h": $0.element] as [String: Any] }
        try store.setValue(name: "rows", value: more)
        h.drain(0.3)
        cv.layoutIfNeeded()
        XCTAssertEqual(cv.numberOfItems(inSection: 0), 7)
        XCTAssertEqual(Array(frames(cv).prefix(4)), before)
    }

    // MARK: - 2. Tallest item

    func testHorizontalListIsAsTallAsItsTallestItemAndAlignsTheOthers() throws {
        let h = RenderHarness()
        let cv = try render(h, layout: #"{ "type": "horizontal", "itemWidth": 100, "itemSpacing": 8, "itemHeight": "tallest", "itemAlignment": "bottom" }"#, heights: [60, 120, 90])
        let f = frames(cv)
        XCTAssertEqual(f.map(\.height), [120, 120, 120], "each slot as tall as the tallest item")
        let blocks = all(cv).filter { $0.accessibilityIdentifier == "block" && $0.window != nil }
            .sorted { $0.convert($0.bounds, to: cv).minX < $1.convert($1.bounds, to: cv).minX }
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks.map { $0.bounds.height }, [60, 120, 90], "each item keeps its own height")
        XCTAssertEqual(blocks.map { b in b.convert(b.bounds, to: b.superview?.superview).maxY }, [120, 120, 120], "bottom aligned in the cell")
    }

    func testTallestWithStretchGivesEveryItemTheRowHeight() throws {
        let cv = try render(RenderHarness(), layout: #"{ "type": "horizontal", "itemWidth": 100, "itemHeight": "tallest", "itemAlignment": "stretch" }"#, heights: [60, 120], template: Self.contentBlock)
        let blocks = all(cv).filter { $0.accessibilityIdentifier == "block" && $0.window != nil }
        XCTAssertEqual(Set(blocks.map { $0.bounds.height }), [120])
    }

    private static let labelCard = #"""
    { "type": "view", "id": "block", "content": {
      "children": [ { "type": "label", "id": "title", "content": { "properties": { "text": "{{item.title}}", "numberOfLines": 0 },
        "style": { "text": { "fontSize": 15 } },
        "layout": { "constraints": [ { "type": "top", "target": "superview", "constant": 12 }, { "type": "bottom", "target": "superview", "constant": -12 },
          { "type": "leading", "target": "superview", "constant": 12 }, { "type": "trailing", "target": "superview", "constant": -12 } ] } } } ] } }
    """#

    private func renderTitles(_ h: RenderHarness, layout: String, titles: [String]) throws -> UICollectionView {
        let rows = titles.enumerated().map { #"{ "id": "t\#($0.offset)", "title": "\#($0.element)" }"# }.joined(separator: ",")
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "rows": { "type": "array", "initialValue": [\(rows)] } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "list", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 844 },
            "properties": { "data": "{{rows}}", "layout": \(layout) },
            "template": \(Self.labelCard) } }
        ] } }
        """)
        root.layoutIfNeeded()
        return try XCTUnwrap(all(root).compactMap { $0 as? UICollectionView }.first)
    }

    func testWrappingLabelsAreMeasuredAtTheirWidthOnTheFirstPass() throws {
        let h = RenderHarness()
        let titles = ["Short", "A much longer title that wraps onto three lines at this width", "Mid length title here"]
        let rail = try renderTitles(h, layout: #"{ "type": "horizontal", "itemWidth": 120, "itemHeight": "tallest" }"#, titles: titles)
        let first = frames(rail).first?.height ?? 0
        XCTAssertGreaterThan(first, 70, "three lines of 15 pt plus 24 on the first pass")
        let board = try renderTitles(RenderHarness(), layout: #"{ "type": "masonry", "columns": 2 }"#, titles: titles)
        let before = frames(board).map(\.height)
        h.drain(0.3)
        board.layoutIfNeeded()
        XCTAssertEqual(before, frames(board).map(\.height), "masonry heights are final on the first pass")
        XCTAssertGreaterThan(before[1], 70)
    }

    func testTallestKeepsAContentSizedItemAtItsOwnHeight() throws {
        let rail = try renderTitles(RenderHarness(), layout: #"{ "type": "horizontal", "itemWidth": 120, "itemHeight": "tallest", "itemAlignment": "bottom" }"#,
                                    titles: ["Short", "A much longer title that wraps onto three lines at this width"])
        rail.layoutIfNeeded()
        let blocks = all(rail).filter { $0.accessibilityIdentifier == "block" && $0.window != nil && !($0.superview?.superview?.isHidden ?? false) }
            .sorted { $0.convert($0.bounds, to: rail).minX < $1.convert($1.bounds, to: rail).minX }
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.first?.bounds.height ?? 0, 42, accuracy: 0.5, "the short item keeps its height")
        XCTAssertEqual(blocks.first.map { $0.convert($0.bounds, to: $0.superview?.superview).maxY } ?? 0, frames(rail).first?.height ?? -1, accuracy: 0.5)
    }

    func testTallestAlignsInAHorizontalSectionOfAMixedList() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "events": { "type": "array", "initialValue": [ { "id": "e0", "title": "Short" }, { "id": "e1", "title": "A much longer title that wraps onto three lines at this width" } ] },
                         "tasks": { "type": "array", "initialValue": [ { "id": "t0", "title": "Task" } ] } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "collection", "id": "list", "content": {
            "layout": { "top": 0, "leading": 0, "width": 390, "height": 844 },
            "properties": { "sectionDefinitions": [ { "key": "events", "data": "{{events}}" }, { "key": "tasks", "data": "{{tasks}}" } ],
              "layout": { "type": "vertical" },
              "sectionLayouts": { "events": { "type": "horizontal", "itemWidth": 120, "itemHeight": "tallest", "itemAlignment": "bottom" },
                                  "tasks": { "type": "masonry", "columns": 2 } } },
            "template": \(Self.labelCard) } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.3)
        root.layoutIfNeeded()
        let cv = try XCTUnwrap(all(root).compactMap { $0 as? UICollectionView }.first)
        let row = try XCTUnwrap(cv.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame.height)
        let short = try XCTUnwrap(cv.cellForItem(at: IndexPath(item: 0, section: 0))?.contentView.subviews.first)
        XCTAssertEqual(short.bounds.height, 42, accuracy: 0.5, "the short item keeps its height (row \(row))")
        XCTAssertEqual(short.frame.maxY, row, accuracy: 0.5)
    }
}
