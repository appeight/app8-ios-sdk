import XCTest
@testable import App8Engine

/// `pageControl` `backgroundStyle` (page-control.md, System dots, 0.7.27).
@MainActor
final class PageControlSystemTests: XCTestCase {

    private func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }

    func testBackgroundStyleDecodes() throws {
        typealias P = DSL.Model.Component.PageControl.Properties
        let decode = { (json: String) in try JSONDecoder().decode(P.self, from: Data(json.utf8)) }
        XCTAssertNil(try decode(#"{ "numberOfPages": 3 }"#).backgroundStyle, "unset: the media capsule")
        XCTAssertEqual(try decode(#"{ "backgroundStyle": "prominent" }"#).backgroundStyle, .prominent)
        XCTAssertEqual(try decode(#"{ "backgroundStyle": "minimal" }"#).backgroundStyle, .minimal)
        XCTAssertEqual(try decode(#"{ "backgroundStyle": "glass" }"#).backgroundStyle, .automatic)
    }

    func testTheSystemControlDrawsOnlyWithABackgroundStyle() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "type": "view", "id": "root", "content": { "layout": { "width": 390, "height": 844 }, "children": [
          { "type": "pageControl", "id": "system", "content": { "properties": { "numberOfPages": 3, "currentPage": 1, "backgroundStyle": "minimal" }, "layout": { "top": 100, "leading": 20 } } },
          { "type": "pageControl", "id": "media", "content": { "properties": { "numberOfPages": 3 }, "layout": { "top": 200, "leading": 20 } } }
        ] } }
        """)
        harness.drain(0.2)
        let views = all(harness.superview).compactMap { $0 as? CPageControlView }
        XCTAssertEqual(views.count, 2)
        let system = try XCTUnwrap(views.first { $0.accessibilityIdentifier == "system" } ?? views.first)
        let media = try XCTUnwrap(views.first { $0 !== system })
        let control = try XCTUnwrap(all(system).compactMap { $0 as? UIPageControl }.first { !$0.isHidden })
        XCTAssertEqual(control.backgroundStyle, .minimal)
        XCTAssertEqual(control.numberOfPages, 3)
        XCTAssertEqual(control.currentPage, 1)
        XCTAssertTrue(all(system).contains { $0 is MediaPageControl && $0.isHidden })
        XCTAssertFalse(all(media).contains { $0 is UIPageControl }, "no backgroundStyle: no system control")
    }
}
