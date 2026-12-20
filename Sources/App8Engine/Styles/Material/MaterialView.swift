import UIKit

final class MaterialView: UIView {

    private typealias Fill = DSL.Model.Style.Fill
    private typealias Outline = DSL.Model.Style.Outline
    private typealias Shadow = DSL.Model.Style.Shadow
    private typealias VisualEffect = DSL.Model.Style.VisualEffect
    private typealias Material = DSL.Model.Style.Material

    /// Tracked layer with its type key for diffing
    private struct TrackedLayer {
        weak var layer: CALayer?
        let typeKey: DSL.Model.Style.SType.Key
    }

    /// Tracked view with its type key for diffing
    private struct TrackedView {
        weak var view: UIView?
        let typeKey: DSL.Model.Style.SType.Key
        /// iOS 26 `UIGlassEffect` view — its corner is driven by
        /// `cornerConfiguration`, not a CALayer mask.
        var isGlass: Bool = false
        /// Container glass — the owning view's content is hosted inside this
        /// effect view's `contentView`.
        var isContainerGlass: Bool = false
        /// `glass: normal` on any iOS: adapts to its backdrop (clear glass does not).
        var isRegularGlass: Bool = false
        /// The glass `tint` (styles.md, Glass tint).
        var tint: UIColor? = nil
    }

    private var trackedLayers: [TrackedLayer] = []

    /// Shapes cut out of the owner (styles.md, Cutouts), in this view's
    /// coordinates: the shadows are cast by the shape without them.
    var cutoutPath: CGPath? {
        didSet {
            for tracked in trackedLayers {
                (tracked.layer as? DSL.Model.Style.Shadow.MaterialLayer)?.cutoutPath = cutoutPath
            }
        }
    }

    /// Loads image fills (styles.md, Image Fill). Owners that know their
    /// engine set it; others use the engine that started last.
    weak var imageFillLoader: ImageFillLoading? {
        didSet { reloadImageFills() }
    }
    /// The loader of the engine that started last, for materials whose owner
    /// has no engine at hand (section cards, tab bars).
    static weak var defaultImageFillLoader: ImageFillLoading?

    private var effectiveImageFillLoader: ImageFillLoading? { imageFillLoader ?? Self.defaultImageFillLoader }

    /// The image fill layers, bottom to top (tests).
    var imageFillLayers: [ImageFillLayer] { trackedLayers.compactMap { $0.layer as? ImageFillLayer } }

    private func reloadImageFills() {
        for layer in imageFillLayers { layer.update(fill: layer.fill, loader: effectiveImageFillLoader) }
    }
    private var trackedViews: [TrackedView] = []

    // MARK: - Adaptive glass (styles.md, glassAppearance)

    /// How the material's glass looks: `auto` follows the content behind it
    /// (iOS 26: the system glass does; earlier: a light or dark blur chosen from
    /// the sampled backdrop), `light` / `dark` pin it.
    var glassAppearance: DSL.Model.Style.GlassAppearance = .auto {
        didSet { applyGlassAppearance() }
    }
    /// Below iOS 26: whether the backdrop last read as dark (nil: not sampled yet).
    private var sampledDark: Bool?
    private var sampleTimer: Timer?

    private var hasGlass: Bool { trackedViews.contains { $0.isRegularGlass } }

    private func applyGlassAppearance() {
        for tracked in trackedViews where tracked.isGlass || tracked.isRegularGlass {
            guard let v = tracked.view as? UIVisualEffectView else { continue }
            if #available(iOS 26.0, *) {
                // The system glass adapts to what is behind it whatever the
                // interface style: a pinned one gets a light or dark tint.
                v.overrideUserInterfaceStyle = glassAppearance.interfaceStyle
                if glassAppearance != .auto || appliedPin != .auto {
                    let glass = UIGlassEffect(style: .regular)
                    glass.isInteractive = tracked.isContainerGlass
                    switch glassAppearance {
                    case .dark: glass.tintColor = UIColor(white: 0.08, alpha: 0.62)
                    case .light: glass.tintColor = UIColor(white: 1, alpha: 0.7)
                    case .auto: break
                    }
                    // The author's tint wins over the pin's.
                    if let tint = tracked.tint { glass.tintColor = tint }
                    GlassGroupView.setEffect(glass, on: v)
                }
            } else {
                guard tracked.isRegularGlass else { continue }
                let dark: Bool
                switch glassAppearance {
                case .light: dark = false
                case .dark: dark = true
                case .auto: dark = sampledDark ?? (traitCollection.userInterfaceStyle == .dark)
                }
                v.effect = UIBlurEffect(style: dark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
            }
        }
        appliedPin = glassAppearance
        updateBackdropSampling()
    }
    /// The pin the glass views were last drawn with (to drop a tint when it goes back to auto).
    private var appliedPin: DSL.Model.Style.GlassAppearance = .auto

    private func updateBackdropSampling() {
        var needed = false
        if #unavailable(iOS 26.0) { needed = glassAppearance == .auto && window != nil && hasGlass }
        if needed, sampleTimer == nil {
            sampleTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sampleBackdrop() }
            }
            sampleBackdrop()
        } else if !needed {
            sampleTimer?.invalidate()
            sampleTimer = nil
        }
    }

    private func sampleBackdrop() {
        // The owning component (its glass and its content) is left out of the sample.
        guard let l = BackdropLuminance.sample(behind: superview ?? self) else { return }
        let next = BackdropLuminance.nextDark(current: sampledDark, luminance: l)
        guard next != sampledDark else { return }
        let first = sampledDark == nil
        sampledDark = next
        if first {
            applyGlassAppearance()
        } else {
            UIView.transition(with: self, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.applyGlassAppearance()
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateBackdropSampling()
        if trackedViews.contains(where: { $0.isGlass && !$0.isContainerGlass }) { setNeedsLayout() }
    }

    /// The container glass effect view, if the current material declares one.
    /// The owning component reparents its `contentView` into this view's
    /// `contentView` so children render inside the glass.
    var containerGlassEffectView: UIVisualEffectView? {
        for tracked in trackedViews where tracked.isContainerGlass {
            if let v = tracked.view as? UIVisualEffectView { return v }
        }
        return nil
    }

    /// Classify a visual-effect style as iOS 26 glass / container glass.
    private static func glassInfo(_ style: DSL.Model.Style.`Any`) -> (isGlass: Bool, isContainer: Bool, isRegular: Bool) {
        guard let entity: VisualEffect.Entity = style.asConcreteEntity(),
              let glass = entity.content.glass else { return (false, false, false) }
        let regular = entity.content.blur == nil && glass == .normal
        if #available(iOS 26.0, *) {
            return (true, entity.content.container == true, regular)
        }
        return (false, false, regular)
    }

    /// Corner of the current material, kept so a `fraction` radius can be
    /// re-resolved against the real bounds on every layout pass.
    private var cornerStyleForLayout: DSL.Model.Style.Corner?

    override func layoutSubviews() {
        super.layoutSubviews()
        // A CALayer doesn't autoresize, so the fill's geometry is set by hand —
        // and *how* it's set must match how the host is resizing, or the fill
        // visibly lags/leads the view:
        //   • Direct, per-frame resize (dragging a sheet, static layout): snap to
        //     `bounds` with actions disabled — no independent implicit animation.
        //   • Animated resize (a sheet settling between detents): replay the host's
        //     *exact* bounds animation — spring physics and all — onto the fill so
        //     it resizes in perfect sync. Approximating the curve (e.g. a spring's
        //     settling duration as an ease) is what makes it trail.
        // (Style/appearance animations go through `update`/`apply`, not here.)
        let hostResize = layer.animation(forKey: "bounds.size") as? CABasicAnimation
                      ?? layer.animation(forKey: "bounds") as? CABasicAnimation

        CATransaction.begin()
        CATransaction.setDisableActions(true)   // we add explicit animations, never implicit ones
        defer { CATransaction.commit() }

        for tracked in trackedLayers {
            setGeometry(of: tracked.layer, mirroring: hostResize)
        }
        for tracked in trackedViews {
            // Glass drawn by a group (styles.md, Glass that merges) is placed by it.
            if tracked.isGlass, !tracked.isContainerGlass, let glass = tracked.view as? UIVisualEffectView,
               let group = GlassGroupView.group(for: self) {
                group.adopt(glass, owner: self)
                continue
            }
            if let view = tracked.view, view.superview !== self, !(view is GlassGroupView) {
                // Out of a group that is gone: back to its owner.
                insertSubview(view, at: 0)
                view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                view.isHidden = false
                view.alpha = 1
                if let glass = view as? UIVisualEffectView { GlassGroupView.restoreHeldEffect(of: glass) }
            }
            setGeometry(of: tracked.view?.layer, mirroring: hostResize)
        }
        // Re-resolve a size-dependent (fraction) corner now that bounds are known.
        // Outline / shadow layers self-resolve in their own `layoutSublayers`;
        // only flat fill layers and visual-effect views need an explicit re-apply.
        if let cornerStyle = cornerStyleForLayout, cornerStyle.radius.isRelative {
            for tracked in trackedLayers where tracked.typeKey == .fill {
                tracked.layer?.apply(cornerStyle: cornerStyle)
            }
            for tracked in trackedViews where tracked.typeKey == .visualEffect {
                if #available(iOS 26.0, *), tracked.isGlass, let v = tracked.view as? UIVisualEffectView {
                    v.cornerConfiguration = cornerStyle.uiCornerConfiguration(in: v.bounds.size)
                } else {
                    tracked.view?.layer.apply(cornerStyle: cornerStyle)
                }
            }
        }
    }

    private static let fillBoundsKey = "app8.fill.bounds"
    private static let fillPositionKey = "app8.fill.position"

    /// Pin `sublayer` to `bounds`. When the host is mid-resize-animation, replay a
    /// copy of that animation onto the sublayer's bounds + position (centre) so it
    /// tracks the view exactly; `from` is read from the sublayer's live
    /// presentation so spring/additive encodings don't matter.
    private func setGeometry(of sublayer: CALayer?, mirroring hostResize: CABasicAnimation?) {
        guard let sublayer else { return }
        let fromSize = sublayer.presentation()?.bounds.size ?? sublayer.bounds.size
        sublayer.frame = bounds                 // model → final (actions disabled here)
        let toSize = bounds.size

        guard let hostResize, fromSize != toSize else {
            sublayer.removeAnimation(forKey: Self.fillBoundsKey)
            sublayer.removeAnimation(forKey: Self.fillPositionKey)
            return
        }
        if let boundsAnim = hostResize.copy() as? CABasicAnimation {
            boundsAnim.isAdditive = false
            boundsAnim.keyPath = "bounds"
            boundsAnim.fromValue = NSValue(cgRect: CGRect(origin: .zero, size: fromSize))
            boundsAnim.toValue = NSValue(cgRect: CGRect(origin: .zero, size: toSize))
            sublayer.add(boundsAnim, forKey: Self.fillBoundsKey)
        }
        if let positionAnim = hostResize.copy() as? CABasicAnimation {
            positionAnim.isAdditive = false
            positionAnim.keyPath = "position"
            positionAnim.fromValue = NSValue(cgPoint: CGPoint(x: fromSize.width / 2, y: fromSize.height / 2))
            positionAnim.toValue = NSValue(cgPoint: CGPoint(x: toSize.width / 2, y: toSize.height / 2))
            sublayer.add(positionAnim, forKey: Self.fillPositionKey)
        }
    }

    func applyLayoutFill() {
        removeAllTracked()

        let fillLayer = CALayer()
        fillLayer.backgroundColor = UIColor.black.withAlphaComponent(0.1).cgColor
        fillLayer.frame = bounds
        layer.addSublayer(fillLayer)
        trackedLayers.append(TrackedLayer(layer: fillLayer, typeKey: .fill))
    }

    func update(material: DSL.Model.Style.Material) {
        let cornerStyle = Self.cornerStyle(inMaterial: material)
        cornerStyleForLayout = cornerStyle?.content

        var expectedLayers: [(typeKey: DSL.Model.Style.SType.Key, style: DSL.Model.Style.`Any`)] = []
        for layerStyle in material.layers where !layerStyle.type.isKeyed(.corner) {
            guard case .key(let typeKey) = layerStyle.type else { continue }
            expectedLayers.append((typeKey, layerStyle))
        }

        var expectedCALayers: [(typeKey: DSL.Model.Style.SType.Key, style: DSL.Model.Style.`Any`)] = []
        var expectedUIViews: [(typeKey: DSL.Model.Style.SType.Key, style: DSL.Model.Style.`Any`)] = []
        // Stacking order: the array's order (later layers above earlier
        // ones), whether a layer is a CALayer (fill, outline, shadow) or a
        // view (visual effect, glass, nested material). A shadow is cast
        // behind the shape: shadows go under everything else, whatever their
        // place in the array (a shadow above a fill drew its blurred shape
        // over the fill; the web draws a box-shadow outside the box only).
        // Before, every view sat above every CALayer: a tint fill listed
        // after a blur was drawn under it and the blur washed it out (a 50%
        // black over a dark blur came out grey).
        let stacked = expectedLayers.filter { $0.typeKey == .shadow } + expectedLayers.filter { $0.typeKey != .shadow }
        var layerZ: [CGFloat] = []
        var viewZ: [CGFloat] = []
        for entry in stacked {
            switch entry.typeKey {
            case .shadow, .fill, .outline:
                layerZ.append(CGFloat(layerZ.count + viewZ.count))
                expectedCALayers.append(entry)
            case .visualEffect, .material:
                viewZ.append(CGFloat(layerZ.count + viewZ.count))
                expectedUIViews.append(entry)
            default:
                break
            }
        }

        updateCALayers(expected: expectedCALayers, cornerStyle: cornerStyle)
        updateUIViews(expected: expectedUIViews, cornerStyle: cornerStyle)

        for (index, tracked) in trackedLayers.enumerated() where index < layerZ.count {
            tracked.layer?.zPosition = layerZ[index]
        }
        for (index, tracked) in trackedViews.enumerated() where index < viewZ.count {
            tracked.view?.layer.zPosition = viewZ[index]
        }
    }

    /// The material's stacking order as type keys, bottom to top (tests).
    var stackedTypeKeys: [DSL.Model.Style.SType.Key] {
        let layers: [(CGFloat, DSL.Model.Style.SType.Key)] = trackedLayers.compactMap { t in t.layer.map { ($0.zPosition, t.typeKey) } }
        let views: [(CGFloat, DSL.Model.Style.SType.Key)] = trackedViews.compactMap { t in t.view.map { ($0.layer.zPosition, t.typeKey) } }
        return (layers + views).sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: - Diffing

    private func updateCALayers(
        expected: [(typeKey: DSL.Model.Style.SType.Key, style: DSL.Model.Style.`Any`)],
        cornerStyle: DSL.Model.Style.Corner.Entity?
    ) {
        for (index, entry) in expected.enumerated() {
            if index < trackedLayers.count, trackedLayers[index].typeKey == entry.typeKey {
                if let existingLayer = trackedLayers[index].layer {
                    if updateLayerInPlace(existingLayer, typeKey: entry.typeKey, style: entry.style, cornerStyle: cornerStyle) {
                        continue
                    }
                }
                // In-place update failed or layer was deallocated — replace
                trackedLayers[index].layer?.removeFromSuperlayer()
                if let newLayer = createCALayer(typeKey: entry.typeKey, style: entry.style, cornerStyle: cornerStyle) {
                    newLayer.frame = layer.bounds
                    layer.addSublayer(newLayer)
                    trackedLayers[index] = TrackedLayer(layer: newLayer, typeKey: entry.typeKey)
                }
            } else if index < trackedLayers.count {
                trackedLayers[index].layer?.removeFromSuperlayer()
                if let newLayer = createCALayer(typeKey: entry.typeKey, style: entry.style, cornerStyle: cornerStyle) {
                    newLayer.frame = layer.bounds
                    layer.addSublayer(newLayer)
                    trackedLayers[index] = TrackedLayer(layer: newLayer, typeKey: entry.typeKey)
                }
            } else {
                if let newLayer = createCALayer(typeKey: entry.typeKey, style: entry.style, cornerStyle: cornerStyle) {
                    newLayer.frame = layer.bounds
                    layer.addSublayer(newLayer)
                    trackedLayers.append(TrackedLayer(layer: newLayer, typeKey: entry.typeKey))
                }
            }
        }

        while trackedLayers.count > expected.count {
            trackedLayers.removeLast().layer?.removeFromSuperlayer()
        }
    }

    private func updateUIViews(
        expected: [(typeKey: DSL.Model.Style.SType.Key, style: DSL.Model.Style.`Any`)],
        cornerStyle: DSL.Model.Style.Corner.Entity?
    ) {
        for (index, entry) in expected.enumerated() {
            let canReuse = index < trackedViews.count
                && trackedViews[index].typeKey == entry.typeKey
                && trackedViews[index].view != nil

            if canReuse {
                // Reusing the existing view; nested materials still need recursive update.
                if entry.typeKey == .material,
                   let nestedMaterialView = trackedViews[index].view as? MaterialView,
                   let nestedMaterial: Material.Entity = entry.style.asConcreteEntity() {
                    nestedMaterialView.update(material: nestedMaterial.content)
                }
                if entry.typeKey == .visualEffect, let effect: VisualEffect.Entity = entry.style.asConcreteEntity(),
                   let view = trackedViews[index].view as? UIVisualEffectView {
                    let tint = effect.content.tint?.ui
                    if tint != trackedViews[index].tint {
                        trackedViews[index].tint = tint
                        Self.applyTint(tint, to: view)
                    }
                }
                continue
            } else if index < trackedViews.count {
                trackedViews[index].view?.removeFromSuperview()
                let newView = createUIView(typeKey: entry.typeKey, style: entry.style, cornerStyle: cornerStyle)
                if let newView {
                    newView.frame = bounds
                    insertSubview(newView, at: index)
                    let g = entry.typeKey == .visualEffect ? Self.glassInfo(entry.style) : (isGlass: false, isContainer: false, isRegular: false)
                    trackedViews[index] = TrackedView(view: newView, typeKey: entry.typeKey, isGlass: g.isGlass, isContainerGlass: g.isContainer, isRegularGlass: g.isRegular, tint: Self.tint(of: entry))
                }
            } else {
                let newView = createUIView(typeKey: entry.typeKey, style: entry.style, cornerStyle: cornerStyle)
                if let newView {
                    newView.frame = bounds
                    addSubview(newView)
                    let g = entry.typeKey == .visualEffect ? Self.glassInfo(entry.style) : (isGlass: false, isContainer: false, isRegular: false)
                    trackedViews.append(TrackedView(view: newView, typeKey: entry.typeKey, isGlass: g.isGlass, isContainerGlass: g.isContainer, isRegularGlass: g.isRegular, tint: Self.tint(of: entry)))
                }
            }
        }

        while trackedViews.count > expected.count {
            trackedViews.removeLast().view?.removeFromSuperview()
        }
    }

    // MARK: - In-Place Update

    /// Try to update a layer's properties in-place without recreating it.
    /// Returns true if the update succeeded. In-place updates participate in
    /// the surrounding `CATransaction` set up by `AnimationRunner.run`, so
    /// animatable CALayer keypaths (background color, gradient, shadow*,
    /// stroke color) animate with the configured duration and timing function.
    private func updateLayerInPlace(
        _ layer: CALayer,
        typeKey: DSL.Model.Style.SType.Key,
        style: DSL.Model.Style.`Any`,
        cornerStyle: DSL.Model.Style.Corner.Entity?
    ) -> Bool {
        switch typeKey {
        case .fill:
            guard let fillStyle: Fill.Entity = style.asConcreteEntity() else { return false }
            return updateFillLayerInPlace(layer, fill: fillStyle.content, cornerStyle: cornerStyle?.content)
        case .shadow:
            guard let shadowStyle: Shadow.Entity = style.asConcreteEntity(),
                  let shadowLayer = layer as? DSL.Model.Style.Shadow.MaterialLayer else { return false }
            return updateShadowLayerInPlace(shadowLayer, newStyle: shadowStyle.content)
        case .outline:
            guard let outlineStyle: Outline.Entity = style.asConcreteEntity(),
                  let outlineLayer = layer as? DSL.Model.Style.Outline.Layer else { return false }
            return updateOutlineLayerInPlace(outlineLayer, newStyle: outlineStyle.content)
        default:
            return false
        }
    }

    /// Animate-friendly shadow update. Mutates `shadow*` keypaths on the
    /// existing `Shadow.MaterialLayer` so the surrounding `CATransaction`
    /// drives the transition. Layer-count or hollow-flag changes can't be
    /// animated cleanly — those fall back to recreate.
    private func updateShadowLayerInPlace(
        _ shadowLayer: DSL.Model.Style.Shadow.MaterialLayer,
        newStyle: DSL.Model.Style.Shadow
    ) -> Bool {
        guard newStyle.layers.count == 1,
              shadowLayer.ownStyle.layers.count == 1,
              newStyle.layers[0].isHollow == shadowLayer.ownStyle.layers[0].isHollow else {
            return false
        }
        let def = newStyle.layers[0]
        let resolvedColor = def.color.ui.resolvedColor(with: traitCollection)
        shadowLayer.shadowColor = resolvedColor.cgColor
        shadowLayer.shadowRadius = def.radius
        shadowLayer.shadowOffset = def.offset.cgSize
        shadowLayer.shadowOpacity = Float(def.opacity)
        return true
    }

    /// Animate-friendly outline update. Updates the inner content layer's
    /// fill (solid → backgroundColor; gradient → CAGradientLayer keypaths).
    /// `lineWidth` and `position` changes alter the geometry path computed
    /// in `layoutSublayers` — those fall back to recreate.
    private func updateOutlineLayerInPlace(
        _ outlineLayer: DSL.Model.Style.Outline.Layer,
        newStyle: DSL.Model.Style.Outline
    ) -> Bool {
        guard newStyle.lineWidth == outlineLayer.ownStyle.lineWidth,
              newStyle.position == outlineLayer.ownStyle.position,
              let content = outlineLayer[.content] else {
            return false
        }
        if let solid = newStyle.fill.solid?.ui {
            content.backgroundColor = solid.resolvedColor(with: traitCollection).cgColor
            return true
        }
        if let gradient = newStyle.fill.gradient, let gradientLayer = content as? CAGradientLayer {
            gradientLayer.apply(gradient: gradient, in: self)
            return true
        }
        return false
    }

    /// Update fill layer colors in-place. Participates in the surrounding
    /// `CATransaction` so when the caller wraps this in `AnimationRunner.run`,
    /// background-color and gradient color/location changes animate with the
    /// configured duration and timing function. When the caller passes a
    /// `nil` animation, the surrounding transaction has actions disabled, so
    /// changes still apply instantaneously.
    private func updateFillLayerInPlace(_ layer: CALayer, fill: Fill, cornerStyle: DSL.Model.Style.Corner?) -> Bool {
        if fill.solid == nil, fill.gradient == nil, let image = fill.image {
            guard let imageLayer = layer as? ImageFillLayer else { return false }
            imageLayer.update(fill: image, loader: effectiveImageFillLoader)
            imageLayer.apply(cornerStyle: cornerStyle ?? .none)
            return true
        }
        if layer is ImageFillLayer { return false }
        if let solid = fill.solid?.ui {
            let resolvedColor = solid.resolvedColor(with: traitCollection)
            layer.backgroundColor = resolvedColor.cgColor
            if let cornerStyle {
                layer.apply(cornerStyle: cornerStyle)
            }
            return true
        } else if let gradient = fill.gradient, let gradientLayer = layer as? CAGradientLayer {
            gradientLayer.apply(gradient: gradient, in: self)
            if let cornerStyle {
                gradientLayer.apply(cornerStyle: cornerStyle)
            }
            return true
        }
        return false
    }

    // MARK: - Layer/View Creation

    private func createCALayer(
        typeKey: DSL.Model.Style.SType.Key,
        style: DSL.Model.Style.`Any`,
        cornerStyle: DSL.Model.Style.Corner.Entity?
    ) -> CALayer? {
        switch typeKey {
        case .fill:
            if let fillStyle: Fill.Entity = style.asConcreteEntity() {
                let made = Fill.LayerFactory.makeLayer(
                    style: fillStyle.content,
                    cornerStyle: cornerStyle?.content,
                    in: self
                )
                if let imageLayer = made as? ImageFillLayer {
                    imageLayer.update(fill: imageLayer.fill, loader: effectiveImageFillLoader)
                }
                return made
            }
        case .outline:
            if let outlineStyle: Outline.Entity = style.asConcreteEntity() {
                return Outline.Layer(
                    style: outlineStyle.content,
                    cornerStyle: cornerStyle?.content,
                    env: self
                )
            }
        case .shadow:
            if let shadowStyle: Shadow.Entity = style.asConcreteEntity() {
                return Shadow.MaterialLayer(
                    style: shadowStyle.content,
                    cornerStyle: cornerStyle?.content,
                    env: self
                )
            }
        default:
            break
        }
        return nil
    }

    private func createUIView(
        typeKey: DSL.Model.Style.SType.Key,
        style: DSL.Model.Style.`Any`,
        cornerStyle: DSL.Model.Style.Corner.Entity?
    ) -> UIView? {
        switch typeKey {
        case .visualEffect:
            if let effectStyle: VisualEffect.Entity = style.asConcreteEntity() {
                if let radius = effectStyle.content.blurRadius {
                    let view = RadiusBlurView(radius: radius, taper: effectStyle.content.taper)
                    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    if let cornerStyle { view.layer.apply(cornerStyle: cornerStyle.content) }
                    return view
                }
                return makeVisualEffectView(
                    style: effectStyle.content,
                    cornerStyle: cornerStyle?.content
                )
            }
        case .material:
            if let nestedMaterial: Material.Entity = style.asConcreteEntity() {
                let nestedView = MaterialView()
                nestedView.imageFillLoader = imageFillLoader
                nestedView.update(material: nestedMaterial.content)
                return nestedView
            }
        default:
            break
        }
        return nil
    }

    // MARK: - Cleanup

    private func removeAllTracked() {
        for tracked in trackedLayers {
            tracked.layer?.removeFromSuperlayer()
        }
        for tracked in trackedViews {
            tracked.view?.removeFromSuperview()
        }
        trackedLayers.removeAll()
        trackedViews.removeAll()
    }

    // MARK: - Utils

    private func makeVisualEffectView(
        style: DSL.Model.Style.VisualEffect,
        cornerStyle: DSL.Model.Style.Corner?
    ) -> UIVisualEffectView {
        if style.glassGroup == true {
            return GlassGroupView(spacing: style.spacing ?? 0)
        }
        let effect: UIVisualEffect
        var isGlass26 = false
        if let blur = style.blur {
            effect = UIBlurEffect(style: blur.uiBlurStyle)
        } else if style.glass != nil {
            if #available(iOS 26.0, *) {
                let glass = UIGlassEffect(style: .regular)
                // Container glass hosts interactive content, so make the glass
                // itself interactive (touch-responsive morph).
                glass.isInteractive = (style.container == true)
                effect = glass
                isGlass26 = true
            } else {
                effect = UIBlurEffect(style: .systemUltraThinMaterial)
            }
        } else {
            effect = UIBlurEffect(style: .regular)
        }

        let view = UIVisualEffectView(effect: effect)
        if style.glass != nil, style.blur == nil, let tint = style.tint?.ui { Self.applyTint(tint, to: view) }
        // UIVisualEffectView self-manages its layout and ignores the manual
        // `layer.frame` poke MaterialView applies to other tracked views, so it
        // would otherwise stay 0×0 and collapse any hosted content. Track the
        // MaterialView's bounds via autoresizing instead.
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if let cornerStyle {
            if #available(iOS 26.0, *), isGlass26 {
                // iOS 26 glass renders its own contoured corner via the view's
                // corner configuration — don't hard-clip the layer (which would
                // slice off the glass edge). Re-applied on resize in
                // layoutSubviews for size-relative radii.
                view.cornerConfiguration = cornerStyle.uiCornerConfiguration(in: view.bounds.size)
            } else {
                view.layer.apply(cornerStyle: cornerStyle)
                view.clipsToBounds = true
            }
        }
        return view
    }

    /// A glass layer's tint (nil for blurs and untinted glass).
    private static func tint(of entry: (typeKey: DSL.Model.Style.SType.Key, style: DSL.Model.Style.`Any`)) -> UIColor? {
        guard entry.typeKey == .visualEffect, let effect: VisualEffect.Entity = entry.style.asConcreteEntity(),
              effect.content.glass != nil, effect.content.blur == nil, effect.content.blurRadius == nil else { return nil }
        return effect.content.tint?.ui
    }

    /// The colour over the glass (styles.md, Glass tint). iOS 26: the glass
    /// effect's own `tintColor`, which the system blends into the glass the way
    /// a tinted system control is. Earlier iOS: a view of that colour at the
    /// bottom of the fallback blur's content, under any content hosted inside.
    static let tintViewTag = 0x7417

    static func applyTint(_ tint: UIColor?, to view: UIVisualEffectView) {
        // Glass a group holds back (styles.md, Glass that merges) has its effect there.
        if #available(iOS 26.0, *), let glass = (view.effect ?? GlassGroupView.heldEffect(of: view)) as? UIGlassEffect {
            guard glass.tintColor != tint else { return }
            let tinted = UIGlassEffect(style: .regular)
            tinted.isInteractive = glass.isInteractive
            tinted.tintColor = tint
            GlassGroupView.setEffect(tinted, on: view)
            return
        }
        let existing = view.contentView.viewWithTag(tintViewTag)
        guard let tint else { existing?.removeFromSuperview(); return }
        let overlay = existing ?? UIView()
        overlay.tag = tintViewTag
        overlay.isUserInteractionEnabled = false
        overlay.backgroundColor = tint
        overlay.frame = view.contentView.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if existing == nil { view.contentView.insertSubview(overlay, at: 0) }
    }

    static func cornerStyle(inMaterial material: DSL.Model.Style.Material) -> DSL.Model.Style.Corner.Entity? {
        return material.layers.first(where: { $0.type.isKeyed(.corner) })?.asConcreteEntity()
    }
}
