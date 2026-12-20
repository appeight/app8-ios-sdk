//
//  CShimmerView.swift
//  App8Engine
//

import UIKit
import Combine

class CShimmerView: App8BaseView<DSL.Model.Component.Shimmer.C>, CViewProtocol {

    weak var materialView: MaterialView?
    let contentView = UIView()
    private var viewModel: CShimmerViewModel?

    private var trackedChildren: [String: (view: UIView, typeName: String)] = [:]

    private let shimmerLayer = CAGradientLayer()
    private var isShimmerAnimating = false
    /// `target: content`: the children's pixels, the mask of the sweep.
    private let contentMask = CALayer()
    private var contentMaskSize: CGSize = .zero
    /// `effect: fade`: the moving band that fades the children's pixels (the content view's mask).
    private let fadeMask = CAGradientLayer()
    private var fadeMaskSize: CGSize = .zero

    private var propertiesCancellable: AnyCancellable?
    private var variablesCancellable: AnyCancellable?

    // MARK: - Setup

    override func setup() {
        super.setup()

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()
        contentView.clipsToBounds = true

        shimmerLayer.colors = [
            UIColor.white.withAlphaComponent(0.0).cgColor,
            UIColor.white.withAlphaComponent(0.3).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor
        ]
        shimmerLayer.locations = [0.0, 0.5, 1.0]
        shimmerLayer.masksToBounds = true
    }

    // MARK: - Configure

    func configure(viewModel: CShimmerViewModel, superview: UIView? = nil, animated: Bool = true) {
        guard let superview = superview ?? self.superview else { return }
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
        configureContent(viewModel: viewModel, animated: animated)
        applyCurrentProperties()

        propertiesCancellable = viewModel.properties
            .receiveOnMain()
            .sink { [weak self] _ in
                self?.applyCurrentProperties()
            }

        variablesCancellable = viewModel.variablesChanged
            .receiveOnMain()
            .sink { [weak self] _ in
                self?.applyCurrentProperties()
            }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        if contentView.layer.mask === fadeMask {
            // The band follows the shimmer's size.
            if contentView.bounds.size != fadeMaskSize { startFade() }
        } else if shimmerLayer.superlayer != nil {
            // Update frame/radius without restarting the animation.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shimmerLayer.frame = contentView.bounds
            shimmerLayer.cornerRadius = contentView.layer.cornerRadius
            CATransaction.commit()
            if contentView.bounds.size != contentMaskSize { updateContentMask() }
        } else if isShimmerAnimating || (viewModel != nil && contentView.bounds.size != .zero) {
            // Deferred start: shimmer was requested while bounds were still zero.
            applyCurrentProperties()
        }
    }

    // MARK: - Properties

    private func applyCurrentProperties() {
        guard let vm = viewModel else { return }
        let props = vm.currentProperties

        let shouldAnimate: Bool
        if let expr = props.isAnimating {
            shouldAnimate = vm.resolvePropertyToBool(expr) ?? true
        } else {
            shouldAnimate = true
        }

        if shouldAnimate && !isShimmerAnimating {
            startShimmerAnimation()
        } else if !shouldAnimate && isShimmerAnimating {
            stopShimmerAnimation()
        } else if isShimmerAnimating && sweepsContentOnly && props.effect != .fade {
            // The children may have changed with the variables.
            DispatchQueue.main.async { [weak self] in self?.updateContentMask() }
        }
    }

    // MARK: - Shimmer Animation

    private func startShimmerAnimation() {
        guard let vm = viewModel else { return }
        guard contentView.bounds.size != .zero else { return }
        let props = vm.currentProperties
        if props.effect == .fade {
            startFade()
            isShimmerAnimating = true
            return
        }
        let duration = props.duration ?? 1.5
        let direction = props.direction ?? .leftToRight

        switch direction {
        case .leftToRight:
            shimmerLayer.startPoint = CGPoint(x: 0, y: 0.5)
            shimmerLayer.endPoint = CGPoint(x: 1, y: 0.5)
        case .rightToLeft:
            shimmerLayer.startPoint = CGPoint(x: 1, y: 0.5)
            shimmerLayer.endPoint = CGPoint(x: 0, y: 0.5)
        case .topToBottom:
            shimmerLayer.startPoint = CGPoint(x: 0.5, y: 0)
            shimmerLayer.endPoint = CGPoint(x: 0.5, y: 1)
        }

        shimmerLayer.frame = contentView.bounds
        shimmerLayer.cornerRadius = contentView.layer.cornerRadius
        if shimmerLayer.superlayer == nil {
            contentView.layer.addSublayer(shimmerLayer)
        }

        // Animate locations to sweep the highlight band across.
        let animation = CABasicAnimation(keyPath: "locations")
        animation.fromValue = [-1.0, -0.5, 0.0]
        animation.toValue = [1.0, 1.5, 2.0]
        animation.duration = duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        shimmerLayer.add(animation, forKey: "shimmer")

        isShimmerAnimating = true
        updateContentMask()
    }

    /// `effect: fade` (shimmer.md, Effect): the content view's mask is a gradient,
    /// opaque but for a transparent band (alpha 1, 1, 0, 1, 1), that moves by
    /// twice the shimmer's length per pass, its centre from half a length before
    /// the start edge to half a length past the end. Only the children's own
    /// pixels fade; nothing is drawn between them. One repeating layer animation
    /// on `position`: with it removed the mask's model place keeps the band
    /// outside, so the shapes show at full opacity at rest.
    private func startFade() {
        guard let props = viewModel?.currentProperties else { return }
        let size = contentView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let vertical = props.direction == .topToBottom
        let length = vertical ? size.height : size.width
        let band = CGFloat(max(0.01, props.bandWidth ?? 1))
        // Half the mask, in lengths: at least 1.5 (the band's centre runs from -0.5 to 1.5),
        // and wide enough that the band's ends never leave the mask.
        let half = max(1.5, 1 + band / 2)
        let a = (half - band / 2) / (2 * half), b = (half + band / 2) / (2 * half)
        let opaque = UIColor.black.cgColor, clear = UIColor.black.withAlphaComponent(0).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.colors = [opaque, opaque, clear, opaque, opaque]
        fadeMask.locations = [0, NSNumber(value: Double(a)), 0.5, NSNumber(value: Double(b)), 1]
        fadeMask.startPoint = vertical ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = vertical ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 1, y: 0.5)
        fadeMask.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        fadeMask.bounds = vertical ? CGRect(x: 0, y: 0, width: size.width, height: 2 * half * length) : CGRect(x: 0, y: 0, width: 2 * half * length, height: size.height)
        // At rest: the band ends at the start edge.
        let rest = -band / 2 * length
        fadeMask.position = vertical ? CGPoint(x: size.width / 2, y: rest) : CGPoint(x: props.direction == .rightToLeft ? length - rest : rest, y: size.height / 2)
        CATransaction.commit()
        contentView.layer.mask = fadeMask
        fadeMaskSize = size

        var from = -0.5 * length, to = 1.5 * length
        if props.direction == .rightToLeft { (from, to) = (length - from, length - to) }
        let move = CABasicAnimation(keyPath: vertical ? "position.y" : "position.x")
        move.fromValue = from
        move.toValue = to
        move.duration = props.duration ?? 1.5
        move.timingFunction = CAMediaTimingFunction(name: {
            switch props.curve ?? .linear {
            case .linear: return .linear
            case .easeIn: return .easeIn
            case .easeOut: return .easeOut
            case .easeInOut: return .easeInEaseOut
            }
        }())
        move.repeatCount = .infinity
        fadeMask.add(move, forKey: "shimmerFade")
    }

    /// The target the sweep lights; `content` masks it by the children's own
    /// pixels (shimmer.md, Target).
    var sweepsContentOnly: Bool { viewModel?.currentProperties.target == .content }

    /// `target: content`: draws the children (without the sweep) into the
    /// mask of the sweep, so empty space between them stays plain.
    func updateContentMask() {
        guard sweepsContentOnly, contentView.bounds.width > 0, contentView.bounds.height > 0 else {
            shimmerLayer.mask = nil
            contentMaskSize = .zero
            return
        }
        let bounds = contentView.bounds
        let wasShown = shimmerLayer.isHidden
        shimmerLayer.isHidden = true
        let format = UIGraphicsImageRendererFormat()
        format.scale = window?.screen.scale ?? traitCollection.displayScale
        format.opaque = false
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { ctx in
            for child in contentView.subviews where !child.isHidden && child.alpha > 0 {
                ctx.cgContext.saveGState()
                ctx.cgContext.translateBy(x: child.frame.minX, y: child.frame.minY)
                child.layer.render(in: ctx.cgContext)
                ctx.cgContext.restoreGState()
            }
        }
        shimmerLayer.isHidden = wasShown
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentMask.frame = CGRect(origin: .zero, size: bounds.size)
        contentMask.contents = image.cgImage
        contentMask.contentsScale = format.scale
        CATransaction.commit()
        shimmerLayer.mask = contentMask
        contentMaskSize = bounds.size
    }

    private func stopShimmerAnimation() {
        fadeMask.removeAnimation(forKey: "shimmerFade")
        if contentView.layer.mask === fadeMask { contentView.layer.mask = nil }
        fadeMaskSize = .zero
        shimmerLayer.removeAnimation(forKey: "shimmer")
        shimmerLayer.removeFromSuperlayer()
        isShimmerAnimating = false
    }

    // MARK: - Content (Children)

    private func configureContent(viewModel: CShimmerViewModel, animated: Bool = false) {
        let children = viewModel.component.children

        for child in children {
            if trackedChildren[child.id] != nil { continue }

            let result = viewModel.service.renderComponent(
                child,
                superview: contentView,
                parentPath: viewModel.componentPath,
                parentVariableStore: viewModel.variableStore
            )
            trackedChildren[child.id] = (result.view, typeName(for: result.type))
        }
    }

    private func typeName(for ctype: DSL.Model.Component.CType) -> String {
        switch ctype {
        case .key(let key): return key.rawValue
        case .custom(let name): return name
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

        shimmerLayer.cornerRadius = contentView.layer.cornerRadius
    }
}

// MARK: - StreamingUpdatable

extension CShimmerView: StreamingUpdatable {

    @discardableResult
    func streamingUpdate(
        component: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentVariableStore: VariableStoreProtocol,
        componentPath: String,
        animated: Bool
    ) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CShimmerViewModel(
                  component: entity,
                  service: service,
                  componentPath: componentPath,
                  parentVariableStore: parentVariableStore
              ) else { return nil }

        stopShimmerAnimation()
        self.viewModel = vm
        bindStyle(vm.style, animation: vm.animation)
        configureContent(viewModel: vm, animated: animated)
        applyCurrentProperties()

        propertiesCancellable = vm.properties
            .receiveOnMain()
            .sink { [weak self] _ in
                self?.applyCurrentProperties()
            }
        variablesCancellable = vm.variablesChanged
            .receiveOnMain()
            .sink { [weak self] _ in
                self?.applyCurrentProperties()
            }
        return vm
    }
}
