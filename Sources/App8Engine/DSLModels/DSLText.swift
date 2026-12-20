import Foundation

/// A text field of the app's chrome (a tab label, a navigation title, a back
/// label, a bar button label, a search placeholder) that may be a plain string
/// or `{"$i18n": "key"}` (localization.md). A key becomes the template
/// `{{i18n('key')}}`, so it resolves through the same path as the field's
/// expressions: the active locale, then `{{…}}` interpolation of the rest.
@propertyWrapper
public struct DSLText: Decodable, Sendable {
    public var wrappedValue: String

    public init(wrappedValue: String) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        wrappedValue = DSLText.template(try LocalizedString(from: decoder))
    }

    static func template(_ value: LocalizedString) -> String {
        switch value {
        case .literal(let s):
            return s
        case .key(let k):
            // A key with a quote or a brace cannot sit in the template: shown as the key, like a missing translation.
            guard !k.contains("'"), !k.contains("{"), !k.contains("}") else { return k }
            return "{{i18n('\(k)')}}"
        }
    }
}

/// `DSLText` for an optional field: absent or null decodes to nil.
@propertyWrapper
public struct DSLTextOptional: Decodable, Sendable {
    public var wrappedValue: String?

    public init(wrappedValue: String?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        wrappedValue = single.decodeNil() ? nil : DSLText.template(try LocalizedString(from: decoder))
    }
}

extension KeyedDecodingContainer {
    func decode(_ type: DSLTextOptional.Type, forKey key: Key) throws -> DSLTextOptional {
        try decodeIfPresent(type, forKey: key) ?? DSLTextOptional(wrappedValue: nil)
    }
}
