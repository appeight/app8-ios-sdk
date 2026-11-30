import UIKit
import Combine

class CButtonView: App8BaseView<DSL.Model.Component.Button.C>, CViewProtocol {

    weak var materialView: MaterialView?
    let contentView = UIView()
    private let button = TapMenuButton(type: .system)
    private var viewModel: CButtonViewModel?  // strong ref keeps viewModel alive
    private var propertiesCancellable: AnyCancellable?

    /// `true` while a `style.system` configuration owns the button's appearance.
    /// Title/subtitle are then injected into `button.configuration` rather than via
    /// `setTitle(_:for:)`, so content survives independent style/property updates.
    private var usesSystemConfig = false
    private var currentTitle: String = ""
    private var currentSubtitle: String?

    override var intrinsicContentSource: UIView? { button }

    override func setup() {
        super.setup()

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()

        contentView.addSubview(button)
        button.cMakeEqualToSuperview()

        button.addTarget(self, action: #selector(handleTouchDown), for: [.touchDown, .touchDragInside])
        button.addTarget(self, action: #selector(handleTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragOutside])
        button.addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    func configure(viewModel: CButtonViewModel, superview: UIView? = nil, animated: Bool = true) {
        guard let superview = superview ?? self.superview else {
            return
        }
        self.viewModel = viewModel
        bindLayout(viewModel.layout, in: superview, viewRegistry: viewModel.service.componentRegistry.viewRegistry, parentComponentPath: viewModel.parentPath, keyboardService: viewModel.service.context.keyboardService, animated: animated)
        bindStyle(viewModel.style, animation: viewModel.animation)
        bindProperties(viewModel.propertiesWithVariables)
    }

    private func bindProperties(_ publisher: AnyPublisher<Content.Properties, Never>) {
        propertiesCancellable = publisher
            .receiveOnMain()
            .sink { [weak self] properties in
                self?.applyProperties(properties)
            }
    }

    private func applyProperties(_ properties: Content.Properties) {
        currentTitle = viewModel?.resolvePropertyToString(properties.text) ?? properties.text

        // isEnabled (button.md): the boolean coercion; missing or unresolved stays enabled.
        let isEnabled = properties.isEnabled.flatMap { viewModel?.resolvePropertyToBool($0) } ?? true
        let isSelected = properties.isSelected.flatMap { viewModel?.resolvePropertyToBool($0) } ?? false
        button.isEnabled = isEnabled
        button.isSelected = isSelected
        // System configs dim themselves when disabled; the Material path doesn't, so
        // reflect the disabled state by dimming the button's own content.
        button.alpha = (usesSystemConfig || isEnabled) ? 1.0 : 0.4

        refreshButtonContent()
    }

    /// Applies the current title/subtitle to whichever rendering path is active.
    /// Ordering-independent: works whether style or properties were applied first.
    private func refreshButtonContent() {
        if usesSystemConfig, button.configuration != nil {
            button.configuration?.title = currentTitle
            button.configuration?.subtitle = currentSubtitle
        } else {
            button.setTitle(currentTitle, for: .normal)
        }
    }

    // MARK: - Touch Triggers

    /// Whether this button has custom press states defined in DSL, or a system
    /// configuration that supplies its own highlighted/disabled appearance. In
    /// either case the built-in alpha press feedback is suppressed.
    private var hasCustomPressStates: Bool {
        viewModel?.component.triggers != nil || usesSystemConfig
    }

    @objc private func handleTouchDown() {
        viewModel?.fireTrigger(.touchDown)
        // Default press feedback when no custom states are declared in DSL.
        // Routed through AnimationRunner so it picks up the same defaults
        // (Reduce Motion, .beginFromCurrentState) as state-driven transitions.
        if !hasCustomPressStates {
            AnimationRunner.run(
                animation: .defaultPressFeedback,
                additionalOptions: [.beginFromCurrentState, .allowUserInteraction],
                viewBlock: { [self] in self.alpha = 0.6 }
            )
        }
    }

    @objc private func handleTouchUp() {
        viewModel?.fireTrigger(.touchUp)
        if !hasCustomPressStates {
            AnimationRunner.run(
                animation: .defaultPressFeedback,
                additionalOptions: [.beginFromCurrentState, .allowUserInteraction],
                viewBlock: { [self] in self.alpha = 1.0 }
            )
        }
    }

    @objc private func handleTap() {
        // A tap that belongs to the menu (menu.md) runs no `tap` actions.
        switch tapMenu?.session.state ?? .none {
        case .none: viewModel?.executeAction(for: .tap)
        case .empty: tapMenu?.session.tapOnEmptyMenu()
        // Without a context menu the inner button has opened its own menu.
        case .open: if hasContextMenu { tapMenu?.handleTap() }
        }
    }

    // MARK: - Tap menu (menu.md)

    private var tapMenu: TapMenuBinder?
    private var tapMenuCancellable: AnyCancellable?

    /// `UIButton.menu` opens as the touch goes down and would swallow the
    /// long press: with a `contextMenu` the tap presents the menu instead.
    private var hasContextMenu: Bool { viewModel?.contextMenuProps != nil }

    func installTapMenu(_ binder: TapMenuBinder) {
        tapMenu = binder
        button.session = binder.session
        observeTapMenu()
    }

    /// The button's menu exists from the start and follows the variables, so
    /// VoiceOver announces and opens it without a touch before.
    private func observeTapMenu() {
        guard tapMenu != nil, let viewModel else { return }
        tapMenuCancellable = viewModel.variablesChanged
            .receiveOnMain()
            .sink { [weak self] _ in self?.refreshTapMenu() }
        refreshTapMenu()
    }

    func refreshTapMenu() {
        guard let session = tapMenu?.session else { return }
        if !hasContextMenu, case .open = session.state {
            if button.menu == nil {
                button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak session] completion in
                    completion(session?.makeElements() ?? [])
                }])
            }
            button.showsMenuAsPrimaryAction = true
        } else if button.menu != nil || button.showsMenuAsPrimaryAction {
            button.showsMenuAsPrimaryAction = false
            button.menu = nil
        }
    }

    /// Conditions that follow no variable (a camera, the time) are current
    /// when a touch starts; asking again changes nothing.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit != nil { refreshTapMenu() }
        return hit
    }

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)

        if let system = style?.system {
            applySystemConfiguration(system, textModel: style?.text)
        } else if usesSystemConfig {
            // Reverted to the Material path (e.g. via a streaming update).
            usesSystemConfig = false
            button.configuration = nil
        }

        // Material background layers are ignored in the system path (the configuration
        // owns the background/corner), but alpha/transform/shadow still apply.
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)

        if !usesSystemConfig, let textModel = style?.text {
            applyTextModel(textModel)
        }
    }

    /// Renders the button via `UIButton.Configuration`, giving it the native system
    /// look (filled / tinted / bordered / the iOS 26 glassy capsule, …) plus the
    /// system's automatic highlighted/disabled appearance.
    private func applySystemConfiguration(
        _ system: DSL.Model.Style.SystemButton,
        textModel: DSL.Model.Style.TextModel?
    ) {
        usesSystemConfig = true
        var configuration = system.makeConfiguration()
        configuration.image = system.image?.resolved()

        if let subtitleExpr = system.subtitle {
            currentSubtitle = viewModel?.resolvePropertyToString(subtitleExpr) ?? subtitleExpr
        } else {
            currentSubtitle = nil
        }
        if let indicatorExpr = system.showsActivityIndicator,
           let shows = viewModel?.resolvePropertyToBool(indicatorExpr) {
            configuration.showsActivityIndicator = shows
        }

        // Honour an explicit `style.text` font/colour on top of the configuration.
        if let textModel {
            let font = textModel.resolveUIFont()
            let color = textModel.color?.ui
            configuration.titleTextAttributesTransformer = .init { incoming in
                var outgoing = incoming
                outgoing.font = font
                if let color { outgoing.foregroundColor = color }
                return outgoing
            }
            // A configuration title wraps by default; `numberOfLines: 1` (or a
            // truncating lineBreakMode) keeps it on one line with an ellipsis.
            if textModel.numberOfLines == 1 {
                configuration.titleLineBreakMode = textModel.lineBreakMode?.ui ?? .byTruncatingTail
            }
        }

        button.configuration = configuration
        if #available(iOS 26.0, *), let role = system.uiRole {
            button.role = role
        }
        refreshButtonContent()
    }

    private func applyTextModel(_ textModel: DSL.Model.Style.TextModel) {
        if let alignment = textModel.alignment {
            button.titleLabel?.textAlignment = alignment.ui
        }
        if let themedColor = textModel.color {
            button.setTitleColor(themedColor.ui, for: .normal)
        }
        button.titleLabel?.font = textModel.resolveUIFont()
    }
}

// MARK: - StreamingUpdatable

extension CButtonView: StreamingUpdatable {

    @discardableResult
    func streamingUpdate(
        component: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentVariableStore: VariableStoreProtocol,
        componentPath: String,
        animated: Bool
    ) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CButtonViewModel(
                  component: entity,
                  service: service,
                  componentPath: componentPath,
                  parentVariableStore: parentVariableStore
              ) else { return nil }

        self.viewModel = vm
        observeTapMenu()
        bindStyle(vm.style, animation: vm.animation)
        bindProperties(vm.propertiesWithVariables)
        return vm
    }
}

// MARK: - ContextMenuHost

extension CButtonView: ContextMenuHost {
    var contextMenuViewModel: ComponentViewModelAbstract? { viewModel }
}
