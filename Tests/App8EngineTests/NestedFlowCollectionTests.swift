//
//  NestedFlowCollectionTests.swift
//  App8EngineTests
//
//  A `flow` collection (collections.md, "Flow") inside a cell of a vertical
//  collection: it lays its chips out in lines and the row is as tall as them.
//  It used to draw nothing.
//

import XCTest
import UIKit
@testable import App8Engine

@MainActor
final class NestedFlowCollectionTests: XCTestCase {

    static func json(scrollEnabled: String) -> String { """
    { "type": "view", "id": "root", "content": {
        "variables": { "rows": { "type": "array", "initialValue": [
          { "id": "a", "title": "Colours", "tags": [ { "id": "1", "t": "Red" }, { "id": "2", "t": "Green" }, { "id": "3", "t": "Blue" }, { "id": "4", "t": "Yellow" }, { "id": "5", "t": "Purple" }, { "id": "6", "t": "Orange" }, { "id": "7", "t": "Turquoise" } ] },
          { "id": "b", "title": "Sizes", "tags": [ { "id": "1", "t": "S" }, { "id": "2", "t": "M" } ] }
        ] } },
        "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
        "children": [ { "id": "list", "type": "collection", "content": {
          "properties": { "data": "{{rows}}", "layout": { "type": "vertical", "itemSpacing": 12 } },
          "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
          "template": { "type": "view", "id": "row", "content": { "children": [
            { "type": "label", "id": "title", "content": {
              "properties": { "text": "{{item.title}}" },
              "layout": { "constraints": [
                { "type": "top", "target": "superview", "constant": 8 },
                { "type": "leading", "target": "superview", "constant": 16 } ] } } },
            { "type": "collection", "id": "tags", "content": {
              "properties": { "data": "{{item.tags}}",
                "layout": { "type": "flow", "itemSpacing": 8, "lineSpacing": 8, "estimatedItemWidth": 60\(scrollEnabled) } },
              "layout": { "constraints": [
                { "type": "top", "target": "title", "attribute": "bottom", "constant": 8 },
                { "type": "leading", "target": "superview", "constant": 16 },
                { "type": "trailing", "target": "superview", "constant": -16 },
                { "type": "bottom", "target": "superview", "constant": -8 } ] },
              "template": { "type": "view", "id": "chip", "content": {
                "style": { "material": [ { "id": "f", "type": "fill", "content": { "solid": "#E5E5EA" } } ] },
                "children": [ { "type": "label", "id": "chipL", "content": {
                  "properties": { "text": "{{item.t}}", "numberOfLines": 1 },
                  "style": { "text": { "fontSize": 15 } },
                  "layout": { "constraints": [
                    { "type": "top", "target": "superview", "constant": 6 },
                    { "type": "leading", "target": "superview", "constant": 12 },
                    { "type": "trailing", "target": "superview", "constant": -12 },
                    { "type": "bottom", "target": "superview", "constant": -6 } ] } } } ] } }
            } }
          ] } }
        } } ] } }
    """ }

    /// As the spec's nested example writes it: no `scrollEnabled`.
    func testAFlowCollectionInACellDrawsItsChips() throws {
        try check(scrollEnabled: "")
    }

    func testWithScrollEnabledFalse() throws {
        try check(scrollEnabled: #", "scrollEnabled": false"#)
    }

    private func check(scrollEnabled: String) throws {
        let h = RenderHarness(size: CGSize(width: 320, height: 700))
        let start = Date()
        try h.render(Self.json(scrollEnabled: scrollEnabled))
        for _ in 0..<4 { h.drain(0.15); h.window?.layoutIfNeeded() }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "lays out without going round in circles")

        let outer = try XCTUnwrap(h.find(CCollectionView.self))
        let outerCV = try XCTUnwrap(h.find(UICollectionView.self, in: outer))
        outerCV.layoutIfNeeded()
        XCTAssertEqual(outerCV.numberOfItems(inSection: 0), 2)

        for (row, expected) in [(0, 7), (1, 2)] {
            let cell = try XCTUnwrap(outerCV.cellForItem(at: IndexPath(item: row, section: 0)), "row \(row)")
            let inner = try XCTUnwrap(h.find(UICollectionView.self, in: cell.contentView), "row \(row) has its flow collection")
            inner.layoutIfNeeded()
            XCTAssertEqual(inner.numberOfItems(inSection: 0), expected, "row \(row)")
            let chips = inner.indexPathsForVisibleItems.compactMap { inner.cellForItem(at: $0) }
            XCTAssertEqual(chips.count, expected, "row \(row): every chip is on screen")
            let frames: [CGRect] = chips.map { $0.convert($0.bounds, to: cell) }
            for frame in frames {
                XCTAssertGreaterThan(frame.width, 20, "row \(row): a chip has its width")
                XCTAssertGreaterThan(frame.height, 20, "row \(row): a chip has its height")
            }
            let innerFrame = inner.convert(inner.bounds, to: cell)
            XCTAssertGreaterThan(innerFrame.height, 20, "row \(row): the flow collection has a height")
            let lowest = frames.map(\.maxY).max() ?? 0
            XCTAssertEqual(innerFrame.maxY, lowest, accuracy: 1, "row \(row): the flow collection is as tall as its lines")
            XCTAssertEqual(cell.bounds.height, innerFrame.maxY + 8, accuracy: 1, "row \(row): the row is as tall as its content")
        }
        // Seven colours in 288 pt wrap onto at least two lines.
        let first = try XCTUnwrap(outerCV.cellForItem(at: IndexPath(item: 0, section: 0)))
        let inner = try XCTUnwrap(h.find(UICollectionView.self, in: first.contentView))
        let tops = Set(inner.visibleCells.map { Int($0.frame.minY.rounded()) })
        XCTAssertGreaterThanOrEqual(tops.count, 2, "the colours wrap")
    }
}
