//
//  CStackViewDSL.swift
//  App8Engine
//

import Foundation

extension DSL.Model.Component {

    struct StackView {

        typealias Entity = ConcreteEntity<C>

        typealias C = Content<StackView.Properties, Style.View>

        struct Properties: CustomDecodable {
            /// Stack axis: "horizontal" | "vertical" (default: "vertical")
            private(set) var axis: String?

            /// Spacing between arranged subviews
            private(set) var spacing: CGFloat?

            /// Alignment: "fill" | "center" | "top" | "bottom" | "leading" | "trailing"
            private(set) var alignment: String?

            /// Distribution: "fill" | "fillEqually" | "fillProportionally" | "equalSpacing" | "equalCentering"
            private(set) var distribution: String?

            /// Background color as a hex string, e.g. "#F2F2F7"
            private(set) var backgroundColor: String?

            /// Corner radius for the background
            private(set) var cornerRadius: CGFloat?

            /// Horizontal stacks: start a new line when the next child does not
            /// fit (stack-view.md, "Wrapping"). Since 0.7.25.
            private(set) var wrap: Bool?

            /// Wrapping stacks: points between lines (default: `spacing`).
            private(set) var lineSpacing: CGFloat?

            /// Wrapping stacks: where each line sits along the axis:
            /// "leading" | "center" | "trailing" (default: "leading").
            private(set) var lineAlignment: String?

            static func decode<CodingKeys: CodingKey>(fromContainer container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) throws -> Self {
                if container.contains(key) {
                    return try container.decode(Self.self, forKey: key)
                } else {
                    return .init()
                }
            }
        }
    }
}
