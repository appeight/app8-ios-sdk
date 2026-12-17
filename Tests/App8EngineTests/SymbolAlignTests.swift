import XCTest
import UIKit
@testable import App8Engine

/// Inline symbol `align: "baseline"` (label.md, Inline symbols, 0.7.27): the
/// symbol is placed as UIKit places `NSTextAttachment(image:)` with no bounds,
/// so the label is as tall as a plain UILabel with that attributed text.
@MainActor
final class SymbolAlignTests: XCTestCase {

    private func labelJSON(align: String?) -> String {
        let alignField = align.map { #", "align": "\#($0)""# } ?? ""
        return """
        { "type": "label", "id": "name", "content": {
          "properties": { "text": "Anna Berg", "spans": [ { "symbol": "checkmark.seal.fill", "color": "#0A84FF"\(alignField) } ] },
          "style": { "text": { "fontSize": 26, "fontWeight": "semibold", "color": "#000000" } },
          "layout": { "top": 0, "leading": 0 } } }
        """
    }

    private func renderedLabel(align: String?) throws -> UILabel {
        let harness = RenderHarness()
        try harness.render(labelJSON(align: align))
        harness.superview.layoutIfNeeded()
        return try XCTUnwrap(harness.find(UILabel.self))
    }

    private func attachments(in label: UILabel) -> [NSTextAttachment] {
        var out: [NSTextAttachment] = []
        guard let text = label.attributedText else { return out }
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { v, _, _ in
            if let a = v as? NSTextAttachment { out.append(a) }
        }
        return out
    }

    func testBaselineMatchesPlainAttachment() throws {
        let label = try renderedLabel(align: "baseline")
        let attachment = try XCTUnwrap(attachments(in: label).first)
        XCTAssertEqual(attachment.bounds, .zero, "bounds left unset: UIKit places the image")

        let font = UIFont.systemFont(ofSize: 26, weight: .semibold)
        let image = try XCTUnwrap(UIImage(systemName: "checkmark.seal.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold)))
        // A native label: the name, a word joiner and the attachment, the font on all of it.
        let text = NSMutableAttributedString(string: "Anna Berg\u{2060}")
        text.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
        text.addAttribute(.font, value: font, range: NSRange(location: 0, length: text.length))
        let plain = UILabel()
        plain.attributedText = text
        let width: CGFloat = 1000
        let expected = plain.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let ours = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        XCTAssertEqual(ours, expected, accuracy: 0.01, "same height as the native label")
    }

    func testCapHeightStaysDefault() throws {
        let label = try renderedLabel(align: nil)
        let attachment = try XCTUnwrap(attachments(in: label).first)
        XCTAssertNotEqual(attachment.bounds, .zero, "today's centred bounds")
        let unknown = try renderedLabel(align: "middle")
        XCTAssertNotEqual(try XCTUnwrap(attachments(in: unknown).first).bounds, .zero, "an unknown value reads as capHeight")
    }

}
