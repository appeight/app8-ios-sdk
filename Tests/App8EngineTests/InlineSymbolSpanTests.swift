//
//  InlineSymbolSpanTests.swift
//  App8EngineTests
//
//  Inline symbols in label text (app8-dsl components/label.md, "Inline
//  symbols"): a span with `symbol` draws an SF Symbol in the line of text, as
//  a text attachment sized to the font at its position and centred on its
//  cap height. Measured on rendered pixels where it matters.
//

import XCTest
@testable import App8Engine

@MainActor
final class InlineSymbolSpanTests: XCTestCase {

    private typealias Span = DSL.Model.Component.Label.Properties.Span

    // MARK: - Decoding

    func testSymbolSpanDecodesWithoutARange() throws {
        let json = ##"{ "text": "Added", "spans": [ { "symbol": "checkmark", "at": 5, "scale": 0.8, "color": "#FF0000", "weight": "bold", "spacing": 0.1 }, { "from": 0, "to": 2, "color": "#00FF00" } ] }"##
        let p = try JSONDecoder().decode(DSL.Model.Component.Label.Properties.self, from: Data(json.utf8))
        let spans = try XCTUnwrap(p.spans)
        XCTAssertEqual(spans.count, 2)
        XCTAssertEqual(spans[0].symbol, "checkmark")
        XCTAssertEqual(spans[0].at, 5)
        XCTAssertEqual(spans[0].scale, 0.8)
        XCTAssertEqual(spans[0].weight, .bold)
        XCTAssertEqual(spans[0].spacing, 0.1)
        XCTAssertTrue(spans[0].isSymbol)
        XCTAssertNil(spans[0].from)
        XCTAssertFalse(spans[1].isSymbol)
        XCTAssertEqual(spans[1].from, 0)
        XCTAssertEqual(spans[1].to, 2)
    }

    func testSymbolSpanDefaultsAndUnknownWeight() throws {
        let json = ##"{ "text": "x", "spans": [ { "symbol": "{{ done ? 'checkmark' : '' }}", "weight": "chunky" } ] }"##
        let p = try JSONDecoder().decode(DSL.Model.Component.Label.Properties.self, from: Data(json.utf8))
        let span = try XCTUnwrap(p.spans?.first)
        XCTAssertEqual(span.symbol, "{{ done ? 'checkmark' : '' }}", "expressions are kept for the view to resolve")
        XCTAssertNil(span.at)
        XCTAssertNil(span.scale)
        XCTAssertNil(span.weight, "an unknown weight is ignored")
    }

    func testARangeSpanStillNeedsBothEnds() {
        let json = ##"{ "text": "x", "spans": [ { "from": 0, "color": "#000000" } ] }"##
        XCTAssertThrowsError(try JSONDecoder().decode(DSL.Model.Component.Label.Properties.self, from: Data(json.utf8)))
    }

    // MARK: - Insertion

    private let font = UIFont.systemFont(ofSize: 20)

    private func inserted(_ text: String, _ symbols: [InlineSymbols.Symbol], attributes: [NSAttributedString.Key: Any]? = nil) -> NSMutableAttributedString {
        let attrs = attributes ?? [.font: font, .foregroundColor: UIColor.black]
        let s = NSMutableAttributedString(string: text, attributes: attrs)
        InlineSymbols.insert(symbols, into: s, baseAttributes: attrs, defaultColor: .black)
        return s
    }

    /// The text with attachments as "◆" and word joiners as "+".
    private func shape(_ s: NSAttributedString) -> String {
        var out = ""
        let ns = s.string as NSString
        for i in 0..<ns.length {
            if s.attribute(.attachment, at: i, effectiveRange: nil) != nil { out += "◆"; continue }
            let c = ns.character(at: i)
            out += c == 0x2060 ? "+" : String(utf16CodeUnits: [c], count: 1)
        }
        return out
    }

    func testPositionDefaultsToTheEndAndClamps() {
        XCTAssertEqual(shape(inserted("Added", [.init(name: "checkmark")])), "Added+◆")
        XCTAssertEqual(shape(inserted("Added", [.init(name: "checkmark", at: 999)])), "Added+◆")
        XCTAssertEqual(shape(inserted("Added", [.init(name: "checkmark", at: -3)])), "◆+Added")
        XCTAssertEqual(shape(inserted("Added", [.init(name: "checkmark", at: 2)])), "Ad+◆+ded")
    }

    func testASpaceNextToTheSymbolStaysABreakOpportunity() {
        XCTAssertEqual(shape(inserted("Added ", [.init(name: "checkmark")])), "Added ◆")
        XCTAssertEqual(shape(inserted("Free shipping", [.init(name: "shippingbox", at: 0), .init(name: "checkmark", at: 5)])), "◆+Free ◆+shipping")
    }

    func testSymbolsAtOneOffsetKeepTheirOrder() {
        let s = inserted("Hi", [.init(name: "star.fill"), .init(name: "heart.fill"), .init(name: "checkmark")])
        XCTAssertEqual(shape(s), "Hi+◆+◆+◆")
        let bounds = (0..<s.length).compactMap { (s.attribute(.attachment, at: $0, effectiveRange: nil) as? NSTextAttachment)?.bounds.size }
        let expected = ["star.fill", "heart.fill", "checkmark"].map { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))!.size }
        // Between two symbols: 0.25 + 0.25 em of padding after the first one.
        let padding: [CGFloat] = [10, 10, 0]
        XCTAssertEqual(bounds.count, 3)
        for i in 0..<min(3, bounds.count) {
            XCTAssertEqual(bounds[i].height, expected[i].height, accuracy: 0.01)
            XCTAssertEqual(bounds[i].width, expected[i].width + padding[i], accuracy: 0.01)
        }
    }

    func testEmptyAndUnknownSymbolsDrawNothing() {
        XCTAssertEqual(shape(inserted("Added", [.init(name: "")])), "Added")
        XCTAssertEqual(shape(inserted("Added", [.init(name: "not.a.real.symbol.name")])), "Added")
    }

    func testEmptyTextHoldsOnlyTheSymbol() {
        let s = inserted("", [.init(name: "checkmark", at: 4)])
        XCTAssertEqual(shape(s), "◆")
        XCTAssertGreaterThan(s.size().width, 10)
    }

    func testSizeFollowsTheFontAndScale() throws {
        for (size, scale) in [(15.0, 1.0), (28.0, 1.0), (20.0, 0.8), (20.0, 1.5)] {
            let f = UIFont.systemFont(ofSize: size)
            let s = inserted("A", [.init(name: "checkmark", scale: scale)], attributes: [.font: f])
            let a = try XCTUnwrap(s.attribute(.attachment, at: s.length - 1, effectiveRange: nil) as? NSTextAttachment)
            let expected = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: size * scale))!.size
            XCTAssertEqual(a.bounds.size.width, expected.width, accuracy: 0.01)
            XCTAssertEqual(a.bounds.size.height, expected.height, accuracy: 0.01)
            // Centred on the cap height.
            XCTAssertEqual(a.bounds.midY, f.capHeight / 2, accuracy: 0.5, "size \(size) scale \(scale)")
        }
    }

    func testColorAndWeightComeFromThePosition() throws {
        let s = NSMutableAttributedString(string: "Ab", attributes: [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.black])
        s.addAttributes([.foregroundColor: UIColor.red, .font: UIFont.systemFont(ofSize: 20, weight: .bold)], range: NSRange(location: 1, length: 1))
        let base: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 20)]
        InlineSymbols.insert([.init(name: "checkmark", at: 2), .init(name: "checkmark", at: 1), .init(name: "checkmark", at: 0, color: .blue, weight: .ultraLight)],
                             into: s, baseAttributes: base, defaultColor: .black)
        let attachments = (0..<s.length).compactMap { s.attribute(.attachment, at: $0, effectiveRange: nil) as? NSTextAttachment }
        XCTAssertEqual(attachments.count, 3)
        func size(_ w: UIImage.SymbolWeight) -> CGSize { UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: w))!.size }
        // Symbols that touch a letter on the right carry 0.25 em (5 pt) of padding.
        func unpadded(_ a: NSTextAttachment, _ padding: CGFloat) -> CGSize { CGSize(width: a.bounds.width - padding, height: a.bounds.height) }
        XCTAssertEqual(unpadded(attachments[0], 5), size(.ultraLight), "override weight")
        XCTAssertEqual(unpadded(attachments[1], 5), size(.regular), "after the regular 'A'")
        XCTAssertEqual(unpadded(attachments[2], 0), size(.bold), "after the bold 'b'")
        XCTAssertEqual(UIFont.systemFont(ofSize: 20, weight: .semibold).inlineSymbolWeight, .semibold)
    }

    /// The kern (space after a glyph) at UTF-16 offset `i`.
    private func kern(_ s: NSAttributedString, _ i: Int) -> CGFloat {
        (s.attribute(.kern, at: i, effectiveRange: nil) as? CGFloat) ?? 0
    }

    /// The space after the attachment at `i`: TextKit ignores kern on an
    /// attachment, so it is transparent padding right of the symbol image.
    private func trailing(_ s: NSAttributedString, _ i: Int, symbol: String = "checkmark", pointSize: CGFloat = 20) -> CGFloat {
        guard let a = s.attribute(.attachment, at: i, effectiveRange: nil) as? NSTextAttachment else { return .nan }
        return a.bounds.width - UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize))!.size.width
    }

    func testSpacingGoesOnTheSidesThatTouchAWord() {
        // "Added" + ⁠ + ◆: 0.25 em after the "d", none after the symbol at the end.
        let end = inserted("Added", [.init(name: "checkmark")])
        XCTAssertEqual(kern(end, 4), 5, accuracy: 0.001, "0.25 em of 20 pt before the symbol")
        XCTAssertEqual(trailing(end, 6), 0, accuracy: 0.01, "nothing after the symbol at the end of the text")
        // "Ad" ⁠◆⁠ "ded": both sides.
        let middle = inserted("Added", [.init(name: "checkmark", at: 2)])
        XCTAssertEqual(kern(middle, 1), 5, accuracy: 0.001)
        XCTAssertEqual(trailing(middle, 3), 5, accuracy: 0.01)
        XCTAssertEqual(kern(middle, 0), 0)
        // At the start, and right after a space.
        let spaced = inserted("In stock", [.init(name: "checkmark", at: 0), .init(name: "checkmark", at: 3)])
        XCTAssertEqual(shape(spaced), "◆+In ◆+stock")
        XCTAssertEqual(trailing(spaced, 0), 5, accuracy: 0.01, "after the leading symbol, before 'In'")
        XCTAssertEqual(kern(spaced, 4), 0, "the space before the second symbol keeps its advance")
        XCTAssertEqual(trailing(spaced, 5), 5, accuracy: 0.01, "after the second symbol, before 'stock'")
        // Two symbols: their spacings add up between them; custom and zero spacing.
        let pair = inserted("Hi", [.init(name: "star.fill", spacing: 0.5), .init(name: "checkmark", spacing: 0)])
        XCTAssertEqual(shape(pair), "Hi+◆+◆")
        XCTAssertEqual(kern(pair, 1), 10, accuracy: 0.001, "0.5 em before the first symbol")
        XCTAssertEqual(trailing(pair, 3, symbol: "star.fill"), 10, accuracy: 0.01, "0.5 + 0 em between the symbols")
        XCTAssertEqual(trailing(pair, 5), 0, accuracy: 0.01)
        let glued = inserted("Added", [.init(name: "checkmark", spacing: 0)])
        XCTAssertEqual(kern(glued, 4), 0)
    }

    /// A symbol in the middle of the text next to a space: spacing only on
    /// the side that touches a letter, and the space is kept as it is.
    func testMidTextSymbolNextToASpace() {
        // "In" ⁠◆ " stock": spacing after "n", none after the symbol, the space kept.
        let before = inserted("In stock", [.init(name: "checkmark", at: 2)])
        XCTAssertEqual(shape(before), "In+◆ stock")
        XCTAssertEqual(kern(before, 1), 5, accuracy: 0.001, "0.25 em between 'In' and the symbol")
        XCTAssertEqual(trailing(before, 3), 0, accuracy: 0.01, "no spacing before the space")
        XCTAssertEqual(kern(before, 4), 0, "the space keeps its advance")
        // "In " ◆⁠ "stock": no spacing after the space, spacing before "stock".
        let after = inserted("In stock", [.init(name: "checkmark", at: 3)])
        XCTAssertEqual(shape(after), "In ◆+stock")
        XCTAssertEqual(kern(after, 1), 0)
        XCTAssertEqual(kern(after, 2), 0, "the space keeps its advance")
        XCTAssertEqual(trailing(after, 3), 5, accuracy: 0.01, "0.25 em between the symbol and 'stock'")
        // Spaces on both sides ("In ◆ stock" from "In  stock"): no spacing at all.
        let both = inserted("In  stock", [.init(name: "checkmark", at: 3)])
        XCTAssertEqual(shape(both), "In ◆ stock")
        XCTAssertEqual(kern(both, 2), 0)
        XCTAssertEqual(trailing(both, 3), 0, accuracy: 0.01)
    }

    func testSpacingAddsToLetterSpacing() {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .kern: CGFloat(2)]
        let s = inserted("Ab", [.init(name: "checkmark", at: 1)], attributes: attrs)
        XCTAssertEqual(kern(s, 0), 7, accuracy: 0.001)
        XCTAssertEqual(trailing(s, 2), 7, accuracy: 0.01)
    }

    func testTheCacheReusesUnchangedAttachments() {
        let cache = InlineSymbols.Cache()
        func build() -> NSAttributedString {
            let s = NSMutableAttributedString(string: "Added", attributes: [.font: font, .foregroundColor: UIColor.black])
            InlineSymbols.insert([.init(name: "checkmark")], into: s, baseAttributes: [:], defaultColor: .black, cache: cache)
            return s
        }
        XCTAssertTrue(build().isEqual(to: build()), "the same text and symbols compare equal, so the label does not measure again")
    }

    // MARK: - Rendering

    private func labelJSON(_ id: String, text: String, spans: String, fontSize: Int, top: Int, extra: String = "") -> String {
        """
        { "type": "label", "id": "\(id)",
          "content": {
            "properties": { "text": "\(text)", "numberOfLines": 1, "spans": \(spans) },
            "style": { "text": { "fontSize": \(fontSize), "color": "#000000"\(extra) } },
            "layout": { "constraints": [ { "type": "leading", "target": "superview", "constant": 10 }, { "type": "top", "target": "superview", "constant": \(top) } ] }
          } }
        """
    }

    private func render(_ children: [String], variables: String = "{}", size: CGSize = CGSize(width: 320, height: 200)) throws -> RenderHarness {
        let json = """
        { "type": "view", "id": "box",
          "content": { "variables": \(variables), "layout": { "width": \(Int(size.width)), "height": \(Int(size.height)) }, "children": [ \(children.joined(separator: ",")) ] } }
        """
        let harness = RenderHarness(size: size, inWindow: false)
        try harness.render(json)
        settle(harness)
        return harness
    }

    private func settle(_ harness: RenderHarness) {
        for _ in 0..<3 {
            harness.drain(0.1)
            harness.superview.setNeedsLayout()
            harness.superview.layoutIfNeeded()
        }
    }

    private func labelView(_ harness: RenderHarness, _ path: String) throws -> UIView {
        try XCTUnwrap(harness.service.componentRegistry.viewRegistry.view(forId: path))
    }

    /// The symbol is part of the label's size and sits centred on the
    /// capitals: its ink's middle is the middle of the "H" ink.
    func testSymbolIsSizedAndCentredOnTheCapitals() throws {
        for fontSize in [15, 28] {
            let h = try render([
                labelJSON("plain", text: "HH", spans: "[]", fontSize: fontSize, top: 10),
                labelJSON("sym", text: "HH", spans: ##"[ { "symbol": "checkmark" } ]"##, fontSize: fontSize, top: 100),
            ])
            let plain = try labelView(h, "box.plain"), sym = try labelView(h, "box.sym")
            let checkWidth = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: CGFloat(fontSize)))!.size.width
            XCTAssertEqual(sym.frame.width - plain.frame.width, checkWidth + 0.25 * CGFloat(fontSize), accuracy: 1, "\(fontSize) pt: the label grows by the symbol and its spacing")
            let capInk = InkRows(of: h.superview, scale: 3, in: CGRect(x: 0, y: plain.frame.minY - 5, width: 320, height: plain.frame.height + 10))
            let symInk = InkRows(of: h.superview, scale: 3, in: CGRect(x: plain.frame.maxX + 0.5, y: sym.frame.minY - 5, width: 320 - plain.frame.maxX - 0.5, height: sym.frame.height + 10))
            let capMid = capInk.centre - plain.frame.minY, symMid = symInk.centre - sym.frame.minY
            let capHeight = capInk.bottom - capInk.top, symHeight = symInk.bottom - symInk.top
            print(String(format: "[inline-symbol] %d pt: cap ink %.2f pt tall, mid %.2f; symbol ink %.2f pt tall, mid %.2f", fontSize, capHeight, capMid, symHeight, symMid))
            XCTAssertEqual(symMid, capMid, accuracy: 0.75, "\(fontSize) pt: centred on the capitals")
            XCTAssertEqual(symHeight, capHeight, accuracy: capHeight * 0.25, "\(fontSize) pt: about as tall as the capitals")
            XCTAssertEqual(sym.frame.height, plain.frame.height, accuracy: 0.5, "\(fontSize) pt: the line keeps its height")
        }
    }

    /// The drawn gap between the word and the symbol is about 0.25 em: the
    /// spacing plus the symbol's and the letter's own small side bearings.
    func testGapBetweenTheWordAndTheSymbol() throws {
        for fontSize in [15, 28] {
            let h = try render([
                labelJSON("plain", text: "HH", spans: "[]", fontSize: fontSize, top: 10),
                labelJSON("sym", text: "HH", spans: ##"[ { "symbol": "checkmark" } ]"##, fontSize: fontSize, top: 100),
                labelJSON("glued", text: "HH", spans: ##"[ { "symbol": "checkmark", "spacing": 0 } ]"##, fontSize: fontSize, top: 150),
            ])
            let plain = try labelView(h, "box.plain"), sym = try labelView(h, "box.sym"), glued = try labelView(h, "box.glued")
            let text = try XCTUnwrap(InkRows(of: h.superview, scale: 3, in: plain.frame.insetBy(dx: 0, dy: -4)).columns)
            func symbolLeft(_ v: UIView) throws -> CGFloat {
                let r = CGRect(x: text.upperBound + 0.4, y: v.frame.minY - 4, width: 320 - text.upperBound - 0.4, height: v.frame.height + 8)
                return try XCTUnwrap(InkRows(of: h.superview, scale: 3, in: r).columns).lowerBound
            }
            let gap = try symbolLeft(sym) - text.upperBound, gluedGap = try symbolLeft(glued) - text.upperBound
            print(String(format: "[inline-symbol] %d pt: ink gap %.2f pt (%.3f em), with spacing 0: %.2f pt", fontSize, gap, gap / CGFloat(fontSize), gluedGap))
            XCTAssertEqual(gap - gluedGap, 0.25 * CGFloat(fontSize), accuracy: 0.5, "\(fontSize) pt: the spacing is 0.25 em")
            // The letter's and the symbol's own side bearings add about 0.2 em (Android: 0.19 em).
            XCTAssertEqual(gap / CGFloat(fontSize), 0.46, accuracy: 0.08, "\(fontSize) pt: the drawn gap is 0.25 em plus the bearings")
        }
    }

    /// Drawn: a symbol between "H" and "H" has 0.25 em on both sides, and
    /// next to a space it keeps the space and adds nothing on that side.
    func testMidTextGapsAreDrawn() throws {
        let fontSize: CGFloat = 28
        let h = try render([
            labelJSON("both", text: "HH", spans: ##"[ { "symbol": "checkmark", "at": 1 } ]"##, fontSize: 28, top: 10),
            labelJSON("glued", text: "HH", spans: ##"[ { "symbol": "checkmark", "at": 1, "spacing": 0 } ]"##, fontSize: 28, top: 60),
            labelJSON("space", text: "H H", spans: ##"[ { "symbol": "checkmark", "at": 2 } ]"##, fontSize: 28, top: 110),
            labelJSON("spaceGlued", text: "H H", spans: ##"[ { "symbol": "checkmark", "at": 2, "spacing": 0 } ]"##, fontSize: 28, top: 160),
        ], size: CGSize(width: 320, height: 220))
        /// The ink runs (left, right) of a label's row, in points.
        func runs(_ path: String) throws -> [ClosedRange<CGFloat>] {
            let v = try labelView(h, path)
            var out: [ClosedRange<CGFloat>] = []
            var x: CGFloat = 0, start: CGFloat?
            let step: CGFloat = 1.0 / 3
            while x < 320 {
                let ink = InkRows(of: h.superview, scale: 3, in: CGRect(x: x, y: v.frame.minY, width: step, height: v.frame.height)).columns != nil
                if ink, start == nil { start = x }
                if !ink, let s = start { out.append(s...x); start = nil }
                x += step
            }
            // One run per glyph: thin strokes (the crossbar of an H) leave hairline gaps.
            var merged: [ClosedRange<CGFloat>] = []
            for r in out {
                if let last = merged.last, r.lowerBound - last.upperBound < 1.5 { merged[merged.count - 1] = last.lowerBound...r.upperBound } else { merged.append(r) }
            }
            return merged
        }
        let both = try runs("box.both"), glued = try runs("box.glued")
        XCTAssertEqual(both.count, 3, "H, ✓, H: \(both)")
        XCTAssertEqual(glued.count, 3)
        guard both.count == 3, glued.count == 3 else { return }
        let leftGap = (both[1].lowerBound - both[0].upperBound) - (glued[1].lowerBound - glued[0].upperBound)
        let rightGap = (both[2].lowerBound - both[1].upperBound) - (glued[2].lowerBound - glued[1].upperBound)
        print(String(format: "[inline-symbol] mid-text spacing: left %.2f pt, right %.2f pt (0.25 em = %.2f)", leftGap, rightGap, 0.25 * fontSize))
        XCTAssertEqual(leftGap, 0.25 * fontSize, accuracy: 0.5, "spacing before the symbol")
        XCTAssertEqual(rightGap, 0.25 * fontSize, accuracy: 0.5, "spacing after the symbol")
        // "H ✓H": the space is kept, spacing only before the second "H".
        let space = try runs("box.space"), spaceGlued = try runs("box.spaceGlued")
        guard space.count == 3, spaceGlued.count == 3 else { return XCTFail("H, ✓, H: \(space) \(spaceGlued)") }
        XCTAssertEqual(space[1].lowerBound - space[0].upperBound, spaceGlued[1].lowerBound - spaceGlued[0].upperBound, accuracy: 0.4, "the space before the symbol is unchanged")
        XCTAssertEqual((space[2].lowerBound - space[1].upperBound) - (spaceGlued[2].lowerBound - spaceGlued[1].upperBound), 0.25 * fontSize, accuracy: 0.5, "spacing after it")
    }

    func testScaleAndColorOverride() throws {
        let h = try render([
            labelJSON("a", text: "HH", spans: ##"[ { "symbol": "checkmark", "scale": 1 } ]"##, fontSize: 20, top: 10),
            labelJSON("b", text: "HH", spans: ##"[ { "symbol": "checkmark", "scale": 2, "color": "#FF0000" } ]"##, fontSize: 20, top: 100),
        ])
        let a = try labelView(h, "box.a"), b = try labelView(h, "box.b")
        XCTAssertGreaterThan(b.frame.width - a.frame.width, 15, "scale 2 draws a symbol twice the size")
        XCTAssertGreaterThan(b.frame.height, a.frame.height, "a symbol taller than the line makes the line taller")
    }

    /// Bound text: the symbol follows the text and the label measures again.
    func testBoundTextMovesTheSymbolAndRemeasures() throws {
        let h = try render(
            [labelJSON("l", text: "{{ word }}", spans: ##"[ { "symbol": "{{ done ? 'checkmark' : '' }}" } ]"##, fontSize: 17, top: 10)],
            variables: ##"{ "word": { "type": "string", "initialValue": "Add" }, "done": { "type": "boolean", "initialValue": false } }"##
        )
        let root = try XCTUnwrap(h.viewModel("box", as: CViewModel.self))
        let label = try labelView(h, "box.l")
        let w0 = label.frame.width
        try root.variableStore.setValue(name: "done", value: true)
        settle(h)
        let w1 = label.frame.width
        XCTAssertGreaterThan(w1, w0 + 10, "the symbol appears")
        try root.variableStore.setValue(name: "word", value: "Added to bag")
        settle(h)
        let uiLabel = try XCTUnwrap(h.find(UILabel.self, in: label))
        XCTAssertGreaterThan(label.frame.width, w1 + 40, "the label measures the longer text with the symbol")
        XCTAssertEqual(uiLabel.attributedText?.string.hasPrefix("Added to bag"), true)
        XCTAssertNotNil(uiLabel.attributedText?.attribute(.attachment, at: (uiLabel.attributedText?.length ?? 1) - 1, effectiveRange: nil), "the symbol is still at the end")
    }

    /// A centred, wrapping label: the symbol stays on the line of the word
    /// it touches and the label is as tall as its two lines.
    func testWrappedCentredLabelKeepsTheSymbolWithItsWord() throws {
        let json = """
        { "type": "label", "id": "l",
          "content": {
            "properties": { "text": "Added to your bag", "numberOfLines": 2, "spans": [ { "symbol": "checkmark" } ] },
            "style": { "text": { "fontSize": 20, "color": "#000000", "alignment": "center" } },
            "layout": { "constraints": [ { "type": "leading", "target": "superview", "constant": 10 }, { "type": "trailing", "target": "superview", "constant": -10 }, { "type": "top", "target": "superview", "constant": 10 } ] }
          } }
        """
        let h = try render([json], size: CGSize(width: 150, height: 200))
        let label = try labelView(h, "box.l")
        let ui = try XCTUnwrap(h.find(UILabel.self, in: label))
        XCTAssertEqual(label.frame.height, ui.font.lineHeight * 2, accuracy: 2, "two lines")
        let ink = InkRows(of: h.superview, scale: 3, in: label.frame)
        XCTAssertEqual(ink.bands.count, 2, "two lines of ink")
        // The last line holds "bag✓": the symbol did not go to a line on its own.
        let attributed = try XCTUnwrap(ui.attributedText)
        let storage = NSTextStorage(attributedString: attributed)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        var lines: [String] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, range, _ in
            lines.append((attributed.string as NSString).substring(with: manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)))
        }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.last?.contains("bag") == true && lines.last?.contains("\u{FFFC}") == true, "lines: \(lines)")
    }

    // MARK: - Sample render

    /// The sample of the spec ("Added" and a checkmark at 15 and 28 pt in a
    /// custom font, a centred label wrapped on two lines), written as a PNG
    /// when `TEST_RUNNER_INLINE_SYMBOL_SHOTS` names a directory.
    func testSampleRender() throws {
        func label(_ id: String, _ text: String, _ size: Int, top: Int, spans: String = ##"[ { "symbol": "checkmark" } ]"##, width: Int? = nil, extra: String = "") -> String {
            let w = width.map { #", { "type": "width", "constant": \#($0) }"# } ?? ""
            let x = width == nil ? #"{ "type": "leading", "target": "superview", "constant": 20 }"# : #"{ "type": "centerX", "target": "superview" }"#
            return """
            { "type": "label", "id": "\(id)",
              "content": {
                "properties": { "text": "\(text)", "numberOfLines": \(width == nil ? 1 : 2), "spans": \(spans) },
                "style": { "text": { "fontFamily": "Georgia", "fontSize": \(size), "color": "#1C1C1E", "alignment": "center"\(extra) } },
                "layout": { "constraints": [ \(x), { "type": "top", "target": "superview", "constant": \(top) }\(w) ] }
              } }
            """
        }
        let h = try render([
            label("a15", "Added", 15, top: 20),
            label("a28", "Added", 28, top: 50),
            label("green", "Added", 28, top: 100, spans: ##"[ { "from": 0, "to": 5, "color": "#1E7D32" }, { "symbol": "checkmark", "at": 5, "weight": "bold" } ]"##),
            label("lead", "In stock", 15, top: 150, spans: ##"[ { "symbol": "shippingbox", "at": 0, "scale": 0.9 }, { "symbol": "checkmark.circle.fill", "at": 2, "color": "#1E7D32" } ]"##),
            label("wrap", "Added to your bag", 28, top: 190, width: 200),
            label("wrap15", "Added to your bag", 15, top: 290, width: 110),
        ], size: CGSize(width: 390, height: 350))
        let wrap = try labelView(h, "box.wrap")
        XCTAssertGreaterThan(wrap.frame.height, 60, "two lines")
        guard let dir = ProcessInfo.processInfo.environment["INLINE_SYMBOL_SHOTS"] else { return }
        let view = h.superview
        view.backgroundColor = .white
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(view.bounds)
            view.layer.render(in: ctx.cgContext)
        }
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: dir).appendingPathComponent("ios-inline-symbols.png"))
    }
}
