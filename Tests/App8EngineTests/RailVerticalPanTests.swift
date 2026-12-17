import XCTest
import UIKit
@testable import App8Engine

/// collections.md, "Horizontal": a rail whose height and itemHeight are the same
/// expression that is not a whole pixel (220 × screen.width / 402) had items a tenth of a
/// point taller than the frame Auto Layout gave it, so UIKit's scroll view for the rail could
/// move up and down and kept every vertical drag that started on it (0.7.27; 0.7.26 too).
/// Real drags: app8-conformance fixtures RailShortList and RailInList.
@MainActor
final class RailVerticalPanTests: XCTestCase {

    func testAnItemHeightNeverEndsAboveTheHeightItScrollsIn() {
        for scale in [2.0, 3.0] as [CGFloat] {
            for width in [375.0, 390.0, 393.0, 402.0, 440.0] as [CGFloat] {
                let height = 220 * width / 402
                // The frame of the same expression, as Auto Layout rounds it.
                let frame = (height * scale).rounded() / scale
                let fitted = CCollectionView.sidewaysItemHeight(height, room: frame, scale: scale)
                XCTAssertLessThanOrEqual(fitted, frame, "width \(width) scale \(scale)")
                XCTAssertEqual(fitted, frame, accuracy: 0.0001, "within a pixel: the frame's own height")
                // Not laid out yet: down to the pixel, never above the rounded frame.
                let unknown = CCollectionView.sidewaysItemHeight(height, room: nil, scale: scale)
                XCTAssertLessThanOrEqual(unknown, frame + 0.0001, "width \(width) scale \(scale)")
                XCTAssertEqual((unknown * scale).rounded(), unknown * scale, accuracy: 0.001)
            }
        }
        // A rail whose items are really taller than its frame keeps them.
        XCTAssertEqual(CCollectionView.sidewaysItemHeight(240, room: 200, scale: 3), 240)
        XCTAssertEqual(CCollectionView.sidewaysItemHeight(199.5, room: 213.333, scale: 3), 199.333, accuracy: 0.001)
    }

    func testTheRailsScrollViewCannotMoveUpAndDown() throws {
        for width in [375.0, 390.0, 393.0, 402.0, 440.0] as [CGFloat] {
            let h = 220 * width / 402
            let w = 130 * width / 402
            let harness = RenderHarness(size: CGSize(width: width, height: 800))
            _ = try harness.render("""
            { "type": "view", "id": "root", "content": {
              "variables": { "items": { "type": "array", "initialValue": [1, 2, 3, 4, 5, 6, 7, 8] } },
              "layout": { "width": \(width), "height": 800 },
              "children": [
              { "type": "collection", "id": "rail", "content": {
                "layout": { "top": 100, "leading": 0, "width": \(width), "height": \(h) },
                "properties": { "data": "{{items}}",
                  "layout": { "type": "horizontal", "itemWidth": \(w), "itemHeight": \(h), "itemSpacing": 10,
                              "contentInsets": { "left": 25, "right": 25 } } },
                "template": { "type": "view", "id": "card", "content": { "layout": { "width": \(w), "height": \(h) } } } } }
            ] } }
            """)
            harness.drain()
            let list = try XCTUnwrap(harness.find(App8CollectionView.self))
            list.layoutIfNeeded(); harness.drain(0.05)
            list.superview?.setNeedsLayout(); list.superview?.layoutIfNeeded()
            let scrollers = list.subviews.compactMap { $0 as? UIScrollView }
            XCTAssertFalse(scrollers.isEmpty, "width \(width): an orthogonal scroll view")
            for scroller in scrollers {
                XCTAssertLessThanOrEqual(scroller.contentSize.height, scroller.bounds.height + 0.001,
                                         "width \(width): content \(scroller.contentSize.height) in \(scroller.bounds.height)")
            }
        }
    }

    /// layout.md, `interaction.clipsToBounds`: "false" on a collection reaches its scroll
    /// view and UIKit's scroll view of a horizontal section, so shadows of the cards show
    /// past the rail's edges (0.7.27). Without it they clip, as before.
    func testClipsToBoundsFalseReachesTheRailsScrollViews() throws {
        for clips in [nil, "false"] as [String?] {
            let harness = RenderHarness()
            let interaction = clips.map { #", "interaction": { "clipsToBounds": "\#($0)" }"# } ?? ""
            _ = try harness.render("""
            { "type": "view", "id": "root", "content": {
              "variables": { "items": { "type": "array", "initialValue": [1, 2, 3, 4, 5, 6] } },
              "layout": { "width": 390, "height": 800 },
              "children": [
              { "type": "collection", "id": "rail", "content": {
                "layout": { "top": 100, "leading": 0, "width": 390, "height": 120 }\(interaction),
                "properties": { "data": "{{items}}",
                  "layout": { "type": "horizontal", "itemWidth": 100, "itemHeight": 100, "itemSpacing": 10 } },
                "template": { "type": "view", "id": "card", "content": { "layout": { "width": 100, "height": 100 } } } } }
            ] } }
            """)
            harness.drain()
            let list = try XCTUnwrap(harness.find(App8CollectionView.self))
            list.layoutIfNeeded(); harness.drain(0.05)
            list.superview?.setNeedsLayout(); list.superview?.layoutIfNeeded()
            let scrollers = list.subviews.compactMap { $0 as? UIScrollView }
            XCTAssertFalse(scrollers.isEmpty)
            XCTAssertEqual(list.clipsToBounds, clips == nil)
            for scroller in scrollers { XCTAssertEqual(scroller.clipsToBounds, clips == nil, "clips \(clips ?? "default")") }
        }
    }
}
