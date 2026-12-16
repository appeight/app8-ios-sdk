import UIKit

extension DSL.Model {

    public struct Layout: Decodable, Sendable {
        var width: Dimension?
        var height: Dimension?
        var leading: Dimension?
        var trailing: Dimension?
        var top: Dimension?
        var bottom: Dimension?
        var ignoresSafeArea: Bool?
        @SafeOptionalArrayDecodable
        var constraints: [Constraint]? = nil
        /// Per-axis content hugging priorities. Only specified axes are applied;
        /// unspecified axes preserve UIKit defaults (e.g. UILabel's vertical hugging).
        var contentHuggingPriority: AxisPriority?
        /// Per-axis content compression resistance priorities. Only specified axes are applied.
        var contentCompressionResistancePriority: AxisPriority?

        static var fillSuperview: Layout {
            return Layout(
                width: nil, height: nil,
                leading: .fixed(0), trailing: .fixed(0),
                top: .fixed(0), bottom: .fixed(0),
                ignoresSafeArea: nil, constraints: [],
                contentHuggingPriority: nil,
                contentCompressionResistancePriority: nil
            )
        }

        /// Constraints whose `constant` is an expression (layout.md, "Live constants").
        var hasLiveConstants: Bool { constraints?.contains { $0.constantExpression != nil } ?? false }

        /// Set on a layout re-sent because only live constants changed: how the
        /// change animates (nil: at once). Not part of the JSON.
        var liveConstantChange: LiveConstantChange? = nil

        struct LiveConstantChange: Decodable, Sendable {
            let animation: DSL.Model.Animation.Inline?
        }

        /// The layout with each live constant worked out by `resolve`; a value
        /// that does not resolve keeps the last one (0 at first).
        func resolvingConstants(_ resolve: (String) -> CGFloat?) -> Layout {
            var copy = self
            copy.constraints = constraints?.map { c in
                guard let expression = c.constantExpression else { return c }
                var resolved = c
                if let value = resolve(expression), value.isFinite { resolved.constant = Float(value) }
                return resolved
            }
            return copy
        }

        /// The live constants' values, to tell a change.
        var liveConstantValues: [Float?] { (constraints ?? []).filter { $0.constantExpression != nil }.map(\.constant) }

        /// True when the layout object carries no positioning or sizing information.
        /// An empty `{}` JSON object decodes to this state and should behave like `nil`.
        var isEmpty: Bool {
            width == nil && height == nil &&
            leading == nil && trailing == nil &&
            top == nil && bottom == nil &&
            ignoresSafeArea == nil &&
            (constraints ?? []).isEmpty &&
            contentHuggingPriority == nil &&
            contentCompressionResistancePriority == nil
        }
        
        enum Dimension: Decodable {
            case fixed(Float), fraction(Float), expression(String)

            private enum CodingKeys: String, CodingKey {
                case type, value
            }

            private enum DimensionType: String, Decodable {
                case fixed, fraction, expression
            }

            init(from decoder: any Decoder) throws {
                // Shorthand: bare number → fixed.
                if let container = try? decoder.singleValueContainer(),
                   let floatValue = try? container.decode(Float.self) {
                    self = .fixed(floatValue)
                    return
                }

                // Shorthand: bare "{{...}}" string → expression.
                if let container = try? decoder.singleValueContainer(),
                   let stringValue = try? container.decode(String.self),
                   stringValue.contains("{{") {
                    self = .expression(stringValue)
                    return
                }

                // Shorthand: "80%" → fraction of the superview (layout.md, "Relative Dimensions").
                if let container = try? decoder.singleValueContainer(),
                   let stringValue = try? container.decode(String.self).trimmingCharacters(in: .whitespaces),
                   stringValue.hasSuffix("%"), let percent = Float(stringValue.dropLast()) {
                    self = .fraction(percent / 100)
                    return
                }

                let container = try decoder.container(keyedBy: CodingKeys.self)
                let type = try container.decode(DimensionType.self, forKey: .type)

                switch type {
                case .fixed:
                    let value = try container.decode(Float.self, forKey: .value)
                    self = .fixed(value)
                case .fraction:
                    let value = try container.decode(Float.self, forKey: .value)
                    self = .fraction(value)
                case .expression:
                    let value = try container.decode(String.self, forKey: .value)
                    self = .expression(value)
                }
            }
        }
    }
}

extension DSL.Model.Layout {

    /// A single constraint. When `target` is omitted, `type` must be `.width` or
    /// `.height` and the constraint applies to the view itself (e.g. a min-height clamp).
    public struct Constraint: Decodable, Sendable {
        let type: Attribute
        let target: Target?
        var attribute: Attribute?
        var constant: Float?
        var multiplier: Float?
        /// Relation between the two sides. Tiny field name (`op`) chosen for LLM-generated DSL.
        var op: Relation?
        /// Priority for the resulting NSLayoutConstraint. Reuses the same
        /// `PriorityValue` decoder as `contentHuggingPriority`.
        var priority: PriorityValue?
        /// `constant` as an expression, followed live (layout.md, "Live
        /// constants"; 0.7.27). `constant` holds its latest value.
        var constantExpression: String?
        /// `constant: { "value": …, "animation": … }`: how a change of the
        /// expression's value animates. None: it applies at once.
        var constantAnimation: DSL.Model.Animation?

        private enum CodingKeys: String, CodingKey { case type, target, attribute, constant, multiplier, op, priority }
        private enum ValueKeys: String, CodingKey { case value, animation }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = try c.decode(Attribute.self, forKey: .type)
            target = try c.decodeIfPresent(Target.self, forKey: .target)
            attribute = try c.decodeIfPresent(Attribute.self, forKey: .attribute)
            multiplier = try c.decodeIfPresent(Float.self, forKey: .multiplier)
            op = try c.decodeIfPresent(Relation.self, forKey: .op)
            priority = try c.decodeIfPresent(PriorityValue.self, forKey: .priority)
            guard c.contains(.constant) else { return }
            if let number = try? c.decode(Float.self, forKey: .constant) {
                constant = number
            } else if let text = try? c.decode(String.self, forKey: .constant) {
                guard text.contains("{{") else {
                    throw DecodingError.dataCorruptedError(forKey: .constant, in: c, debugDescription: "constant: a number or an expression")
                }
                constantExpression = text
            } else if let wrapped = try? c.nestedContainer(keyedBy: ValueKeys.self, forKey: .constant) {
                if let number = try? wrapped.decode(Float.self, forKey: .value) {
                    constant = number
                } else if let text = try? wrapped.decode(String.self, forKey: .value), text.contains("{{") {
                    constantExpression = text
                }
                constantAnimation = try? wrapped.decodeIfPresent(DSL.Model.Animation.self, forKey: .animation)
            }
        }

        enum Attribute: String, Decodable {
            case leading, trailing, top, bottom, centerX, centerY, width, height
        }

        /// Decodes from `"="` (default if omitted), `"<="`, `">="`.
        public enum Relation: String, Decodable, Sendable {
            case equal = "="
            case lessThanOrEqual = "<="
            case greaterThanOrEqual = ">="
        }

        enum Target: Decodable {
            case superview, sibling(String), keyboard, selfView
            /// Safe-area layout guide. `nil` anchors to the superview's safe area
            /// (`"safeArea"`); a non-nil id anchors to the safe area of the sibling
            /// component with that id (`"safeArea(headerBar)"`).
            case safeArea(String?)

            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                let targetString = try container.decode(String.self)
                switch targetString.lowercased() {
                case "superview":
                    self = .superview
                case "keyboard":
                    self = .keyboard
                case "safearea":
                    self = .safeArea(nil)
                case "self":
                    self = .selfView
                default:
                    if let siblingId = Self.wrappedId(in: targetString, keyword: "safearea") {
                        self = .safeArea(siblingId)
                    } else if let siblingId = Self.wrappedId(in: targetString, keyword: "sibling") {
                        // `sibling(<id>)` is the documented form; a bare id works too.
                        self = .sibling(siblingId)
                    } else {
                        self = .sibling(targetString)
                    }
                }
            }

            /// Parses the `<keyword>(<id>)` form (`safeArea(header)`,
            /// `sibling(title)`). The keyword is matched case-insensitively; the
            /// inner id is returned verbatim because sibling ids are case-sensitive.
            /// Returns `nil` for any other string.
            private static func wrappedId(in raw: String, keyword: String) -> String? {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                guard trimmed.lowercased().hasPrefix(keyword + "("),
                      trimmed.hasSuffix(")") else { return nil }
                let start = trimmed.index(trimmed.startIndex, offsetBy: keyword.count + 1)
                let end = trimmed.index(before: trimmed.endIndex)
                let id = trimmed[start..<end].trimmingCharacters(in: .whitespaces)
                return id.isEmpty ? nil : id
            }
        }
    }
}

// MARK: - Content priority

extension DSL.Model.Layout {

    /// Per-axis content priority. Either axis may be nil — only specified axes
    /// are applied to the view.
    public struct AxisPriority: Decodable, Sendable, Equatable {
        let h: PriorityValue?
        let v: PriorityValue?
    }

    /// Decodes from either a named priority (`"defaultHigh"`) or a raw `Float` (e.g. `749`).
    public enum PriorityValue: Decodable, Sendable, Equatable {
        case named(Named)
        case custom(Float)

        public enum Named: String, Decodable, Sendable {
            case required
            case defaultHigh
            case defaultLow
            case fittingSizeLevel
            case dragThatCanResizeScene
            case sceneSizeStayPut
            case dragThatCannotResizeScene
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let f = try? c.decode(Float.self) {
                self = .custom(f)
                return
            }
            if let s = try? c.decode(String.self), let n = Named(rawValue: s) {
                self = .named(n)
                return
            }
            throw DecodingError.dataCorruptedError(
                in: c,
                debugDescription: "Expected a named priority string or a numeric Float"
            )
        }

        var ui: UILayoutPriority {
            switch self {
            case .custom(let f):
                return UILayoutPriority(f)
            case .named(let n):
                switch n {
                case .required:                   return .required
                case .defaultHigh:                return .defaultHigh
                case .defaultLow:                 return .defaultLow
                case .fittingSizeLevel:           return .fittingSizeLevel
                case .dragThatCanResizeScene:     return .dragThatCanResizeScene
                case .sceneSizeStayPut:           return .sceneSizeStayPut
                case .dragThatCannotResizeScene:  return .dragThatCannotResizeScene
                }
            }
        }
    }
}

