//
//  CPickerView.swift
//  App8Engine
//

import UIKit
import Combine

class CPickerView: App8BaseView<DSL.Model.Component.Picker.C>, CViewProtocol {

    weak var materialView: MaterialView?
    let contentView = UIView()

    private var menuButton: UIButton?
    private var segmentedControl: UISegmentedControl?

    override var intrinsicContentSource: UIView? { menuButton ?? segmentedControl }

    private var viewModel: CPickerViewModel?
    private var propertiesCancellable: AnyCancellable?
    private var variablesCancellable: AnyCancellable?
    private var externalUpdateCancellable: AnyCancellable?
    private var optionsCancellable: AnyCancellable?

    // MARK: - Setup

    override func setup() {
        super.setup()

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let button = menuButton, button.frame.contains(point) { return true }
        if let sc = segmentedControl, sc.frame.contains(point) { return true }
        return super.point(inside: point, with: event)
    }

    // MARK: - Configure

    func configure(viewModel: CPickerViewModel, superview: UIView? = nil, animated: Bool = true) {
        guard let superview = superview ?? self.superview else { return }

        menuButton?.removeFromSuperview()
        segmentedControl?.removeFromSuperview()
        menuButton = nil
        segmentedControl = nil

        self.viewModel = viewModel

        bindLayout(
            viewModel.layout,
            in: superview,
            viewRegistry: viewModel.service.componentRegistry.viewRegistry,
            parentComponentPath: viewModel.parentPath,
            keyboardService: viewModel.service.context.keyboardService,
            animated: animated
        )
        bindStyle(viewModel.style, animation: viewModel.animation)

        let mode = viewModel.currentProperties.displayMode ?? .menu
        switch mode {
        case .menu:
            setupMenuMode(viewModel: viewModel)
        case .segmented:
            setupSegmentedMode(viewModel: viewModel)
        }

        externalUpdateCancellable = viewModel.externalSelectionUpdate
            .receiveOnMain()
            .sink { [weak self] value in
                self?.updateSelection(value)
            }
        optionsCancellable = viewModel.optionsUpdate
            .receiveOnMain()
            .sink { [weak self] options in
                self?.updateOptions(options)
            }

        propertiesCancellable = viewModel.propertiesWithVariables
            .receiveOnMain()
            .sink { [weak self] properties in
                self?.applyProperties(properties)
            }
    }

    // MARK: - Menu Mode

    private func setupMenuMode(viewModel: CPickerViewModel) {
        let style = viewModel.currentStyle
        let button: UIButton
        if style?.usesPullDownLook == true {
            button = MenuButton(configuration: Self.pullDownConfiguration(style: style))
        } else {
            button = MenuButton(type: .system)
        }
        button.showsMenuAsPrimaryAction = true
        button.changesSelectionAsPrimaryAction = viewModel.currentProperties.showsCheckmark ?? true
        // The DSL id, like other components (UI tests find the control by it).
        button.accessibilityIdentifier = viewModel.componentPath.split(separator: ".").last.map(String.init)

        contentView.addSubview(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        if style?.usesPullDownLook == true {
            // Hugs its content, leading-aligned in its frame.
            button.setContentHuggingPriority(.required, for: .horizontal)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                button.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
                button.topAnchor.constraint(equalTo: contentView.topAnchor),
                button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
        } else {
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                button.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                button.topAnchor.constraint(equalTo: contentView.topAnchor),
                button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
            ])
        }

        self.menuButton = button
        rebuildMenu()
    }

    /// Plain pull-down configuration: title in `style.label`, then the
    /// indicator symbol, no background, no insets.
    static func pullDownConfiguration(style: Content.Style?, optionIcon: String? = nil) -> UIButton.Configuration {
        var config = UIButton.Configuration.plain()
        config.contentInsets = .zero
        config.background.backgroundColor = .clear
        config.indicator = .none
        let font = style?.label?.resolveUIFont() ?? style?.text?.resolveUIFont() ?? .systemFont(ofSize: 17)
        let color = style?.label?.color?.ui ?? style?.text?.color?.ui ?? .label
        config.baseForegroundColor = color
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var attrs = incoming
            attrs.font = font
            attrs.foregroundColor = color
            return attrs
        }
        let indicator = style?.indicator ?? "chevron.up.chevron.down"
        if !indicator.isEmpty {
            // The selected option's own icon takes the indicator's place.
            let symbol = optionIcon ?? indicator
            let size = style?.indicatorSize ?? font.pointSize * 0.8
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: size, weight: .regular)
            let tint = style?.indicatorColor?.ui ?? color
            // Drawn into a plain image: a button centres a symbol in a wider
            // box of its own, so the gap to the title was not `indicatorSpacing`.
            config.image = UIImage(systemName: symbol, withConfiguration: symbolConfig).map { image in
                UIGraphicsImageRenderer(size: image.size).image { _ in image.withTintColor(tint, renderingMode: .alwaysOriginal).draw(at: .zero) }
                    .withRenderingMode(.alwaysOriginal)
            }
            config.imagePlacement = .trailing
            config.imagePadding = style?.indicatorSpacing ?? 6
        }
        return config
    }

    /// Rebuilds the menu from the current options with a checkmark on the
    /// selected option, and sets the title.
    private func rebuildMenu() {
        guard let button = menuButton, let viewModel else { return }
        let options = viewModel.currentOptions
        let selection = viewModel.currentSelection
        let marksSelection = viewModel.currentProperties.showsCheckmark ?? true
        let actions = options.map { option in
            let action = UIAction(title: option.label) { [weak self] _ in
                self?.viewModel?.selectionChanged.send(option.value)
                self?.showOptionIcon(option.icon)
                self?.setMenuTitle(option.label)
            }
            action.state = marksSelection && option.value == selection ? .on : .off
            if let iconName = option.icon {
                action.image = UIImage(systemName: iconName)
            }
            return action
        }
        // A button with `changesSelectionAsPrimaryAction` forces a selection in
        // its menu, and UIKit asserts (-[UIMenu establishInitialDefaultSingleSelection])
        // when the menu has nothing to select. A reused card can switch to a
        // product with no variants, so drop the menu instead of handing UIKit
        // an empty one.
        if !marksSelection {
            // Without a marked option UIKit shows neither its icon nor its title in the button.
            button.menu = UIMenu(children: actions)
        } else if actions.isEmpty {
            button.changesSelectionAsPrimaryAction = false
            button.menu = nil
        } else {
            button.menu = UIMenu(options: .singleSelection, children: actions)
            button.changesSelectionAsPrimaryAction = true
        }
        // The selected option's icon takes the indicator's place, with or without
        // the checkmark; an option without an icon keeps the indicator.
        showOptionIcon(options.first { $0.value == selection }?.icon)
        let selectedLabel = options.first(where: { $0.value == selection })?.label
        setMenuTitle(selectedLabel ?? viewModel.currentProperties.placeholder ?? (selection.isEmpty ? "Select" : selection))
    }

    private func showOptionIcon(_ icon: String?) {
        guard let button = menuButton, let style = viewModel?.currentStyle, style.usesPullDownLook else { return }
        let title = button.configuration?.title
        button.configuration = Self.pullDownConfiguration(style: style, optionIcon: icon)
        button.configuration?.title = title
    }

    private func setMenuTitle(_ title: String) {
        guard let button = menuButton else { return }
        if button.configuration != nil {
            button.configuration?.title = title
        } else {
            button.setTitle(title, for: .normal)
        }
        invalidateIntrinsicContentSize()
    }

    // MARK: - Segmented Mode

    private func setupSegmentedMode(viewModel: CPickerViewModel) {
        let options = viewModel.currentOptions
        let sc = UISegmentedControl(items: options.map { $0.label })
        sc.accessibilityIdentifier = viewModel.componentPath.split(separator: ".").last.map(String.init)

        if let selectedIndex = options.firstIndex(where: { $0.value == viewModel.currentSelection }) {
            sc.selectedSegmentIndex = selectedIndex
        }

        sc.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)

        contentView.addSubview(sc)
        sc.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sc.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sc.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            sc.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])

        self.segmentedControl = sc
    }

    @objc private func segmentChanged() {
        guard let sc = segmentedControl,
              let options = viewModel?.currentOptions,
              sc.selectedSegmentIndex < options.count else { return }
        viewModel?.selectionChanged.send(options[sc.selectedSegmentIndex].value)
    }

    // MARK: - Update Selection

    private func updateSelection(_ value: String) {
        guard let options = viewModel?.currentOptions else { return }

        if menuButton != nil {
            rebuildMenu()
        }

        if let sc = segmentedControl,
           let index = options.firstIndex(where: { $0.value == value }) {
            sc.selectedSegmentIndex = index
        }
    }

    private func updateOptions(_ options: [DSL.Model.Component.Picker.Option]) {
        if menuButton != nil {
            rebuildMenu()
        }
        if let sc = segmentedControl {
            sc.removeAllSegments()
            for (i, option) in options.enumerated() {
                sc.insertSegment(withTitle: option.label, at: i, animated: false)
            }
            if let index = options.firstIndex(where: { $0.value == viewModel?.currentSelection }) {
                sc.selectedSegmentIndex = index
            }
        }
    }

    // MARK: - Properties

    private func applyProperties(_ properties: Content.Properties) {
        guard let vm = viewModel else { return }
        if let enabledExpr = properties.isEnabled {
            let enabled = vm.resolvePropertyToBool(enabledExpr) ?? true
            menuButton?.isEnabled = enabled
            segmentedControl?.isEnabled = enabled
        }
    }

    // MARK: - Style

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)

        if let button = menuButton, button.configuration != nil {
            button.configuration = Self.pullDownConfiguration(style: style)
            rebuildMenu()
        } else if let textModel = style?.text, let button = menuButton {
            button.titleLabel?.font = textModel.resolveUIFont()
            if let color = textModel.color {
                button.setTitleColor(color.ui, for: .normal)
            }
        }

        if let color = viewModel?.resolveColor(style?.selectedSegmentTintColor) {
            segmentedControl?.selectedSegmentTintColor = color
        }
    }
}

// MARK: - StreamingUpdatable

extension CPickerView: StreamingUpdatable {

    @discardableResult
    func streamingUpdate(
        component: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentVariableStore: VariableStoreProtocol,
        componentPath: String,
        animated: Bool
    ) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CPickerViewModel(
                  component: entity,
                  service: service,
                  componentPath: componentPath,
                  parentVariableStore: parentVariableStore
              ) else { return nil }

        menuButton?.removeFromSuperview()
        segmentedControl?.removeFromSuperview()
        menuButton = nil
        segmentedControl = nil

        self.viewModel = vm
        bindStyle(vm.style, animation: vm.animation)

        let mode = vm.currentProperties.displayMode ?? .menu
        switch mode {
        case .menu: setupMenuMode(viewModel: vm)
        case .segmented: setupSegmentedMode(viewModel: vm)
        }

        externalUpdateCancellable = vm.externalSelectionUpdate
            .receiveOnMain()
            .sink { [weak self] value in
                self?.updateSelection(value)
            }
        optionsCancellable = vm.optionsUpdate
            .receiveOnMain()
            .sink { [weak self] options in
                self?.updateOptions(options)
            }
        propertiesCancellable = vm.propertiesWithVariables
            .receiveOnMain()
            .sink { [weak self] properties in
                self?.applyProperties(properties)
            }
        return vm
    }
}
