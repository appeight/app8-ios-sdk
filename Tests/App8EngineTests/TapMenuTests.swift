//
//  TapMenuTests.swift
//  App8EngineTests
//
//  `content.menu` (docs/menu.md) and the anchored `capturePhoto` chooser
//  (docs/photos.md, "The chooser"): decoding, evaluation in the component's
//  scope, what a tap opens, and that the menu replaces the `tap` actions.
//

import UIKit
import XCTest
@testable import App8Engine

@MainActor
final class TapMenuTests: XCTestCase {

    private func decodeMenu(_ json: String) throws -> DSL.Model.Menu {
        try JSONDecoder().decode(DSL.Model.Menu.self, from: Data(json.utf8))
    }

    private func actions(_ json: String) throws -> [DSL.Model.Action] {
        try JSONDecoder().decode(DSL.Model.ActionList.self, from: Data(json.utf8)).actions
    }

    // MARK: - Decoding

    func testDecodesMenuAndItems() throws {
        let menu = try decodeMenu("""
        {
          "title": "Sort by",
          "isEnabled": "{{canSort}}",
          "items": [
            { "id": "new", "title": "Newest", "subtitle": "First", "icon": "clock", "actions": [ { "type": "updateVariable", "variableName": "s", "value": "new" } ] },
            { "title": "Delete", "destructive": true, "isEnabled": false, "hidden": "{{locked}}", "actions": { "type": "dismiss" } },
            { "id": 7, "title": "Seven", "actions": [] }
          ]
        }
        """)
        XCTAssertEqual(menu.title, "Sort by")
        XCTAssertEqual(menu.isEnabled, "{{canSort}}")
        XCTAssertEqual(menu.items.count, 3)
        XCTAssertEqual(menu.items[0].id, "new")
        XCTAssertEqual(menu.items[0].subtitle, "First")
        XCTAssertEqual(menu.items[0].icon, "clock")
        XCTAssertEqual(menu.items[0].actions.first?.type, .updateVariable)
        XCTAssertNil(menu.items[1].id)
        XCTAssertTrue(menu.items[1].destructive)
        XCTAssertEqual(menu.items[1].isEnabled, "false")
        XCTAssertEqual(menu.items[1].hidden, "{{locked}}")
        XCTAssertEqual(menu.items[1].actions.first?.type, .dismiss)
        XCTAssertEqual(menu.items[2].id, "7")
    }

    func testMenuDecodingIsLenient() throws {
        // A mistyped field is ignored; an item without a title is dropped.
        let menu = try decodeMenu("""
        { "title": 3, "isEnabled": [1], "items": [
            { "title": "A", "destructive": "yes", "subtitle": 2, "icon": false, "actions": [] },
            { "id": "noTitle", "actions": [] },
            "not an item"
        ] }
        """)
        XCTAssertNil(menu.title)
        XCTAssertNil(menu.isEnabled)
        XCTAssertEqual(menu.items.map(\.title), ["A"])
        XCTAssertFalse(menu.items[0].destructive)
        XCTAssertNil(menu.items[0].subtitle)
        XCTAssertNil(menu.items[0].icon)
        // Without an `items` array there is no menu: the tap runs.
        XCTAssertThrowsError(try decodeMenu(#"{ "items": "x" }"#))
        XCTAssertThrowsError(try decodeMenu(#"{ "title": "x" }"#))
        XCTAssertTrue(try decodeMenu(#"{ "items": [] }"#).items.isEmpty)
    }

    func testComponentsCarryMenuAndBadMenuDoesNotFailTheScreen() throws {
        let json = """
        { "type": "view", "id": "root", "content": { "children": [
            { "type": "button", "id": "b", "content": { "properties": { "text": "B" }, "menu": { "items": [ { "title": "One", "actions": [] } ] } } },
            { "type": "image", "id": "i", "content": { "menu": { "items": [ { "title": "One", "actions": [] } ] } } },
            { "type": "stackView", "id": "s", "content": { "properties": { "axis": "vertical" }, "menu": "oops" } }
        ] } }
        """
        let root = try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
        let view: DSL.Model.Component.View.Entity = try XCTUnwrap(root.asConcreteEntity())
        let children = view.content.children
        XCTAssertEqual(children.count, 3)
        let button: DSL.Model.Component.Button.Entity = try XCTUnwrap(children[0].asConcreteEntity())
        XCTAssertEqual(button.content.menu?.items.first?.title, "One")
        let image: DSL.Model.Component.Image.Entity = try XCTUnwrap(children[1].asConcreteEntity())
        XCTAssertNotNil(image.content.menu)
        let stack: DSL.Model.Component.StackView.Entity = try XCTUnwrap(children[2].asConcreteEntity())
        XCTAssertNil(stack.content.menu)
    }

    // MARK: - Evaluation in the component's scope

    private let menuScreen = """
    { "type": "view", "id": "root", "content": {
        "variables": {
          "count": { "type": "number", "initialValue": 2 },
          "locked": { "type": "boolean", "initialValue": true },
          "enabled": { "type": "boolean", "initialValue": true },
          "last": { "type": "string", "initialValue": "none" }
        },
        "children": [
          { "type": "view", "id": "card", "content": {
              "layout": { "width": 200, "height": 80 },
              "actions": { "tap": [ { "type": "updateVariable", "variableName": "last", "value": "tap" } ] },
              "analytics": { "tap": "cardTapped" },
              "menu": {
                "title": "{{count}} photos",
                "isEnabled": "{{enabled}}",
                "items": [
                  { "id": "share", "title": "Share {{count}}", "subtitle": "to {{count}} people", "icon": "square.and.arrow.up",
                    "actions": [ { "type": "updateVariable", "variableName": "last", "value": "share" } ] },
                  { "title": "Unlock", "hidden": "{{!locked}}", "actions": [] },
                  { "title": "Delete", "destructive": true, "isEnabled": "{{!locked}}", "hidden": "{{locked == null}}", "actions": [] },
                  { "title": "Never", "hidden": true, "actions": [] }
                ]
              } } },
          { "type": "button", "id": "btn", "content": {
              "properties": { "text": "Options" },
              "layout": { "width": 120, "height": 44 },
              "actions": { "tap": [ { "type": "updateVariable", "variableName": "last", "value": "button tap" } ] },
              "menu": { "isEnabled": "{{enabled}}", "items": [ { "title": "One", "actions": [] } ] } } }
        ] } }
    """

    func testItemsAreEvaluatedWhenTheMenuOpens() throws {
        let harness = RenderHarness()
        try harness.render(menuScreen)
        let vm = try XCTUnwrap((harness.service.componentRegistry.viewModel(forId: "root.card") as? ComponentViewModelAbstract))
        let menu = try XCTUnwrap(vm.menuProps)

        var (title, entries) = TapMenu.evaluate(menu, in: vm)
        XCTAssertEqual(title, "2 photos")
        XCTAssertEqual(entries.map(\.title), ["Share 2", "Unlock", "Delete"])
        XCTAssertEqual(entries.map(\.id), ["share", "1", "2"])
        XCTAssertEqual(entries[0].subtitle, "to 2 people")
        XCTAssertEqual(entries[0].icon, "square.and.arrow.up")
        XCTAssertTrue(entries[2].destructive)
        XCTAssertFalse(entries[2].isEnabled)
        XCTAssertTrue(entries[0].isEnabled)

        // The next open sees the variables as they are then.
        let store = try XCTUnwrap((harness.service.componentRegistry.viewModel(forId: "root") as? ComponentViewModelAbstract)).variableStore
        try store.setValue(name: "count", value: 5)
        try store.setValue(name: "locked", value: false)
        (title, entries) = TapMenu.evaluate(menu, in: vm)
        XCTAssertEqual(title, "5 photos")
        XCTAssertEqual(entries.map(\.title), ["Share 5", "Delete"])
        XCTAssertTrue(entries[1].isEnabled)
    }

    func testDisabledMenuLetsTheTapRun() throws {
        let harness = RenderHarness()
        try harness.render(menuScreen)
        let vm = try XCTUnwrap((harness.service.componentRegistry.viewModel(forId: "root.card") as? ComponentViewModelAbstract))
        guard case .menu? = TapMenu.kind(for: vm, cameraAvailable: false) else { return XCTFail("menu expected") }
        let store = try XCTUnwrap((harness.service.componentRegistry.viewModel(forId: "root") as? ComponentViewModelAbstract)).variableStore
        try store.setValue(name: "enabled", value: false)
        XCTAssertNil(TapMenu.kind(for: vm, cameraAvailable: false))
    }

    // MARK: - The view's control and the button's menu

    private func store(_ harness: RenderHarness) throws -> ScopedVariableStore {
        try XCTUnwrap(harness.service.componentRegistry.viewModel(forId: "root") as? ComponentViewModelAbstract).variableStore
    }

    private func view(_ path: String, _ harness: RenderHarness) throws -> UIView {
        try XCTUnwrap(findView(in: harness.superview) { ($0 as? ContextMenuHost)?.contextMenuViewModel?.componentPath == path })
    }

    private func inner(_ button: UIView) throws -> TapMenuButton {
        try XCTUnwrap(findView(in: button) { $0 is TapMenuButton } as? TapMenuButton)
    }

    private func element(_ index: Int, _ elements: [UIMenuElement]) throws -> UIAction {
        try XCTUnwrap(elements[index] as? UIAction)
    }

    func testMenuWithoutItemsArrayLetsTheTapRun() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": {
            "variables": { "last": { "type": "string", "initialValue": "none" } },
            "children": [ { "type": "button", "id": "b", "content": { "properties": { "text": "B" },
              "actions": { "tap": { "type": "updateVariable", "variableName": "last", "value": "tap" } },
              "menu": { "title": "No items" } } } ] } }
        """)
        harness.fire(try inner(try view("root.b", harness)), .touchUpInside)
        XCTAssertEqual(try store(harness).getValue(name: "last") as? String, "tap")
    }

    func testViewTapBelongsToTheMenuOnlyWhileEnabled() throws {
        let harness = RenderHarness()
        try harness.render(menuScreen)
        let card = try view("root.card", harness)
        XCTAssertTrue(TapMenuBinder.ownsTap(card))
        XCTAssertFalse(card.accessibilityTraits.isDisjoint(with: .button))
        try store(harness).setValue(name: "enabled", value: false)
        XCTAssertFalse(TapMenuBinder.ownsTap(card))
        XCTAssertFalse(TapMenuBinder.activate(card))
    }

    func testControlTakesNoTouches() throws {
        let harness = RenderHarness()
        try harness.render(menuScreen)
        let card = try view("root.card", harness)
        let session = try XCTUnwrap(TapMenuBinder.session(of: card))
        let control = TapMenuControl(session: session)
        control.frame = card.bounds
        XCTAssertNil(control.hitTest(CGPoint(x: 5, y: 5), with: nil))
    }

    func testExplicitInteractionDisabledIsKept() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": { "children": [ { "type": "view", "id": "v", "content": {
            "interaction": { "enabled": "false" }, "menu": { "items": [ { "title": "One", "actions": [] } ] } } } ] } }
        """)
        XCTAssertFalse(try view("root.v", harness).isUserInteractionEnabled)
    }

    func testMenuOpenFiresTapAnalyticsAndItemRunsAfterClose() throws {
        let harness = RenderHarness()
        try harness.render(menuScreen)
        var names: [String] = []
        let sub = harness.service.context.analyticsBus.subscribe { names.append($0.name) }
        defer { sub.cancel() }
        let session = try XCTUnwrap(TapMenuBinder.session(of: try view("root.card", harness)))
        let menu = try XCTUnwrap(session.makeMenu())
        XCTAssertEqual(menu.title, "2 photos")
        XCTAssertEqual(menu.children.count, 3)
        XCTAssertFalse(names.contains("app8.cardTapped"), "not before the menu shows")
        session.menuWillDisplay()
        XCTAssertEqual(names.filter { $0 == "app8.cardTapped" }.count, 1)

        try element(0, menu.children).performWithSender(nil, target: nil)
        XCTAssertEqual(try store(harness).getValue(name: "last") as? String, "none", "after the close, not before")
        session.menuWillEnd(animator: nil)
        harness.drain(0.1)
        XCTAssertEqual(try store(harness).getValue(name: "last") as? String, "share")
    }

    /// The menu is on the button before any touch (VoiceOver activates it
    /// directly) and follows the variables.
    func testButtonMenuIsInstalledEagerlyAndFollowsVariables() throws {
        let harness = RenderHarness()
        try harness.render(menuScreen)
        let button = try inner(try view("root.btn", harness))
        XCTAssertTrue(button.showsMenuAsPrimaryAction)
        XCTAssertNotNil(button.menu)
        harness.fire(button, .touchUpInside)
        XCTAssertEqual(try store(harness).getValue(name: "last") as? String, "none")

        try store(harness).setValue(name: "enabled", value: false)
        harness.drain(0.1)
        XCTAssertFalse(button.showsMenuAsPrimaryAction)
        XCTAssertNil(button.menu)
        harness.fire(button, .touchUpInside)
        XCTAssertEqual(try store(harness).getValue(name: "last") as? String, "button tap")

        try store(harness).setValue(name: "enabled", value: true)
        harness.drain(0.1)
        XCTAssertTrue(button.showsMenuAsPrimaryAction)
    }

    /// Hit tests keep nothing: an open without a touch sees the current state.
    func testHitTestsLeaveNoStaleState() throws {
        let harness = RenderHarness()
        try harness.render(menuScreen)
        let buttonView = try view("root.btn", harness)
        let button = try inner(buttonView)
        let menu = button.menu
        for _ in 0..<3 { _ = buttonView.hitTest(CGPoint(x: 5, y: 5), with: nil) }
        XCTAssertTrue(button.menu === menu)
        try store(harness).setValue(name: "enabled", value: false)
        let session = try XCTUnwrap(TapMenuBinder.session(of: buttonView))
        XCTAssertTrue(session.makeElements().isEmpty)
        XCTAssertFalse(session.ownsTap)
    }

    func testButtonWithContextMenuKeepsItsLongPress() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": { "children": [ { "type": "button", "id": "b", "content": {
            "properties": { "text": "B" },
            "menu": { "items": [ { "title": "One", "actions": [] } ] },
            "contextMenu": { "items": [ { "id": "c", "title": "Two", "actions": [] } ] } } } ] } }
        """)
        let view = try view("root.b", harness)
        XCTAssertFalse(try inner(view).showsMenuAsPrimaryAction)
        XCTAssertTrue(view.interactions.contains { $0 is UIContextMenuInteraction })
        XCTAssertTrue(TapMenuBinder.ownsTap(view))
    }

    func testAllItemsHiddenFiresOnlyAnalytics() throws {
        let menu = """
        "analytics": { "tap": "tapped" },
        "actions": { "tap": [ { "type": "updateVariable", "variableName": "last", "value": "tap" } ] },
        "menu": { "items": [ { "title": "X", "hidden": true, "actions": [] } ] }
        """
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": {
            "variables": { "last": { "type": "string", "initialValue": "none" } },
            "children": [
              { "type": "button", "id": "b", "content": { "properties": { "text": "B" }, \(menu) } },
              { "type": "view", "id": "v", "content": { \(menu) } } ] } }
        """)
        var names: [String] = []
        let sub = harness.service.context.analyticsBus.subscribe { names.append($0.name) }
        defer { sub.cancel() }
        let button = try inner(try view("root.b", harness))
        XCTAssertFalse(button.showsMenuAsPrimaryAction)
        harness.fire(button, .touchUpInside)
        XCTAssertEqual(names.filter { $0 == "app8.tapped" }.count, 1)
        let card = try view("root.v", harness)
        XCTAssertTrue(TapMenuBinder.activate(card))
        XCTAssertEqual(names.filter { $0 == "app8.tapped" }.count, 2)
        XCTAssertEqual(try store(harness).getValue(name: "last") as? String, "none")
    }

    // MARK: - Anchored chooser

    func testAnchoredChooserDetection() throws {
        XCTAssertEqual(TapMenu.anchoredChooserIndex(in: try actions(#"[ { "type": "capturePhoto" } ]"#)), 0)
        XCTAssertEqual(TapMenu.anchoredChooserIndex(in: try actions(#"[ { "type": "updateVariable", "variableName": "a", "value": 1 }, { "type": "capturePhoto", "source": "cameraOrLibrary" }, { "type": "capturePhoto" } ]"#)), 1)
        XCTAssertNil(TapMenu.anchoredChooserIndex(in: try actions(#"[ { "type": "capturePhoto", "source": "camera" }, { "type": "capturePhoto", "source": "library" }, { "type": "capturePhoto", "source": "gallery" } ]"#)))
        // Only the top level counts: inside an `if` there is no anchored chooser.
        XCTAssertNil(TapMenu.anchoredChooserIndex(in: try actions(#"[ { "type": "if", "condition": true, "then": { "type": "capturePhoto" } } ]"#)))
        XCTAssertNil(TapMenu.anchoredChooserIndex(in: []))
    }

    private let chooserScreen = """
    { "type": "view", "id": "root", "content": {
        "variables": { "last": { "type": "string", "initialValue": "none" }, "lang": { "type": "string", "initialValue": "de" } },
        "children": [
          { "type": "button", "id": "add", "content": {
              "properties": { "text": "Add photo" }, "layout": { "width": 160, "height": 44 },
              "actions": { "tap": [
                { "type": "updateVariable", "variableName": "last", "value": "before" },
                { "type": "capturePhoto", "aspectRatio": 1,
                  "labels": { "camera": "{{lang == 'de' ? 'Foto aufnehmen' : 'Take'}}", "library": "" },
                  "onCancel": { "type": "updateVariable", "variableName": "last", "value": "cancel" } }
              ] } } },
          { "type": "button", "id": "own", "content": {
              "properties": { "text": "Own menu" }, "layout": { "width": 160, "height": 44 },
              "actions": { "tap": { "type": "capturePhoto" } },
              "menu": { "items": [ { "title": "Mine", "actions": [] } ] } } }
        ] } }
    """

    func testChooserKindAndEntries() throws {
        let harness = RenderHarness()
        try harness.render(chooserScreen)
        let add = try XCTUnwrap((harness.service.componentRegistry.viewModel(forId: "root.add") as? ComponentViewModelAbstract))
        guard case .photoChooser(let index)? = TapMenu.kind(for: add, cameraAvailable: true) else { return XCTFail("chooser expected") }
        XCTAssertEqual(index, 1)
        // No camera: no menu, the tap runs (the library opens directly).
        XCTAssertNil(TapMenu.kind(for: add, cameraAvailable: false))
        // A component with its own menu keeps it.
        let own = try XCTUnwrap((harness.service.componentRegistry.viewModel(forId: "root.own") as? ComponentViewModelAbstract))
        guard case .menu? = TapMenu.kind(for: own, cameraAvailable: true) else { return XCTFail("own menu expected") }

        let entries = TapMenu.chooserEntries(tapActions: add.tapActionList, index: index, in: add)
        XCTAssertEqual(entries.map(\.title), ["Foto aufnehmen", "Choose from Library"])
        XCTAssertEqual(entries.map(\.icon), ["camera", "photo.on.rectangle"])
        // Each runs the whole tap list, the capture's source set.
        XCTAssertEqual(entries[0].actions.count, 2)
        XCTAssertEqual(entries[0].actions[0].type, .updateVariable)
        XCTAssertEqual(entries[0].actions[1].source, "camera")
        XCTAssertEqual(entries[1].actions[1].source, "library")
        XCTAssertEqual(add.tapActionList[1].source, nil, "the component's own actions are unchanged")
    }

    /// A chooser whose items and cancel only count: no capture opens.
    private func countingChooser() throws -> (RenderHarness, TapMenuSession) {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": {
            "variables": { "runs": { "type": "number", "initialValue": 0 }, "cancels": { "type": "number", "initialValue": 0 } },
            "children": [ { "type": "button", "id": "add", "content": { "properties": { "text": "Add" },
              "actions": { "tap": [
                { "type": "incrementVariable", "variableName": "runs", "by": 1 },
                { "type": "capturePhoto", "onCancel": { "type": "incrementVariable", "variableName": "cancels", "by": 1 } } ] } } } ] } }
        """)
        let session = try XCTUnwrap(TapMenuBinder.session(of: try view("root.add", harness)))
        session.cameraAvailable = { true }
        return (harness, session)
    }

    /// The counts. A choice really starts a capture, which the host test app
    /// cannot finish (no usage string): the camera answers with an error.
    private func counts(_ harness: RenderHarness) throws -> [Double] {
        try ["runs", "cancels"].map { name in
            (try store(harness).getValue(name: name) as? NSNumber)?.doubleValue ?? -1
        }
    }

    func testChooserClosedWithoutChoiceRunsOnCancelOnce() throws {
        let (harness, session) = try countingChooser()
        XCTAssertEqual(session.makeElements().count, 2)
        session.menuWillDisplay()
        session.menuWillEnd(animator: nil)
        harness.drain(TapMenuSession.closeLimit + TapMenuSession.cancelGrace + 0.3)
        XCTAssertEqual(try counts(harness), [0, 1], "onCancel once; the actions before the capture did not run")
    }

    func testChoiceBeforeTheEndNeverCancels() throws {
        let (harness, session) = try countingChooser()
        let camera = try element(0, session.makeElements())
        session.menuWillDisplay()
        camera.performWithSender(nil, target: nil)
        session.menuWillEnd(animator: nil)
        harness.drain(TapMenuSession.closeLimit + TapMenuSession.cancelGrace + 0.3)
        XCTAssertEqual(try counts(harness), [1, 0])
    }

    /// The handler arrives after the end, within the grace.
    func testLateChoiceNeverCancels() throws {
        let (harness, session) = try countingChooser()
        let camera = try element(0, session.makeElements())
        session.menuWillDisplay()
        session.menuWillEnd(animator: nil)
        harness.drain(0.15)
        camera.performWithSender(nil, target: nil)
        harness.drain(TapMenuSession.closeLimit + TapMenuSession.cancelGrace + 0.3)
        XCTAssertEqual(try counts(harness), [1, 0])
    }

    /// Later than the grace: the cancel stands, the two never both run.
    func testTooLateChoiceAfterCancelIsIgnored() throws {
        let (harness, session) = try countingChooser()
        let camera = try element(0, session.makeElements())
        session.menuWillDisplay()
        session.menuWillEnd(animator: nil)
        harness.drain(TapMenuSession.cancelGrace + 0.3)
        camera.performWithSender(nil, target: nil)
        harness.drain(0.2)
        XCTAssertEqual(try counts(harness), [0, 1])
    }

    /// The earlier opening's timers do not touch a menu opened after it.
    func testReopenedMenuIsNotClosedByTheEarlierTimers() throws {
        let (harness, session) = try countingChooser()
        _ = session.makeElements()
        session.menuWillDisplay()
        session.menuWillEnd(animator: nil)
        harness.drain(0.05)
        let camera = try element(0, session.makeElements())
        session.menuWillDisplay()
        XCTAssertEqual(try counts(harness), [0, 1], "the first opening was cancelled")
        harness.drain(TapMenuSession.closeLimit + TapMenuSession.cancelGrace + 0.3)
        XCTAssertEqual(try counts(harness), [0, 1], "the second is still open")
        camera.performWithSender(nil, target: nil)
        XCTAssertEqual(try counts(harness), [0, 1], "waits for its own close")
        session.menuWillEnd(animator: nil)
        harness.drain(0.2)
        XCTAssertEqual(try counts(harness), [1, 1])
    }

    // MARK: - Helpers

    private func findView(in root: UIView, where match: (UIView) -> Bool) -> UIView? {
        if match(root) { return root }
        for sub in root.subviews {
            if let found = findView(in: sub, where: match) { return found }
        }
        return nil
    }
}
