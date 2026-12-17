//
//  TextChangeOrderTests.swift
//  App8EngineTests
//
//  0.7.27: a text field's bound variable holds the field's text before the
//  field's own onTextChange runs, also with a mask (text-field.md).
//

import XCTest
@testable import App8Engine

@MainActor
final class TextChangeOrderTests: XCTestCase {

    private func page(_ h: RenderHarness, onTextChange: String) throws -> (UITextField, CViewModel) {
        try h.render("""
        { "type": "view", "id": "page", "content": {
          "variables": {
            "birthday": { "type": "string", "initialValue": "" },
            "seen": { "type": "string", "initialValue": "" },
            "digits": { "type": "number", "initialValue": 0 }
          },
          "layout": { "width": 390, "height": 844 },
          "children": [
            { "type": "textField", "id": "date", "content": {
              "properties": { "bindVariable": "birthday", "inputMask": "## / ## / ####", "inputMaskPlaceholder": "MM / DD / YYYY", "keyboardType": "numberPad" },
              "layout": { "top": 100, "leading": 16, "width": 300, "height": 44 },
              "actions": { "onTextChange": \(onTextChange) } } }
          ] } }
        """)
        let field = try XCTUnwrap(h.find(UITextField.self))
        let vm = try XCTUnwrap(h.viewModel("page", as: CViewModel.self))
        return (field, vm)
    }

    /// Types one digit at a time the way UIKit does: the delegate is asked,
    /// the text changes, editingChanged fires; no run loop turn in between.
    private func typeDigits(_ h: RenderHarness, _ field: UITextField, _ digits: String) {
        for d in digits {
            let current = field.text ?? ""
            let range = NSRange(location: (current as NSString).length, length: 0)
            if field.delegate?.textField?(field, shouldChangeCharactersIn: range, replacementString: String(d)) ?? true {
                field.text = current + String(d)
                h.fire(field, .editingChanged)
            }
        }
    }

    func testOnTextChangeReadsTheBoundVariableAsTheFieldShowsIt() throws {
        let h = RenderHarness()
        let (field, vm) = try page(h, onTextChange: #"[ { "type": "updateVariable", "variableName": "seen", "value": "{{birthday}}" } ]"#)
        typeDigits(h, field, "03141998")
        XCTAssertEqual(field.text, "03 / 14 / 1998")
        XCTAssertEqual(vm.variableStore.getValue(name: "birthday") as? String, "03 / 14 / 1998")
        XCTAssertEqual(vm.variableStore.getValue(name: "seen") as? String, "03 / 14 / 1998")
        h.drain(0.3)
        XCTAssertEqual(vm.variableStore.getValue(name: "birthday") as? String, field.text)
    }

    func testOnTextChangeThatWritesTheBoundVariableDoesNotDropLaterDigits() throws {
        let h = RenderHarness()
        let (field, vm) = try page(h, onTextChange: #"[ { "type": "updateVariable", "variableName": "birthday", "value": "{{$value}}" }, { "type": "updateVariable", "variableName": "digits", "value": "{{length($value)}}" } ]"#)
        typeDigits(h, field, "0314")
        h.drain(0.02)
        typeDigits(h, field, "1998")
        h.drain(0.3)
        XCTAssertEqual(field.text, "03 / 14 / 1998")
        XCTAssertEqual(vm.variableStore.getValue(name: "birthday") as? String, "03 / 14 / 1998")
    }

    func testAnOnTextChangeThatReformatsTheValueKeepsTheFieldAndVariableTogether() throws {
        let h = RenderHarness()
        let (field, vm) = try page(h, onTextChange: #"[ { "type": "updateVariable", "variableName": "birthday", "value": "{{trim($value)}}" } ]"#)
        typeDigits(h, field, "031")
        h.drain(0.02)
        typeDigits(h, field, "41998")
        h.drain(0.3)
        XCTAssertEqual(vm.variableStore.getValue(name: "birthday") as? String, field.text)
    }

    /// A write from outside (here a reset) is followed at once by typing: the
    /// typed text reaches the variable; it used to be dropped for 100 ms.
    func testTypingRightAfterAnOutsideWriteReachesTheVariable() throws {
        let h = RenderHarness()
        let (field, vm) = try page(h, onTextChange: "[]")
        typeDigits(h, field, "0314")
        h.drain(0.1)
        try vm.variableStore.setValue(name: "birthday", value: "")
        h.drain(0.01)
        field.text = ""
        typeDigits(h, field, "12")
        h.drain(0.3)
        XCTAssertEqual(field.text, "12")
        XCTAssertEqual(vm.variableStore.getValue(name: "birthday") as? String, "12")
    }

    /// A paste changes the text, the bound variable, and runs onTextChange once.
    /// UIKit's paste asks the delegate once for the whole pasted string, then
    /// fires editingChanged (`paste(_:)` itself needs the system pasteboard
    /// prompt, which a unit test does not get; the Paste fixture covers it).
    func testAPasteChangesTheTextTheVariableAndRunsOnTextChangeOnce() throws {
        let h = RenderHarness()
        let (field, vm) = try page(h, onTextChange: #"[ { "type": "incrementVariable", "variableName": "digits", "by": 1 } ]"#)
        let pasted = "03141998"
        if field.delegate?.textField?(field, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: pasted) ?? true {
            field.text = pasted
        }
        h.fire(field, .editingChanged)
        h.drain(0.2)
        XCTAssertEqual(field.text, "03 / 14 / 1998")
        XCTAssertEqual(vm.variableStore.getValue(name: "birthday") as? String, "03 / 14 / 1998")
        XCTAssertEqual((vm.variableStore.getValue(name: "digits") as? NSNumber)?.intValue, 1)
    }

    /// `inputMaskPlaceholder`: the untyped rest of the mask is drawn after the
    /// typed text; it is never in the field's text or the variable.
    func testTheMaskPlaceholderShowsTheRestAndStaysOutOfTheValue() throws {
        let h = RenderHarness()
        let (field, vm) = try page(h, onTextChange: "[]")
        func hint() -> UILabel? { field.subviews.compactMap { $0 as? UILabel }.first { $0.attributedText?.string.contains("YYYY") == true } }
        XCTAssertTrue(hint()?.isHidden ?? true, "nothing typed: the field's own placeholder")
        typeDigits(h, field, "031")
        h.drain(0.3)
        h.superview.layoutIfNeeded()
        XCTAssertEqual(field.text, "03 / 1")
        XCTAssertEqual(vm.variableStore.getValue(name: "birthday") as? String, "03 / 1")
        let label = try XCTUnwrap(hint())
        XCTAssertFalse(label.isHidden)
        XCTAssertEqual(label.attributedText?.string, "03 / 1D / YYYY")
        XCTAssertEqual(label.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, .clear)
        XCTAssertGreaterThan(label.frame.width, 0)
        typeDigits(h, field, "41998")
        XCTAssertEqual(field.text, "03 / 14 / 1998")
        XCTAssertTrue(label.isHidden, "the mask is full")
    }
}
