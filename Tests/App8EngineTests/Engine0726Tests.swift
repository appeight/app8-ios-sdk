import XCTest
@testable import App8Engine

/// Layout and style additions of 0.7.26, and the bugs fixed with them.
@MainActor
final class Engine0726Tests: XCTestCase {

    private typealias S = DSL.Model.Style

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try JSONDecoder().decode(type, from: Data(json.utf8)) }

    private func find<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { find(type, in: $0) }
    }

    private func settle(_ t: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    // MARK: Styles

    func testShadowIsAListOrWrappedInLayers() throws {
        let list = try decode(S.Shadow.self, ##"[ { "color": "#000000", "radius": 4, "offset": { "y": 2 } }, { "color": "#000000", "radius": 9 } ]"##)
        XCTAssertEqual(list.layers.count, 2)
        XCTAssertEqual(list.layers.first?.offset.y, 2)
        XCTAssertEqual(list.layers.first?.offset.x, 0)
        XCTAssertEqual(try decode(S.Shadow.self, ##"{ "layers": [ { "color": "#000000", "radius": 4, "offset": { "x": 0, "y": 2 } } ] }"##).layers.count, 1)
    }

    func testOnlyTheNamedCornersAreRounded() throws {
        let some = try decode(S.Corner.self, #"{ "radius": 20, "corners": ["bottomLeft", "bottomRight"] }"#)
        XCTAssertEqual(some.mask, [.layerMinXMaxYCorner, .layerMaxXMaxYCorner])
        let path = some.path(in: CGRect(x: 0, y: 0, width: 100, height: 100), radius: 20)
        XCTAssertTrue(path.contains(CGPoint(x: 1, y: 1)))
        XCTAssertFalse(path.contains(CGPoint(x: 1, y: 99)))
        XCTAssertEqual(try decode(S.Corner.self, #"{ "radius": 20 }"#).mask, [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner])
    }

    /// Blurs on top of each other add up by their squares, so the steps together give the asked radius.
    func testTaperedBlurStepsAddUpToTheRadius() {
        let steps = RadiusBlurView.stepRadii(12, count: 4)
        XCTAssertEqual(steps.map { $0 * $0 }.reduce(0, +).squareRoot(), 12, accuracy: 0.001)
        XCTAssertEqual(RadiusBlurView.taperPosition(1), 0, accuracy: 0.001)
        XCTAssertEqual(RadiusBlurView.taperPosition(0), 1, accuracy: 0.001)
    }

    /// UI tests wait for running and held animations, so a blur must not keep any.
    func testBlurHoldsNoAnimation() throws {
        let harness = RenderHarness()
        let root = try harness.render("""
        { "id": "root", "type": "view", "content": { "layout": { "width": 200, "height": 100 },
          "style": { "material": [ { "id": "b", "type": "visualEffect", "content": { "blurRadius": 8, "taper": "bottom" } } ] } } }
        """)
        settle(0.4)
        let effects = find(UIVisualEffectView.self, in: root)
        XCTAssertEqual(effects.count, 4)
        func keys(_ layer: CALayer) -> [String] { (layer.animationKeys() ?? []) + (layer.sublayers ?? []).flatMap(keys) }
        XCTAssertEqual(effects.flatMap { keys($0.layer) }, [])
    }

    func testInteractionTakesPlainValues() throws {
        let i = try decode(DSL.Model.Interaction.self, #"{ "enabled": false, "clipsToBounds": true, "zIndex": 3 }"#)
        XCTAssertEqual(i.enabled, "false")
        XCTAssertEqual(i.clipsToBounds, "true")
        XCTAssertEqual(i.zIndex.flatMap(Double.init), 3)
    }

    // MARK: Layout

    func testPercentageSizes() throws {
        let layout = try decode(DSL.Model.Layout.self, #"{ "width": "80%", "height": "12.5%" }"#)
        guard case .fraction(let width) = layout.width, case .fraction(let height) = layout.height else { return XCTFail("not fractions") }
        XCTAssertEqual(width, 0.8, accuracy: 0.0001)
        XCTAssertEqual(height, 0.125, accuracy: 0.0001)
    }

    func testSizeExpressionsWorkOnEveryComponent() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "id": "root", "type": "view", "content": {
          "variables": { "side": { "type": "number", "initialValue": 40 } },
          "layout": { "width": 390, "height": 400 },
          "children": [
            { "id": "pic", "type": "icon", "content": { "properties": { "type": "symbol", "name": "star" },
              "layout": { "width": "{{side}}", "height": "{{side * 2}}", "constraints": [ { "type": "top", "target": "superview" }, { "type": "leading", "target": "superview" } ] } } } ] } }
        """)
        let icon = try XCTUnwrap(find(CIconView.self, in: XCTUnwrap(harness.window)).first)
        harness.window?.layoutIfNeeded()
        XCTAssertEqual(icon.frame.size, CGSize(width: 40, height: 80))
        try XCTUnwrap(harness.viewModel("root", as: CViewModel.self)).variableStore.setValue(name: "side", value: 60)
        settle()
        harness.window?.layoutIfNeeded()
        XCTAssertEqual(icon.frame.size, CGSize(width: 60, height: 120))
    }

    /// A negative or null width/height from an expression is no length (0.7.27):
    /// the constraint goes and the content decides, also after a number.
    func testNegativeOrNullSizeIsNoLength() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "id": "root", "type": "view", "content": {
          "variables": { "closed": { "type": "boolean", "initialValue": true } },
          "layout": { "width": 390, "height": 400 },
          "children": [
            { "id": "box", "type": "view", "content": {
              "layout": { "height": "{{closed ? 0 : null}}", "constraints": [ { "type": "top", "target": "superview" }, { "type": "leading", "target": "superview" }, { "type": "trailing", "target": "superview" } ] },
              "children": [ { "id": "txt", "type": "label", "content": { "properties": { "text": "Line" }, "style": { "text": { "fontSize": 17 } },
                "layout": { "constraints": [ { "type": "top", "target": "superview" }, { "type": "bottom", "target": "superview" }, { "type": "leading", "target": "superview" } ] } } } ] } },
            { "id": "tag", "type": "label", "content": { "properties": { "text": "Tag" }, "style": { "text": { "fontSize": 17 } },
              "layout": { "width": "{{closed ? 120 : -1}}", "constraints": [ { "type": "bottom", "target": "superview" }, { "type": "leading", "target": "superview" } ] } } } ] } }
        """)
        let window = try XCTUnwrap(harness.window)
        let views = find(UIView.self, in: window)
        let line = try XCTUnwrap(views.compactMap { $0 as? UILabel }.first { $0.text == "Line" })
        let box = try XCTUnwrap(sequence(first: line.superview, next: { $0?.superview }).compactMap { $0 }.first { $0 is CView })
        let tag = try XCTUnwrap(views.compactMap { $0 as? UILabel }.first { $0.text == "Tag" })
        window.layoutIfNeeded()
        XCTAssertEqual(box.frame.height, 0, accuracy: 0.5)
        XCTAssertEqual(tag.frame.width, 120, accuracy: 0.5)
        let store = try XCTUnwrap(harness.viewModel("root", as: CViewModel.self)).variableStore
        try store.setValue(name: "closed", value: false)
        settle()
        window.layoutIfNeeded()
        XCTAssertEqual(box.frame.height, tag.intrinsicContentSize.height, accuracy: 1, "null: the label inside decides")
        XCTAssertEqual(tag.frame.width, tag.intrinsicContentSize.width, accuracy: 1, "-1: the text decides")
        try store.setValue(name: "closed", value: true)
        settle()
        window.layoutIfNeeded()
        XCTAssertEqual(box.frame.height, 0, accuracy: 0.5, "a number again")
        XCTAssertEqual(tag.frame.width, 120, accuracy: 0.5)
    }

    // MARK: Collections

    func testOneDefinitionSplitsIntoAGroupPerValue() throws {
        let harness = RenderHarness()
        try harness.render("""
        { "id": "root", "type": "view", "content": {
            "variables": { "rows": { "type": "array", "initialValue": [ { "id": "a", "month": "May" }, { "id": "b", "month": "May" }, { "id": "c", "month": "June" } ] } },
            "layout": { "width": 390, "height": 844 },
            "children": [ { "id": "list", "type": "collection", "content": {
              "properties": { "sectionDefinitions": [
                { "key": "head", "data": "{{[{'id': 'head'}]}}", "templateName": "row" },
                { "key": "rows", "data": "{{rows}}", "groupBy": "item.month", "templateName": "row" } ] },
              "layout": { "type": "vertical", "leading": 0, "trailing": 0, "top": 0, "bottom": 0 },
              "templates": { "row": { "type": "label", "id": "row", "content": { "properties": { "text": "{{item.id}}" } } } }
            } } ] } }
        """)
        let sections = try XCTUnwrap(harness.viewModel("root.list", as: CCollectionViewModel.self)).currentSections
        XCTAssertEqual(sections.map(\.key), ["head", "May", "June"])
        XCTAssertEqual(sections.map(\.id), ["head", "rows/May", "rows/June"])
        XCTAssertEqual(sections.map(\.items.count), [1, 2, 1])
        XCTAssertEqual(sections[1].entry(in: ["rows": 1, "June": 2]), 1, "The definition's entry")
        XCTAssertEqual(sections[2].entry(in: ["rows": 1, "June": 2]), 2, "The group's own entry wins")
    }

    // MARK: Templates

    /// A template used inside another template takes its variables, as on a screen.
    func testTemplateInsideATemplateIsExpanded() throws {
        func template(_ json: String) throws -> DSL.Model.Component.Template { try decode(DSL.Model.Component.Template.self, json) }
        var resolver = TemplateResolver(templates: [
            try template(#"{ "id": "Card", "type": "view", "content": { "children": [ { "id": "inner", "type": "template", "templateId": "Title", "variables": { "value": "Hello" } } ] } }"#),
            try template(#"{ "id": "Title", "type": "view", "content": { "variables": { "value": { "type": "string", "initialValue": "" } }, "children": [ { "id": "words", "type": "label", "content": { "properties": { "text": "{{value}}" } } } ] } }"#),
            try template(#"{ "id": "Loop", "type": "view", "content": { "children": [ { "id": "again", "type": "template", "templateId": "Loop" } ] } }"#),
        ])
        resolver.resolveAllTemplates()
        let card = String(decoding: try JSONEncoder().encode(XCTUnwrap(resolver.resolvedTemplates["Card"])), as: UTF8.self)
        XCTAssertTrue(card.contains("{{value}}"), card)
        XCTAssertTrue(card.contains("Hello"), card)
        XCTAssertNotNil(resolver.resolvedTemplates["Loop"], "A template that contains itself ends")
    }

    // MARK: Screen size

    func testScreenSizeFollowsTheWindowUnlessTheAppHasItsOwn() throws {
        let harness = RenderHarness()
        let service = harness.service
        service.windowDidResize(to: CGSize(width: 320, height: 568), safeArea: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
        XCTAssertEqual(((service.appVariableStore.getValue(name: "screen") as? [String: Any])?["safeArea"] as? [String: Any])?["top"] as? Double, 20)
        XCTAssertEqual((service.appVariableStore.getValue(name: "screen") as? [String: Any])?["width"] as? Double, 320)
    }

    func testNumbersThatFollowTheScreenAreWorkedOutWhenADocumentLoads() throws {
        let service = RenderHarness().service
        service.windowDidResize(to: CGSize(width: 320, height: 568), safeArea: .zero)
        service.defineAppVariables([
            "unit": try decode(VariableDefinition.self, #"{ "type": "number", "computed": "{{screen.height < 700 ? 0.5 : 1}}" }"#),
            "gap": try decode(VariableDefinition.self, #"{ "type": "number", "computed": "{{unit * 8}}" }"#),
            "count": try decode(VariableDefinition.self, #"{ "type": "number", "initialValue": 3 }"#),
        ])
        let document = """
        { "constant": "{{20 * unit}}", "contentInsets": { "top": "{{gap}}", "left": 5 }, "itemSpacing": "{{count * unit}}",
          "width": "{{screen.width / 2}}", "text": "{{screen.width}}", "numberOfLines": "{{screen.width < 350 ? 1 : 2}}" }
        """
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: service.resolveScreenNumbers(Data(document.utf8))) as? [String: Any])
        XCTAssertEqual(out["constant"] as? Double, 10)
        XCTAssertEqual(out["contentInsets"] as? [String: Double], ["top": 4, "left": 5])
        XCTAssertEqual(out["numberOfLines"] as? Int, 1)
        XCTAssertEqual(out["itemSpacing"] as? String, "{{count * unit}}", "`count` can change")
        XCTAssertEqual(out["width"] as? String, "{{screen.width / 2}}", "width follows its expression live")
        XCTAssertEqual(out["text"] as? String, "{{screen.width}}")
        let plain = Data(#"{ "screen": "home", "text": "{{name}}" }"#.utf8)
        XCTAssertEqual(service.resolveScreenNumbers(plain), plain)
    }

    // MARK: Picker

    /// picker.md "Option Icons": the selected option's icon takes the indicator's
    /// place on the closed button, also with the default `showsCheckmark`; an
    /// option without an icon keeps the indicator.
    func testSelectedOptionIconReplacesTheIndicatorWithTheCheckmark() throws {
        let styleJSON = ##"{ "label": { "fontSize": 15, "color": "#333333" }, "indicator": "chevron.down" }"##
        let style = try decode(DSL.Model.Style.Picker.self, styleJSON)
        func png(_ icon: String?) -> Data? { CPickerView.pullDownConfiguration(style: style, optionIcon: icon).image?.pngData() }
        for (selected, icon) in [("a", "star.fill" as String?), ("b", nil)] {
            let harness = RenderHarness()
            let root = try harness.render("""
            { "id": "p", "type": "picker", "content": {
              "properties": { "displayMode": "menu", "selectedValue": "\(selected)",
                "options": [ { "value": "a", "label": "Alpha", "icon": "star.fill" }, { "value": "b", "label": "Beta" } ] },
              "style": \(styleJSON), "layout": { "width": 200, "height": 44 } } }
            """)
            settle()
            let button = try XCTUnwrap(find(UIButton.self, in: root).first)
            XCTAssertTrue(button.changesSelectionAsPrimaryAction, "the default marks the selected option")
            XCTAssertEqual(button.configuration?.image?.pngData(), png(icon), "selected \(selected)")
            XCTAssertNotEqual(png("star.fill"), png(nil))
        }
    }
}
