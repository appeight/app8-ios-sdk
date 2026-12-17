//
//  PermissionsTests.swift
//  App8EngineTests
//
//  `system.permissions`, `requestPermission` and `openSettings` (variables.md
//  "System values", actions.md "Request Permission"). No test shows a system
//  prompt: the asking path is covered by the conformance fixture.
//

import XCTest
@testable import App8Engine

@MainActor
final class PermissionsTests: XCTestCase {

    private var harness: RenderHarness!
    private var root: CViewModel!
    private let realDeclares = Permissions.declares

    override func setUp() async throws {
        harness = RenderHarness()
        harness.service.defineAppVariables(["outcome": VariableDefinition(type: .string, initialValue: "")])
        try harness.render(#"{ "id": "root", "type": "view", "content": { "layout": { "width": 390, "height": 844 } } }"#)
        root = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self))
    }

    override func tearDown() {
        Permissions.declares = realDeclares
        super.tearDown()
    }

    private func run(_ json: String) throws {
        root.executeAction(try JSONDecoder().decode(DSL.Model.Action.self, from: Data(json.utf8)))
    }

    private func app(_ name: String) -> Any? { harness.service.appVariableStore.getValue(name: name) }

    func testSystemPermissionsHoldEveryKindWithAKnownStatus() throws {
        let permissions = try XCTUnwrap((app("system") as? [String: Any])?["permissions"] as? [String: String])
        XCTAssertEqual(Set(permissions.keys), ["notifications", "contacts", "camera", "photos", "microphone"])
        for (kind, status) in permissions { XCTAssertTrue(["notDetermined", "denied", "authorized"].contains(status), "\(kind): \(status)") }
        let label = PropertyResolver()
        let text = try label.resolve("{{system.permissions.camera == 'authorized' || system.permissions.camera == 'denied' || system.permissions.camera == 'notDetermined'}}", context: VariableContext(store: harness.service.appVariableStore))
        XCTAssertEqual("\(text)", "true")
    }

    func testAnAppVariableNamedSystemTakesItsPlace() {
        let other = RenderHarness()
        other.service.defineAppVariables(["system": VariableDefinition(type: .string, initialValue: "mine")])
        XCTAssertEqual(other.service.appVariableStore.getValue(name: "system") as? String, "mine")
        XCTAssertNil(other.service.systemValues)
    }

    func testAPermissionWithoutAUsageTextIsNeverAskedFor() throws {
        Permissions.declares = { _ in false }
        try run(#"{ "type": "requestPermission", "permission": "microphone", "onSuccess": { "type": "updateVariable", "variableName": "outcome", "value": "asked" }, "onError": { "type": "updateVariable", "variableName": "outcome", "value": "{{error.code}}" } }"#)
        XCTAssertEqual(app("outcome") as? String, "unavailable", "answered at once, without a prompt")
        XCTAssertFalse(Permissions.isDeclared(.camera))
        XCTAssertTrue(Permissions.isDeclared(.notifications), "notifications need no text")
    }

    func testAnUnknownPermissionIsUnavailable() throws {
        try run(#"{ "type": "requestPermission", "permission": "location", "onError": { "type": "updateVariable", "variableName": "outcome", "value": "{{error.code}}" } }"#)
        XCTAssertEqual(app("outcome") as? String, "unavailable")
    }

    func testTheNewActionsDecode() throws {
        for type in ["requestPermission", "openSettings", "cancelRequest"] {
            let a = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "\#(type)", "permission": "camera", "id": "x" }"#.utf8))
            XCTAssertEqual(a.type.rawValue, type)
        }
    }
}
