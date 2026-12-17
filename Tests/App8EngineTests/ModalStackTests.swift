//
//  ModalStackTests.swift
//  App8EngineTests
//
//  A modal over a modal (navigation.md, Modal over a modal): a sheet, popup or
//  full-screen modal opens from a modal; dismiss closes the top one; a route
//  closes all.
//

import XCTest
@testable import App8Engine

@MainActor
private final class ModalStackLoader: ScreenLoaderProtocol {
    var loads: [String] = []
    func loadScreen(id: String) async throws -> DSL.Model.Component.`Any` {
        loads.append(id)
        let json = ##"{ "id": "\##(id)", "type": "screen", "content": { "properties": { "backgroundColor": "#FFFFFF" } } }"##
        return try JSONDecoder().decode(DSL.Model.Component.Any.self, from: Data(json.utf8))
    }
}

private final class ModalStackDataSource: App8DataSource, @unchecked Sendable {
    func getApp() async throws -> Data { Data() }
    func getStyles() async throws -> [Data] { [] }
    func getComponents() async throws -> [Data] { [] }
    func getComponent(componentId: String) async throws -> Data { Data() }
    func getAsset(assetId: String?, assetName: String?) async throws -> Data? { nil }
    func getScreen(screenId: String) async throws -> Data { Data() }
}

@MainActor
final class ModalStackTests: XCTestCase {

    private func waitFor(_ condition: () -> Bool, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func present(_ id: String, _ style: ModalPresentationStyle) {
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .presentModal(
            screenId: id, params: [:], style: style, detents: nil, grabber: nil)))
    }

    func testASheetOpensOverAModalAndDismissClosesTheTopOne() async throws {
        let context = App8Context()
        let service = App8Service(publicDataSource: ModalStackDataSource(), context: context)
        let app = try JSONDecoder().decode(DSL.Model.App.self, from: Data("""
        { "id": "modal-stack", "navigation": { "startFlow": "main", "flows": [ { "id": "main", "startScreen": "home" } ] } }
        """.utf8))
        let loader = ModalStackLoader()
        let coordinator = FlowCoordinator(app: app, screenLoader: loader, appService: service, context: context)
        defer { coordinator.stop() }
        let rootVC = try await coordinator.start()
        let flowVC = try XCTUnwrap(coordinator.currentFlowViewController)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        present("editor", .fullScreen)
        await waitFor { flowVC.modals.count == 1 }
        let first = try XCTUnwrap(flowVC.presentedModal)
        present("picker", .sheet)
        await waitFor { flowVC.modals.count == 2 }
        XCTAssertEqual(flowVC.modals.count, 2, "the second modal opens over the first")
        let second = try XCTUnwrap(flowVC.presentedModal)
        // Logic tests have no host app: UIKit may not carry out the presentation.
        if second.presentingViewController != nil {
            XCTAssertTrue(second.presentingViewController === first, "presented from the modal on top")
        }
        XCTAssertTrue(flowVC.topScreenViewController === second.topScreenViewController)

        await flowVC.dismissModalAndWait(animated: false)
        XCTAssertEqual(flowVC.modals.count, 1, "dismiss closes the top one")
        XCTAssertTrue(flowVC.presentedModal === first)

        present("picker", .sheet)
        await waitFor { flowVC.modals.count == 2 }
        await flowVC.dismissAllModalsAndWait(animated: false)
        XCTAssertTrue(flowVC.modals.isEmpty, "a route closes them all")
    }

    func testOnlyTheTopModalTakesAPush() async throws {
        let context = App8Context()
        let service = App8Service(publicDataSource: ModalStackDataSource(), context: context)
        let app = try JSONDecoder().decode(DSL.Model.App.self, from: Data("""
        { "id": "modal-stack-2", "navigation": { "startFlow": "main", "flows": [ { "id": "main", "startScreen": "home" } ] } }
        """.utf8))
        let loader = ModalStackLoader()
        let coordinator = FlowCoordinator(app: app, screenLoader: loader, appService: service, context: context)
        defer { coordinator.stop() }
        let rootVC = try await coordinator.start()
        let flowVC = try XCTUnwrap(coordinator.currentFlowViewController)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        present("editor", .fullScreen)
        await waitFor { flowVC.modals.count == 1 }
        present("picker", .fullScreen)
        await waitFor { flowVC.modals.count == 2 }
        let (first, second) = (flowVC.modals[0], flowVC.modals[1])
        guard first.presentedViewController === second else {
            throw XCTSkip("UIKit did not present in this test host; the fixture covers it on a simulator")
        }
        NotificationCenter.default.post(name: .app8NavigationRequest, object: NavigationRequest(type: .push(screenId: "detail", params: [:])))
        await waitFor { loader.loads.contains("detail") }
        await waitFor { second.stackDepth == 2 }
        XCTAssertEqual(second.stackDepth, 2)
        XCTAssertEqual(first.stackDepth, 1, "the covered modal does not push")
    }

    /// navigation.md, "Result from a modal": `dismiss` with `result` and `count`;
    /// the opener of the lowest closed modal hears it, once; a route tells no one.
    func testDismissHandsItsResultToTheOpener() async throws {
        let context = App8Context()
        let service = App8Service(publicDataSource: ModalStackDataSource(), context: context)
        let app = try JSONDecoder().decode(DSL.Model.App.self, from: Data("""
        { "id": "modal-result", "navigation": { "startFlow": "main", "flows": [ { "id": "main", "startScreen": "home" } ] } }
        """.utf8))
        let coordinator = FlowCoordinator(app: app, screenLoader: ModalStackLoader(), appService: service, context: context)
        defer { coordinator.stop() }
        let rootVC = try await coordinator.start()
        let flowVC = try XCTUnwrap(coordinator.currentFlowViewController)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        var heard: [String] = []
        func present(_ id: String, _ style: ModalPresentationStyle) {
            var request = NavigationRequest(type: .presentModal(screenId: id, params: [:], style: style, detents: nil, grabber: nil))
            request.onResult = { value in heard.append("\(id):\(value.map { "\($0)" } ?? "nil")") }
            NotificationCenter.default.post(name: .app8NavigationRequest, object: request)
        }
        func dismiss(result: Any?, count: Int = 1) {
            var request = NavigationRequest(type: .dismiss)
            request.result = result
            request.dismissCount = count
            NotificationCenter.default.post(name: .app8NavigationRequest, object: request)
        }

        present("editor", .fullScreen)
        await waitFor { flowVC.modals.count == 1 }
        dismiss(result: "saved")
        await waitFor { flowVC.modals.isEmpty }
        await waitFor { !heard.isEmpty }
        XCTAssertEqual(heard, ["editor:saved"])

        // Two levels at once: the lower opener hears the result, the upper one nothing.
        heard = []
        present("editor", .fullScreen)
        await waitFor { flowVC.modals.count == 1 }
        present("picker", .sheet)
        await waitFor { flowVC.modals.count == 2 }
        dismiss(result: 3, count: 2)
        await waitFor { flowVC.modals.isEmpty }
        await waitFor { !heard.isEmpty }
        XCTAssertEqual(heard, ["editor:3"])

        // A route closes them: nobody hears.
        heard = []
        present("editor", .fullScreen)
        await waitFor { flowVC.modals.count == 1 }
        await flowVC.dismissAllModalsAndWait(animated: false)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(heard, [])
    }
}
