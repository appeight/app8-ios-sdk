import XCTest
import UIKit
@testable import App8Engine

/// Inline symbol `align: "baseline"` (label.md, Inline symbols, 0.7.27): the
/// symbol is what `NSAttributedString(attachment:)` gives, a U+FFFC with the
/// attachment and no other attribute, so the label is as tall and as wide as
/// a plain UILabel built that way.
@MainActor
final class SymbolAlignTests: XCTestCase {

    private func labelJSON(family: String?, align: String?) -> String {
        let alignField = align.map { #", "align": "\#($0)""# } ?? ""
        let familyField = family.map { #""fontFamily": "\#($0)", "# } ?? ""
        return """
        { "type": "label", "id": "name", "content": {
          "properties": { "text": "Anna Berg", "spans": [ { "symbol": "checkmark.seal.fill", "scale": 0.72, "color": "#0A84FF"\(alignField) } ] },
          "style": { "text": { \(familyField)"fontSize": 25, "letterSpacing": -0.25, "lineHeight": { "type": "multiplier", "value": 0.91 }, "color": "#000000" } },
          "layout": { "top": 0, "leading": 0 } } }
        """
    }

    private func renderedLabel(family: String?, align: String?) throws -> UILabel {
        let harness = RenderHarness()
        try harness.render(labelJSON(family: family, align: align))
        harness.superview.layoutIfNeeded()
        return try XCTUnwrap(harness.find(UILabel.self))
    }

    private func attachmentRuns(in label: UILabel) -> [(NSTextAttachment, [NSAttributedString.Key: Any])] {
        var out: [(NSTextAttachment, [NSAttributedString.Key: Any])] = []
        guard let text = label.attributedText else { return out }
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, _, _ in
            if let a = attrs[.attachment] as? NSTextAttachment { out.append((a, attrs)) }
        }
        return out
    }

    /// The native label: the text with its font, kern and paragraph style,
    /// then `NSAttributedString(attachment:)` with only the system font at the symbol's size.
    private func nativeSize(font: UIFont) throws -> CGSize {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 0.91
        paragraph.lineBreakStrategy = .pushOut
        let text = NSMutableAttributedString(string: "Anna Berg", attributes: [.font: font, .kern: -0.25, .paragraphStyle: paragraph])
        let config = UIImage.SymbolConfiguration(pointSize: 25 * 0.72, weight: font.inlineSymbolWeight)
        let image = try XCTUnwrap(UIImage(systemName: "checkmark.seal.fill", withConfiguration: config))
        // The symbol's character with the system font at the symbol's size: UIKit
        // draws a symbol attachment at its character's font size.
        let symbol = NSMutableAttributedString(attachment: NSTextAttachment(image: image.withTintColor(.systemBlue, renderingMode: .alwaysOriginal)))
        symbol.addAttribute(.font, value: UIFont.systemFont(ofSize: 25 * 0.72), range: NSRange(location: 0, length: symbol.length))
        text.append(symbol)
        let plain = UILabel()
        plain.attributedText = text
        return plain.sizeThatFits(CGSize(width: 1000, height: 1000))
    }

    private func check(family: String?, font: UIFont) throws {
        let label = try renderedLabel(family: family, align: "baseline")
        let runs = attachmentRuns(in: label)
        XCTAssertEqual(runs.count, 1)
        let (attachment, attrs) = try XCTUnwrap(runs.first)
        XCTAssertEqual(attachment.bounds, .zero, "bounds left unset: UIKit places the image")
        XCTAssertEqual(Set(attrs.keys), [.attachment, .font], "no kern or paragraph style on the attachment")
        XCTAssertEqual((attrs[.font] as? UIFont)?.pointSize ?? 0, 18, accuracy: 0.001, "the system font at the symbol's point size, not the text's")
        XCTAssertFalse(label.attributedText?.string.contains("\u{2060}") ?? true, "no word joiner")
        let ours = label.sizeThatFits(CGSize(width: 1000, height: 1000))
        let native = try nativeSize(font: font)
        XCTAssertEqual(ours.width, native.width, accuracy: 0.01, "\(family ?? "system"): as wide as the native label")
        XCTAssertEqual(ours.height, native.height, accuracy: 0.01, "\(family ?? "system"): as tall as the native label")
    }

    func testBaselineMatchesNativeLabelSystemFont() throws {
        try check(family: nil, font: .systemFont(ofSize: 25))
    }

    func testBaselineMatchesNativeLabelSerif() throws {
        try check(family: "Georgia", font: try XCTUnwrap(UIFont(name: "Georgia", size: 25)))
    }

    func testCapHeightStaysDefault() throws {
        let label = try renderedLabel(family: nil, align: nil)
        XCTAssertNotEqual(try XCTUnwrap(attachmentRuns(in: label).first).0.bounds, .zero, "today's centred bounds")
        let unknown = try renderedLabel(family: nil, align: "middle")
        XCTAssertNotEqual(try XCTUnwrap(attachmentRuns(in: unknown).first).0.bounds, .zero, "an unknown value reads as capHeight")
    }
}
