//
//  CStackViewView.swift
//  App8Engine
//

import UIKit
import Combine

class CStackViewView: App8BaseView<DSL.Model.Component.StackView.C>, CViewProtocol {

    private var viewModel: CStackViewViewModel?
    var layoutModeContext: App8LayoutMode? { viewModel?.service.context.layoutMode }
    weak var materialView: MaterialView?
    let contentView = UIView()

    private let stackView = UIStackView()

    override var intrinsicContentSource: UIView? { stackView }

    private lazy var dynamicBackgroundView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }()

    private var cancellables = Set<AnyCancellable>()

    override func setup() {
        super.setup()
        addSubview(contentView)
        contentView.cMakeEqualToSuperview()
        contentView.addSubview(stackView)
        stackView.cMakeEqualToSuperview()
    }

    func configure(viewModel: CStackViewViewModel, superview: UIView? = nil, animated: Bool = true) {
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
        viewModel.style
            .map { $0?.layoutMargins }
            .removeDuplicates()
            .receiveOnMain()
            .sink { [weak self] margins in self?.applyLayoutMargins(margins) }
            .store(in: &cancellables)
        bindDynamicBackgroundColor(viewModel: viewModel)
        bindProperties(viewModel.propertiesWithVariables)
        configureContent(viewModel: viewModel, animated: animated)
        // Re-layout after children are added so centerY resolves against actual content height.
        superview.layoutIfNeeded()
        setupTapGestureIfNeeded()
        viewModel.startEventTriggers()
    }

    override func removeFromSuperview() {
        viewModel?.cancelEventTriggers()
        super.removeFromSuperview()
    }

    // MARK: - Dynamic Background Color

    private func bindDynamicBackgroundColor(viewModel: CStackViewViewModel) {
        viewModel.resolvedBackgroundColor
            .receiveOnMain()
            .sink { [weak self] color in
                self?.applyDynamicBackgroundColor(color, cornerRadius: viewModel.cornerRadius)
            }
            .store(in: &cancellables)
    }

    private func applyDynamicBackgroundColor(_ color: UIColor?, cornerRadius: CGFloat?) {
        guard let color = color, !(viewModel?.service.context.layoutMode.isEnabled == true) else {
            dynamicBackgroundView.removeFromSuperview()
            return
        }
        if dynamicBackgroundView.superview == nil {
            insertSubview(dynamicBackgroundView, at: 0)
            dynamicBackgroundView.cMakeEqualToSuperview()
        }
        dynamicBackgroundView.backgroundColor = color
        if let radius = cornerRadius {
            dynamicBackgroundView.layer.cornerRadius = radius
            dynamicBackgroundView.layer.cornerCurve = .continuous
            dynamicBackgroundView.clipsToBounds = true
            // Don't set self.clipsToBounds — allows MaterialView shadow to render
            // beyond bounds. Children are clipped by contentView (applyCornerClipping).
        }
    }

    // MARK: - Properties Binding

    private func bindProperties(_ propertiesPublisher: some Publisher<DSL.Model.Component.StackView.Properties, Never>) {
        propertiesPublisher
            .receiveOnMain()
            .sink { [weak self] _ in
                self?.applyStackProperties()
            }
            .store(in: &cancellables)
        applyStackProperties()
    }

    private func applyStackProperties() {
        guard let viewModel = viewModel else { return }
        stackView.axis = viewModel.stackAxis
        stackView.alignment = viewModel.stackAlignment
        stackView.distribution = viewModel.stackDistribution
        stackView.spacing = viewModel.currentProperties.spacing ?? 0
        applyLayoutMargins(viewModel.currentStyle?.layoutMargins)
        applyCornerClipping(viewModel.cornerRadius)
    }

    /// `style.layoutMargins`: the arranged subviews sit inside the margins
    /// (`isLayoutMarginsRelativeArrangement`); the background still covers
    /// the whole frame. The safe area never adds to them.
    private func applyLayoutMargins(_ margins: DSL.Model.Style.View.LayoutMargins?) {
        let insets = margins?.directional ?? .zero
        stackView.insetsLayoutMarginsFromSafeArea = false
        guard stackView.directionalLayoutMargins != insets || stackView.isLayoutMarginsRelativeArrangement != (insets != .zero) else { return }
        stackView.directionalLayoutMargins = insets
        stackView.isLayoutMarginsRelativeArrangement = insets != .zero
        setNeedsLayout()
    }

    /// `properties.cornerRadius` rounds the stack AND clips its arranged
    /// children (docs: "clips children to rounded bounds"). Applied to
    /// `contentView` rather than `self` so MaterialView shadows on `self`
    /// can still render outside the bounds. Independent of `backgroundColor`.
    private func applyCornerClipping(_ radius: CGFloat?) {
        let radius = max(0, radius ?? 0)
        contentView.layer.cornerRadius = radius
        contentView.layer.cornerCurve = .continuous
        contentView.layer.masksToBounds = radius > 0
    }

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
    }

    private func configureContent(viewModel: CStackViewViewModel, animated: Bool = false) {
        stackView.arrangedSubviews.forEach {
            stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        let queue = DeferredBuildQueue.shared
        viewModel.component.children.forEach { child in
            if let deferral = child.deferral, queue.defersNow {
                // Deferred section: a placeholder now, the child once the
                // screen is on screen.
                let placeholder = DeferredPlaceholderView(deferral: deferral, axis: stackView.axis)
                // A section that will be hidden holds no space (its own
                // variables don't exist yet: read in the stack's scope).
                if let flag = child.asEntity().flatMap({ $0.content.hiddenFlag })?.trimmingCharacters(in: .whitespaces), !flag.isEmpty {
                    placeholder.isHidden = flag.contains("{{")
                        ? viewModel.resolvePropertyToBool(flag) ?? false
                        : flag.lowercased() == "true" || flag == "1"
                }
                stackView.addArrangedSubview(placeholder)
                queue.enqueue(anchor: placeholder) { [weak self, weak viewModel, weak placeholder] in
                    guard let self, let viewModel, let placeholder else { return }
                    let result = viewModel.service.renderComponent(
                        child.withoutDeferral(),
                        superview: self.stackView,
                        parentPath: viewModel.componentPath,
                        parentVariableStore: viewModel.variableStore
                    )
                    self.stackView.swapInDeferred(result.view, for: placeholder)
                    if let currentState = viewModel.currentStateName {
                        viewModel.forceReapplyState(currentState)
                    }
                }
                return
            }
            let result = viewModel.service.renderComponent(
                child.withoutDeferral(),
                superview: stackView,
                parentPath: viewModel.componentPath,
                parentVariableStore: viewModel.variableStore
            )
            stackView.addArrangedSubview(result.view)
        }

        // Re-apply current state to propagate childStates now that children exist.
        if let currentState = viewModel.currentStateName {
            viewModel.forceReapplyState(currentState)
        }
    }

    // MARK: - Touch Triggers

    private var tapGesture: UITapGestureRecognizer?

    private var shouldHandleTouches: Bool {
        guard let viewModel = viewModel else { return false }
        let hasTriggers = viewModel.component.triggers != nil
        let hasActions = viewModel.component.actions != nil
        return hasTriggers || hasActions
    }

    private func setupTapGestureIfNeeded() {
        guard shouldHandleTouches, tapGesture == nil else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTapGesture(_:)))
        addGestureRecognizer(tap)
        tapGesture = tap
    }

    @objc private func handleTapGesture(_ gesture: UITapGestureRecognizer) {
        viewModel?.service.context.logger.debug("CStackViewView.handleTapGesture: \(viewModel?.componentPath ?? "unknown")")
        // The tap opened the component's menu (menu.md): its actions don't run.
        if TapMenuBinder.ownsTap(self) { return }
        viewModel?.executeAction(for: .tap)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard shouldHandleTouches else { return }
        viewModel?.service.context.logger.debug("CStackViewView.touchesBegan: \(viewModel?.componentPath ?? "unknown")")
        viewModel?.fireTrigger(.touchDown)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard shouldHandleTouches else { return }
        viewModel?.service.context.logger.debug("CStackViewView.touchesEnded: \(viewModel?.componentPath ?? "unknown")")
        viewModel?.fireTrigger(.touchUp)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        guard shouldHandleTouches else { return }
        viewModel?.service.context.logger.debug("CStackViewView.touchesCancelled: \(viewModel?.componentPath ?? "unknown")")
        viewModel?.fireTrigger(.touchUp)
    }

    // MARK: - Helpers

    private func typeName(for ctype: DSL.Model.Component.CType) -> String {
        switch ctype {
        case .key(let key): return key.rawValue
        case .custom(let name): return name
        }
    }
}

// MARK: - StreamingUpdatable

extension CStackViewView: StreamingUpdatable {

    @discardableResult
    func streamingUpdate(
        component: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentVariableStore: VariableStoreProtocol,
        componentPath: String,
        animated: Bool
    ) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CStackViewViewModel(
                  component: entity,
                  service: service,
                  componentPath: componentPath,
                  parentVariableStore: parentVariableStore
              ) else { return nil }

        self.viewModel?.cancelEventTriggers()
        self.viewModel = vm

        bindStyle(vm.style, animation: vm.animation)
        bindDynamicBackgroundColor(viewModel: vm)
        bindProperties(vm.propertiesWithVariables)

        // Diff children against existing arranged subviews.
        let newChildren = vm.component.children
        let existingViews = stackView.arrangedSubviews

        for (index, child) in newChildren.enumerated() {
            let childPath = vm.componentPath + "." + child.id
            if index < existingViews.count,
               let updatable = existingViews[index] as? StreamingUpdatable {
                updatable.streamingUpdate(
                    component: child, service: service,
                    parentVariableStore: vm.variableStore,
                    componentPath: childPath, animated: animated
                )
            } else if index < existingViews.count {
                // Type mismatch or non-updatable — replace.
                let old = existingViews[index]
                stackView.removeArrangedSubview(old)
                old.removeFromSuperview()
                let result = service.renderComponent(
                    child, superview: stackView,
                    parentPath: vm.componentPath,
                    parentVariableStore: vm.variableStore
                )
                stackView.insertArrangedSubview(result.view, at: index)
            } else {
                let result = service.renderComponent(
                    child, superview: stackView,
                    parentPath: vm.componentPath,
                    parentVariableStore: vm.variableStore
                )
                stackView.addArrangedSubview(result.view)
            }
        }

        while stackView.arrangedSubviews.count > newChildren.count {
            if let last = stackView.arrangedSubviews.last {
                stackView.removeArrangedSubview(last)
                last.removeFromSuperview()
            }
        }

        // Re-apply current state to propagate childStates now that children exist.
        if let currentState = vm.currentStateName {
            vm.forceReapplyState(currentState)
        }

        setupTapGestureIfNeeded()
        vm.startEventTriggers()
        return vm
    }
}

// MARK: - ContextMenuHost

extension CStackViewView: ContextMenuHost {
    var contextMenuViewModel: ComponentViewModelAbstract? { viewModel }
}
