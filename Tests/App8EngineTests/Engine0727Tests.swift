import XCTest
import UIKit
@testable import App8Engine

/// 0.7.27: `interactive.settle` (transitions.md) and image fills (styles.md, Image Fill).
@MainActor
final class Engine0727Tests: XCTestCase {

    // MARK: - Settle

    private func interactive(_ json: String) throws -> DSL.Model.ScreenTransition.InteractiveConfig {
        try JSONDecoder().decode(DSL.Model.ScreenTransition.InteractiveConfig.self, from: Data(json.utf8))
    }

    func testSettleDecodes() throws {
        let config = try interactive(#"{ "enabled": true, "settle": { "duration": 0.15, "curve": "easeOut" } }"#)
        XCTAssertEqual(config.settle, .init(duration: 0.15, curve: .easeOut))
        XCTAssertNil(try interactive(#"{ "enabled": true }"#).settle)
        XCTAssertEqual(try interactive(#"{ "settle": { "curve": "linear" } }"#).settle, .init(duration: nil, curve: .linear))
        XCTAssertEqual(try interactive(#"{ "settle": { "duration": 0.2, "cubicBezier": [0.2, 0.8, 0.2, 1] } }"#).settle?.cubicBezier, [0.2, 0.8, 0.2, 1])
        // Mistyped values are ignored, not fatal.
        XCTAssertNil(try interactive(#"{ "settle": { "duration": "fast" } }"#).settle?.duration)
        XCTAssertNil(try interactive(#"{ "settle": 3 }"#).settle)
        // `interactive: true` is `{ "enabled": true }`.
        XCTAssertTrue(try interactive("true").enabled)
    }

    func testSettleTakesItsDurationWhateverIsLeft() {
        typealias S = DSL.Model.ScreenTransition.Settle
        let settle = S(duration: 0.15, curve: .easeOut)
        // A 0.5 s transition released at 90%: 0.05 s left at speed 1, 0.15 s wanted.
        let late = S.completionSpeed(settle: settle, progress: 0.9, finishing: true, animationDuration: 0.5)
        XCTAssertEqual(0.5 * 0.1 / late, 0.15, accuracy: 1e-9)
        let early = S.completionSpeed(settle: settle, progress: 0.2, finishing: true, animationDuration: 0.5)
        XCTAssertEqual(0.5 * 0.8 / early, 0.15, accuracy: 1e-9)
        // Cancelled: the way back is the progress made.
        let back = S.completionSpeed(settle: settle, progress: 0.2, finishing: false, animationDuration: 0.5)
        XCTAssertEqual(0.5 * 0.2 / back, 0.15, accuracy: 1e-9)
        // Without a duration: the rest of the animation's own time, as before.
        XCTAssertEqual(S.completionSpeed(settle: nil, progress: 0.5, finishing: true, animationDuration: 0.5), 1)
        XCTAssertEqual(S.completionSpeed(settle: S(duration: nil, curve: .linear), progress: 0.5, finishing: true, animationDuration: 0.5), 1)
    }

    func testDriverAppliesSettleCurve() throws {
        let config = try interactive(#"{ "settle": { "duration": 0.15, "curve": "easeOut" } }"#)
        let driver = App8InteractiveTransitionDriver(edge: .trailing, config: config, begin: {})
        driver.prepareSettle(finishing: true)
        XCTAssertEqual(driver.completionCurve, .easeOut)
        XCTAssertEqual((driver.timingCurve as? UICubicTimingParameters)?.animationCurve, .easeOut)

        let plain = App8InteractiveTransitionDriver(edge: .trailing, config: try interactive("{}"), begin: {})
        plain.prepareSettle(finishing: true)
        XCTAssertNil(plain.timingCurve, "no settle: the animator keeps its own curve")
        XCTAssertEqual(plain.completionSpeed, 1)
    }

    // MARK: - Image fill

    private func fill(_ json: String) throws -> DSL.Model.Style.Fill {
        try JSONDecoder().decode(DSL.Model.Style.Fill.self, from: Data(json.utf8))
    }

    func testImageFillDecodesWithImageComponentNames() throws {
        XCTAssertEqual(try fill(#"{ "image": { "asset": "paper" } }"#).image, .init(source: .asset("paper")))
        XCTAssertEqual(try fill(#"{ "image": { "url": "https://example.com/p.jpg", "contentMode": "scaleAspectFit" } }"#).image,
                       .init(source: .remote(id: nil, name: nil, url: "https://example.com/p.jpg"), contentMode: .scaleAspectFit))
        XCTAssertEqual(try fill(#"{ "image": { "name": "paper" } }"#).image?.source, .asset("paper"))
        XCTAssertEqual(try fill(#"{ "image": { "asset": "paper", "contentMode": "sideways" } }"#).image?.contentMode, .scaleAspectFill)
        XCTAssertNil(try fill(#"{ "image": {} }"#).image)
        XCTAssertNil(try fill(##"{ "image": 4, "solid": "#FF0000" }"##).image)
        XCTAssertNotNil(try fill(##"{ "image": 4, "solid": "#FF0000" }"##).solid, "a mistyped image leaves the rest")
    }

    @MainActor private final class Loader: ImageFillLoading {
        var requests: [String] = []
        func loadImageFill(_ fill: DSL.Model.Style.ImageFill) async -> UIImage? {
            requests.append(fill.key)
            return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 2)).image { ctx in
                UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
            }
        }
    }

    private func material(_ layers: [[String: Any]]) throws -> DSL.Model.Style.Material {
        let data = try JSONSerialization.data(withJSONObject: layers)
        return try JSONDecoder().decode(DSL.Model.Style.Material.self, from: data)
    }

    func testImageFillLayerLoadsClipsAndStacks() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        window.makeKeyAndVisible()
        let view = MaterialView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        window.addSubview(view)
        let loader = Loader()
        view.imageFillLoader = loader
        view.update(material: try material([
            ["id": "under", "type": "fill", "content": ["solid": "#0000FF"]],
            ["id": "photo", "type": "fill", "content": ["image": ["asset": "paper", "contentMode": "scaleAspectFit"]]],
            ["id": "tint", "type": "fill", "content": ["solid": "#00000033"]],
            ["id": "round", "type": "corner", "content": ["radius": 12]]
        ]))
        view.layoutIfNeeded()
        for _ in 0..<20 where view.imageFillLayers.first?.contents == nil { try await Task.sleep(nanoseconds: 50_000_000) }

        let layer = try XCTUnwrap(view.imageFillLayers.first)
        XCTAssertNotNil(layer.contents, "the picture is drawn once loaded")
        XCTAssertEqual(layer.contentsGravity, .resizeAspect)
        XCTAssertTrue(layer.masksToBounds)
        XCTAssertEqual(layer.cornerRadius, 12, "clipped to the material's corner")
        XCTAssertEqual(layer.frame, view.bounds)
        XCTAssertEqual(view.stackedTypeKeys, [.fill, .fill, .fill], "in the array's order")
        let ordered = (view.layer.sublayers ?? []).sorted { $0.zPosition < $1.zPosition }
        XCTAssertTrue(ordered[1] === layer, "between the fill under it and the tint over it")
        XCTAssertEqual(loader.requests, ["asset:paper"])

        // The same source again: no new load.
        view.update(material: try material([
            ["id": "under", "type": "fill", "content": ["solid": "#0000FF"]],
            ["id": "photo", "type": "fill", "content": ["image": ["asset": "paper", "contentMode": "scaleAspectFill"]]],
            ["id": "tint", "type": "fill", "content": ["solid": "#00000033"]]
        ]))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(loader.requests, ["asset:paper"])
        XCTAssertEqual(view.imageFillLayers.first?.contentsGravity, .resizeAspectFill)
        window.isHidden = true
    }

    func testImageFillGravityFollowsUIKit() {
        // A view's layer maps `.top` to the bottom gravity (iOS layer geometry).
        for mode in [DSL.Model.Style.View.ContentMode.top, .bottom, .topLeft, .bottomRight, .left, .center, .scaleToFill, .scaleAspectFit, .scaleAspectFill] {
            let view = UIView()
            view.contentMode = mode.ui
            XCTAssertEqual(ImageFillLayer.gravity(for: mode), view.layer.contentsGravity, "\(mode)")
        }
    }
}
