import UIKit

/// Inline symbols in label text (app8-dsl `components/label.md`, "Inline
/// symbols"): an SF Symbol drawn as part of a line of text, as a text
/// attachment, sized to the font at its position and centred on its cap
/// height. Android: `InlineSymbols.kt`; web renderer: `inline-spans.ts`.
enum InlineSymbols {

    /// A symbol span with its expressions resolved.
    struct Symbol: Equatable {
        /// SF Symbol name. Empty draws nothing.
        let name: String
        /// UTF-16 offset in the text the symbol goes before; nil = the end.
        let at: Int?
        /// The symbol's point size as a multiple of the font size there.
        let scale: CGFloat
        /// Overrides the text color at the position.
        let color: UIColor?
        /// Overrides the weight of the font at the position.
        let weight: UIImage.SymbolWeight?
        /// Space between the symbol and a character it touches, in em of
        /// the font size at its position.
        let spacing: CGFloat
        /// `align: "baseline"` (0.7.27): placed as UIKit places an image
        /// attachment with zero bounds, not centred on the cap height.
        let baseline: Bool

        init(name: String, at: Int? = nil, scale: CGFloat = 1, color: UIColor? = nil, weight: UIImage.SymbolWeight? = nil,
             spacing: CGFloat = InlineSymbols.defaultSpacing, baseline: Bool = false) {
            self.baseline = baseline
            self.name = name
            self.at = at
            self.scale = scale
            self.color = color
            self.weight = weight
            self.spacing = spacing
        }
    }

    /// U+2060 WORD JOINER: no line break between a symbol and the word it
    /// touches. Default-ignorable, so it draws nothing and has no width.
    static let wordJoiner = "\u{2060}"

    /// The default space between a symbol and a character it touches, in em.
    static let defaultSpacing: CGFloat = 0.25

    /// Reuses attachments between updates: `NSTextAttachment` compares by
    /// identity, so an unchanged text with new attachments would read as a
    /// changed one and the label would measure again on every variable
    /// update.
    final class Cache {
        private var entries: [String: NSTextAttachment] = [:]
        private var used: Set<String> = []

        func attachment(for key: String, make: () -> NSTextAttachment?) -> NSTextAttachment? {
            used.insert(key)
            if let hit = entries[key] { return hit }
            let made = make()
            entries[key] = made
            return made
        }

        /// Forgets the attachments the last build did not use.
        func endBuild() {
            entries = entries.filter { used.contains($0.key) }
            used.removeAll()
        }
    }

    /// Inserts `symbols` into `text`. Offsets count `text` as given (the
    /// caller applies range spans first, with their own offsets), clamped to
    /// it. Symbols at one offset keep their order. Each takes the attributes
    /// of the character before it (the first character at offset 0, or
    /// `baseAttributes` for empty text): its font sets the size and weight,
    /// its foreground color the tint, unless the symbol overrides them.
    static func insert(
        _ symbols: [Symbol],
        into text: NSMutableAttributedString,
        baseAttributes: [NSAttributedString.Key: Any],
        defaultColor: UIColor,
        cache: Cache? = nil
    ) {
        let length = text.length
        let string = NSString(string: text.string)
        var groups: [Int: [Symbol]] = [:]
        for symbol in symbols where !symbol.name.isEmpty {
            let offset = max(0, min(symbol.at ?? length, length))
            groups[offset, default: []].append(symbol)
        }
        let original = NSAttributedString(attributedString: text)
        // From the end, so the offsets still to insert at stay valid.
        for offset in groups.keys.sorted(by: >) {
            // From the text as given: a later group's spacing (kern on the
            // character before it) is not this one's letter spacing.
            let attributes: [NSAttributedString.Key: Any] = length == 0
                ? baseAttributes
                : original.attributes(at: offset > 0 ? offset - 1 : 0, effectiveRange: nil)
            let fontSize = ((attributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 17)).pointSize
            let symbolsHere = groups[offset]!
            let touchesBefore = offset > 0 && !isBreakable(string.character(at: offset - 1))
            let touchesAfter = offset < length && !isBreakable(string.character(at: offset))
            let baseKern = (attributes[.kern] as? CGFloat) ?? 0
            // The space after each symbol: its right spacing (plus the next
            // symbol's left spacing), and the letter spacing. TextKit ignores
            // kern on an attachment (and on the joiner after it), so the
            // attachment's image carries it as transparent padding.
            let drawn = symbolsHere.enumerated().compactMap { i, symbol -> (Symbol, NSTextAttachment)? in
                var after: CGFloat = 0
                if i + 1 < symbolsHere.count {
                    after = (symbol.spacing + symbolsHere[i + 1].spacing) * fontSize
                } else if touchesAfter {
                    after = symbol.spacing * fontSize
                }
                // `baseline`: UIKit's own attachment, so the letter spacing
                // of the text does not reach it (its character has no kern).
                let kernAfter = symbol.baseline ? 0 : baseKern
                return attachment(for: symbol, attributes: attributes, defaultColor: defaultColor, trailing: max(0, after + kernAfter), cache: cache)
                    .map { (symbol, $0) }
            }
            guard !drawn.isEmpty else { continue }
            let joiner = NSAttributedString(string: wordJoiner, attributes: attributes)
            let group = NSMutableAttributedString()
            // `align: "baseline"` symbols are what NSAttributedString(attachment:)
            // gives in a UILabel: a U+FFFC with the attachment, no kern or
            // paragraph style of its own and no word joiners around it. UIKit
            // draws a symbol image attachment at its character's font size, not
            // at the image's point size (measured: an 18 pt image under no font
            // draws 17 pt, the label's default; under a 30 pt font, 30 pt), so the
            // character carries the system font at the symbol's point size
            // (scale x the text's size) and nothing else.
            if touchesBefore, !drawn[0].0.baseline { group.append(joiner) }
            for (i, (symbol, attachment)) in drawn.enumerated() {
                if symbol.baseline {
                    let native = NSMutableAttributedString(attachment: attachment)
                    native.addAttribute(.font, value: UIFont.systemFont(ofSize: max(0.5, fontSize * max(0, symbol.scale))), range: NSRange(location: 0, length: native.length))
                    group.append(native)
                    continue
                }
                var attrs = attributes
                attrs[.attachment] = attachment
                // The attachment is not text: no decoration under it, and its
                // spacing is in its image.
                attrs[.underlineStyle] = nil
                attrs[.strikethroughStyle] = nil
                attrs[.kern] = nil
                if i > 0, !drawn[i - 1].0.baseline { group.append(joiner) }
                group.append(NSAttributedString(string: "\u{FFFC}", attributes: attrs))
            }
            if touchesAfter, !drawn[drawn.count - 1].0.baseline { group.append(joiner) }
            // The left spacing: after the character the first symbol touches.
            if touchesBefore, drawn[0].0.spacing != 0 {
                let previous = string.rangeOfComposedCharacterSequence(at: offset - 1)
                let kern = (text.attribute(.kern, at: previous.location, effectiveRange: nil) as? CGFloat) ?? 0
                text.addAttribute(.kern, value: kern + drawn[0].0.spacing * fontSize, range: previous)
            }
            text.insert(group, at: offset)
        }
        cache?.endBuild()
    }

    /// White space a line can break at (a symbol next to it may go to the
    /// next line on its own).
    private static func isBreakable(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.properties.isWhitespace && scalar != "\u{00A0}" && scalar != "\u{202F}" && scalar != "\u{2007}"
    }

    /// The attachment drawing `symbol` with the font and color of `attributes`.
    static func attachment(
        for symbol: Symbol,
        attributes: [NSAttributedString.Key: Any],
        defaultColor: UIColor,
        trailing: CGFloat = 0,
        cache: Cache? = nil
    ) -> NSTextAttachment? {
        let font = (attributes[.font] as? UIFont) ?? UIFont.systemFont(ofSize: 17)
        let color = symbol.color ?? (attributes[.foregroundColor] as? UIColor) ?? defaultColor
        let weight = symbol.weight ?? font.inlineSymbolWeight
        let pointSize = max(0.5, font.pointSize * max(0, symbol.scale))
        let key = "\(symbol.name)|\(pointSize)|\(weight.rawValue)|\(font.capHeight)|\(color.inlineSymbolKey)|\(trailing)|\(symbol.baseline)"
        func make() -> NSTextAttachment? {
            let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            guard let image = UIImage(systemName: symbol.name, withConfiguration: config) else { return nil }
            let attachment = NSTextAttachment()
            let tinted = image.withTintColor(color, renderingMode: .alwaysOriginal)
            if symbol.baseline {
                // UIKit's own placement: no bounds, so TextKit sizes and
                // places the image from its size, baseline offset and
                // alignment insets. Spacing after it widens the image on the
                // right, keeping the baseline and insets.
                guard trailing > 0.01 else { return NSTextAttachment(image: tinted) }
                let format = UIGraphicsImageRendererFormat.preferred()
                format.opaque = false
                let size = CGSize(width: image.size.width + trailing, height: image.size.height)
                var padded = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    tinted.draw(in: CGRect(origin: .zero, size: image.size))
                }
                padded = padded.withAlignmentRectInsets(image.alignmentRectInsets)
                if let offset = image.baselineOffsetFromBottom { padded = padded.withBaselineOffset(fromBottom: offset) }
                return NSTextAttachment(image: padded)
            }
            var bounds = centredBounds(imageSize: image.size, capHeight: font.capHeight)
            if trailing > 0.01 {
                // The symbol on the left of a wider, transparent image.
                let format = UIGraphicsImageRendererFormat.preferred()
                format.opaque = false
                let size = CGSize(width: image.size.width + trailing, height: image.size.height)
                attachment.image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    tinted.draw(in: CGRect(origin: .zero, size: image.size))
                }
                bounds.size.width = size.width
            } else {
                attachment.image = tinted
            }
            attachment.bounds = bounds
            return attachment
        }
        if let cache { return cache.attachment(for: key, make: make) }
        return make()
    }

    /// The attachment's bounds: the image at its size, its middle half the
    /// cap height above the baseline.
    static func centredBounds(imageSize: CGSize, capHeight: CGFloat) -> CGRect {
        CGRect(x: 0, y: ((capHeight - imageSize.height) / 2).rounded(toScale: UIScreen.main.scale),
               width: imageSize.width, height: imageSize.height)
    }

    /// `source` with every attachment's bounds scaled by `scale` (autoshrink
    /// scales the fonts; symbols scale with them).
    static func scalingAttachments(of source: NSMutableAttributedString, by scale: CGFloat) {
        let range = NSRange(location: 0, length: source.length)
        source.enumerateAttribute(.attachment, in: range) { value, r, _ in
            guard let original = value as? NSTextAttachment else { return }
            let scaled = NSTextAttachment()
            scaled.image = original.image
            let b = original.bounds
            scaled.bounds = CGRect(x: b.minX * scale, y: b.minY * scale, width: b.width * scale, height: b.height * scale)
            source.addAttribute(.attachment, value: scaled, range: r)
        }
    }
}

private extension CGFloat {
    func rounded(toScale scale: CGFloat) -> CGFloat {
        guard scale > 0 else { return self }
        return (self * scale).rounded() / scale
    }
}

private extension UIColor {
    /// A key for the color as drawn now (a dynamic color in the current traits).
    var inlineSymbolKey: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return description }
        return String(format: "%.4f,%.4f,%.4f,%.4f", r, g, b, a)
    }
}

extension UIFont {
    /// The font's weight as a symbol weight: the weight trait (system fonts
    /// and most custom faces have one), else regular.
    var inlineSymbolWeight: UIImage.SymbolWeight {
        let traits = fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        let w = (traits?[.weight] as? NSNumber).map { CGFloat($0.doubleValue) }
            ?? (fontDescriptor.symbolicTraits.contains(.traitBold) ? UIFont.Weight.bold.rawValue : UIFont.Weight.regular.rawValue)
        // The nearest of the nine weights.
        return Self.symbolWeight(nearest: w)
    }

    /// The symbol weight nearest to a font weight value.
    static func symbolWeight(nearest w: CGFloat) -> UIImage.SymbolWeight {
        let table: [(UIFont.Weight, UIImage.SymbolWeight)] = [
            (.ultraLight, .ultraLight), (.thin, .thin), (.light, .light), (.regular, .regular),
            (.medium, .medium), (.semibold, .semibold), (.bold, .bold), (.heavy, .heavy), (.black, .black),
        ]
        return table.min(by: { abs($0.0.rawValue - w) < abs($1.0.rawValue - w) })!.1
    }
}
