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

        struct Properties: Decodable, Sendable {
            /// Whether shimmer animation is active. Expression: "{{isLoading}}"
            let isAnimating: String?
            /// Duration of one shimmer pass in seconds. Default: 1.5
            let duration: Double?
            /// Shimmer direction. Default: leftToRight
            let direction: Direction?
            /// What the sweep lights. Default: box
            let target: Target?

            private enum CodingKeys: String, CodingKey {
                case isAnimating, duration, direction, target
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                isAnimating = try c.decodeScalarOrExpressionIfPresent(forKey: .isAnimating)
                duration = try c.decodeIfPresent(Double.self, forKey: .duration)
                direction = try c.decodeIfPresent(Direction.self, forKey: .direction)
                target = (try? c.decodeIfPresent(Target.self, forKey: .target)) ?? nil
            }
        }
    }
}
