import UIKit

extension DSL.Model.Style {

    struct Corner: Decodable {
        typealias Entity = ConcreteEntity<Self>

        let radius: Radius
        let curve: Curve
        /// The rounded corners; the others stay square. Nil: all four.
        var corners: Set<Position>?

        enum Position: String, Decodable { case topLeft, topRight, bottomLeft, bottomRight }

        init(radius: Radius, curve: Curve) {
            self.radius = radius
            self.curve = curve
        }

        private enum CodingKeys: String, CodingKey { case radius, curve, corners }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            radius = try c.decode(Radius.self, forKey: .radius)
            // `curve` is optional — defaults to circular (the capsule shorthand
            // and simple radii rarely need to specify it).
            curve = try c.decodeIfPresent(Curve.self, forKey: .curve) ?? .circular
            let named = try c.decodeIfPresent([FailableDecodable<Position>].self, forKey: .corners)?.resolve()
            corners = named.map(Set.init)
        }

        private func has(_ position: Position) -> Bool { corners?.contains(position) ?? true }

        var mask: CACornerMask {
            var mask: CACornerMask = []
            if has(.topLeft) { mask.insert(.layerMinXMinYCorner) }
            if has(.topRight) { mask.insert(.layerMaxXMinYCorner) }
            if has(.bottomLeft) { mask.insert(.layerMinXMaxYCorner) }
            if has(.bottomRight) { mask.insert(.layerMaxXMaxYCorner) }
            return mask
        }

        /// A rectangle with `radius` at the rounded corners only.
        func path(in rect: CGRect, radius: CGFloat) -> CGPath {
            let r = max(0, min(radius, min(rect.width, rect.height) / 2))
            guard corners != nil else { return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil) }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            for (position, corner, next) in [
                (Position.topRight, CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY)),
                (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY)),
                (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)),
                (.topLeft, CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY)),
            ] {
                path.addArc(tangent1End: corner, tangent2End: next, radius: has(position) ? r : 0)
            }
            path.closeSubpath()
            return path
        }

        static var none: Corner {
            .init(radius: .fixed(0), curve: .circular)
        }

        /// Resolve the corner radius for a concrete layer/view size.
        func resolvedRadius(in size: CGSize) -> CGFloat {
            radius.resolved(in: size)
        }

        /// Map to an iOS 26 `UICornerConfiguration`, used for `UIGlassEffect`
        /// views so the glass renders its own contoured edge instead of being
        /// hard-clipped by a CALayer mask. `capsule` (and any fraction ≥ 0.5)
        /// becomes a size-scaling capsule; everything else is a fixed radius.
        @available(iOS 26.0, *)
        func uiCornerConfiguration(in size: CGSize) -> UICornerConfiguration {
            if corners != nil {
                let r = UICornerRadius(floatLiteral: Double(resolvedRadius(in: size)))
                return .corners(
                    topLeftRadius: has(.topLeft) ? r : 0, topRightRadius: has(.topRight) ? r : 0,
                    bottomLeftRadius: has(.bottomLeft) ? r : 0, bottomRightRadius: has(.bottomRight) ? r : 0)
            }
            switch radius {
            case .capsule:
                return .capsule()
            case .fraction(let f) where f >= 0.5:
                return .capsule()
            default:
                // A fixed point radius; UICornerRadius is ExpressibleByFloatLiteral.
                return .corners(radius: UICornerRadius(floatLiteral: Double(resolvedRadius(in: size))))
            }
        }

        enum Curve: String, SafeEnumCodable {
            case circular, continuous
            static var unknownCase: Self { .circular }
            var ca: CALayerCornerCurve {
                switch self {
                case .circular: return .circular
                case .continuous: return .continuous
                }
            }
        }

        /// Corner radius — either an absolute point value or a fraction of the
        /// view's smaller dimension. A fraction stays correct under resize, so
        /// `0.5` always yields a perfect circle/capsule regardless of size.
        ///
        /// DSL forms:
        /// - bare number — `"radius": 12` → fixed points
        /// - percent string — `"radius": "50%"` → fraction (0.5)
        /// - keyed object — `"radius": { "type": "fraction", "value": 0.5 }`
        enum Radius: Decodable {
            /// Absolute radius in points.
            case fixed(CGFloat)
            /// Fraction of `min(width, height)`. `0.5` = full circle.
            case fraction(CGFloat)
            /// Pill shape: `min(width, height) / 2`, scaling with the view. The
            /// natural fit for the iOS 26 glass capsule (see `uiCornerConfiguration`).
            case capsule

            /// True when the resolved value depends on the view's size and so
            /// must be re-applied on every layout pass.
            var isRelative: Bool {
                switch self {
                case .fraction, .capsule: return true
                case .fixed: return false
                }
            }

            func resolved(in size: CGSize) -> CGFloat {
                switch self {
                case .fixed(let value):
                    return max(0, value)
                case .fraction(let fraction):
                    return max(0, min(size.width, size.height) * fraction)
                case .capsule:
                    return max(0, min(size.width, size.height) / 2)
                }
            }

            private enum CodingKeys: String, CodingKey { case type, value }
            private enum RadiusType: String, Decodable { case fixed, fraction, capsule }

            init(from decoder: any Decoder) throws {
                if let single = try? decoder.singleValueContainer() {
                    // Shorthand: bare number → fixed points.
                    if let number = try? single.decode(CGFloat.self) {
                        self = .fixed(number)
                        return
                    }
                    if let string = try? single.decode(String.self) {
                        // Shorthand: "capsule" → pill shape.
                        if string == "capsule" {
                            self = .capsule
                            return
                        }
                        // Shorthand: "50%" → fraction of the smaller dimension.
                        if string.hasSuffix("%"), let percent = Double(string.dropLast()) {
                            self = .fraction(CGFloat(percent) / 100)
                            return
                        }
                    }
                }
                // Keyed form: { "type": "fixed" | "fraction" | "capsule", "value": N }
                let container = try decoder.container(keyedBy: CodingKeys.self)
                let type = try container.decode(RadiusType.self, forKey: .type)
                switch type {
                case .capsule:  self = .capsule
                case .fixed:    self = .fixed(try container.decode(CGFloat.self, forKey: .value))
                case .fraction: self = .fraction(try container.decode(CGFloat.self, forKey: .value))
                }
            }
        }
    }
}

extension CALayer {

    /// Apply a corner style, resolving a `fraction` radius against this layer's
    /// current `bounds`. Callers must re-invoke this after the layer is resized
    /// — the engine does this from `layoutSubviews` (see `MaterialView`).
    func apply(cornerStyle: DSL.Model.Style.Corner) {
        apply(cornerStyle: cornerStyle, in: bounds.size)
    }

    /// Apply a corner style, resolving a `fraction` radius against an explicit
    /// `size`. Used when the layer's own `bounds` are not yet up to date for
    /// the current layout pass (e.g. a layer nested below the component view —
    /// see `App8BaseView.layoutSubviews`).
    func apply(cornerStyle: DSL.Model.Style.Corner, in size: CGSize) {
        let radius = cornerStyle.resolvedRadius(in: size)
        masksToBounds = radius > 0
        cornerRadius = radius
        cornerCurve = cornerStyle.curve.ca
        maskedCorners = cornerStyle.mask
    }
}
