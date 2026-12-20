//
//  CameraTests.swift
//  App8EngineTests
//
//  The `camera` component (docs/components/camera.md, 0.7.27). A simulator has no
//  camera: `state` is `unavailable`, the box keeps its background, its children are
//  drawn over it, and `takePhoto` / `startRecording` answer `onError` with
//  `unavailable`, as they do for a component that is not a camera.
//

import XCTest
@testable import App8Engine

@MainActor
final class CameraTests: XCTestCase {

    private func render(_ h: RenderHarness, declares: Bool = true) throws -> CViewModel {
        let before = Permissions.declares
        Permissions.declares = { _ in declares }
        addTeardownBlock { @MainActor in Permissions.declares = before }
        try h.render(#"""
        { "id": "root", "type": "view", "content": {
            "variables": { "camState": { "type": "string", "initialValue": "" }, "camZoom": { "type": "number", "initialValue": 0 },
                           "outcome": { "type": "string", "initialValue": "" }, "shot": { "type": "string", "initialValue": "" } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "scanner", "type": "camera", "content": {
              "properties": { "position": "{{'front'}}", "mode": "video", "zoom": "{{2}}", "outputVariables": { "state": "camState", "zoom": "camZoom" } },
              "style": { "material": [ { "id": "camBg", "type": "fill", "content": { "solid": "#202020" } } ] },
              "layout": { "top": 0, "leading": 0, "width": 390, "height": 600 },
              "children": [ { "type": "label", "id": "hint", "content": { "properties": { "text": "Hold still" }, "layout": { "centerX": 0, "bottom": -20 } } } ] } } ] } }
        """#)
        h.drain()
        return try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
    }

    private func value(_ vm: CViewModel, _ name: String) -> Any? { try? vm.variableStore.getValue(name: name) }

    func testWithoutACameraTheStateIsUnavailableAndTheChildrenAreDrawn() throws {
        let h = RenderHarness()
        let root = try render(h)
        let camera = try XCTUnwrap(h.find(CCameraView.self))
        XCTAssertEqual(camera.state, .unavailable)
        XCTAssertEqual(value(root, "camState") as? String, "unavailable")
        XCTAssertEqual(value(root, "camZoom") as? Double, 2, "the zoom property, as asked, with no camera to clamp it")
        XCTAssertNotNil(h.find(CLabelView.self, in: camera.contentView), "children lie over the picture")
        XCTAssertEqual(camera.viewModel?.position, .front)
        XCTAssertEqual(camera.viewModel?.mode, .video)
    }

    func testWithoutAUsageTextTheCameraIsUnavailable() throws {
        let h = RenderHarness()
        let root = try render(h, declares: false)
        XCTAssertEqual(value(root, "camState") as? String, "unavailable")
    }

    func testActionsWithoutARunningCameraAnswerUnavailable() throws {
        let h = RenderHarness()
        let root = try render(h)
        let onError = #"{ "type": "updateVariable", "variableName": "outcome", "value": "{{error.code}}" }"#
        for json in [
            #"{ "type": "takePhoto", "component": "scanner", "resultVariable": "shot", "onError": \#(onError) }"#,
            #"{ "type": "startRecording", "component": "{{'scan' + 'ner'}}", "onError": \#(onError) }"#,
            #"{ "type": "takePhoto", "component": "nothing", "onError": \#(onError) }"#,
        ] {
            try root.variableStore.setValue(name: "outcome", value: "")
            let action = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8))
            root.executeAction(action)
            h.drain(0.05)
            XCTAssertEqual(value(root, "outcome") as? String, "unavailable", json)
        }
        XCTAssertEqual(value(root, "shot") as? String, "", "no reference written")
        // stopRecording with nothing recording does nothing.
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "stopRecording", "component": "scanner" }"#.utf8)))
    }
}

@MainActor
final class CodeTrackerTests: XCTestCase {

    func testACodeRunsOnceWhileInSightAgainAfterOneSecondOutOfSightLargestFirst() {
        var t = CodeTracker()
        let a = CodeTracker.Seen(type: "qr", value: "A", area: 100)
        let b = CodeTracker.Seen(type: "ean13", value: "4006381333931", area: 400)
        XCTAssertEqual(t.see([a, b], now: 0).map(\.value), ["4006381333931", "A"], "both, the larger first")
        XCTAssertEqual(t.see([a, b], now: 0.1), [], "still in sight")
        XCTAssertEqual(t.see([a], now: 0.6), [], "a stays; b gone for 0.5 s")
        XCTAssertEqual(t.see([a, b], now: 1.0), [], "b back after 0.9 s: not again")
        XCTAssertEqual(t.see([a], now: 1.6), [], "a seen on every look stays quiet")
        XCTAssertEqual(t.see([a, b], now: 2.1).map(\.value), ["4006381333931"], "b out of sight 1.1 s: again")
        XCTAssertEqual(t.see([CodeTracker.Seen(type: "aztec", value: "A", area: 1)], now: 2.2).map(\.type), ["aztec"], "the same value as another kind is another code")
        XCTAssertEqual(t.see([a, a], now: 4).map(\.value), ["A"], "the same code twice in one picture runs once")
    }

    func testOnlyNamesInTheClosedListAreReadAndCodeDetectedSeesCode() throws {
        let h = RenderHarness()
        try h.render(#"""
        { "id": "root", "type": "view", "content": {
            "variables": { "got": { "type": "string", "initialValue": "" } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "reader", "type": "camera", "content": {
              "properties": { "codes": ["qr", "QR", "ean13", "qr", 5] },
              "actions": { "codeDetected": { "type": "updateVariable", "variableName": "got", "value": "{{code.type}}:{{code.value}}" } },
              "layout": { "top": 0, "leading": 0, "width": 390, "height": 400 } } } ] } }
        """#)
        h.drain()
        let camera = try XCTUnwrap(h.find(CCameraView.self)?.viewModel)
        XCTAssertEqual(camera.codes, ["qr", "ean13"])
        camera.codeDetected(type: "qr", value: "hello")
        h.drain(0.05)
        let root = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        XCTAssertEqual(try root.variableStore.getValue(name: "got") as? String, "qr:hello")
    }
}
