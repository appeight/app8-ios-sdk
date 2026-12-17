extension DSL.Model.Component {

    struct Label {
        typealias C = Content<Label.Properties, DSL.Model.Style.Label>
        typealias Entity = ConcreteEntity<C>

        struct Properties: Decodable {
            /// Either a plain literal or `{"$i18n": "key"}` for a localised lookup.
            /// See `LocalizedString` for the decoding rules.
            let text: LocalizedString
            /// Dynamic background color — accepts the bare expression form or
            /// the wrapped `{ value, animation }` form for per-property animation.
            let backgroundColor: DSL.Model.AnimatedValue<String>?
            /// Dynamic visibility — supports expressions like "{{!isChecked}}"
            let isHidden: String?
            /// Number of lines (0 = unlimited)
            let numberOfLines: Int?
            /// Per-character-range style overrides on top of the base text style.
            /// Used for inline rich text (e.g. a swashed first letter, a colored
            /// keyword inside a sentence) without splitting into sibling labels.
            let spans: [Span]?

            private enum CodingKeys: String, CodingKey {
                case text, backgroundColor, isHidden, numberOfLines, spans
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                text = try c.decodeIfPresent(LocalizedString.self, forKey: .text) ?? .literal("")
                backgroundColor = try c.decodeIfPresent(DSL.Model.AnimatedValue<String>.self, forKey: .backgroundColor)
                isHidden = c.decodeFlagIfPresent(forKey: .isHidden)
                numberOfLines = try c.decodeIfPresent(Int.self, forKey: .numberOfLines)
                spans = try c.decodeIfPresent([Span].self, forKey: .spans)
            }

            /// Inline style override for a character range on a label, or an
            /// inline symbol (`symbol` set).
            ///
            /// Range spans: `from` is inclusive, `to` is exclusive. Indices are
            /// UTF-16 offsets — for ASCII / BMP-only text these match
            /// `text.count`. Out-of-range indices are clamped silently at
            /// render time.
            ///
            /// Symbol spans: an SF Symbol drawn in the line of text before the
            /// UTF-16 offset `at` (default: the end), at `scale` × the point
            /// size of the font there, centred on its cap height, in `color`
            /// or the text's color, in `weight` or the font's weight
            /// (app8-dsl `components/label.md`, "Inline symbols").
            struct Span: Decodable {
                let from: Int?
                let to: Int?
                let fontFamily: String?
                let color: String?
                /// SF Symbol name; may be an expression. Empty draws nothing.
                let symbol: String?
                let at: Int?
                let scale: Double?
                let weight: DSL.Model.Style.Font.Weight?
                /// Space between the symbol and a character it touches, in em.
                let spacing: Double?
                /// Pair kerning in the span's range (styles.md, Kerning). Since 0.7.27.
                var kerning: DSL.Model.Style.TextModel.Kerning? = nil
                /// Range spans: the weight and style of the text in the range (0.7.27).
                var fontWeight: DSL.Model.Style.Font.Weight? = nil
                var fontStyle: FontStyle? = nil
                /// A symbol's vertical placement (label.md, Inline symbols). Since 0.7.27.
                var align: SymbolAlign? = nil

                enum SymbolAlign: String, SafeEnumCodable, Sendable {
                    /// Centred on the cap height in a frame of the image's size (default).
                    case capHeight
                    /// UIKit's own: the attachment's bounds left unset, so the
                    /// image's size, baseline and alignment insets place it.
                    case baseline
                    static var unknownCase: Self { .capHeight }
                }

                enum FontStyle: String, SafeEnumCodable, Sendable {
                    case normal, italic
                    static var unknownCase: Self { .normal }
                }

                init(from: Int? = nil, to: Int? = nil, fontFamily: String? = nil, color: String? = nil,
                     symbol: String? = nil, at: Int? = nil, scale: Double? = nil, weight: DSL.Model.Style.Font.Weight? = nil, spacing: Double? = nil) {
                    self.from = from
                    self.to = to
                    self.fontFamily = fontFamily
                    self.color = color
                    self.symbol = symbol
                    self.at = at
                    self.scale = scale
                    self.weight = weight
                    self.spacing = spacing
                }

                private enum CodingKeys: String, CodingKey {
                    case from, to, fontFamily, color, symbol, at, scale, weight, spacing, kerning, fontWeight, fontStyle, align
                }

                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
                    if symbol == nil {
                        // A range span: both ends are required, as before.
                        from = try c.decode(Int.self, forKey: .from)
                        to = try c.decode(Int.self, forKey: .to)
                    } else {
                        from = try c.decodeIfPresent(Int.self, forKey: .from)
                        to = try c.decodeIfPresent(Int.self, forKey: .to)
                    }
                    fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily)
                    color = try c.decodeIfPresent(String.self, forKey: .color)
                    at = try c.decodeIfPresent(Int.self, forKey: .at)
                    scale = try c.decodeIfPresent(Double.self, forKey: .scale)
                    weight = try? c.decodeIfPresent(DSL.Model.Style.Font.Weight.self, forKey: .weight)
                    spacing = try c.decodeIfPresent(Double.self, forKey: .spacing)
                    kerning = (try? c.decodeIfPresent(DSL.Model.Style.TextModel.Kerning.self, forKey: .kerning)) ?? nil
                    fontWeight = (try? c.decodeIfPresent(DSL.Model.Style.Font.Weight.self, forKey: .fontWeight)) ?? nil
                    fontStyle = (try? c.decodeIfPresent(FontStyle.self, forKey: .fontStyle)) ?? nil
                    align = (try? c.decodeIfPresent(SymbolAlign.self, forKey: .align)) ?? nil
                }

                var isSymbol: Bool { symbol != nil }
            }
        }
    }
}
