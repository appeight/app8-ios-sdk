//
//  CTextFieldView.swift
//  App8Engine
//

import UIKit
import Combine

/// View for TextField component
class CTextFieldView: App8BaseView<DSL.Model.Component.TextField.C>, CViewProtocol, UITextFieldDelegate, Focusable {

    // MARK: - Properties

    weak var materialView: MaterialView?
    let contentView = UIView()
    private let textField = UITextField()
    /// `inputMaskPlaceholder`: the rest of the mask after the typed text, drawn
    /// over the field; not part of the text, so the caret and delete skip it.
    private let maskHint = UILabel()

    override var intrinsicContentSource: UIView? { textField }

    private var viewModel: CTextFieldViewModel?
    /// The screen's focus manager, kept weakly: no `service` read in late UIKit callbacks.
    private weak var focusManager: FocusManager?
    private var cancellables = Set<AnyCancellable>()
    private var placeholderStyle: DSL.Model.Style.TextModel?

    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?
    private var topConstraint: NSLayoutConstraint?
    private var bottomConstraint: NSLayoutConstraint?

    // MARK: - Focusable

    var focusableId: String? { viewModel?.componentPath }

    func requestFocus() {
        textField.becomeFirstResponder()
    }

    func resignFocus() {
        resigningOnPurpose = true
        textField.resignFirstResponder()
        resigningOnPurpose = false
    }

    /// A blur the app asked for: a menu that is open does not hold the focus then.
    private var resigningOnPurpose = false

    /// An opening or open menu leaves the focus here (MenuPresence).
    func textFieldShouldEndEditing(_ textField: UITextField) -> Bool {
        resigningOnPurpose || !MenuPresence.isOpen
    }

    // MARK: - Setup

    override func setup() {
        super.setup()

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()

        contentView.addSubview(textField)
        textField.translatesAutoresizingMaskIntoConstraints = false

        // Default padding; overridden by style.padding in applyStyle.
        leadingConstraint = textField.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12)
        trailingConstraint = textField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12)
        topConstraint = textField.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 0)
        bottomConstraint = textField.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: 0)

        NSLayoutConstraint.activate([
            leadingConstraint!, trailingConstraint!, topConstraint!, bottomConstraint!
        ])

        textField.delegate = self
        textField.addTarget(self, action: #selector(textDidChange), for: .editingChanged)

        textField.textColor = .black

        maskHint.isUserInteractionEnabled = false
        maskHint.lineBreakMode = .byClipping
        maskHint.isHidden = true
        textField.addSubview(maskHint)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutMaskHint()
    }

    /// The hint shows the mask's untyped rest: the typed part is drawn clear,
    /// so the rest starts where the typed text ends, in the field's own font.
    private func updateMaskHint() {
        let text = textField.text ?? ""
        guard let mask = viewModel?.currentProperties.inputMaskPlaceholder, !text.isEmpty, text.count < mask.count,
              !textField.isSecureTextEntry, textField.textAlignment == .natural || textField.textAlignment == .left else {
            if !maskHint.isHidden { maskHint.isHidden = true }
            return
        }
        var attributes = textField.defaultTextAttributes
        attributes[.foregroundColor] = UIColor.clear
        let hint = NSMutableAttributedString(string: text, attributes: attributes)
        attributes[.foregroundColor] = placeholderStyle?.color?.ui ?? UIColor.placeholderText
        hint.append(NSAttributedString(string: String(mask.dropFirst(text.count)), attributes: attributes))
        maskHint.attributedText = hint
        maskHint.textAlignment = .natural
        maskHint.isHidden = false
        layoutMaskHint()
    }

    private func layoutMaskHint() {
        guard !maskHint.isHidden else { return }
        maskHint.frame = textField.isEditing ? textField.editingRect(forBounds: textField.bounds) : textField.textRect(forBounds: textField.bounds)
    }

    // MARK: - Configuration

    func configure(viewModel: CTextFieldViewModel, superview: UIView? = nil, animated: Bool = true) {
        self.viewModel = viewModel

        guard let superview = superview ?? self.superview else {
            return
        }

        bindLayout(
            viewModel.layout,
            in: superview,
            viewRegistry: viewModel.service.componentRegistry.viewRegistry,
            parentComponentPath: viewModel.parentPath,
            keyboardService: viewModel.service.context.keyboardService,
            animated: animated
        )
        bindStyle(viewModel.style, animation: viewModel.animation)
        bindProperties(viewModel.propertiesWithVariables)
        bindExternalTextUpdates()

        textField.text = viewModel.currentText
        updateMaskHint()

        focusManager = viewModel.service.context.focusManager
        viewModel.service.context.focusManager.register(id: viewModel.componentPath, view: self)
        viewModel.startEventTriggers()
    }

    private func bindProperties(_ propertiesPublisher: AnyPublisher<DSL.Model.Component.TextField.Properties, Never>) {
        propertiesPublisher
            .receiveOnMain()
            .sink { [weak self] properties in
                self?.applyProperties(properties)
            }
            .store(in: &cancellables)
    }

    private func bindExternalTextUpdates() {
        viewModel?.externalTextUpdate
            .receiveOnMain()
            .sink { [weak self] text in
                self?.textField.text = text
                self?.updateMaskHint()
            }
            .store(in: &cancellables)
    }

    private func applyProperties(_ properties: DSL.Model.Component.TextField.Properties) {
        if let placeholder = properties.placeholder {
            let resolvedPlaceholder = viewModel?.resolvePropertyToString(placeholder) ?? placeholder
            textField.placeholder = resolvedPlaceholder
            // Re-apply placeholder style now that the text is set.
            if let style = placeholderStyle {
                applyPlaceholderStyle(style)
            }
        }

        if let keyboardType = properties.keyboardType {
            textField.keyboardType = keyboardType.uiKeyboardType
        }

        if let contentType = properties.textContentType {
            textField.textContentType = contentType.uiTextContentType
        }

        if let returnKeyType = properties.returnKeyType {
            textField.returnKeyType = returnKeyType.uiReturnKeyType
        }

        textField.isSecureTextEntry = properties.isSecure ?? false

        if let autocap = properties.autocapitalization {
            textField.autocapitalizationType = autocap.uiType
        }

        if let autocorrect = properties.autocorrection {
            textField.autocorrectionType = autocorrect ? .yes : .no
        }

        // spellCheck false: no spelling marks, no autocorrection, no prediction bar.
        if properties.spellCheck == false {
            textField.spellCheckingType = .no
            textField.autocorrectionType = .no
            textField.inlinePredictionType = .no
        } else if properties.spellCheck == true {
            textField.spellCheckingType = .yes
        }

        applyTextInsets(properties.textInsets)

        if let clearMode = properties.clearButtonMode {
            textField.clearButtonMode = clearMode.uiMode
        }

        // isEnabled false on the focused field keeps the focus and the
        // keyboard and refuses changes; UITextField would resign it.
        let enabled = properties.isEnabled.flatMap { viewModel?.resolvePropertyToBool($0.raw) } ?? true
        editsRefused = !enabled
        viewModel?.followDisabledState(enabled: enabled, focused: textField.isFirstResponder)
        if enabled || !textField.isFirstResponder {
            textField.isEnabled = enabled
        }
        updateMaskHint()
    }

    /// `isEnabled` is false: no change is taken (also while focused).
    private var editsRefused = false

    // MARK: - Text Change Handling

    @objc private func textDidChange() {
        guard let viewModel = viewModel else { return }

        var text = textField.text ?? ""

        if viewModel.currentProperties.inputMask != nil {
            let maskedText = viewModel.applyInputMask(text)
            if maskedText != text {
                textField.text = maskedText
                text = maskedText
            }
        }

        updateMaskHint()
        viewModel.textChanged.send(text)

        // Fire onTextChange with a $value overlay so the action sees the new text.
        viewModel.dispatchTextChange(text)

        // `advanceWhenFull`: the next field takes the focus once maxLength is
        // reached. It used to happen for every field with a maxLength.
        if viewModel.currentProperties.advanceWhenFull == true,
           let maxLength = viewModel.currentProperties.maxLength,
           text.count >= maxLength {
            focusManager?.focusNext()
        }
    }

    // MARK: - UITextFieldDelegate

    func textFieldDidBeginEditing(_ textField: UITextField) {
        layoutMaskHint()
        // The screen can be gone already (UIKit ends editing as it leaves the window).
        guard viewModel?.serviceLiveness()() == true else { return }
        viewModel?.fireTrigger(.focus)
        viewModel?.executeAction(for: .onFocus)
        if let id = focusableId {
            focusManager?.didFocus(id: id)
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        layoutMaskHint()
        if focusManager?.currentFocusId == focusableId {
            focusManager?.didFocus(id: nil)
        }
        // The screen can be gone already (UIKit ends editing as it leaves the window).
        guard viewModel?.serviceLiveness()() == true else { return }
        viewModel?.flushBoundText()
        if editsRefused { textField.isEnabled = false }
        if editsRefused { viewModel?.followDisabledState(enabled: false, focused: false) }
        viewModel?.fireTrigger(.blur)
        viewModel?.executeAction(for: .onBlur)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        // Return: the text reaches its variable, then `onSubmit` and the
        // field's `tap` actions run (text-field.md, Return), and the keyboard
        // closes unless an action moved the focus.
        viewModel?.flushBoundText()
        viewModel?.executeAction(for: .onSubmit)
        viewModel?.executeAction(for: .tap)
        resigningOnPurpose = true
        textField.resignFirstResponder()
        resigningOnPurpose = false
        return true
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        guard let viewModel = viewModel else { return true }
        if editsRefused { return false }
        let currentText = textField.text ?? ""
        // `characters`: what is outside the class is left out of a typed or pasted text.
        if let characters = viewModel.currentProperties.characters {
            let kept = TextInputValidation.keepCharacters(string, characters: characters)
            if kept != string {
                guard !kept.isEmpty,
                      viewModel.isCharacterAllowed(kept, in: range, currentText: currentText),
                      let swap = Range(range, in: currentText) else { return false }
                textField.text = currentText.replacingCharacters(in: swap, with: kept)
                let caret = range.location + (kept as NSString).length
                if let at = textField.position(from: textField.beginningOfDocument, offset: caret) {
                    textField.selectedTextRange = textField.textRange(from: at, to: at)
                }
                textDidChange()
                return false
            }
        }
        return viewModel.isCharacterAllowed(string, in: range, currentText: currentText)
    }

    // MARK: - Style Application

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)

        if let textModel = style?.text {
            applyTextStyle(textModel)
        }

        if let placeholderModel = style?.placeholder {
            placeholderStyle = placeholderModel
            applyPlaceholderStyle(placeholderModel)
        }

        // tintColor styles the cursor.
        if let tintColor = style?.tintColor {
            textField.tintColor = tintColor.ui
        }

        if let padding = style?.padding {
            let resolved = padding.resolve(defaultTop: 0, defaultLeft: 12, defaultBottom: 0, defaultRight: 12)
            styleInsets = (resolved.top, resolved.left, resolved.bottom, resolved.right)
        }
        applyTextInsets(viewModel?.currentProperties.textInsets)
        updateMaskHint()
    }

    /// The insets from `style.padding` (12 left and right by default).
    private var styleInsets: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) = (0, 12, 0, 12)

    /// `textInsets` over `style.padding`, edge by edge; expressions resolve in
    /// the field's scope and follow their variables (applyProperties runs on
    /// every change).
    private func applyTextInsets(_ insets: DSL.Model.Component.TextField.TextInsets?) {
        func value(_ raw: String?) -> CGFloat? {
            guard let raw else { return nil }
            if let n = Double(raw) { return CGFloat(n) }
            return viewModel?.resolvePropertyToFloat(raw)
        }
        // The field's leading and trailing anchors (padding left / right as before).
        let left = value(insets?.leading) ?? styleInsets.left
        let right = value(insets?.trailing) ?? styleInsets.right
        let top = value(insets?.top) ?? styleInsets.top
        let bottom = value(insets?.bottom) ?? styleInsets.bottom
        if leadingConstraint?.constant != left { leadingConstraint?.constant = left }
        if trailingConstraint?.constant != -right { trailingConstraint?.constant = -right }
        if topConstraint?.constant != top { topConstraint?.constant = top }
        if bottomConstraint?.constant != -bottom { bottomConstraint?.constant = -bottom }
    }

    private func applyTextStyle(_ textModel: DSL.Model.Style.TextModel) {
        if let themedColor = textModel.color {
            textField.textColor = themedColor.ui
        }

        if let alignment = textModel.alignment {
            textField.textAlignment = alignment.ui
        }

        textField.font = textModel.resolveUIFont()
        // kerning: none (styles.md, Kerning) on the typed text; a fixed letter spacing wins.
        if textModel.kerning == DSL.Model.Style.TextModel.Kerning.none, let kern = textModel.kernValue {
            textField.defaultTextAttributes[.kern] = kern
        }
    }

    private func applyPlaceholderStyle(_ textModel: DSL.Model.Style.TextModel) {
        guard let placeholder = textField.placeholder else { return }

        var attributes: [NSAttributedString.Key: Any] = [:]

        if let themedColor = textModel.color {
            attributes[.foregroundColor] = themedColor.ui
        }

        attributes[.font] = textModel.resolveUIFont()

        if let kern = textModel.kernValue {
            attributes[.kern] = kern
        }

        textField.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: attributes)
    }

    // MARK: - Cleanup

    override func removeFromSuperview() {
        viewModel?.cancelEventTriggers()
        if let id = focusableId {
            focusManager?.unregister(id: id, view: self)
        }
        cancellables.removeAll()
        super.removeFromSuperview()
    }
}
