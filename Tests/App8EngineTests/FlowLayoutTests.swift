//
//  FlowLayoutTests.swift
//  App8EngineTests
//
//  Wrapping stacks (stack-view.md, "Wrapping") and `flow` collections
//  (collections.md, "Flow"): decoding, the line-breaking geometry, and the
//  rendered frames of a row of size chips in a 343 pt wide container.
//
//  Set `TEST_RUNNER_FLOW_SHOTS=<dir>` to write the chip renders as PNGs
//  (stack-leading.png … flow-rtl.png).
//

import XCTest
import UIKit
@testable import App8Engine

@MainActor
final class FlowLayoutTests: XCTestCase {

    // MARK: - Fixture

    static let titles = ["XS", "S", "M", "L", "XL", "XXL", "3XL", "One size", "EU 36", "EU 38", "EU 40", "EU 42"]
    static let containerWidth: CGFloat = 343
    static let screenWidth: CGFloat = 375

    /// A chip: a light grey rounded view, its label pinned 14 pt leading /
    /// trailing and 8 pt top / bottom, one line.
    static func chipContent(text: String, labelId: String, hidden: String? = nil) -> String {
        let hiddenProperty = hidden.map { #""properties": { "isHidden": "\#($0)" },"# } ?? ""
        return """
        "content": {
          \(hiddenProperty)
          "style": { "material": [ { "id": "chipFill", "type": "fill", "content": { "solid": "#E5E5EA" } }, { "id": "chipCorner", "type": "corner", "content": { "radius": 8 } } ] },
          "children": [
            { "type": "label", "id": "\(labelId)",
              "content": {
                "properties": { "text": "\(text)", "numberOfLines": 1 },
                "style": { "text": { "fontSize": 15, "color": "#1C1C1E" } },
                "layout": { "constraints": [
                  { "type": "top", "target": "superview", "constant": 8 },
                  { "type": "leading", "target": "superview", "constant": 14 },
                  { "type": "trailing", "target": "superview", "constant": -14 },
                  { "type": "bottom", "target": "superview", "constant": -8 }
                ] } } }
          ] }
        """
    }

    /// A wrapping stack of the 12 chips, 16 pt from the screen edges (343 pt
    /// wide). Chip 0's title is `{{title0}}`; "XL" is hidden by `{{hideXL}}`.
    static func stackJSON(lineAlignment: String = "leading", alignment: String = "center",
                          hideXL: Bool = false, layoutMargins: String? = nil, pinTrailing: Bool = true) -> String {
        let chips = titles.enumerated().map { index, title -> String in
            let text = index == 0 ? "{{title0}}" : title
            return #"{ "type": "view", "id": "chip\#(index)", "#
                + chipContent(text: text, labelId: "chip\(index)L", hidden: title == "XL" ? "{{hideXL}}" : nil) + " }"
        }.joined(separator: ",\n")
        let style = layoutMargins.map { #""style": { "layoutMargins": \#($0) },"# } ?? ""
        let trailing = pinTrailing ? #", { "type": "trailing", "target": "superview", "constant": -16 }"# : ""
        return """
        { "type": "view", "id": "root",
          "content": {
            "variables": {
              "hideXL": { "type": "boolean", "initialValue": \(hideXL) },
              "title0": { "type": "string", "initialValue": "XS" }
            },
            "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
            "children": [
              { "type": "stackView", "id": "chips",
                "content": {
                  "properties": { "axis": "horizontal", "wrap": true, "spacing": 8, "lineSpacing": 8,
                                  "alignment": "\(alignment)", "lineAlignment": "\(lineAlignment)" },
                  \(style)
                  "layout": { "constraints": [
                    { "type": "leading", "target": "superview", "constant": 16 },
                    { "type": "top", "target": "superview", "constant": 16 }\(trailing)
                  ] },
                  "children": [ \(chips) ]
                } }
            ]
          } }
        """
    }

    /// A non-scrolling `flow` collection of the chips (data `{{sizes}}`),
    /// 16 pt from the screen edges (343 pt wide).
    static func collectionJSON(lineAlignment: String = "leading", titles: [String] = titles,
                               extraLayout: String = "", sections: Bool = false) -> String {
        let data = titles.map { #"{ "id": "\#($0)", "title": "\#($0)", "group": "\#($0.hasPrefix("EU") ? "EU" : "Letter")" }"# }
            .joined(separator: ", ")
        let grouping = sections ? #""groupBy": "item.group","# : ""
        let header = sections ? #"""
            "defaultSectionHeader": { "type": "label", "id": "sectionTitle", "content": {
                "properties": { "text": "{{section.key}}" },
                "style": { "text": { "fontSize": 13, "fontWeight": "semibold" } },
                "layout": { "leading": 0, "height": 28 } } },
            """# : ""
        return """
        { "type": "view", "id": "root",
          "content": {
            "variables": { "sizes": { "type": "array", "initialValue": [\(data)] } },
            "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
            "children": [
              { "type": "collection", "id": "chips",
                "content": {
                  "properties": {
                    "data": "{{sizes}}", \(grouping)
                    "layout": { "type": "flow", "itemSpacing": 8, "lineSpacing": 8, "lineAlignment": "\(lineAlignment)",
                                "estimatedItemWidth": 56, "scrollEnabled": false\(extraLayout) }
                  },
                  "layout": { "constraints": [
                    { "type": "leading", "target": "superview", "constant": 16 },
                    { "type": "trailing", "target": "superview", "constant": -16 },
                    { "type": "top", "target": "superview", "constant": 16 }
                  ] },
                  \(header)
                  "template": { "type": "view", \(chipContent(text: "{{item.title}}", labelId: "chipL")) }
                } }
            ]
          } }
        """
    }

    // MARK: - Helpers

    private func harness(rtl: Bool = false, height: CGFloat = 400) -> RenderHarness {
        let h = RenderHarness(size: CGSize(width: Self.screenWidth, height: height))
        if rtl { h.window?.traitOverrides.layoutDirection = .rightToLeft }
        h.superview.backgroundColor = .white
        return h
    }

    private func settle(_ h: RenderHarness, _ seconds: TimeInterval = 0.15) {
        for _ in 0..<3 {
            h.drain(seconds / 3)
            h.window?.layoutIfNeeded()
            h.superview.layoutIfNeeded()
        }
    }

    private func stackView(_ h: RenderHarness) throws -> CStackViewView {
        try XCTUnwrap(h.service.componentRegistry.viewRegistry.view(forId: "root.chips") as? CStackViewView
            ?? h.find(CStackViewView.self))
    }

    /// Visible chip frames (index → frame in `space`), in data order.
    private func stackChipFrames(_ h: RenderHarness, in space: UIView) throws -> [(title: String, frame: CGRect)] {
        let stack = try stackView(h)
        let flow = try XCTUnwrap(stack.flowView, "a wrapping stack arranges its children in a flow container")
        return flow.arrangedSubviews.compactMap { view in
            guard !view.isHidden else { return nil }
            let label = view.allSubviewsOfType(UILabel.self).first
            return (label?.text ?? label?.attributedText?.string ?? "?", view.convert(view.bounds, to: space))
        }
    }

    private func collectionView(_ h: RenderHarness) throws -> UICollectionView {
        try XCTUnwrap(h.find(UICollectionView.self))
    }

    private func collectionChipFrames(_ h: RenderHarness, in space: UIView) throws -> [(title: String, frame: CGRect)] {
        let cv = try collectionView(h)
        cv.layoutIfNeeded()
        return cv.indexPathsForVisibleItems.sorted().compactMap { indexPath in
            guard let cell = cv.cellForItem(at: indexPath) else { return nil }
            let label = cell.contentView.allSubviewsOfType(UILabel.self).first
            return (label?.text ?? label?.attributedText?.string ?? "?", cell.convert(cell.bounds, to: space))
        }
    }

    /// Groups frames into lines by their top edge.
    private func lines(_ frames: [(title: String, frame: CGRect)]) -> [[(title: String, frame: CGRect)]] {
        var out: [[(title: String, frame: CGRect)]] = []
        for item in frames {
            if let last = out.last?.first, abs(last.frame.minY - item.frame.minY) < 1 {
                out[out.count - 1].append(item)
            } else {
                out.append([item])
            }
        }
        return out
    }

    private func writeShot(_ h: RenderHarness, name: String, height: CGFloat) throws {
        guard let dir = ProcessInfo.processInfo.environment["FLOW_SHOTS"] else { return }
        let view = h.superview
        let bounds = CGRect(x: 0, y: 0, width: view.bounds.width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(bounds)
            view.layer.render(in: ctx.cgContext)
            // The container's 343 pt frame, so the line box is visible.
            UIColor(red: 0.6, green: 0.75, blue: 1, alpha: 1).setStroke()
            ctx.cgContext.stroke(CGRect(x: 16, y: 16, width: Self.containerWidth, height: height - 32).insetBy(dx: -0.5, dy: -0.5))
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// Checks the chip lines against the rules: in data order, 8 pt apart on
    /// a line, lines 8 pt apart, every line inside the 16…359 box, the line
    /// shifted by `lineAlignment`, and no line could take its next item.
    private func assertFlow(_ frames: [(title: String, frame: CGRect)], lineAlignment: String, rtl: Bool,
                            expectedTitles: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(frames.map(\.title), expectedTitles, "data order", file: file, line: line)
        let rows = lines(frames)
        XCTAssertGreaterThan(rows.count, 1, "the chips wrap", file: file, line: line)
        let boxMin: CGFloat = 16, boxMax: CGFloat = 16 + Self.containerWidth
        for (index, row) in rows.enumerated() {
            // Visual order: right to left in RTL.
            let visual = rtl ? row.reversed() : row
            for (a, b) in zip(visual, visual.dropFirst()) {
                XCTAssertEqual(b.frame.minX - a.frame.maxX, 8, accuracy: 0.5, "spacing \(a.title)→\(b.title)", file: file, line: line)
            }
            let left = visual.first!.frame.minX, right = visual.last!.frame.maxX
            XCTAssertGreaterThanOrEqual(left, boxMin - 0.5, file: file, line: line)
            XCTAssertLessThanOrEqual(right, boxMax + 0.5, file: file, line: line)
            let leadingGap = rtl ? boxMax - right : left - boxMin
            let trailingGap = rtl ? left - boxMin : boxMax - right
            switch lineAlignment {
            case "center": XCTAssertEqual(leadingGap, trailingGap, accuracy: 1, "line \(index) centred", file: file, line: line)
            case "trailing": XCTAssertEqual(trailingGap, 0, accuracy: 0.5, "line \(index) trailing", file: file, line: line)
            default: XCTAssertEqual(leadingGap, 0, accuracy: 0.5, "line \(index) leading", file: file, line: line)
            }
            if index + 1 < rows.count {
                let next = rows[index + 1].first!
                XCTAssertGreaterThan(right - left + 8 + next.frame.width, Self.containerWidth,
                                     "'\(next.title)' would have fit on line \(index)", file: file, line: line)
                XCTAssertEqual(next.frame.minY - row.map(\.frame.maxY).max()!, 8, accuracy: 0.5, "line spacing", file: file, line: line)
            }
        }
    }

    // MARK: - Decoding

    func testStackDecodesWrapProperties() throws {
        let json = #"{ "type": "stackView", "id": "s", "content": { "properties": { "axis": "horizontal", "wrap": true, "spacing": 6, "lineSpacing": 10, "lineAlignment": "center" } } }"#
        let component = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
        let entity: DSL.Model.Component.StackView.Entity = try XCTUnwrap(component.asConcreteEntity())
        XCTAssertEqual(entity.content.properties.wrap, true)
        XCTAssertEqual(entity.content.properties.lineSpacing, 10)
        XCTAssertEqual(entity.content.properties.lineAlignment, "center")
    }

    func testCollectionDecodesFlowLayout() throws {
        let json = #"""
        { "type": "flow", "itemSpacing": 8, "lineAlignment": "trailing", "itemHeight": 36,
          "estimatedItemWidth": 56, "contentInsets": { "left": 16, "right": 12 } }
        """#
        let layout = try JSONDecoder().decode(DSL.Model.Component.Collection.Layout.self, from: Data(json.utf8))
        XCTAssertEqual(layout.type, .flow)
        XCTAssertEqual(layout.itemSpacing, 8)
        XCTAssertNil(layout.lineSpacing, "defaults to itemSpacing at layout time")
        XCTAssertEqual(layout.lineAlignment, "trailing")
        XCTAssertEqual(layout.itemHeight, 36)
        XCTAssertEqual(layout.estimatedItemWidth, 56)
        XCTAssertEqual(layout.contentInsets?.left, 16)
    }

    /// What engines up to 0.7.24 do with `"flow"` (collections.md, "Flow"):
    /// a layout type they don't know is dropped with a `value.ignored`
    /// warning and the collection is a vertical list. Same path here with a
    /// type this engine doesn't know.
    func testUnknownLayoutTypeIsIgnoredWithWarning() throws {
        var warnings: [String] = []
        let json = #"""
        { "type": "collection", "id": "c", "content": {
            "properties": { "data": "{{items}}", "layout": { "type": "masonry", "itemSpacing": 8, "lineAlignment": "center" } },
            "template": { "type": "label", "content": { "properties": { "text": "{{item}}" } } } } }
        """#
        let component = try LenientDocumentDecoding.decode(DSL.Model.Component.Any.self, from: Data(json.utf8),
                                                           using: JSONDecoder()) { warnings.append($0) }
        let entity: DSL.Model.Component.Collection.Entity = try XCTUnwrap(component.asConcreteEntity())
        XCTAssertNil(entity.content.properties.layout?.type, "unknown type dropped: the vertical list applies")
        XCTAssertEqual(entity.content.properties.layout?.itemSpacing, 8, "the rest of the layout stays")
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings.first?.hasPrefix("value.ignored:") == true && warnings.first?.contains("properties.layout.type") == true,
                      "\(warnings)")
    }

    // MARK: - Line breaking (pure)

    func testLineBreakingPutsItemsInOrderAndWraps() {
        let sizes: [CGSize?] = [50, 60, 70, 80, 30].map { CGSize(width: $0, height: 20) }
        let r = FlowLineLayout.layout(sizes: sizes, width: 200, spacing: 10, lineSpacing: 5)
        // 50+10+60+10+70 = 200 fits exactly; 80 starts line 2; 80+10+30 fits.
        XCTAssertEqual(r.lines, [[0, 1, 2], [3, 4]])
        XCTAssertEqual(r.frames[2], CGRect(x: 130, y: 0, width: 70, height: 20))
        XCTAssertEqual(r.frames[3], CGRect(x: 0, y: 25, width: 80, height: 20))
        XCTAssertEqual(r.frames[4], CGRect(x: 90, y: 25, width: 30, height: 20))
        XCTAssertEqual(r.size, CGSize(width: 200, height: 45))
    }

    func testLineAlignmentAndRightToLeft() {
        let sizes: [CGSize?] = [CGSize(width: 40, height: 10), CGSize(width: 40, height: 10)]
        let center = FlowLineLayout.layout(sizes: sizes, width: 100, spacing: 10, lineSpacing: 0, lineAlignment: .center)
        XCTAssertEqual(center.frames[0]?.minX, 5)
        XCTAssertEqual(center.frames[1]?.minX, 55)
        let trailing = FlowLineLayout.layout(sizes: sizes, width: 100, spacing: 10, lineSpacing: 0, lineAlignment: .trailing)
        XCTAssertEqual(trailing.frames[0]?.minX, 10)
        let rtl = FlowLineLayout.layout(sizes: sizes, width: 100, spacing: 10, lineSpacing: 0, rightToLeft: true)
        XCTAssertEqual(rtl.frames[0]?.maxX, 100, "the first item hugs the right edge")
        XCTAssertEqual(rtl.frames[1]?.maxX, 50)
        let rtlTrailing = FlowLineLayout.layout(sizes: sizes, width: 100, spacing: 10, lineSpacing: 0, lineAlignment: .trailing, rightToLeft: true)
        XCTAssertEqual(rtlTrailing.frames[1]?.minX, 0, "trailing is the left edge in RTL")
    }

    func testHiddenItemsTakeNoSpaceAndWideItemsAreCapped() {
        let sizes: [CGSize?] = [CGSize(width: 40, height: 10), nil, CGSize(width: 40, height: 10), CGSize(width: 500, height: 30)]
        let r = FlowLineLayout.layout(sizes: sizes, width: 120, insets: (4, 10, 6, 10), spacing: 8, lineSpacing: 2)
        XCTAssertNil(r.frames[1])
        XCTAssertEqual(r.frames[2]?.minX, 58, "no spacing added for the hidden item")
        XCTAssertEqual(r.lines, [[0, 2], [3]])
        XCTAssertEqual(r.frames[3], CGRect(x: 10, y: 16, width: 100, height: 30), "capped at the inner width")
        XCTAssertEqual(r.size.height, 4 + 10 + 2 + 30 + 6)
    }

    func testItemAlignmentInsideALine() {
        let sizes: [CGSize?] = [CGSize(width: 10, height: 10), CGSize(width: 10, height: 30)]
        func y(_ a: FlowItemAlignment) -> CGRect? {
            FlowLineLayout.layout(sizes: sizes, width: 100, spacing: 0, lineSpacing: 0, itemAlignment: a).frames[0]
        }
        XCTAssertEqual(y(.top)?.minY, 0)
        XCTAssertEqual(y(.center)?.minY, 10)
        XCTAssertEqual(y(.bottom)?.minY, 20)
        XCTAssertEqual(y(.fill)?.height, 30)
    }

    func testUnboundedWidthIsOneLine() {
        let sizes: [CGSize?] = (0..<10).map { _ in CGSize(width: 50, height: 10) }
        let r = FlowLineLayout.layout(sizes: sizes, width: .greatestFiniteMagnitude, spacing: 5, lineSpacing: 5)
        XCTAssertEqual(r.lines.count, 1)
        XCTAssertEqual(r.size.width, 545)
    }

    func testLineShiftsForCompositionalFrames() {
        // Two lines laid out from the left in a 0…100 box.
        let frames = [CGRect(x: 0, y: 0, width: 40, height: 10), CGRect(x: 50, y: 0, width: 30, height: 10),
                      CGRect(x: 0, y: 20, width: 60, height: 10)]
        XCTAssertEqual(FlowLineLayout.lineShifts(frames: frames, minX: 0, maxX: 100, lineAlignment: .center, rightToLeft: false), [10, 10, 20])
        XCTAssertEqual(FlowLineLayout.lineShifts(frames: frames, minX: 0, maxX: 100, lineAlignment: .trailing, rightToLeft: false), [20, 20, 40])
        XCTAssertEqual(FlowLineLayout.lineShifts(frames: frames, minX: 0, maxX: 100, lineAlignment: .leading, rightToLeft: false), [0, 0, 0])
    }

    func testFrameDirectionDetection() {
        let ltr = [CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 20, y: 0, width: 10, height: 10)]
        let rtl = [CGRect(x: 20, y: 0, width: 10, height: 10), CGRect(x: 0, y: 0, width: 10, height: 10)]
        let oneEach = [CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 0, y: 20, width: 10, height: 10)]
        XCTAssertEqual(FlowCompositionalLayout.framesRunRightToLeft(ltr), false)
        XCTAssertEqual(FlowCompositionalLayout.framesRunRightToLeft(rtl), true)
        XCTAssertNil(FlowCompositionalLayout.framesRunRightToLeft(oneEach))
    }

    // MARK: - Wrapping stack

    func testWrappingStackLaysChipsOutInLines() throws {
        let h = harness()
        try h.render(Self.stackJSON(lineAlignment: "leading"))
        settle(h)
        let stack = try stackView(h)
        XCTAssertEqual(stack.frame.width, Self.containerWidth, accuracy: 0.5)
        let frames = try stackChipFrames(h, in: h.superview)
        assertFlow(frames, lineAlignment: "leading", rtl: false, expectedTitles: Self.titles)
        let rows = lines(frames)
        // The stack hugs its lines.
        let bottom = rows.last!.map(\.frame.maxY).max()!
        XCTAssertEqual(stack.frame.maxY, bottom, accuracy: 0.5, "the stack is as tall as its lines")
        XCTAssertEqual(stack.frame.minY, 16, accuracy: 0.5)
        // Chips hug their titles (the label keeps its text on one line).
        for (title, frame) in frames {
            let label = UILabel()
            label.font = .systemFont(ofSize: 15)
            label.text = title
            XCTAssertEqual(frame.width, ceil(label.intrinsicContentSize.width) + 28, accuracy: 1.5, title)
        }
    }

    func testWrappingStackCenterAndTrailing() throws {
        for alignment in ["center", "trailing"] {
            let h = harness()
            try h.render(Self.stackJSON(lineAlignment: alignment))
            settle(h)
            assertFlow(try stackChipFrames(h, in: h.superview), lineAlignment: alignment, rtl: false, expectedTitles: Self.titles)
        }
    }

    func testWrappingStackRightToLeft() throws {
        let h = harness(rtl: true)
        try h.render(Self.stackJSON())
        settle(h)
        let frames = try stackChipFrames(h, in: h.superview)
        assertFlow(frames, lineAlignment: "leading", rtl: true, expectedTitles: Self.titles)
        XCTAssertEqual(frames.first!.frame.maxX, 16 + Self.containerWidth, accuracy: 0.5, "XS at the right edge")
    }

    func testHiddenChildTakesNoSpaceAndShowingItAgainReflows() throws {
        let h = harness()
        try h.render(Self.stackJSON(hideXL: true))
        settle(h)
        let stack = try stackView(h)
        let titlesWithoutXL = Self.titles.filter { $0 != "XL" }
        assertFlow(try stackChipFrames(h, in: h.superview), lineAlignment: "leading", rtl: false, expectedTitles: titlesWithoutXL)
        let frames = try stackChipFrames(h, in: h.superview)
        let l = try XCTUnwrap(frames.first { $0.title == "L" }), xxl = try XCTUnwrap(frames.first { $0.title == "XXL" })
        if abs(l.frame.minY - xxl.frame.minY) < 1 {
            XCTAssertEqual(xxl.frame.minX - l.frame.maxX, 8, accuracy: 0.5, "no space or spacing for the hidden XL")
        }
        let vm = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        try vm.variableStore.setValue(name: "hideXL", value: false)
        settle(h)
        assertFlow(try stackChipFrames(h, in: h.superview), lineAlignment: "leading", rtl: false, expectedTitles: Self.titles)
        _ = stack
    }

    func testIntrinsicHeightFollowsTextAndWidth() throws {
        let h = harness()
        try h.render(Self.stackJSON())
        settle(h)
        let stack = try stackView(h)
        let flow = try XCTUnwrap(stack.flowView)
        let initialHeight = stack.frame.height
        let initialLines = lines(try stackChipFrames(h, in: h.superview)).count
        XCTAssertEqual(flow.intrinsicContentSize.height, initialHeight, accuracy: 0.5)

        // A much longer first title: more lines, a taller stack.
        let vm = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        try vm.variableStore.setValue(name: "title0", value: "Extra extra extra extra extra small")
        settle(h)
        let longer = lines(try stackChipFrames(h, in: h.superview)).count
        XCTAssertGreaterThan(longer, initialLines)
        XCTAssertGreaterThan(stack.frame.height, initialHeight + 10, "the stack grows with its text")
        XCTAssertEqual(flow.intrinsicContentSize.height, stack.frame.height, accuracy: 0.5)
        assertFlow(try stackChipFrames(h, in: h.superview), lineAlignment: "leading", rtl: false,
                   expectedTitles: ["Extra extra extra extra extra small"] + Self.titles.dropFirst())

        try vm.variableStore.setValue(name: "title0", value: "XS")
        settle(h)
        XCTAssertEqual(stack.frame.height, initialHeight, accuracy: 0.5, "and shrinks back")

        // A wider window (rotation): fewer lines, a shorter stack.
        h.window?.frame.size.width = 1000
        h.superview.frame.size.width = 1000
        settle(h)
        XCTAssertEqual(stack.frame.width, 1000 - 32, accuracy: 0.5)
        XCTAssertLessThan(stack.frame.height, initialHeight - 10, "fewer lines at 968 pt")
        XCTAssertEqual(flow.intrinsicContentSize.height, stack.frame.height, accuracy: 0.5)
        XCTAssertEqual(lines(try stackChipFrames(h, in: h.superview)).count, 1, "all 12 chips fit one 968 pt line")

        h.window?.frame.size.width = Self.screenWidth
        h.superview.frame.size.width = Self.screenWidth
        settle(h)
        XCTAssertEqual(stack.frame.height, initialHeight, accuracy: 0.5, "back to the phone width")
    }

    func testLayoutMarginsSurroundTheLines() throws {
        let h = harness()
        try h.render(Self.stackJSON(layoutMargins: #"{ "top": 10, "leading": 12, "bottom": 14, "trailing": 12 }"#))
        settle(h)
        let stack = try stackView(h)
        let frames = try stackChipFrames(h, in: stack)
        XCTAssertEqual(frames.first!.frame.minX, 12, accuracy: 0.5)
        XCTAssertEqual(frames.first!.frame.minY, 10, accuracy: 0.5)
        XCTAssertEqual(stack.bounds.height - frames.map(\.frame.maxY).max()!, 14, accuracy: 0.5)
        XCTAssertLessThanOrEqual(frames.map(\.frame.maxX).max()!, Self.containerWidth - 12 + 0.5)
    }

    func testStackWithoutWidthIsOneLineCappedByItsContainer() throws {
        let h = harness()
        // Leading + top only: as wide as the one-line width, never wider than the screen.
        try h.render(Self.stackJSON(pinTrailing: false))
        settle(h)
        let stack = try stackView(h)
        XCTAssertLessThanOrEqual(stack.frame.width, Self.screenWidth + 0.5)
        XCTAssertGreaterThan(lines(try stackChipFrames(h, in: h.superview)).count, 1, "capped, it wraps")
    }

    func testFillAlignmentStretchesToTheLine() throws {
        let h = harness()
        try h.render(Self.stackJSON(alignment: "fill"))
        settle(h)
        for row in lines(try stackChipFrames(h, in: h.superview)) {
            let height = row.map(\.frame.height).max()!
            for item in row { XCTAssertEqual(item.frame.height, height, accuracy: 0.5) }
        }
    }

    // MARK: - Flow collection

    func testFlowCollectionLaysChipsOutInLines() throws {
        let h = harness()
        try h.render(Self.collectionJSON())
        settle(h, 0.4)
        let frames = try collectionChipFrames(h, in: h.superview)
        assertFlow(frames, lineAlignment: "leading", rtl: false, expectedTitles: Self.titles)
        // It sizes to its content (it doesn't scroll itself).
        let cv = try collectionView(h)
        let bottom = frames.map(\.frame.maxY).max()!
        XCTAssertEqual(cv.convert(cv.bounds, to: h.superview).maxY, bottom, accuracy: 1, "as tall as its lines")
        // Same chip widths as the stack.
        for (title, frame) in frames {
            let label = UILabel()
            label.font = .systemFont(ofSize: 15)
            label.text = title
            XCTAssertEqual(frame.width, ceil(label.intrinsicContentSize.width) + 28, accuracy: 1.5, title)
        }
    }

    func testFlowCollectionCenterAndTrailing() throws {
        for alignment in ["center", "trailing"] {
            let h = harness()
            try h.render(Self.collectionJSON(lineAlignment: alignment))
            settle(h, 0.4)
            assertFlow(try collectionChipFrames(h, in: h.superview), lineAlignment: alignment, rtl: false, expectedTitles: Self.titles)
        }
    }

    func testFlowCollectionRightToLeft() throws {
        for alignment in ["leading", "trailing"] {
            let h = harness(rtl: true)
            try h.render(Self.collectionJSON(lineAlignment: alignment))
            settle(h, 0.4)
            _ = try collectionView(h)
            assertFlow(try collectionChipFrames(h, in: h.superview), lineAlignment: alignment, rtl: true, expectedTitles: Self.titles)
        }
    }

    func testFlowCollectionCapsWideItemsAndInsets() throws {
        let h = harness()
        let long = "A very long chip title that cannot fit on one line of the collection"
        try h.render(Self.collectionJSON(titles: ["S", long, "M"], extraLayout: #", "contentInsets": { "left": 10, "right": 20 }"#))
        settle(h, 0.4)
        let frames = try collectionChipFrames(h, in: h.superview)
        XCTAssertEqual(frames.count, 3)
        let wide = try XCTUnwrap(frames.first { $0.title == long })
        XCTAssertEqual(wide.frame.width, Self.containerWidth - 30, accuracy: 0.5, "capped at the line")
        XCTAssertEqual(wide.frame.minX, 16 + 10, accuracy: 0.5, "left inset")
        XCTAssertEqual(frames[0].frame.minX, 26, accuracy: 0.5)
        XCTAssertLessThan(frames[0].frame.maxY, wide.frame.minY, "S, the long chip and M each on a line")
        XCTAssertLessThan(wide.frame.maxY, frames[2].frame.minY)
    }

    func testFlowCollectionSectionsStartNewLinesUnderHeaders() throws {
        let h = harness(height: 500)
        let json = Self.collectionJSON(sections: true)
        try h.render(json)
        settle(h, 0.4)
        let cv = try collectionView(h)
        let frames = try collectionChipFrames(h, in: h.superview)
        XCTAssertEqual(Set(frames.map(\.title)), Set(Self.titles))
        let headers = cv.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
            .map { $0.convert($0.bounds, to: h.superview) }.sorted { $0.minY < $1.minY }
        XCTAssertEqual(headers.count, 2)
        guard headers.count == 2 else { return }
        let letters = frames.filter { !$0.title.hasPrefix("EU") }, eu = frames.filter { $0.title.hasPrefix("EU") }
        XCTAssertGreaterThanOrEqual(letters.map(\.frame.minY).min()!, headers[0].maxY - 0.5)
        XCTAssertGreaterThanOrEqual(headers[1].minY, letters.map(\.frame.maxY).max()! - 0.5)
        XCTAssertGreaterThanOrEqual(eu.map(\.frame.minY).min()!, headers[1].maxY - 0.5)
        XCTAssertEqual(eu.map(\.frame.minX).min()!, 16, accuracy: 0.5, "EU 36 starts its own line")
    }

    func testFlowCollectionGrowsWhenItemsChange() throws {
        let h = harness()
        try h.render(Self.collectionJSON(titles: Array(Self.titles.prefix(3))))
        settle(h, 0.4)
        let cv = try collectionView(h)
        let short = cv.frame.height
        let vm = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        try vm.variableStore.setValue(name: "sizes", value: Self.titles.map { ["id": $0, "title": $0, "group": "x"] })
        settle(h, 0.4)
        XCTAssertGreaterThan(cv.frame.height, short + 30, "more lines, a taller collection")
        assertFlow(try collectionChipFrames(h, in: h.superview), lineAlignment: "leading", rtl: false, expectedTitles: Self.titles)
    }

    // MARK: - Screenshots

    func testChipScreenshots() throws {
        let variants: [(name: String, alignment: String, hideXL: Bool, rtl: Bool)] = [
            ("leading", "leading", false, false),
            ("center", "center", false, false),
            ("hidden", "leading", true, false),
            ("rtl", "leading", false, true),
        ]
        for v in variants {
            let h = harness(rtl: v.rtl, height: 220)
            try h.render(Self.stackJSON(lineAlignment: v.alignment, hideXL: v.hideXL))
            settle(h)
            let expected = v.hideXL ? Self.titles.filter { $0 != "XL" } : Self.titles
            assertFlow(try stackChipFrames(h, in: h.superview), lineAlignment: v.alignment, rtl: v.rtl, expectedTitles: expected)
            let stack = try stackView(h)
            try writeShot(h, name: "stack-\(v.name)", height: stack.frame.maxY + 16)

            let c = harness(rtl: v.rtl, height: 220)
            // A collection hides an item by leaving it out of its data.
            try c.render(Self.collectionJSON(lineAlignment: v.alignment, titles: expected))
            settle(c, 0.4)
            assertFlow(try collectionChipFrames(c, in: c.superview), lineAlignment: v.alignment, rtl: v.rtl, expectedTitles: expected)
            let cv = try collectionView(c)
            try writeShot(c, name: "flow-\(v.name)", height: cv.convert(cv.bounds, to: c.superview).maxY + 16)
        }
    }
}

private extension UIView {
    func allSubviewsOfType<T: UIView>(_ type: T.Type) -> [T] {
        subviews.flatMap { sub -> [T] in ((sub as? T).map { [$0] } ?? []) + sub.allSubviewsOfType(type) }
    }
}
