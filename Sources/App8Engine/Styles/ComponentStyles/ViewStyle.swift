import UIKit

extension DSL.Model.Style {

    protocol BaseStyleProtocol {
        var contentMode: View.ContentMode? { get }
        var material: Material? { get }
        var alpha: CGFloat? { get }
        var transform: View.Transform? { get }
        var blendMode: View.BlendMode? { get }
        var glassAppearance: GlassAppearance? { get }
    }
}

extension DSL.Model.Style.BaseStyleProtocol {
    /// Only view and image styles carry a blend mode; every other style
    /// composites normally.
    var blendMode: DSL.Model.Style.View.BlendMode? { nil }
    /// Only view styles pin glass; every other style's glass is adaptive.
    var glassAppearance: DSL.Model.Style.GlassAppearance? { nil }
}

extension DSL.Model.Style {

    struct View: Decodable, BaseStyleProtocol, StylePointerResolvable, CustomDecodable {

        private(set) var contentMode: ContentMode?
        @Wrapped var material: Material?
        @Alpha private(set) var alpha: CGFloat? = nil
        private(set) var transform: Transform?
        private(set) var blendMode: BlendMode?
        /// Adaptive glass: `auto` (default) follows the content behind, `light` / `dark` pin it.
        private(set) var glassAppearance: GlassAppearance?
        /// stackView only: insets of the arranged subviews (`top`, `leading`, `bottom`, `trailing`).
        private(set) var layoutMargins: LayoutMargins?

        /// `view` only: the content fades out towards these edges (styles.md, "Edge Fade"). Since 0.7.26.
        private(set) var edgeFade: EdgeFade?

        /// `view` only: shapes cut out of the view, its material, shadow and
        /// children (styles.md, "Cutouts"). Since 0.7.27.
        private(set) var cutouts: [Cutout]?

        struct Cutout: Decodable, Sendable {
            enum Shape: String, Decodable, Sendable { case circle, rect }
            var shape: Shape = .rect
            /// Numbers or expressions, in the view's points.
            var x: AnyCodableValue?
            var y: AnyCodableValue?
            var width: AnyCodableValue?
            var height: AnyCodableValue?
            var corner: AnyCodableValue?

            private enum CodingKeys: String, CodingKey { case shape, x, y, width, height, corner }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                shape = ((try? c.decodeIfPresent(Shape.self, forKey: .shape)) ?? nil) ?? .rect
                x = try? c.decodeIfPresent(AnyCodableValue.self, forKey: .x)
                y = try? c.decodeIfPresent(AnyCodableValue.self, forKey: .y)
                width = try? c.decodeIfPresent(AnyCodableValue.self, forKey: .width)
                height = try? c.decodeIfPresent(AnyCodableValue.self, forKey: .height)
                corner = try? c.decodeIfPresent(AnyCodableValue.self, forKey: .corner)
            }

            /// The cut in the view's coordinates, with numbers from `number`
            /// (an expression's value); nil when it has no size.
            func path(number: (AnyCodableValue?) -> CGFloat?) -> UIBezierPath? {
                let rect = CGRect(x: number(x) ?? 0, y: number(y) ?? 0, width: number(width) ?? 0, height: number(height) ?? 0)
                guard rect.width > 0, rect.height > 0 else { return nil }
                switch shape {
                case .circle: return UIBezierPath(ovalIn: rect)
                case .rect: return UIBezierPath(roundedRect: rect, cornerRadius: min(max(0, number(corner) ?? 0), min(rect.width, rect.height) / 2))
                }
            }
        }

        struct EdgeFade: Decodable, Sendable {
            var top: Side?
            var bottom: Side?
            var leading: Side?
            var trailing: Side?

            struct Side: Decodable, Sendable {
                /// Points over which the content goes from clear to opaque.
                let length: CGFloat
                /// Clear points between the edge and the fade.
                let inset: CGFloat?
                /// Start from the safe area instead of the edge. Default true.
                let safeArea: Bool?
            }
        }

        struct LayoutMargins: Decodable, Sendable, Equatable {
            var top: CGFloat?
            var leading: CGFloat?
            var bottom: CGFloat?
            var trailing: CGFloat?

            var directional: NSDirectionalEdgeInsets {
                NSDirectionalEdgeInsets(top: top ?? 0, leading: leading ?? 0, bottom: bottom ?? 0, trailing: trailing ?? 0)
            }
        }

        static func decode<CodingKeys: CodingKey>(fromContainer container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) throws -> Self {
            if container.contains(key) {
                return try container.decode(Self.self, forKey: key)
            } else {
                return .init()
            }
        }
        
        mutating func resolveStylePointers(resolver: (String) -> (any DSL.Model.Style.Entity)?) {
            _material.resolvePointer(type: .key(.material), resolver: resolver)
        }

        func isResolved() -> Bool {
            material?.isResolved() ?? false
        }

        func unresolvedPointerIds() -> [String] {
            _material.unresolvedPointerIds()
        }

        /// Transform for animations (translateY, scale, rotation)
        struct Transform: Decodable, Sendable {
            let translateY: CGFloat?
            let scale: CGFloat?
            let rotation: CGFloat?  // Rotation in degrees

            var affineTransform: CGAffineTransform {
                var t = CGAffineTransform.identity
                if let translateY {
                    t = t.translatedBy(x: 0, y: translateY)
                }
                if let scale {
                    t = t.scaledBy(x: scale, y: scale)
                }
                if let rotation {
                    t = t.rotated(by: rotation * .pi / 180)  // Convert degrees to radians
                }
                return t
            }
        }

        /// How the view composites with what's rendered beneath it (the
        /// Figma / CSS `mix-blend-mode` set). Applied as the layer's
        /// `compositingFilter`; `normal` clears it.
        enum BlendMode: String, SafeEnumCodable, Sendable {
            case normal
            case multiply
            case screen
            case overlay
            case darken
            case lighten
            case colorDodge
            case colorBurn
            case softLight
            case hardLight
            case difference
            case exclusion
            case hue
            case saturation
            case color
            case luminosity

            static var unknownCase: Self { .normal }

            /// Core Image compositing filter name, nil for `normal`.
            var compositingFilter: String? {
                switch self {
                case .normal: return nil
                case .multiply: return "multiplyBlendMode"
                case .screen: return "screenBlendMode"
                case .overlay: return "overlayBlendMode"
                case .darken: return "darkenBlendMode"
                case .lighten: return "lightenBlendMode"
                case .colorDodge: return "colorDodgeBlendMode"
                case .colorBurn: return "colorBurnBlendMode"
                case .softLight: return "softLightBlendMode"
                case .hardLight: return "hardLightBlendMode"
                case .difference: return "differenceBlendMode"
                case .exclusion: return "exclusionBlendMode"
                case .hue: return "hueBlendMode"
                case .saturation: return "saturationBlendMode"
                case .color: return "colorBlendMode"
                case .luminosity: return "luminosityBlendMode"
                }
            }
        }

        enum ContentMode: String, Decodable, MappedCodableBridge {
            typealias MappedValue = UIView.ContentMode
            static var mappedKeyPath: KeyPath<Self, MappedValue> { \.ui }
            
            case scaleToFill
            case scaleAspectFit
            case scaleAspectFill
            case redraw
            case center
            case top
            case bottom
            case left
            case right
            case topLeft
            case topRight
            case bottomLeft
            case bottomRight
            
            var ui: UIView.ContentMode {
                switch self {
                case .scaleToFill: return .scaleToFill
                case .scaleAspectFit: return .scaleAspectFit
                case .scaleAspectFill: return .scaleAspectFill
                case .redraw: return .redraw
                case .center: return .center
                case .top: return .top
                case .bottom: return .bottom
                case .left: return .left
                case .right: return .right
                case .topLeft: return .topLeft
                case .topRight: return .topRight
                case .bottomLeft: return .bottomLeft
                case .bottomRight: return .bottomRight
                }
            }
            
            init(_ mappedValue: MappedValue) {
                switch mappedValue {
                case .scaleToFill:
                    self = .scaleToFill
                case .scaleAspectFit:
                    self = .scaleAspectFit
                case .scaleAspectFill:
                    self = .scaleAspectFill
                case .redraw:
                    self = .redraw
                case .center:
                    self = .center
                case .top:
                    self = .top
                case .bottom:
                    self = .bottom
                case .left:
                    self = .left
                case .right:
                    self = .right
                case .topLeft:
                    self = .topLeft
                case .topRight:
                    self = .topRight
                case .bottomLeft:
                    self = .bottomLeft
                case .bottomRight:
                    self = .bottomRight
                @unknown default:
                    self = .scaleAspectFit
                }
            }
        }
    }
}

extension DSL.Model.Style.View: DSL.Model.Style.AlphaExpressionHolder {
    var alphaSlot: DSL.Model.Style.Alpha {
        get { _alpha }
        set { _alpha = newValue }
    }
}
