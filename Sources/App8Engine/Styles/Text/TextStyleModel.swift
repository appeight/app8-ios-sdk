import UIKit

extension DSL.Model.Style {

    struct TextModel: Decodable, StylePointerResolvable {
        let fontSize: CGFloat
        let fontWeight: Font.Weight?
        let alignment: Alignment?
        let lineHeight: LineHeight?
        let letterSpacing: LetterSpacing?
        /// `none` switches the font's pair kerning off (styles.md, Kerning). Since 0.7.27.
        let kerning: Kerning?
        let numberOfLines: Int?

        /// How text is truncated/wrapped when it overflows. Defaults to UIKit's
        /// behavior (`.byTruncatingTail`) when omitted.
        let lineBreakMode: LineBreakMode?
        /// Draws a single underline under the text.
        let underline: Bool?
        /// Draws a single strikethrough line through the text.
        let strikethrough: Bool?

        /// Shrinks the font to fit the label's width instead of truncating.
        /// Most effective with a constrained `numberOfLines` (e.g. 1).
        let adjustsFontSizeToFitWidth: Bool?

        /// Smallest multiple of the font size autoshrink may use (0–1).
        /// Only consulted when `adjustsFontSizeToFitWidth` is true; without it
        /// UILabel won't shrink at all. Defaults to 0.5 when omitted.
        let minimumScaleFactor: CGFloat?

        /// Flat shortcut for a registered font's PostScript name. Wins over
        /// `font.family.displayName` when set. Use this for simple "just give
        /// me this exact custom font" cases; use `font` when the DSL needs to
        /// describe a full family (foundry, license, faces, variable axes).
        let fontFamily: String?

        @Wrapped var color: Color.Themed?
        @Wrapped var font: DSL.Model.Style.Font?

        /// A shadow that follows the glyphs (styles.md, Text shadow). Since 0.7.27.
        var shadow: GlyphShadow?

        mutating func resolveStylePointers(resolver: (String) -> (any DSL.Model.Style.Entity)?) {
            _color.resolvePointer(type: .key(.color), resolver: resolver)
            _font.resolvePointer(type: .key(.font), resolver: resolver)
            shadow?.layer?.resolveStylePointers(resolver: resolver)
        }
        
        func isResolved() -> Bool {
            return [
                color?.isResolved() ?? false,
                font.isNotNil
            ].allSatisfy { $0 }
        }

        func unresolvedPointerIds() -> [String] {
            _color.unresolvedPointerIds() + _font.unresolvedPointerIds()
        }
        
        struct LineHeight: Decodable {
            let type: `Type`
            let value: CGFloat
            /// Where a `fixed` line's leading goes (styles.md, Leading, 0.7.27):
            /// `split` (default) half above and half below the glyphs, `above`
            /// all of it above them, as UIKit draws a fixed line height.
            var leading: Leading? = nil

            enum Leading: String, SafeEnumCodable, Sendable {
                case split, above
                static var unknownCase: Self { .split }
            }

            private enum CodingKeys: String, CodingKey { case type, value, leading }

            init(type: `Type`, value: CGFloat, leading: Leading? = nil) {
                self.type = type
                self.value = value
                self.leading = leading
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                type = try c.decode(`Type`.self, forKey: .type)
                value = try c.decode(CGFloat.self, forKey: .value)
                leading = (try? c.decodeIfPresent(Leading.self, forKey: .leading)) ?? nil
            }

            enum `Type`: String, Decodable {
                case auto
                case multiplier
                case fontSizeFraction
                case fixed
                case interLineSpacing
            }
        }

        enum Kerning: String, SafeEnumCodable, Sendable {
            case auto, none
            static var unknownCase: Self { .auto }
        }

        /// The `.kern` to set: a fixed letter spacing wins; `kerning: none`
        /// without one is 0, which switches pair kerning off; nil leaves the
        /// font's kerning on.
        var kernValue: CGFloat? {
            if let letterSpacing, letterSpacing.type == .fixed { return letterSpacing.value }
            return kerning == DSL.Model.Style.TextModel.Kerning.none ? 0 : nil
        }

        struct LetterSpacing: Decodable {
            let type: `Type`
            let value: CGFloat

            enum `Type`: String, Decodable {
                case auto
                case fixed
            }

            init(type: `Type`, value: CGFloat) {
                self.type = type
                self.value = value
            }

            private enum CodingKeys: String, CodingKey { case type, value }

            init(from decoder: any Decoder) throws {
                // Shorthand: a bare number is fixed letter spacing in points
                // (`"letterSpacing": -1.5` ⇒ `{ "type": "fixed", "value": -1.5 }`).
                if let single = try? decoder.singleValueContainer(),
                   let number = try? single.decode(CGFloat.self) {
                    self.type = .fixed
                    self.value = number
                    return
                }
                // Object form: `{ "type": "fixed" | "auto", "value": <number> }`.
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.type = try c.decode(`Type`.self, forKey: .type)
                self.value = (try c.decodeIfPresent(CGFloat.self, forKey: .value)) ?? 0
            }
        }

        enum Alignment: Int, Codable {
            case left, center, right, justified, natural

            /// Authors write the documented names (`"center"`); the raw
            /// `NSTextAlignment` integer is still accepted.
            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let name = try? container.decode(String.self) {
                    switch name {
                    case "left": self = .left
                    case "center": self = .center
                    case "right": self = .right
                    case "justified": self = .justified
                    case "natural": self = .natural
                    default:
                        throw DecodingError.dataCorruptedError(
                            in: container, debugDescription: "Unknown text alignment '\(name)'")
                    }
                    return
                }
                let raw = try container.decode(Int.self)
                guard let value = Alignment(rawValue: raw) else {
                    throw DecodingError.dataCorruptedError(
                        in: container, debugDescription: "Unknown text alignment \(raw)")
                }
                self = value
            }
        }

        /// Author-facing line-break modes mapped to `NSLineBreakMode`.
        enum LineBreakMode: String, Decodable {
            case wordWrap, charWrap, clip
            case truncateHead, truncateTail, truncateMiddle

            var ui: NSLineBreakMode {
                switch self {
                case .wordWrap:        return .byWordWrapping
                case .charWrap:        return .byCharWrapping
                case .clip:            return .byClipping
                case .truncateHead:    return .byTruncatingHead
                case .truncateTail:    return .byTruncatingTail
                case .truncateMiddle:  return .byTruncatingMiddle
                }
            }
        }
    }
}

extension DSL.Model.Style.TextModel {

    /// Resolves the UIFont for this text style. Lookup order:
    /// 1. `fontFamily` (PostScript name) — exact name registered with the process font manager.
    /// 2. `font.family.displayName` when `isSystemFont == false`.
    /// 3. Fallback: `UIFont.systemFont(ofSize:weight:)` using `fontWeight`.
    func resolveUIFont() -> UIFont {
        let weight = fontWeight?.uiFontWeight ?? .regular
        if let name = fontFamily, let custom = UIFont(name: name, size: fontSize) {
            return custom
        }
        if let family = font?.family, family.isSystemFont == false,
           let custom = UIFont(name: family.displayName, size: fontSize) {
            return custom
        }
        return UIFont.systemFont(ofSize: fontSize, weight: weight)
    }
}

extension DSL.Model.Style {
    /// `shadow` on text and symbols (styles.md, Text shadow, 0.7.27): the
    /// fields of a shadow layer, as one layer or a list (its first layer
    /// counts). Lenient: anything else is no shadow.
    struct GlyphShadow: Decodable, Sendable {
        var layer: Shadow.Layer?

        init(from decoder: any Decoder) throws {
            if let one = try? Shadow.Layer(from: decoder) {
                layer = one
            } else {
                layer = (try? Shadow(from: decoder))?.layers.first
            }
        }

        /// Sets `layer`'s shadow on a view's layer: drawn from what the view
        /// draws, so it follows the glyphs of a label or the shape of a symbol.
        @MainActor
        static func apply(_ shadow: Shadow.Layer?, to layer: CALayer) {
            guard let shadow else {
                layer.shadowOpacity = 0
                return
            }
            layer.shadowPath = nil
            layer.shadowColor = shadow.color.ui.cgColor
            layer.shadowRadius = shadow.radius
            layer.shadowOffset = shadow.offset.cgSize
            layer.shadowOpacity = Float(max(0, min(1, shadow.opacity)))
        }
    }
}
