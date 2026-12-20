//
//  RegionTests.swift
//  App8EngineTests
//
//  system.region, regionName and regionFlag (variables.md, Regions, 0.7.27).
//

import XCTest
@testable import App8Engine

@MainActor
final class RegionTests: XCTestCase {

    private func eval(_ expression: String, locale: Locale = Locale(identifier: "en_US"), store: VariableStore = VariableStore()) throws -> Any? {
        let evaluator = ExpressionEvaluator()
        evaluator.locale = locale
        return try evaluator.evaluate(ExpressionParser().parse(expression), context: VariableContext(store: store))
    }

    func testSystemRegionIsTheDevicesRegion() throws {
        XCTAssertEqual(try eval("system.region") as? String, Locale.current.region?.identifier ?? "")
        XCTAssertEqual(ExpressionEvaluator.systemValues(locale: Locale(identifier: "de_AT"))["region"] as? String, "AT")
        XCTAssertEqual(ExpressionEvaluator.systemValues(locale: Locale(identifier: "de"))["region"] as? String, "")
    }

    func testAVariableNamedSystemWins() throws {
        let store = VariableStore()
        try store.defineVariable(name: "system", definition: VariableDefinition(type: .object, initialValue: ["region": "own"]))
        XCTAssertEqual(try eval("system.region", store: store) as? String, "own")
    }

    func testRegionNameInTheUsersLanguage() throws {
        XCTAssertEqual(try eval("regionName('GB')") as? String, "United Kingdom")
        XCTAssertEqual(try eval("regionName('gb')", locale: Locale(identifier: "de_DE")) as? String, "Vereinigtes Königreich")
        XCTAssertEqual(try eval("regionName('G1')") as? String, "", "not a region code")
    }

    func testRegionFlag() throws {
        XCTAssertEqual(try eval("regionFlag('GB')") as? String, "\u{1F1EC}\u{1F1E7}")
        XCTAssertEqual(try eval("regionFlag('jp')") as? String, "\u{1F1EF}\u{1F1F5}")
        XCTAssertEqual(try eval("regionFlag('')") as? String, "")
    }

    func testALabelReadsThem() throws {
        let h = RenderHarness()
        try h.render("""
        { "type": "label", "id": "where", "content": { "properties": { "text": "{{regionFlag('FR')}} {{regionName('FR')}}" }, "layout": { "width": 300, "height": 40 } } }
        """)
        let label = try XCTUnwrap(h.find(UILabel.self))
        XCTAssertTrue(label.text?.hasPrefix("\u{1F1EB}\u{1F1F7} ") == true, label.text ?? "")
        XCTAssertFalse(label.text?.hasSuffix(" ") ?? true)
    }
}
