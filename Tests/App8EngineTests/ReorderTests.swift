//
//  ReorderTests.swift
//  App8EngineTests
//
//  Collection reorder (collections.md, "Reorder", 0.7.27).
//

import XCTest
@testable import App8Engine

@MainActor
final class ReorderTests: XCTestCase {

    private func list(_ h: RenderHarness, reorder: String, data: String = "{{rows}}") throws -> CCollectionViewModel {
        try h.render("""
        { "id": "root", "type": "view", "content": {
            "variables": { "rows": { "type": "array", "initialValue": [ { "id": "a" }, { "id": "b" }, { "id": "c" } ] },
                           "editing": { "type": "boolean", "initialValue": true },
                           "saved": { "type": "string", "initialValue": "" }, "movedId": { "type": "string", "initialValue": "" } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "list", "type": "collection", "content": {
              "properties": { "data": "\(data)", "reorder": \(reorder),
                "layout": { "type": "vertical", "itemHeight": 44 } },
              "layout": { "leading": 0, "trailing": 0, "top": 0, "bottom": 0 },
              "templates": { "row": { "type": "view", "id": "row", "content": { "children": [
                { "type": "label", "id": "name", "content": { "properties": { "text": "{{item.id}}" } } },
                { "type": "icon", "id": "grip", "content": { "properties": { "type": "symbol", "name": "line.3.horizontal" } } } ] } } },
              "templateName": "row"
            } } ] } }
        """)
        return try XCTUnwrap(h.viewModel("root.list", as: CCollectionViewModel.self))
    }

    private func ids(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["id"] as? String }
    }

    func testAVariableListIsReorderedInPlaceAndOnReorderSeesTheScope() throws {
        let h = RenderHarness()
        let vm = try list(h, reorder: #"{ "enabled": "{{editing}}", "handle": "grip", "onReorder": [ { "type": "updateVariable", "variableName": "saved", "value": "{{reorder.from}}-{{reorder.to}}-{{length(reorder.items)}}" }, { "type": "updateVariable", "variableName": "movedId", "value": "{{reorder.id}}" } ] }"#)
        XCTAssertTrue(vm.reorderEnabled)
        XCTAssertEqual(vm.component.properties.reorder?.handle, "grip")
        vm.commitReorder(from: 0, to: 2)
        let root = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        XCTAssertEqual(ids(root.variableStore.getValue(name: "rows")), ["b", "c", "a"])
        XCTAssertEqual(root.variableStore.getValue(name: "saved") as? String, "0-2-3")
        XCTAssertEqual(root.variableStore.getValue(name: "movedId") as? String, "a")
        XCTAssertEqual(vm.currentSections.first?.items.map { ($0.data.value as? [String: Any])?["id"] as? String }, ["b", "c", "a"])
    }

    func testEnabledFollowsItsExpression() throws {
        let h = RenderHarness()
        let vm = try list(h, reorder: #"{ "enabled": "{{editing}}" }"#)
        let root = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        try root.variableStore.setValue(name: "editing", value: false)
        XCTAssertFalse(vm.reorderEnabled)
    }

    func testAComputedListOnlyRunsTheActions() throws {
        let h = RenderHarness()
        let vm = try list(h, reorder: #"{ "onReorder": { "type": "updateVariable", "variableName": "saved", "value": "{{reorder.items[0].id}}{{reorder.items[1].id}}{{reorder.items[2].id}}" } }"#, data: "{{reverse(rows)}}")
        vm.commitReorder(from: 2, to: 0)
        let root = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        XCTAssertEqual(ids(root.variableStore.getValue(name: "rows")), ["a", "b", "c"], "a computed list is not written")
        XCTAssertEqual(root.variableStore.getValue(name: "saved") as? String, "acb")
    }

    func testTheDataSourceMovesItsItems() throws {
        let h = RenderHarness()
        _ = try list(h, reorder: "{}")
        h.drain(0.3)
        let view = try XCTUnwrap(h.find(CCollectionView.self))
        let cv = try XCTUnwrap(h.find(UICollectionView.self, in: view))
        XCTAssertTrue(view.collectionView(cv, canMoveItemAt: IndexPath(item: 0, section: 0)))
        view.collectionView(cv, moveItemAt: IndexPath(item: 0, section: 0), to: IndexPath(item: 1, section: 0))
        h.drain(0.3)
        let root = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        XCTAssertEqual(ids(root.variableStore.getValue(name: "rows")), ["b", "a", "c"])
    }
}
