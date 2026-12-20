//
//  IconHugWidthTests.swift
//  App8EngineTests
//
//  A box that hugs an icon and a label (centred, leading >= 20, no width) is as
//  wide as its content, with the icon's style as an entity or flat, and also
//  when the icon's properties carry no `type` (it must never come out 0 wide).
//

import XCTest
@testable import App8Engine

@MainActor
final class IconHugWidthTests: XCTestCase {

    enum Shape { case styleEntity, flatStyle, strayIconKey }

    private func icon(_ shape: Shape) -> String {
        let layout = ##""layout": { "constraints": [ { "type": "leading", "target": "superview", "constant": 15 }, { "type": "top", "target": "superview", "constant": 13 } ], "width": 30, "height": 30 }"##
        switch shape {
        case .styleEntity:
            return ##"{ "type": "icon", "id": "dot", "content": { "properties": { "type": "symbol", "name": "star.fill" }, "style": { "icon": { "id": "dotStyle", "type": "icon", "content": { "tint": "#D04040", "symbolFontSize": 26 } } }, "##+layout+" } }"
        case .flatStyle:
            return ##"{ "type": "icon", "id": "dot", "content": { "properties": { "type": "symbol", "name": "star.fill", "tintColor": "#D04040" }, "style": { "symbolFontSize": 26 }, "##+layout+" } }"
        case .strayIconKey:
            return ##"{ "type": "icon", "id": "dot", "content": { "properties": { "icon": "star.fill" }, "style": { "icon": { "id": "dotStyle", "type": "icon", "content": { "tint": "#D04040", "symbolFontSize": 26 } } }, "##+layout+" } }"
        }
    }

    private func boxWidth(_ shape: Shape) throws -> (box: CGFloat, label: CGFloat) {
        let h = RenderHarness()
        let root = try h.render(#"""
        { "id": "root", "type": "view", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "view", "id": "box", "content": {
            "layout": { "constraints": [ { "type": "centerX", "target": "superview" }, { "type": "leading", "target": "superview", "constant": 20, "op": ">=" }, { "type": "top", "target": "superview", "constant": 200 } ] },
            "children": [ \#(icon(shape)),
              { "type": "label", "id": "text", "content": { "properties": { "text": "Saved", "numberOfLines": 0 }, "style": { "text": { "fontSize": 17 } },
                "layout": { "constraints": [ { "type": "leading", "target": "sibling(dot)", "attribute": "trailing", "constant": 10 }, { "type": "trailing", "target": "superview", "constant": -15 }, { "type": "top", "target": "superview", "constant": 13 }, { "type": "bottom", "target": "superview", "constant": -13 } ] } } } ] } } ] } }
        """#)
        h.drain()
        root.layoutIfNeeded()
        let box = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == "box" })
        let label = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == "text" })
        return (box.frame.width, label.frame.width)
    }

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    private func assertHugs(_ shape: Shape, file: StaticString = #filePath, line: UInt = #line) throws {
        let (box, label) = try boxWidth(shape)
        XCTAssertGreaterThan(label, 30, file: file, line: line)
        XCTAssertEqual(box, 15 + 30 + 10 + label + 15, accuracy: 0.5, file: file, line: line)
    }

    func testIconWithAStyleEntityHugs() throws { try assertHugs(.styleEntity) }
    func testIconWithAFlatStyleHugs() throws { try assertHugs(.flatStyle) }
    /// `properties.icon` is not an icon property (icon.md): nothing is drawn, but the icon's
    /// view stays, so the label's constraint to it holds. Up to 0.7.26 the icon was dropped
    /// and the box came out 0 wide.
    func testIconWithoutATypeKeepsItsView() throws { try assertHugs(.strayIconKey) }
}
