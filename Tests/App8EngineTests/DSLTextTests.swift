//
//  DSLTextTests.swift
//  App8EngineTests
//
//  Chrome text fields (tab labels, navigation titles, back labels, bar button
//  labels, search placeholders) take `{"$i18n": "key"}` like a label's text.
//

import XCTest
@testable import App8Engine

final class DSLTextTests: XCTestCase {

    private let decoder = JSONDecoder()

    func test_tabLabelDecodesPlainAndKey() throws {
        let plain = try decoder.decode(DSL.Model.Tab.self, from: Data(#"{"id":"a","label":"Home","icon":"house","screen":"s"}"#.utf8))
        XCTAssertEqual(plain.label, "Home")
        let keyed = try decoder.decode(DSL.Model.Tab.self, from: Data(#"{"id":"a","label":{"$i18n":"tab.home"},"icon":"house","screen":"s"}"#.utf8))
        XCTAssertEqual(keyed.label, "{{i18n('tab.home')}}")
    }

    func test_navigationBarTextFieldsDecodeKeys() throws {
        let json = #"{"title":{"$i18n":"nav.title"},"backLabel":{"$i18n":"nav.back"},"rightAction":{"label":{"$i18n":"nav.save"},"action":{"type":"dismiss"}},"search":{"placeholder":{"$i18n":"nav.search"}}}"#
        let nav = try decoder.decode(DSL.Model.NavigationBar.self, from: Data(json.utf8))
        XCTAssertEqual(nav.title, "{{i18n('nav.title')}}")
        XCTAssertEqual(nav.backLabel, "{{i18n('nav.back')}}")
        XCTAssertEqual(nav.rightAction?.label, "{{i18n('nav.save')}}")
        XCTAssertEqual(nav.search?.placeholder, "{{i18n('nav.search')}}")
    }

    func test_absentOptionalFieldsStayNil() throws {
        let nav = try decoder.decode(DSL.Model.NavigationBar.self, from: Data(#"{"title":"Plain"}"#.utf8))
        XCTAssertEqual(nav.title, "Plain")
        XCTAssertNil(nav.backLabel)
    }

    @MainActor
    func test_keyTemplateResolvesInActiveLocale() {
        let store = TranslationStore()
        store.load(defaultLocale: "en", locales: ["en": ["tab.home": "HOME"], "ar": ["tab.home": "الرئيسية"]])
        store.setActive("ar")
        XCTAssertEqual(store.resolveKeyTemplate("{{i18n('tab.home')}}"), "الرئيسية")
        XCTAssertEqual(store.resolveKeyTemplate("{{i18n('missing.key')}}"), "missing.key")
        XCTAssertNil(store.resolveKeyTemplate("Home"))
    }
}
