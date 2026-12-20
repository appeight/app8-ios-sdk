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

    // MARK: - Across sections (collections.md, "Across sections")

    private func board(_ h: RenderHarness, reorder: String) throws -> CCollectionViewModel {
        try h.render("""
        { "id": "root", "type": "view", "content": {
            "variables": { "todo": { "type": "array", "initialValue": [ { "id": "a" }, { "id": "b", "locked": true } ] },
                           "done": { "type": "array", "initialValue": [ { "id": "c" } ] },
                           "saved": { "type": "string", "initialValue": "" } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "list", "type": "collection", "content": {
              "properties": { "reorder": \(reorder),
                "sectionDefinitions": [
                  { "key": "todo", "data": "{{todo}}", "templateName": "row" },
                  { "key": "done", "data": "{{done}}", "templateName": "row", "accepts": "{{item.locked != true}}" } ],
                "layout": { "type": "vertical", "itemHeight": 44 } },
              "layout": { "leading": 0, "trailing": 0, "top": 0, "bottom": 0 },
              "templates": { "row": { "type": "label", "id": "name", "content": { "properties": { "text": "{{item.id}}" } } } }
            } } ] } }
        """)
        return try XCTUnwrap(h.viewModel("root.list", as: CCollectionViewModel.self))
    }

    func testAcrossSectionsMovesTheItemAndWritesBothVariables() throws {
        let h = RenderHarness()
        let vm = try board(h, reorder: #"{ "acrossSections": true, "onReorder": [ { "type": "updateVariable", "variableName": "saved", "value": "{{reorder.fromSection}}:{{reorder.from}}>{{reorder.toSection}}:{{reorder.to}} {{reorder.id}}" } ] }"#)
        XCTAssertTrue(vm.reorderEnabled, "several sections reorder with acrossSections")
        let a = try XCTUnwrap(vm.currentSections[0].items.first?.data.value)
        let b = try XCTUnwrap(vm.currentSections[0].items.last?.data.value)
        XCTAssertTrue(vm.reorderAccepts(a, intoSection: 1))
        XCTAssertFalse(vm.reorderAccepts(b, intoSection: 1), "accepts refuses a locked item")
        vm.commitReorder(from: IndexPath(item: 0, section: 0), to: IndexPath(item: 1, section: 1))
        let root = try XCTUnwrap(h.viewModel("root", as: CViewModel.self))
        XCTAssertEqual(ids(root.variableStore.getValue(name: "todo")), ["b"])
        XCTAssertEqual(ids(root.variableStore.getValue(name: "done")), ["c", "a"])
        XCTAssertEqual(root.variableStore.getValue(name: "saved") as? String, "todo:0>done:1 a")
        XCTAssertEqual(vm.currentSections.map { $0.items.compactMap { ($0.data.value as? [String: Any])?["id"] as? String } }, [["b"], ["c", "a"]])
    }

    func testSeveralSectionsWithoutAcrossSectionsDoNotReorder() throws {
        let h = RenderHarness()
        let vm = try board(h, reorder: "{ }")
        XCTAssertFalse(vm.reorderEnabled)
    }

    /// The cells show the items at their places after a move across sections
    /// (the drop goes through the data source as UIKit's does).
    func testAcrossSectionsTheCellsShowTheNewPlaces() throws {
        let h = RenderHarness()
        _ = try board(h, reorder: #"{ "acrossSections": true }"#)
        for _ in 0..<3 { h.drain(0.1); h.window?.layoutIfNeeded() }
        let list = try XCTUnwrap(h.find(App8CollectionView.self))
        list.dataSource?.collectionView?(list, moveItemAt: IndexPath(item: 0, section: 0), to: IndexPath(item: 1, section: 1))
        for _ in 0..<4 { h.drain(0.1); list.layoutIfNeeded() }
        func shown(_ section: Int) -> [String] {
            (0..<list.numberOfItems(inSection: section)).map { item in
                list.cellForItem(at: IndexPath(item: item, section: section)).flatMap { h.find(UILabel.self, in: $0)?.text } ?? "?"
            }
        }
        XCTAssertEqual(shown(0), ["b"])
        XCTAssertEqual(shown(1), ["c", "a"])
    }
}
