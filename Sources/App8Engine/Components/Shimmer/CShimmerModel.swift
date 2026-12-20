//
//  CShimmerModel.swift
//  App8Engine
//

import Foundation

extension DSL.Model.Component {

    struct Shimmer {
        typealias C = Content<Shimmer.Properties, DSL.Model.Style.View>
        typealias Entity = ConcreteEntity<C>

        enum Direction: String, Decodable, Sendable {
            case leftToRight, rightToLeft, topToBottom
        }

        /// What the sweep lights (shimmer.md, Target). Since 0.7.27.
        enum Target: String, SafeEnumCodable, Sendable {
            /// The whole box, empty space between the children included (default).
            case box
            /// Only the children's own pixels.
            case content
            static var unknownCase: Self { .box }
        }

        /// How the sweep shows (shimmer.md, Effect). Since 0.7.27.
        enum Effect: String, SafeEnumCodable, Sendable {
            /// A white band over the box or the children (default).
            case highlight
            /// The children's own pixels fade out in a moving band; nothing is drawn between them.
            case fade
            static var unknownCase: Self { .highlight }
        }

        /// The band's pace over one pass (animations.md curve names).
        enum Curve: String, SafeEnumCodable, Sendable {
            case linear, easeIn, easeOut, easeInOut
            static var unknownCase: Self { .linear }
        }

        struct Properties: Decodable, Sendable {
            /// Whether shimmer animation is active. Expression: "{{isLoading}}"
            let isAnimating: String?
            /// Duration of one shimmer pass in seconds. Default: 1.5
            let duration: Double?
            /// Shimmer direction. Default: leftToRight
            let direction: Direction?
            /// What the sweep lights. Default: box
            let target: Target?
            /// How the sweep shows. Default: highlight
            let effect: Effect?
            /// The band's pace over one pass. Default: linear
            let curve: Curve?
            /// The band, from where the fade starts to where it ends, as a share of the
            /// shimmer's width (height for topToBottom). Default: 1
            let bandWidth: Double?

            private enum CodingKeys: String, CodingKey {
                case isAnimating, duration, direction, target, effect, curve, bandWidth
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                isAnimating = try c.decodeScalarOrExpressionIfPresent(forKey: .isAnimating)
                duration = try c.decodeIfPresent(Double.self, forKey: .duration)
                direction = try c.decodeIfPresent(Direction.self, forKey: .direction)
                target = (try? c.decodeIfPresent(Target.self, forKey: .target)) ?? nil
                effect = (try? c.decodeIfPresent(Effect.self, forKey: .effect)) ?? nil
                curve = (try? c.decodeIfPresent(Curve.self, forKey: .curve)) ?? nil
                bandWidth = (try? c.decodeIfPresent(Double.self, forKey: .bandWidth)) ?? nil
            }
        }
    }
}
