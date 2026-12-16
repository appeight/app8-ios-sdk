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
}
