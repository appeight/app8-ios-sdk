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
