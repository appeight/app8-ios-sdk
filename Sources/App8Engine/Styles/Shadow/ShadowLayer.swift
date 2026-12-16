import UIKit

extension DSL.Model.Style.Shadow {

    final class MaterialLayer: CALayer {

        let ownStyle: DSL.Model.Style.Shadow
        let cornerStyle: DSL.Model.Style.Corner?
        /// Shapes cut out of the view (styles.md, Cutouts): the shadow is cast
        /// by the shape without them.
        var cutoutPath: CGPath? {
            didSet { setNeedsLayout() }
        }
        private weak var env: UITraitEnvironment?

        // MARK: - Lifecycle

        @MainActor
        init(style: DSL.Model.Style.Shadow, cornerStyle: DSL.Model.Style.Corner?, env: UITraitEnvironment) {
            self.ownStyle = style
            self.cornerStyle = cornerStyle
            self.env = env
            super.init()
            commonInit()
            applyContentScales()
        }

        override init(layer: Any) {
            if let src = layer as? MaterialLayer {
                self.ownStyle = src.ownStyle
                self.cornerStyle = src.cornerStyle
                self.env = src.env
            } else {
                self.ownStyle = DSL.Model.Style.Shadow(UIColor.clear, 0)
                self.cornerStyle = nil
                self.env = nil
            }
            super.init(layer: layer)
            applyContentScales()
            setNeedsLayout()
        }

        required init?(coder: NSCoder) { nil }

        // MARK: - Build

        private func commonInit() {
            needsDisplayOnBoundsChange = true

            if ownStyle.layers.count == 1 {
                configureShadow(on: self, from: ownStyle.layers[0])
            } else {
                for shadowLayer in ownStyle.layers {
                    let sublayer = CALayer()
                    configureShadow(on: sublayer, from: shadowLayer)
                    addSublayer(sublayer)
                }
            }

            setNeedsLayout()
        }

        private func configureShadow(on layer: CALayer, from shadowDef: DSL.Model.Style.Shadow.Layer) {
            let resolvedColor: UIColor
            if let env = env {
                resolvedColor = shadowDef.color.ui.resolvedColor(with: env.traitCollection)
            } else {
                resolvedColor = shadowDef.color.ui
            }

            layer.shadowColor = resolvedColor.cgColor
            layer.shadowRadius = shadowDef.radius
            layer.shadowOffset = shadowDef.offset.cgSize
            layer.shadowOpacity = Float(shadowDef.opacity)
            // No backgroundColor: the shadow is cast from `shadowPath` (set in
            // layoutSublayers), so the layer itself paints nothing. A shadow
            // style never paints the shape in the shadow color; that would hide
            // translucent fills and any fill listed before the shadow.
        }

        // MARK: - Scale

        private func resolvedScaleFromHierarchy() -> CGFloat {
            var L: CALayer? = self
            while let layer = L {
                let s = layer.contentsScale
                if s > 0 {
                    preferredContentsScale = s
                    return s
                }
                L = layer.superlayer
            }
            return 2.0
        }

        var preferredContentsScale: CGFloat? = nil

        private func applyContentScales() {
            let scale = preferredContentsScale ?? resolvedScaleFromHierarchy()
            contentsScale = scale
            sublayers?.forEach { $0.contentsScale = scale }
        }

        // MARK: - Layout

        override func layoutSublayers() {
            super.layoutSublayers()
            guard bounds.width > 0, bounds.height > 0 else { return }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            let radius = cornerStyle?.resolvedRadius(in: bounds.size) ?? 0
            var path = (cornerStyle ?? .none).path(in: bounds, radius: radius)
            if let cutoutPath { path = path.subtracting(cutoutPath) }

            if ownStyle.layers.count == 1 {
                shadowPath = path
            } else {
                for (index, sublayer) in (sublayers ?? []).enumerated() {
                    sublayer.frame = bounds
                    sublayer.shadowPath = path
                    sublayer.zPosition = CGFloat(index)
                }
            }

            CATransaction.commit()

            applyContentScales()
        }
    }
}
