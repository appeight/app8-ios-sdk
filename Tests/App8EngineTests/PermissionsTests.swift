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

/// A host that handles contacts and photos.
private final class HostPermissions: App8DataSource, App8PermissionSource, @unchecked Sendable {
    var statuses: [String: App8PermissionStatus] = ["contacts": .notDetermined, "photos": .denied]
    var asked: [String] = []
    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }
    func status(of permission: String) async -> App8PermissionStatus { statuses[permission] ?? .unavailable }
    func request(_ permission: String) async -> App8PermissionStatus {
        await MainActor.run { asked.append(permission) }
        if statuses[permission] == .notDetermined { statuses[permission] = .authorized }
        return statuses[permission] ?? .unavailable
    }
}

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

    private func waitFor(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), what)
    }

    private func permissions(_ harness: RenderHarness) -> [String: String] {
        (harness.service.appVariableStore.getValue(name: "system") as? [String: Any])?["permissions"] as? [String: String] ?? [:]
    }

    func testSystemPermissionsHoldEveryNameAndWithoutAHostTheRestAreUnavailable() throws {
        waitFor("read") { permissions(harness)["contacts"] != nil }
        let all = permissions(harness)
        XCTAssertEqual(Set(all.keys), ["notifications", "contacts", "camera", "photos", "microphone"])
        for name in ["contacts", "photos", "microphone"] { XCTAssertEqual(all[name], "unavailable", name) }
        let system = try XCTUnwrap(app("system") as? [String: Any])
        XCTAssertNotNil(system["region"], "one system value: region and keyboard beside permissions")
        XCTAssertNotNil(system["keyboard"])
        for (name, status) in all { XCTAssertTrue(["notDetermined", "denied", "authorized", "unavailable"].contains(status), "\(name): \(status)") }
    }

    func testAnAppVariableNamedSystemTakesItsPlace() {
        let other = RenderHarness()
        other.service.defineAppVariables(["system": VariableDefinition(type: .string, initialValue: "mine")])
        XCTAssertEqual(other.service.appVariableStore.getValue(name: "system") as? String, "mine")
        XCTAssertNil(other.service.systemValues)
    }

    func testWithoutAHostSourceAPermissionIsUnavailableAndTheMessageNamesTheProtocol() throws {
        try run(#"{ "type": "requestPermission", "permission": "microphone", "onSuccess": { "type": "updateVariable", "variableName": "outcome", "value": "asked" }, "onError": { "type": "updateVariable", "variableName": "outcome", "value": "{{error.code}} {{error.message}}" } }"#)
        let outcome = app("outcome") as? String ?? ""
        XCTAssertTrue(outcome.hasPrefix("unavailable "), outcome)
        XCTAssertTrue(outcome.contains("App8PermissionSource"), outcome)
    }

    func testACameraWithoutAUsageTextIsNeverAskedFor() throws {
        Permissions.declares = { _ in false }
        try run(#"{ "type": "requestPermission", "permission": "camera", "onError": { "type": "updateVariable", "variableName": "outcome", "value": "{{error.code}}" } }"#)
        XCTAssertEqual(app("outcome") as? String, "unavailable", "answered at once, without a prompt")
        XCTAssertEqual(Permissions.cameraStatus(), .unavailable)
    }

    func testTheHostSourceAnswersStatusAndRequests() throws {
        let host = HostPermissions()
        let other = RenderHarness(dataSource: host)
        other.service.defineAppVariables(["outcome": VariableDefinition(type: .string, initialValue: "")])
        try other.render(#"{ "id": "r", "type": "view", "content": { "layout": { "width": 390, "height": 844 } } }"#)
        let vm = try XCTUnwrap(other.viewModel("r", as: CViewModel.self))
        waitFor("host statuses") { permissions(other)["contacts"] == "notDetermined" && permissions(other)["photos"] == "denied" }
        XCTAssertEqual(permissions(other)["microphone"], "unavailable", "a name the host does not handle")
        let ask = { (name: String) in
            vm.executeAction(try! JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "requestPermission", "permission": "\#(name)", "onSuccess": { "type": "updateVariable", "variableName": "outcome", "value": "ok" }, "onError": { "type": "updateVariable", "variableName": "outcome", "value": "{{error.code}}" } }"#.utf8)))
        }
        ask("contacts")
        waitFor("granted") { other.service.appVariableStore.getValue(name: "outcome") as? String == "ok" }
        XCTAssertEqual(host.asked, ["contacts"])
        waitFor("read again") { permissions(other)["contacts"] == "authorized" }
        ask("photos")
        waitFor("denied") { other.service.appVariableStore.getValue(name: "outcome") as? String == "denied" }
        ask("location")
        waitFor("unavailable") { other.service.appVariableStore.getValue(name: "outcome") as? String == "unavailable" }
    }

    /// The engine links no contacts, photo library or microphone permission API (App Store
    /// processing would ask every host for their usage texts): those go through App8PermissionSource.
    func testTheSourcesUseNoContactsPhotoLibraryOrMicrophonePermissionAPI() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let banned = ["import Contacts", "import Photos\n", "CNContactStore", "PHPhotoLibrary", "PHAsset", "AVAudioApplication", "recordPermission", "requestRecordPermission"]
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 100)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in banned { XCTAssertFalse(text.contains(name), "\(file.lastPathComponent) uses \(name)") }
        }
    }

    func testTheNewActionsDecode() throws {
        for type in ["requestPermission", "openSettings", "cancelRequest"] {
            let a = try JSONDecoder().decode(DSL.Model.Action.self, from: Data(#"{ "type": "\#(type)", "permission": "camera", "id": "x" }"#.utf8))
            XCTAssertEqual(a.type.rawValue, type)
        }
    }
}
