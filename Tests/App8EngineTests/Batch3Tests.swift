//
//  Batch3Tests.swift
//  App8EngineTests
//
//  0.7.27, third batch: copyToClipboard, share, wait, cutouts, shimmer target,
//  countUp, flatMap.
//

import XCTest
@testable import App8Engine

@MainActor
final class Batch3Tests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!

    override func setUp() async throws {
        harness = RenderHarness()
        try harness.render("""
        {
            "id": "root", "type": "view",
            "content": {
                "variables": {
                    "code": { "type": "string", "initialValue": "TASK-42" },
                    "count": { "type": "number", "initialValue": 7 },
                    "copied": { "type": "boolean", "initialValue": false },
                    "log": { "type": "array", "initialValue": [] }
                },
                "layout": { "width": 390, "height": 844 }
            }
        }
        """)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }

    private func run(_ json: String) throws {
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8)))
    }

    private func value(_ name: String) -> Any? { root.variableStore.getValue(name: name) }

    // MARK: - copyToClipboard

    func testCopyToClipboardCopiesTheResolvedText() throws {
        var copied: [String] = []
        let system = SystemActions.writeClipboard
        SystemActions.writeClipboard = { copied.append($0) }
        defer { SystemActions.writeClipboard = system }
        try run(#"{ "type": "copyToClipboard", "value": "{{code}}" }"#)
        try run(#"{ "type": "copyToClipboard", "value": "{{count}}" }"#)
        try run(#"{ "type": "copyToClipboard", "value": "" }"#)
        XCTAssertEqual(copied, ["TASK-42", "7"], "an empty value copies nothing")
    }

    func testClipboardTextOfValues() {
        XCTAssertEqual(SystemActions.clipboardText(2.5), "2.5")
        XCTAssertEqual(SystemActions.clipboardText(true), "true")
        XCTAssertNil(SystemActions.clipboardText(nil))
        XCTAssertNil(SystemActions.clipboardText(["a"]))
    }

    // MARK: - share

    func testShareItemsResolveAndDropEmptyOnes() throws {
        let items = SystemActions.shareItems([
            ["url": "https://example.com/invite/1"], ["text": ""], ["text": "Join the list"], ["image": "cover"], ["other": 1],
        ])
        XCTAssertEqual(items, [.url(URL(string: "https://example.com/invite/1")!), .text("Join the list"), .image("cover")])
        XCTAssertEqual(SystemActions.shareItems("x"), [])
    }

    func testShareDecodesWithItsCallbacks() throws {
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"""
        { "type": "share", "items": [{ "url": "{{code}}" }], "onSuccess": { "type": "updateVariable", "variableName": "copied", "value": true }, "onCancel": [] }
        """#.utf8))
        XCTAssertEqual(action.type, .share)
        XCTAssertEqual(action.onSuccess?.actions.count, 1)
        XCTAssertEqual(action.onCancel?.actions.count, 0)
    }

    // MARK: - wait

    func testWaitRunsThenAfterTheDelayAndTheListGoesOn() throws {
        try run(#"""
        { "type": "wait", "seconds": 0.2, "then": [{ "type": "appendToArray", "variableName": "log", "value": "later" }] }
        """#)
        try run(#"{ "type": "appendToArray", "variableName": "log", "value": "now" }"#)
        XCTAssertEqual(value("log") as? [String], ["now"])
        harness.drain(0.1)
        XCTAssertEqual(value("log") as? [String], ["now"])
        harness.drain(0.3)
        XCTAssertEqual(value("log") as? [String], ["now", "later"])
    }

    func testWaitWithTheSameIdStartsAgain() throws {
        let wait = #"""
        { "type": "wait", "seconds": 0.3, "id": "copied", "then": [{ "type": "appendToArray", "variableName": "log", "value": "hide" }] }
        """#
        try run(wait)
        harness.drain(0.2)
        try run(wait)
        harness.drain(0.2)
        XCTAssertEqual(value("log") as? [String], [], "the first wait was stopped by the second")
        harness.drain(0.3)
        XCTAssertEqual(value("log") as? [String], ["hide"], "only the second one ran")
    }

    func testWaitSecondsTakesAnExpressionAndClampsNegative() {
        XCTAssertEqual(SystemActions.seconds(-1), 0)
        XCTAssertEqual(SystemActions.seconds("1.5"), 1.5)
        XCTAssertEqual(SystemActions.seconds(nil), 0)
    }

    func testWaitEndsWithItsScreen() throws {
        var ran = false
        do {
            let screen = NSObject()
            WaitTimers.start(id: "gone", screen: screen, seconds: 0.1) { ran = true }
        }
        harness.drain(0.3)
        XCTAssertFalse(ran, "the screen closed before the delay was over")
    }

    // MARK: - Cutouts (styles.md, Cutouts)

    func testCutoutsMaskTheViewAndItsShadow() throws {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "variables": { "ring": { "type": "number", "initialValue": 4 } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "view", "id": "avatar", "content": {
            "layout": { "top": 100, "leading": 100, "width": 48, "height": 48 },
            "style": {
              "material": [
                { "id": "s", "type": "shadow", "content": { "layers": [ { "color": "#000000", "radius": 4, "offset": { "x": 0, "y": 2 }, "opacity": 0.3 } ] } },
                { "id": "f", "type": "fill", "content": { "solid": "#3366FF" } },
                { "id": "c", "type": "corner", "content": { "radius": "capsule" } }
              ],
              "cutouts": [
                { "shape": "circle", "x": "{{48 - 12 - ring}}", "y": "{{0 - ring}}", "width": "{{24 + 2 * ring}}", "height": "{{24 + 2 * ring}}" },
                { "shape": "rect", "x": 0, "y": 40, "width": 10, "height": 8, "corner": 2 }
              ]
            } } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.1)
        let avatar = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == "avatar" })
        avatar.layoutIfNeeded()
        let mask = try XCTUnwrap(avatar.layer.mask as? CAShapeLayer, "a mask cuts the shapes")
        let path = try XCTUnwrap(mask.path)
        XCTAssertFalse(path.contains(CGPoint(x: 48, y: 12)), "the ring's middle is cut")
        XCTAssertFalse(path.contains(CGPoint(x: 5, y: 44)), "the rect is cut")
        XCTAssertTrue(path.contains(CGPoint(x: 20, y: 24)), "the rest of the view draws")
        XCTAssertTrue(path.contains(CGPoint(x: 20, y: 52)), "the shadow below the view draws")
        let shadow = try XCTUnwrap(allLayers(avatar.layer).compactMap { $0 as? DSL.Model.Style.Shadow.MaterialLayer }.first)
        shadow.layoutIfNeeded()
        let cast = try XCTUnwrap(shadow.shadowPath ?? shadow.sublayers?.first?.shadowPath)
        XCTAssertFalse(cast.contains(CGPoint(x: 44, y: 8)), "the shadow is cast by the shape without the cut")
        XCTAssertTrue(cast.contains(CGPoint(x: 20, y: 24)))
    }

    func testCutoutsDecodeLeniently() throws {
        let style = try JSONDecoder().decode(DSL.Model.Style.View.self, from: Data(#"""
        { "cutouts": [ { "shape": "star", "x": 1, "y": 2, "width": 3, "height": 4 }, { "width": "{{w}}" } ] }
        """#.utf8))
        XCTAssertEqual(style.cutouts?.count, 2)
        XCTAssertEqual(style.cutouts?.first?.shape, .rect, "an unknown shape is a rect")
    }

    private func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
    private func allLayers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(allLayers) }

    // MARK: - Shimmer target (shimmer.md, Target)

    private func shimmer(target: String?) throws -> CAGradientLayer? {
        let h = RenderHarness()
        let targetLine = target.map { #", "target": "\#($0)""# } ?? ""
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "shimmer", "id": "sk", "content": {
            "properties": { "isAnimating": true\(targetLine) },
            "layout": { "top": 100, "leading": 20, "width": 200, "height": 60 },
            "children": [
              { "type": "view", "id": "dot", "content": { "layout": { "top": 0, "leading": 0, "width": 40, "height": 40 },
                "style": { "material": [ { "id": "f", "type": "fill", "content": { "solid": "#DDDDDD" } } ] } } }
            ] } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.1)
        root.layoutIfNeeded()
        return allLayers(root.layer).compactMap { $0 as? CAGradientLayer }.first { $0.animation(forKey: "shimmer") != nil }
    }

    func testShimmerLightsTheWholeBoxByDefault() throws {
        let sweep = try XCTUnwrap(try shimmer(target: nil))
        XCTAssertNil(sweep.mask, "box: today's sweep over the whole box")
        XCTAssertNil(try XCTUnwrap(try shimmer(target: "nonsense")).mask, "an unknown target is box")
    }

    func testShimmerTargetContentMasksTheSweepByTheChildren() throws {
        let sweep = try XCTUnwrap(try shimmer(target: "content"))
        let mask = try XCTUnwrap(sweep.mask, "content: the sweep is masked")
        let image = try XCTUnwrap(mask.contents.map { $0 as! CGImage })
        let scale = CGFloat(image.width) / 200
        func alpha(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
            var px = [UInt8](repeating: 0, count: 4)
            let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: -x * scale, y: -(CGFloat(image.height) - y * scale - 1), width: CGFloat(image.width), height: CGFloat(image.height)))
            return px[3]
        }
        XCTAssertEqual(alpha(20, 20), 255, "the child's pixels are lit")
        XCTAssertEqual(alpha(120, 30), 0, "empty space between the children is not")
    }

    // MARK: - Shimmer effect fade (shimmer.md, Effect)

    private func fadeShimmer(_ extra: String, width: CGFloat = 200) throws -> (mask: CAGradientLayer, box: UIView, root: UIView, h: RenderHarness) {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "shimmer", "id": "sk", "content": {
            "properties": { "isAnimating": true, "effect": "fade"\(extra) },
            "layout": { "top": 100, "leading": 20, "width": \(Int(width)), "height": 60 },
            "children": [
              { "type": "view", "id": "dot", "content": { "layout": { "top": 0, "leading": 0, "width": 40, "height": 40 },
                "style": { "material": [ { "id": "f", "type": "fill", "content": { "solid": "#DDDDDD" } } ] } } }
            ] } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.1)
        root.layoutIfNeeded()
        let layers = allLayers(root.layer)
        let mask = try XCTUnwrap(layers.compactMap { $0.mask as? CAGradientLayer }.first, "fade: a gradient mask on the children")
        let box: UIView = try XCTUnwrap(h.find(CShimmerView.self, in: root))
        return (mask, box, root, h)
    }

    func testShimmerFadeMasksTheChildrenWithAMovingBand() throws {
        // The reference: a mask 3 lengths wide, stops 0, 0.33, 0.5, 0.67, 1 (band 1.02), 2 s ease in and out, repeating.
        let (mask, _, root, _) = try fadeShimmer(#", "duration": 2, "curve": "easeInOut", "bandWidth": 1.02"#)
        XCTAssertNil(allLayers(root.layer).first { $0.animation(forKey: "shimmer") != nil }, "fade draws no highlight band")
        XCTAssertEqual(mask.colors?.compactMap { UIColor(cgColor: $0 as! CGColor).cgColor.alpha }, [1, 1, 0, 1, 1])
        let stops = try XCTUnwrap(mask.locations).map(\.doubleValue)
        XCTAssertEqual(stops[1], 0.331, accuracy: 0.002)
        XCTAssertEqual(stops[3], 0.669, accuracy: 0.002)
        let move = try XCTUnwrap(mask.animation(forKey: "shimmerFade") as? CABasicAnimation)
        XCTAssertEqual(move.keyPath, "position.x")
        XCTAssertEqual(move.fromValue as? CGFloat, -100)
        XCTAssertEqual(move.toValue as? CGFloat, 300, "twice the width per pass")
        XCTAssertEqual(move.duration, 2)
        XCTAssertEqual(move.repeatCount, .infinity)
        XCTAssertEqual(move.timingFunction, CAMediaTimingFunction(name: .easeInEaseOut))
        // At rest (the animation removed, as a still capture does): the band lies before the box, the shapes are whole.
        XCTAssertLessThanOrEqual(mask.position.x + 0.51 * 200, 0.01)
        XCTAssertLessThanOrEqual(mask.position.x - mask.bounds.width / 2, 0)
        XCTAssertGreaterThanOrEqual(mask.position.x + mask.bounds.width / 2, 200)
    }

    func testShimmerFadeFollowsTheShimmersSize() throws {
        let (mask, box, root, h) = try fadeShimmer("")
        XCTAssertEqual(mask.bounds.width, 600, "the default band is one width; the mask three")
        box.constraints.first { $0.firstAttribute == .width }?.constant = 300
        root.setNeedsLayout(); root.layoutIfNeeded(); h.drain(0.05); root.layoutIfNeeded()
        XCTAssertEqual(mask.bounds.width, 900)
        XCTAssertEqual((mask.animation(forKey: "shimmerFade") as? CABasicAnimation)?.toValue as? CGFloat, 450)
    }



    private func kerningPage() throws -> UIView {
        let h = RenderHarness()
        let root = try h.render("""
        { "type": "view", "id": "page", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "label", "id": "auto", "content": { "properties": { "text": "Talent management" }, "style": { "text": { "fontSize": 13 } },
            "layout": { "top": 100, "leading": 20 } } },
          { "type": "label", "id": "off", "content": { "properties": { "text": "Talent management" }, "style": { "text": { "fontSize": 13, "kerning": "none" } },
            "layout": { "top": 130, "leading": 20 } } },
          { "type": "label", "id": "spaced", "content": { "properties": { "text": "Talent management" }, "style": { "text": { "fontSize": 13, "kerning": "none", "letterSpacing": 1 } },
            "layout": { "top": 160, "leading": 20 } } },
          { "type": "label", "id": "span", "content": { "properties": { "text": "Talent management", "spans": [ { "from": 0, "to": 6, "kerning": "none" } ] }, "style": { "text": { "fontSize": 13 } },
            "layout": { "top": 190, "leading": 20 } } },
          { "type": "button", "id": "button", "content": { "properties": { "text": "Talent management" }, "style": { "text": { "fontSize": 13, "kerning": "none" } },
            "layout": { "top": 220, "leading": 20, "width": 200, "height": 44 } } },
          { "type": "textField", "id": "field", "content": { "properties": { "text": "Talent" }, "style": { "text": { "fontSize": 13, "kerning": "none" } },
            "layout": { "top": 280, "leading": 20, "width": 200, "height": 44 } } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.1)
        root.layoutIfNeeded()
        return root
    }

    private func label(_ id: String, in root: UIView) throws -> UILabel {
        let host = try XCTUnwrap(all(root).first { $0.accessibilityIdentifier == id }, id)
        return try XCTUnwrap(all(host).compactMap { $0 as? UILabel }.first, id)
    }

    func testKerningNoneSwitchesPairKerningOff() throws {
        let root = try kerningPage()
        let auto = try label("auto", in: root), off = try label("off", in: root)
        XCTAssertNil(auto.attributedText?.attribute(.kern, at: 0, effectiveRange: nil), "auto: no .kern, the font kerns")
        XCTAssertEqual(off.attributedText?.attribute(.kern, at: 0, effectiveRange: nil) as? CGFloat, 0, "none: .kern 0")
        let wAuto = auto.intrinsicContentSize.width, wOff = off.intrinsicContentSize.width
        XCTAssertGreaterThan(wOff, wAuto + 0.5, "unkerned text is wider: \(wOff) vs \(wAuto)")
        XCTAssertEqual(try label("spaced", in: root).attributedText?.attribute(.kern, at: 0, effectiveRange: nil) as? CGFloat, 1, "letter spacing wins")
        let span = try label("span", in: root).attributedText
        XCTAssertEqual(span?.attribute(.kern, at: 2, effectiveRange: nil) as? CGFloat, 0, "a span switches it off in its range")
        XCTAssertNil(span?.attribute(.kern, at: 10, effectiveRange: nil))
    }

    func testKerningNoneOnButtonsAndTextFields() throws {
        let root = try kerningPage()
        let button = try XCTUnwrap(all(root).compactMap { $0 as? UIButton }.first)
        XCTAssertEqual(button.attributedTitle(for: .normal)?.attribute(.kern, at: 0, effectiveRange: nil) as? CGFloat, 0)
        XCTAssertEqual(button.attributedTitle(for: .normal)?.string, "Talent management")
        let field = try XCTUnwrap(all(root).compactMap { $0 as? UITextField }.first)
        XCTAssertEqual(field.defaultTextAttributes[.kern] as? CGFloat, 0)
    }

    // MARK: - J. Vertical paging by item (collections.md, Vertical paging)

    private func wheel(_ h: RenderHarness, page: Int) throws -> (UIView, UICollectionView) {
        let hours = (0..<24).map { #"{ "id": "h\#($0)", "label": "\#($0)" }"# }.joined(separator: ", ")
        let root = try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": { "hour": { "type": "number", "initialValue": \(page) }, "hours": { "type": "array", "initialValue": [\(hours)] } },
          "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "view", "id": "wheelFrame", "content": { "layout": { "top": 200, "leading": 150, "width": 90, "height": 45 },
            "style": { "edgeFade": { "top": { "length": 10, "safeArea": false }, "bottom": { "length": 10, "safeArea": false } } },
            "children": [
              { "type": "collection", "id": "wheel", "content": {
                "layout": { "top": 0, "leading": 0, "width": 90, "height": 45 },
                "properties": { "data": "{{hours}}", "layout": { "type": "vertical", "pagingStyle": "paging", "itemHeight": 20,
                  "currentPageVariable": "hour", "contentInsets": { "top": 12.5, "bottom": 12.5 } } },
                "template": { "type": "label", "id": "hourLabel", "content": { "properties": { "text": "{{item.label}}" } } } } }
            ] } }
        ] } }
        """)
        root.layoutIfNeeded()
        h.drain(0.3)
        root.layoutIfNeeded()
        let cv = try XCTUnwrap(all(root).compactMap { $0 as? UICollectionView }.first)
        return (root, cv)
    }

    func testVerticalPagerPagesByItemHeightAndStartsAtTheVariable() throws {
        let h = RenderHarness()
        let (_, cv) = try wheel(h, page: 7)
        let row0 = try XCTUnwrap(cv.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        let row1 = try XCTUnwrap(cv.layoutAttributesForItem(at: IndexPath(item: 1, section: 0)))
        XCTAssertEqual(row0.frame.height, 20, accuracy: 0.01, "rows keep their item height")
        XCTAssertEqual(row1.frame.minY - row0.frame.minY, 20, accuracy: 0.01, "rows one under another")
        XCTAssertEqual(cv.contentInset.top, 12.5, accuracy: 0.01)
        XCTAssertEqual(cv.contentOffset.y, 7 * 20 - 12.5, accuracy: 0.5, "the initial page sits in the middle")
        XCTAssertFalse(cv.isPagingEnabled, "a page is a row, not the frame")
    }

    func testVerticalPagerFollowsAWrittenPageByItem() throws {
        let h = RenderHarness()
        let (root, cv) = try wheel(h, page: 0)
        XCTAssertEqual(cv.contentOffset.y, -12.5, accuracy: 0.5)
        _ = root
        let store = try XCTUnwrap(h.viewModel("page", as: CViewModel.self)?.variableStore)
        try store.setValue(name: "hour", value: 12)
        h.drain(0.6)
        XCTAssertEqual(cv.contentOffset.y, 12 * 20 - 12.5, accuracy: 0.5)
    }

    // MARK: - requestReview (actions.md, "Request review")

    func testRequestReviewDecodesAndRunsWithoutAResult() throws {
        let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "requestReview" }"#.utf8))
        XCTAssertEqual(action.type, .requestReview)
        try run(#"{ "type": "requestReview" }"#)
        try run(#"{ "type": "updateVariable", "variableName": "count", "value": 8 }"#)
        XCTAssertEqual((value("count") as? NSNumber)?.intValue, 8, "the actions after it run")
    }
}
