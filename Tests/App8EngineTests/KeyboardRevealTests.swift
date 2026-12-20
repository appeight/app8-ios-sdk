//
//  KeyboardRevealTests.swift
//  App8EngineTests
//
//  scroll-view.md, "The keyboard": a focused field in a scroll view comes
//  into view above the keyboard, with the space to the next focusable field
//  when there is room; the scroll view gets the covered part as bottom room.
//

import XCTest
import UIKit
@testable import App8Engine

@MainActor
final class KeyboardRevealTests: XCTestCase {

    // MARK: - Geometry

    func testOverlap() {
        let scroll = CGRect(x: 0, y: 100, width: 390, height: 700)
        XCTAssertEqual(KeyboardReveal.overlap(scrollFrame: scroll, keyboardFrame: CGRect(x: 0, y: 500, width: 390, height: 344)), 300)
        XCTAssertEqual(KeyboardReveal.overlap(scrollFrame: scroll, keyboardFrame: .zero), 0)
        XCTAssertEqual(KeyboardReveal.overlap(scrollFrame: scroll, keyboardFrame: CGRect(x: 0, y: 844, width: 390, height: 344)), 0, "keyboard down")
    }

    func testOffsetShowsTheFieldAndTheGapToTheNext() {
        // 500 pt visible; field at 600-648, next field 24 pt below.
        let field = CGRect(x: 0, y: 600, width: 300, height: 48)
        let o = KeyboardReveal.offset(showing: field, gapBelow: 24, offset: 0, height: 800,
                                      topInset: 0, bottomInset: 300, contentHeight: 1200)
        XCTAssertEqual(o, 648 + 24 - 500)
        // No room for the gap: the field alone.
        XCTAssertEqual(KeyboardReveal.offset(showing: field, gapBelow: 600, offset: 0, height: 800,
                                             topInset: 0, bottomInset: 300, contentHeight: 1200), 648 - 500)
        // Already in view: no move.
        XCTAssertNil(KeyboardReveal.offset(showing: CGRect(x: 0, y: 100, width: 300, height: 48), gapBelow: 24, offset: 0, height: 800,
                                           topInset: 0, bottomInset: 300, contentHeight: 1200))
        // Above the visible part: its top comes to the top.
        XCTAssertEqual(KeyboardReveal.offset(showing: CGRect(x: 0, y: 40, width: 300, height: 48), gapBelow: 24, offset: 200, height: 800,
                                             topInset: 10, bottomInset: 300, contentHeight: 1200), 30)
    }

    /// keyboardScroll: where the field comes to rest (0.7.27).
    func testKeyboardScrollPlacement() {
        let field = CGRect(x: 0, y: 600, width: 300, height: 48)
        func at(_ p: KeyboardScroll, offset: CGFloat = 0, top: CGFloat = 100) -> CGFloat? {
            KeyboardReveal.offset(showing: field, gapBelow: 24, offset: offset, height: 800,
                                  topInset: top, bottomInset: 300, contentHeight: 1600, placement: p)
        }
        // Visible area: 100 to 500 of the scroller (400 high).
        XCTAssertEqual(at(KeyboardScroll()), 648 + 24 - 500)
        XCTAssertEqual(at(KeyboardScroll(position: .visible, offset: 8)), 648 + 8 - 500)
        XCTAssertEqual(at(KeyboardScroll(position: .top, offset: 20)), 600 - 100 - 20)
        XCTAssertEqual(at(KeyboardScroll(position: .top)), 500)
        XCTAssertEqual(at(KeyboardScroll(position: .center)), 624 - 100 - 200)
        XCTAssertNil(at(KeyboardScroll(position: .none)))
        // Held within the range: a field near the top cannot go above the content's start.
        XCTAssertEqual(KeyboardReveal.offset(showing: CGRect(x: 0, y: 40, width: 300, height: 48), gapBelow: 0, offset: 0, height: 800,
                                             topInset: 100, bottomInset: 300, contentHeight: 1600,
                                             placement: KeyboardScroll(position: .center)), -100)
        // Decoding: an unknown position reads as visible.
        let decoded = try? JSONDecoder().decode(KeyboardScroll.self, from: Data(#"{ "position": "middle", "offset": 12 }"#.utf8))
        XCTAssertEqual(decoded, KeyboardScroll(position: .visible, offset: 12))
    }

    func testGapToNext() {
        let field = CGRect(x: 0, y: 100, width: 300, height: 48)
        XCTAssertEqual(KeyboardReveal.gapToNext(below: field, among: [CGRect(x: 0, y: 20, width: 300, height: 48),
                                                                      CGRect(x: 0, y: 180, width: 300, height: 48),
                                                                      CGRect(x: 0, y: 260, width: 300, height: 48)]), 32)
        XCTAssertNil(KeyboardReveal.gapToNext(below: field, among: [CGRect(x: 0, y: 20, width: 300, height: 48)]))
    }

    // MARK: - Rendered

    /// A scroll view of `count` fields, 48 pt tall, 32 pt apart, 20 pt from the top.
    static func formJSON(count: Int, liftedByLayout: Bool = false) -> String {
        let fields = (0..<count).map { i in
            """
            { "type": "textField", "id": "f\(i)", "content": {
                "properties": { "placeholder": "Field \(i)" },
                "layout": { "height": 48 } } }
            """
        }.joined(separator: ",")
        return """
        { "type": "view", "id": "root", "content": {
            "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
            "children": [ { "type": "scrollView", "id": "form", "content": {
              "properties": { "contentInsetAdjustment": "never" },
              "layout": { "constraints": \(liftedByLayout ? Self.liftedEdges : #"[ { "type": "edges", "target": "superview" } ]"#) },
              "children": [ { "type": "stackView", "id": "fields", "content": {
                "properties": { "axis": "vertical", "spacing": 32, "alignment": "fill" },
                "layout": { "constraints": [
                  { "type": "top", "target": "superview", "constant": 20 },
                  { "type": "leading", "target": "superview", "constant": 16 },
                  { "type": "trailing", "target": "superview", "constant": -16 },
                  { "type": "bottom", "target": "superview", "constant": -20 },
                  { "type": "width", "target": "superview", "constant": -32 } ] },
                "children": [ \(fields) ] } } ] } } ] } }
        """
    }

    /// Pinned to the superview, the bottom lifted by `system.keyboard.height`
    /// (the app moves its layout with the keyboard itself).
    static let liftedEdges = """
    [ { "type": "top", "target": "superview" }, { "type": "leading", "target": "superview" },
      { "type": "trailing", "target": "superview" },
      { "type": "bottom", "target": "superview", "constant": "{{0 - system.keyboard.height}}" } ]
    """

    /// A vertical collection of `count` rows, each a 48 pt field and 32 pt below it, 20 pt from the top.
    static func listJSON(count: Int) -> String {
        let rows = (0..<count).map { #"{ "n": \#($0) }"# }.joined(separator: ",")
        return """
        { "type": "view", "id": "root", "content": {
            "variables": { "rows": { "type": "array", "initialValue": [ \(rows) ] } },
            "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
            "children": [ { "type": "collection", "id": "list", "content": {
              "properties": { "data": "{{rows}}",
                "layout": { "type": "vertical", "itemHeight": 80, "contentInsets": { "top": 20, "bottom": 20 } } },
              "layout": { "constraints": [ { "type": "edges", "target": "superview" } ] },
              "template": { "type": "view", "id": "row", "content": { "children": [
                { "type": "textField", "id": "field", "content": {
                  "properties": { "placeholder": "Field {{item.n}}" },
                  "layout": { "top": 0, "leading": 16, "trailing": 16, "height": 48 } } } ] } }
            } } ] } }
        """
    }

    private func postKeyboard(_ h: RenderHarness, height: CGFloat) {
        guard let window = h.window else { return }
        let screen = window.convert(window.bounds, to: window.screen.coordinateSpace)
        let frame = height > 0
            ? CGRect(x: screen.minX, y: screen.maxY - height, width: screen.width, height: height)
            : CGRect(x: screen.minX, y: screen.maxY, width: screen.width, height: 336)
        NotificationCenter.default.post(
            name: height > 0 ? UIResponder.keyboardWillShowNotification : UIResponder.keyboardWillHideNotification,
            object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame),
                       UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
                       UIResponder.keyboardAnimationCurveUserInfoKey: UInt(7)])
    }

    private func field(_ h: RenderHarness, _ index: Int) throws -> UIView {
        try XCTUnwrap(h.service.context.focusManager.otherFocusableViews.first {
            h.find(UITextField.self, in: $0)?.placeholder == "Field \(index)"
        }, "field \(index)")
    }

    func testAFocusedFieldComesAboveTheKeyboardWithTheGapToTheNext() throws {
        let h = RenderHarness(size: CGSize(width: 390, height: 844))
        try h.render(Self.formJSON(count: 14))
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        let scroll = try XCTUnwrap(h.find(App8ZoomingScrollView.self))
        XCTAssertEqual(scroll.contentOffset.y, 0)

        // Field 9 lies at 20 + 9 × 80 = 740 … 788: under a 336 pt keyboard (top at 508).
        let target = try field(h, 9)
        let id = try XCTUnwrap(h.service.context.focusManager.registeredFocusId(of: target))
        h.service.context.focusManager.didFocus(id: id)
        postKeyboard(h, height: 336)
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }

        let window = try XCTUnwrap(h.window)
        let keyboardTop = window.bounds.height - 336
        let frame = target.convert(target.bounds, to: window)
        XCTAssertLessThanOrEqual(frame.maxY, keyboardTop + 0.5, "the field is above the keyboard")
        XCTAssertEqual(frame.maxY + 32, keyboardTop, accuracy: 1, "with the 32 pt to the next field")
        XCTAssertEqual(scroll.keyboardRoom, 336, accuracy: 0.5, "the covered part is bottom room")

        // The last field can come up as well: the room lets it scroll that far.
        let last = try field(h, 13)
        h.service.context.focusManager.didFocus(id: try XCTUnwrap(h.service.context.focusManager.registeredFocusId(of: last)))
        for _ in 0..<4 { h.drain(0.15); h.window?.layoutIfNeeded() }
        let lastFrame = last.convert(last.bounds, to: window)
        XCTAssertLessThanOrEqual(lastFrame.maxY, keyboardTop + 0.5, "the last field is above the keyboard")
        XCTAssertGreaterThan(lastFrame.minY, 0, "and on screen")

        // Keyboard down: the room goes.
        h.service.context.focusManager.didFocus(id: nil)
        postKeyboard(h, height: 0)
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        XCTAssertEqual(scroll.keyboardRoom, 0)
        XCTAssertEqual(scroll.contentInset.bottom, 0, accuracy: 0.5)
    }

    func testAFieldInViewDoesNotMove() throws {
        let h = RenderHarness(size: CGSize(width: 390, height: 844))
        try h.render(Self.formJSON(count: 14))
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        let scroll = try XCTUnwrap(h.find(App8ZoomingScrollView.self))
        let first = try field(h, 1)
        h.service.context.focusManager.didFocus(id: try XCTUnwrap(h.service.context.focusManager.registeredFocusId(of: first)))
        postKeyboard(h, height: 336)
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        XCTAssertEqual(scroll.contentOffset.y, 0, accuracy: 0.5)
    }

    /// collections.md, "The keyboard": the same in a vertical collection (the
    /// same test as the scroll view's; web: keyboard-reveal.test.ts).
    func testAFieldInAVerticalCollectionComesAboveTheKeyboard() throws {
        let h = RenderHarness(size: CGSize(width: 390, height: 844))
        try h.render(Self.listJSON(count: 14))
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        let list = try XCTUnwrap(h.find(App8CollectionView.self))
        let target = try field(h, 9)
        h.service.context.focusManager.didFocus(id: try XCTUnwrap(h.service.context.focusManager.registeredFocusId(of: target)))
        postKeyboard(h, height: 336)
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        let window = try XCTUnwrap(h.window)
        let keyboardTop = window.bounds.height - 336
        let frame = target.convert(target.bounds, to: window)
        XCTAssertLessThanOrEqual(frame.maxY, keyboardTop + 0.5, "the field is above the keyboard")
        XCTAssertEqual(frame.maxY + 32, keyboardTop, accuracy: 1, "with the 32 pt to the next field (the list's own 20 pt inset is padding, not covered)")
        XCTAssertEqual(list.keyboardRoom, 336 - max(0, list.adjustedContentInset.bottom - list.contentInset.bottom), accuracy: 0.5)

        h.service.context.focusManager.didFocus(id: nil)
        postKeyboard(h, height: 0)
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        XCTAssertEqual(list.keyboardRoom, 0)
        XCTAssertEqual(list.contentInset.bottom, 20, accuracy: 0.5, "its own bottom inset again")
    }

    /// scroll-view.md, "The keyboard": a layout that moves with
    /// `system.keyboard.height` is not moved again: no room, and the scroll
    /// only shows the field above the lifted bottom.
    func testALayoutLiftedBySystemKeyboardHeightIsNotMovedTwice() throws {
        let h = RenderHarness(size: CGSize(width: 390, height: 844))
        try h.render(Self.formJSON(count: 14, liftedByLayout: true))
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        let scroll = try XCTUnwrap(h.find(App8ZoomingScrollView.self))
        let target = try field(h, 9)
        h.service.context.focusManager.didFocus(id: try XCTUnwrap(h.service.context.focusManager.registeredFocusId(of: target)))
        postKeyboard(h, height: 336)
        for _ in 0..<4 { h.drain(0.1); h.window?.layoutIfNeeded() }
        let window = try XCTUnwrap(h.window)
        let lifted = scroll.convert(scroll.bounds, to: window)
        XCTAssertLessThanOrEqual(lifted.maxY, window.bounds.height - 336 + window.safeAreaInsets.bottom + 0.5, "the app's layout lifted the scroll view")
        XCTAssertEqual(scroll.keyboardRoom, 0, "no room on top of the app's own move")
        let frame = target.convert(target.bounds, to: window)
        XCTAssertLessThanOrEqual(frame.maxY, lifted.maxY + 0.5, "the field shows above the lifted bottom")
        XCTAssertEqual(frame.maxY + 32, lifted.maxY, accuracy: 1, "with the gap, once")
    }

    /// A scroll view that outlives its screen's service (popped while the keyboard
    /// goes down): a keyboard notification and a focus change reach it and nothing
    /// reads the released service.
    func testAScrollViewWhoseServiceIsGoneIgnoresTheKeyboardAndFocus() throws {
        let context = App8Context()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        let host = UIView(frame: window.bounds)
        window.addSubview(host)
        weak var released: App8Service?
        var scroll: App8ZoomingScrollView?
        var fieldId: String?
        try autoreleasepool {
            let service = App8Service(publicDataSource: GoneServiceDataSource(), context: context)
            let component = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(Self.formJSON(count: 14).utf8))
            service.renderComponent(component, superview: host)
            host.layoutIfNeeded()
            scroll = Self.first(App8ZoomingScrollView.self, in: host)
            fieldId = context.focusManager.otherFocusableViews.first.flatMap { context.focusManager.registeredFocusId(of: $0) }
            released = service
        }
        XCTAssertNil(released, "the service is gone")
        XCTAssertNotNil(scroll, "the scroll view is still in the window")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let screen = window.convert(window.bounds, to: window.screen.coordinateSpace)
        NotificationCenter.default.post(
            name: UIResponder.keyboardWillHideNotification, object: nil,
            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: screen.maxY, width: screen.width, height: 336)),
                       UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
                       UIResponder.keyboardAnimationCurveUserInfoKey: UInt(7)])
        if let fieldId { context.focusManager.didFocus(id: fieldId) }
        context.focusManager.didFocus(id: "somewhere-else")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.removeFromSuperview()
    }

    private static func first<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
        if let match = root as? T { return match }
        for sub in root.subviews { if let found = first(type, in: sub) { return found } }
        return nil
    }
}

private final class GoneServiceDataSource: App8DataSource, @unchecked Sendable {
    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }
    func getDatasource(screenId: String, datasourceId: String) async throws -> Data { Data() }
}
