//
//  CTextViewViewModel.swift
//  App8Engine
//

import Combine
import UIKit

/// ViewModel for TextView component with two-way variable binding
class CTextViewViewModel: CBaseViewModel<DSL.Model.Component.TextView.C> {

    let textChanged = PassthroughSubject<String, Never>()

    /// External text updates originating from variable changes.
    let externalTextUpdate = PassthroughSubject<String, Never>()

    private(set) var currentText: String = ""

    /// Guards against view↔variable feedback loops.
    private var isUpdatingFromVariable = false

    override func setup() {
        super.setup()
        setupTwoWayBinding()
        initializeText()
    }

    /// Initializes text from the bound variable, falling back to the `text` property.
    private func initializeText() {
        if let bindVar = currentProperties.bindVariable,
           let value = variableStore.getValue(name: bindVar) as? String {
            currentText = value
        }
        else if let text = currentProperties.text {
            currentText = resolvePropertyToString(text)
        }
    }

    private func setupTwoWayBinding() {
        guard let bindVar = currentProperties.bindVariable else {
            return
        }

        // View -> Variable: 50 ms after the last change, or at once before an
        // action runs or when the field loses focus (BoundTextWriter).
        let writer = BoundTextWriter { [weak self] newText in
            guard let self else { return }
            self.currentText = newText
            do {
                try self.variableStore.setValue(name: bindVar, value: newText)
            } catch {
                self.service.context.logger.error("Failed to update variable '\(bindVar)': \(error)")
            }
        }
        boundWriter = writer
        textChanged
            .filter { [weak self] _ in
                !(self?.isUpdatingFromVariable ?? false)
            }
            .sink { text in writer.changed(text) }
            .store(in: &cancellables)

        // Variable -> View
        variableStore.anyVariableChanged
            .filter { $0 == bindVar }
            .compactMap { [weak self] _ -> String? in
                self?.variableStore.getValue(name: bindVar) as? String
            }
            .filter { [weak self] newText in
                newText != self?.currentText
            }
            .sink { [weak self] text in
                guard let self = self else { return }
                self.boundWriter?.cancel()
                // Only while the field takes the text: the change UIKit reports
                // for it is not typing. Typing right after is (it used to be
                // dropped for 100 ms, and the variable lagged behind the field).
                self.isUpdatingFromVariable = true
                self.currentText = text
                self.externalTextUpdate.send(text)
                self.isUpdatingFromVariable = false
            }
            .store(in: &cancellables)
    }

    /// `text` without `bindVariable` follows its expression (text-view.md):
    /// a text that arrives after the first layout (loaded data) is shown.
    /// Not while the view is edited: the person's text stays.
    func followTextProperty(editing: Bool) {
        guard currentProperties.bindVariable == nil, let raw = currentProperties.text, !editing else { return }
        let text = resolvePropertyToString(raw)
        guard text != currentText else { return }
        isUpdatingFromVariable = true
        currentText = text
        externalTextUpdate.send(text)
        isUpdatingFromVariable = false
    }

    func isCharacterAllowed(_ string: String, in range: NSRange, currentText: String) -> Bool {
        if let maxLength = currentProperties.maxLength {
            let newLength = currentText.count + string.count - range.length
            if newLength > maxLength {
                return false
            }
        }
        return true
    }

    /// Writes the bound variable now if a change is waiting.
    func flushBoundText() {
        boundWriter?.flush()
    }

    private var boundWriter: BoundTextWriter?
    private var cancellables = Set<AnyCancellable>()
}
