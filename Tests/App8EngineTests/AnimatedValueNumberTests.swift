import XCTest
@testable import App8Engine

/// `"value": -820` (a JSON number) in the wrapped `{ value, animation }` form decodes like
/// `"value": "-820"`; before 0.7.27 it failed to decode and the property, with its `repeat`
/// loop, was dropped (a constant ticker stood still).
final class AnimatedValueNumberTests: XCTestCase {
    private func decode(_ json: String) throws -> DSL.Model.AnimatedValue<String> {
        try JSONDecoder().decode(DSL.Model.AnimatedValue<String>.self, from: Data(json.utf8))
    }

    func testWrappedNumberDecodes() throws {
        let number = try decode(#"{ "value": -820, "animation": { "duration": 20, "curve": "linear", "options": ["repeat"] } }"#)
        XCTAssertEqual(number.value, "-820.0")
        XCTAssertEqual(number.animation?.inlineOrNil?.options.contains(.repeat), true)
        XCTAssertEqual(try decode(#"{ "value": 0.5 }"#).value, "0.5")
        XCTAssertEqual(try decode("12").value, "12.0")
        XCTAssertEqual(try decode(#"{ "value": "{{x}}" }"#).value, "{{x}}")
    }

    func testViewWithNumericRepeatKeepsItsProperty() throws {
        let json = #"{ "transformTranslateX": { "value": -820, "animation": { "duration": 20, "curve": "linear", "options": ["repeat"] } } }"#
        let props = try JSONDecoder().decode(DSL.Model.Component.View.Properties.self, from: Data(json.utf8))
        XCTAssertEqual(props.transformTranslateX?.value, "-820.0")
    }
}
