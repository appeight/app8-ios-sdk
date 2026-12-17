//
//  CTextViewView.swift
//  App8Engine
//

import UIKit
import Combine

/// View for TextView component (multi-line text input)
class CTextViewView: App8BaseView<DSL.Model.Component.TextView.C>, CViewProtocol, UITextViewDelegate, Focusable {

    // MARK: - Properties

    weak var materialView: MaterialView?
    let contentView = UIView()
    private let textView = UITextView()
    private let placeholderLabel = UILabel()

    override var intrinsicContentSource: UIView? { textView }

    private var viewModel: CTextViewViewModel?
    /// The screen's focus manager, kept weakly: no `service` read in late UIKit callbacks.
    private weak var focusManager: FocusManager?
    private var cancellables = Set<AnyCancellable>()
    private var heightConstraint: NSLayoutConstraint?
    private var placeholderStyle: DSL.Model.Style.TextModel?

    private var placeholderLeadingConstraint: NSLayoutConstraint?
    private var placeholderTrailingConstraint: NSLayoutConstraint?
    private var placeholderTopConstraint: NSLayoutConstraint?

    private let defaultPadding = (top: CGFloat(12), left: CGFloat(12), bottom: CGFloat(12), right: CGFloat(12))

    // MARK: - Focusable

    var focusableId: String? { viewModel?.componentPath }

    func requestFocus() {
        textView.becomeFirstResponder()
    }

    func resignFocus() {
        resigningOnPurpose = true
        textView.resignFirstResponder()
        resigningOnPurpose = false
    }

    /// A blur the app asked for: a menu that is open does not hold the focus then.
    private var resigningOnPurpose = false

    /// An opening or open menu leaves the focus here (MenuPresence).
    func textViewShouldEndEditing(_ textView: UITextView) -> Bool {
        resigningOnPurpose || !MenuPresence.isOpen
    }

    // MARK: - Setup

    override func setup() {
        super.setup()

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()

        contentView.addSubview(textView)
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        textView.textContainer.lineFragmentPadding = 0

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            textView.topAnchor.constraint(equalTo: contentView.topAnchor),
            textView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])

        // Placeholder label overlays the text view.
        textView.addSubview(placeholderLabel)
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.numberOfLines = 0

        placeholderLeadingConstraint = placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: defaultPadding.left)
        placeholderTrailingConstraint = placeholderLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor, constant: -defaultPadding.right)
        placeholderTopConstraint = placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: defaultPadding.top)

        NSLayoutConstraint.activate([
            placeholderLeadingConstraint!, placeholderTrailingConstraint!, placeholderTopConstraint!
        ])

        textView.delegate = self

        textView.textColor = .black
        placeholderLabel.textColor = .gray
    }

    // MARK: - Configuration

    func configure(viewModel: CTextViewViewModel, superview: UIView? = nil, animated: Bool = true) {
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

        textView.text = viewModel.currentText
        updatePlaceholderVisibility()
        updateHeightForAutoGrow()

        focusManager = viewModel.service.context.focusManager
        viewModel.service.context.focusManager.register(id: viewModel.componentPath, view: self)
        viewModel.startEventTriggers()
    }

    private func bindProperties(_ propertiesPublisher: AnyPublisher<DSL.Model.Component.TextView.Properties, Never>) {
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
                self?.textView.text = text
                self?.updatePlaceholderVisibility()
                self?.updateHeightForAutoGrow()
                // Its height comes from the text (scrollEnabled false): lay out
                // again so the screen, and a sheet sized by its content, follow.
                self?.textView.invalidateIntrinsicContentSize()
                self?.invalidateIntrinsicContentSize()
                self?.screenNeedsLayout()
            }
            .store(in: &cancellables)
    }

    private func applyProperties(_ properties: DSL.Model.Component.TextView.Properties) {
        viewModel?.followTextProperty(editing: textView.isFirstResponder)
        if let placeholder = properties.placeholder {
            let resolvedPlaceholder = viewModel?.resolvePropertyToString(placeholder) ?? placeholder
            placeholderLabel.text = resolvedPlaceholder
            // Re-apply placeholder style now that the text is set.
            if let style = placeholderStyle {
                applyPlaceholderStyle(style)
            }
        }

        if let keyboardType = properties.keyboardType {
            textView.keyboardType = keyboardType.uiKeyboardType
        }

        if let contentType = properties.textContentType {
            textView.textContentType = contentType.uiTextContentType
        }

        if let returnKeyType = properties.returnKeyType {
            textView.returnKeyType = returnKeyType.uiReturnKeyType
        }

        if let autocap = properties.autocapitalization {
            textView.autocapitalizationType = autocap.uiType
        }

        if let autocorrect = properties.autocorrection {
            textView.autocorrectionType = autocorrect ? .yes : .no
        }

        // isEnabled false on the focused view keeps the focus and refuses changes.
        let enabled = properties.isEnabled.flatMap { viewModel?.resolvePropertyToBool($0.raw) } ?? true
        editsRefused = !enabled
        viewModel?.followDisabledState(enabled: enabled, focused: textView.isFirstResponder)
        if enabled || !textView.isFirstResponder {
            textView.isEditable = enabled
        }
        // autoGrow scrolls only past maxHeight (updateHeightForAutoGrow).
        if properties.autoGrow == true { updateHeightForAutoGrow() } else { textView.isScrollEnabled = properties.scrollEnabled ?? true }
    }

    /// `isEnabled` is false: no change is taken (also while focused).
    private var editsRefused = false

    // MARK: - Placeholder

    private func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !textView.text.isEmpty
    }

    // MARK: - UITextViewDelegate

    func textViewDidChange(_ textView: UITextView) {
        guard let viewModel = viewModel else { return }

        let text = textView.text ?? ""
        updatePlaceholderVisibility()

        viewModel.textChanged.send(text)

        // Fire onTextChange with a $value overlay (same contract as textField).
        viewModel.dispatchTextChange(text)

        if viewModel.currentProperties.autoGrow == true {
            updateHeightForAutoGrow()
        }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        // The screen can be gone already (UIKit ends editing as it leaves the window).
        guard viewModel?.serviceLiveness()() == true else { return }
        viewModel?.fireTrigger(.focus)
        viewModel?.executeAction(for: .onFocus)
        if let id = focusableId {
            focusManager?.didFocus(id: id)
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if focusManager?.currentFocusId == focusableId {
            focusManager?.didFocus(id: nil)
        }
        // The screen can be gone already (UIKit ends editing as it leaves the window).
        guard viewModel?.serviceLiveness()() == true else { return }
        viewModel?.flushBoundText()
        if editsRefused { textView.isEditable = false }
        if editsRefused { viewModel?.followDisabledState(enabled: false, focused: false) }
        viewModel?.fireTrigger(.blur)
        viewModel?.executeAction(for: .onBlur)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard let viewModel = viewModel else { return true }
        if editsRefused { return false }
        let currentText = textView.text ?? ""
        return viewModel.isCharacterAllowed(text, in: range, currentText: currentText)
    }

    /// The screen lays out again: its frames follow the new height, and a
    /// popup or sheet sized by its content measures again (it measures in the
    /// screen's layout pass, which a change deep inside does not run by itself).
    private func screenNeedsLayout() {
        var responder: UIResponder? = self
        while let r = responder, !(r is UIViewController) { responder = r.next }
        (responder as? UIViewController)?.view.setNeedsLayout()
        setNeedsLayout()
    }

    // MARK: - Auto-Grow

    /// `autoGrow` (text-view.md): the view is as tall as its text at its width,
    /// between `minHeight` (44) and `maxHeight` (200), and scrolls past that.
    /// The height is a wish below a required one, so a height in the layout wins.
    /// Before, the height constraint was never made: a text view without a
    /// height drew nothing and typing did not grow it.
    private func updateHeightForAutoGrow() {
        guard let viewModel = viewModel,
              viewModel.currentProperties.autoGrow == true else { return }

        let maxHeight = viewModel.currentProperties.maxHeight ?? 200
        let minHeight = viewModel.currentProperties.minHeight ?? 44

        let width = bounds.width
        let fitted = width > 0
            ? textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            : minHeight
        let newHeight = min(max(fitted, minHeight), maxHeight)

        if heightConstraint == nil {
            let constraint = heightAnchor.constraint(equalToConstant: newHeight)
            constraint.priority = UILayoutPriority(999)
            constraint.isActive = true
            heightConstraint = constraint
        } else if heightConstraint?.constant != newHeight {
            heightConstraint?.constant = newHeight
        }

        textView.isScrollEnabled = fitted > maxHeight
    }

    private var grownAtWidth: CGFloat = -1

    override func layoutSubviews() {
        super.layoutSubviews()
        // The fitting height depends on the width the layout gave.
        if bounds.width != grownAtWidth, viewModel?.currentProperties.autoGrow == true {
            grownAtWidth = bounds.width
            updateHeightForAutoGrow()
        }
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
            textView.tintColor = tintColor.ui
        }

        let padding = style?.padding?.resolve(
            defaultTop: defaultPadding.top,
            defaultLeft: defaultPadding.left,
            defaultBottom: defaultPadding.bottom,
            defaultRight: defaultPadding.right
        ) ?? defaultPadding

        textView.textContainerInset = UIEdgeInsets(
            top: padding.top,
            left: padding.left,
            bottom: padding.bottom,
            right: padding.right
        )
        placeholderLeadingConstraint?.constant = padding.left
        placeholderTrailingConstraint?.constant = -padding.right
        placeholderTopConstraint?.constant = padding.top
    }

    private func applyTextStyle(_ textModel: DSL.Model.Style.TextModel) {
        if let themedColor = textModel.color {
            textView.textColor = themedColor.ui
        }

        if let alignment = textModel.alignment {
            textView.textAlignment = alignment.ui
        }

        textView.font = textModel.resolveUIFont()
        // kerning: none (styles.md, Kerning) on the typed text; a fixed letter spacing wins.
        if textModel.kerning == DSL.Model.Style.TextModel.Kerning.none, let kern = textModel.kernValue {
            textView.typingAttributes[.kern] = kern
            if !textView.text.isEmpty {
                textView.textStorage.addAttribute(.kern, value: kern, range: NSRange(location: 0, length: textView.textStorage.length))
            }
        }
    }

    private func applyPlaceholderStyle(_ textModel: DSL.Model.Style.TextModel) {
        if let themedColor = textModel.color {
            placeholderLabel.textColor = themedColor.ui
        }

        if let alignment = textModel.alignment {
            placeholderLabel.textAlignment = alignment.ui
        }

        placeholderLabel.font = textModel.resolveUIFont()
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
