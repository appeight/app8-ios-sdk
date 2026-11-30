//
//  ImageFocusTests.swift
//  App8EngineTests
//
//  `image` `properties.focus` (docs/components/image.md, Focus): the offset
//  formula, clamping and defaults, decoding, and the image view's visible part.
//

import Testing
import UIKit
@testable import App8Engine

@Suite("Image focus")
@MainActor
struct ImageFocusTests {

    private func close(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 0.001) -> Bool { abs(a - b) < eps }

    @Test func offsetFormula() {
        // The doc's example: 4:3 photo in a 160 pt square, scaled to 213.3 × 160.
        let scaled: CGFloat = 160 * 4 / 3
        #expect(ImageFocus.offset(focus: 0.15, scaledSize: scaled, frameSize: 160) == 0)
        #expect(close(ImageFocus.offset(focus: 0.5, scaledSize: scaled, frameSize: 160), (scaled - 160) / 2))
        #expect(close(ImageFocus.offset(focus: 1, scaledSize: scaled, frameSize: 160), scaled - 160))
        #expect(close(ImageFocus.offset(focus: 0.9, scaledSize: scaled, frameSize: 160), scaled - 160))
        #expect(close(ImageFocus.offset(focus: 0.6, scaledSize: 300, frameSize: 100), 130))
        // No overflow: no offset.
        #expect(ImageFocus.offset(focus: 0.9, scaledSize: 160, frameSize: 160) == 0)
    }

    @Test func coordinateClampsAndDefaults() {
        #expect(ImageFocus.coordinate(nil) == 0.5)
        #expect(ImageFocus.coordinate(NSNull()) == 0.5)
        #expect(ImageFocus.coordinate("abc") == 0.5)
        #expect(ImageFocus.coordinate(true) == 0.5)
        #expect(ImageFocus.coordinate(Double.nan) == 0.5)
        #expect(ImageFocus.coordinate(-1) == 0)
        #expect(ImageFocus.coordinate(2.5) == 1)
        #expect(ImageFocus.coordinate(1) == 1)
        #expect(ImageFocus.coordinate(0.25) == 0.25)
        #expect(close(ImageFocus.coordinate(" 0.3"), 0.3))
        #expect(ImageFocus.coordinate(NSNumber(value: 0.75)) == 0.75)
    }

    @Test func visibleRect() throws {
        // 1200×800 in a square: the width overflows, `y` has no effect.
        let r = try #require(ImageFocus.visibleRect(imageSize: CGSize(width: 1200, height: 800), bounds: CGSize(width: 160, height: 160), focus: CGPoint(x: 0.15, y: 0.2)))
        #expect(close(r.minX, 0) && close(r.width, 2.0 / 3) && close(r.minY, 0) && close(r.height, 1))
        let centred = try #require(ImageFocus.visibleRect(imageSize: CGSize(width: 1200, height: 800), bounds: CGSize(width: 160, height: 160), focus: CGPoint(x: 0.5, y: 0.5)))
        #expect(close(centred.minX, 1.0 / 6))
        let end = try #require(ImageFocus.visibleRect(imageSize: CGSize(width: 1200, height: 800), bounds: CGSize(width: 160, height: 160), focus: CGPoint(x: 1, y: 1)))
        #expect(close(end.maxX, 1))
        // A wide frame: the height overflows; y 0.2 keeps the top.
        let wide = try #require(ImageFocus.visibleRect(imageSize: CGSize(width: 1200, height: 800), bounds: CGSize(width: 150, height: 60), focus: CGPoint(x: 0.5, y: 0.2)))
        #expect(close(wide.minX, 0) && close(wide.width, 1) && close(wide.minY, 0) && close(wide.height, 0.6))
        let wideCentre = try #require(ImageFocus.visibleRect(imageSize: CGSize(width: 1200, height: 800), bounds: CGSize(width: 150, height: 60), focus: CGPoint(x: 0.5, y: 0.5)))
        #expect(close(wideCentre.minY, 0.2))
        #expect(ImageFocus.visibleRect(imageSize: .zero, bounds: CGSize(width: 10, height: 10), focus: .zero) == nil)
    }

    @Test func decodesFocusLeniently() throws {
        func props(_ json: String) throws -> DSL.Model.Component.Image.Properties {
            try JSONDecoder().decode(DSL.Model.Component.Image.Properties.self, from: Data(json.utf8))
        }
        let a = try props(#"{ "url": "https://x/y.jpg", "focus": { "x": 0.15, "y": "{{entry.fy}}" } }"#)
        #expect((a.focus?.x?.value as? Double) == 0.15)
        #expect((a.focus?.y?.value as? String) == "{{entry.fy}}")
        #expect(a.focus?.expressions == ["{{entry.fy}}"])
        let b = try props(#"{ "url": "https://x/y.jpg", "focus": "centre" }"#)
        #expect(b.focus == nil)
        let c = try props(#"{ "asset": "a", "focus": { "x": null } }"#)
        #expect(c.focus != nil && c.focus?.x == nil)
    }

    private func photo(_ size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.gray.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    @Test func imageViewShowsTheFocusedPartAndFollowsVariables() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": {
            "variables": { "fx": { "type": "number", "initialValue": 0.15 } },
            "children": [
              { "type": "image", "id": "focused", "content": {
                  "properties": { "focus": { "x": "{{fx}}", "y": 0.2 } },
                  "style": { "contentMode": "scaleAspectFill" },
                  "layout": { "width": 160, "height": 160 } } },
              { "type": "image", "id": "plain", "content": {
                  "properties": { "focus": { "x": null } },
                  "style": { "contentMode": "scaleAspectFill" },
                  "layout": { "width": 160, "height": 160, "constraints": [ { "type": "top", "target": "superview", "constant": 200 } ] } } },
              { "type": "image", "id": "fit", "content": {
                  "properties": { "focus": { "x": 0 } },
                  "style": { "contentMode": "scaleAspectFit" },
                  "layout": { "width": 160, "height": 160, "constraints": [ { "type": "top", "target": "superview", "constant": 400 } ] } } }
            ] } }
        """)
        func imageView(_ id: String) throws -> FocusImageView {
            let host = try #require(Self.find(in: harness.superview) { ($0 as? CImageView)?.contextMenuViewModel?.componentPath == "root.\(id)" })
            return try #require(Self.find(in: host) { $0 is FocusImageView } as? FocusImageView)
        }
        let focused = try imageView("focused")
        let plain = try imageView("plain")
        let fit = try imageView("fit")
        for view in [focused, plain, fit] { view.image = photo(CGSize(width: 1200, height: 800)) }
        harness.superview.layoutIfNeeded()

        #expect(close(focused.focusContentsRect.minX, 0) && close(focused.focusContentsRect.width, 2.0 / 3))
        #expect(close(plain.focusContentsRect.minX, 1.0 / 6), "null focus centres")
        #expect(fit.focusContentsRect == CGRect(x: 0, y: 0, width: 1, height: 1), "only scaleAspectFill")

        // A variable change moves the image.
        let store = try #require((harness.service.componentRegistry.viewModel(forId: "root") as? ComponentViewModelAbstract)).variableStore
        try store.setValue(name: "fx", value: 1)
        harness.drain(0.1)
        #expect(close(focused.focusContentsRect.maxX, 1))
        // So does a frame change.
        focused.bounds = CGRect(x: 0, y: 0, width: 150, height: 60)
        focused.layoutIfNeeded()
        #expect(close(focused.focusContentsRect.width, 1) && close(focused.focusContentsRect.minY, 0))
        // Corners stay the view's own.
        #expect(focused.clipsToBounds)
    }

    /// Every EXIF orientation shows the same part as the upright image: the
    /// top-left quarter (red) of a 4:1 picture with the focus at the left.
    @Test(arguments: [UIImage.Orientation.up, .down, .left, .right, .upMirrored, .downMirrored, .leftMirrored, .rightMirrored])
    func everyOrientationShowsTheFocus(orientation: UIImage.Orientation) throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 100), format: format).image { ctx in
            for (i, color) in [UIColor.red, .green, .blue, .white].enumerated() {
                color.setFill(); ctx.fill(CGRect(x: i * 100, y: 0, width: 100, height: 100))
            }
        }
        // Bitmap that, shown with `orientation`, looks like `picture`: drawn
        // with the inverse orientation (left and right are each other's).
        let inverse: UIImage.Orientation = orientation == .left ? .right : orientation == .right ? .left : orientation
        let stored = FocusImageView.upright(UIImage(cgImage: picture.cgImage!, scale: 1, orientation: inverse))
        let exif = UIImage(cgImage: stored.cgImage!, scale: 1, orientation: orientation)
        #expect(exif.size == CGSize(width: 400, height: 100))

        for (x, wanted) in [(0.0, [255, 0, 0]), (1.0, [255, 255, 255])] {
            let view = FocusImageView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            view.image = exif
            view.focus = CGPoint(x: x, y: 0.5)   // after the image: made upright then
            view.layoutIfNeeded()
            let shot = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { view.layer.render(in: $0.cgContext) }
            var px = [UInt8](repeating: 0, count: 4)
            let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(try #require(shot.cgImage?.cropping(to: CGRect(x: 50, y: 50, width: 1, height: 1))), in: CGRect(x: 0, y: 0, width: 1, height: 1))
            for (got, want) in zip(px, wanted) { #expect(abs(Int(got) - want) < 12, "orientation \(orientation.rawValue) x \(x): \(px)") }
        }
    }

    static func find(in root: UIView, where match: (UIView) -> Bool) -> UIView? {
        if match(root) { return root }
        for sub in root.subviews {
            if let found = find(in: sub, where: match) { return found }
        }
        return nil
    }
}
