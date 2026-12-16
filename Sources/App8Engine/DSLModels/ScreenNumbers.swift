import Foundation

/// Layout and style numbers written as an expression of the screen's size (app8-dsl
/// `docs/variables.md`, "Numbers that follow the screen"):
///
///     "constant": "{{screen.height < 700 ? 16 : 24}}"
///     "itemSpacing": "{{16 * unit}}"          // `unit` is computed from `screen`
///
/// These properties are plain numbers to the decoder, so the expression is worked
/// out on the raw JSON when a document loads. Only expressions that read nothing
/// but `screen`, and app variables computed from it, qualify: their value does
/// not change while the document is up.
enum ScreenNumbers {

    /// The properties that take such an expression. `width`, `height` and `alpha` are
    /// not here: they take any expression and follow it live.
    static let keys: Set<String> = [
        "leading", "trailing", "top", "bottom", "left", "right", "constant",
        "spacing", "itemSpacing", "lineSpacing", "inset", "separatorInset", "length",
        "itemWidth", "itemHeight", "estimatedItemWidth", "estimatedItemHeight", "estimatedWidth", "estimatedHeight",
        "radius", "cornerRadius", "blurRadius", "lineWidth",
        "size", "fontSize", "symbolFontSize", "lineHeight", "letterSpacing", "numberOfLines", "columns",
        "indicatorSize", "indicatorSpacing",
        "bottomOffset", "sideInset"
    ]

    /// Keys that are numbers only inside one object: a tab bar's `barStyle.height`
    /// (a layout `height` elsewhere takes any expression and follows it live).
    static let keysInside: [String: Set<String>] = ["barStyle": ["height"]]

    /// `data` with the expressions replaced by their values; unchanged when it has none.
    @MainActor
    static func resolve(_ data: Data, names: Set<String>, context: VariableContext) -> Data {
        guard !names.isEmpty, data.range(of: Data("{{".utf8)) != nil,
              names.contains(where: { data.range(of: Data(($0 == "screen" ? "screen." : $0).utf8)) != nil }),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return data }
        let resolved = resolve(json, key: nil, parent: nil, names: names, resolver: PropertyResolver(), context: context)
        return resolved == json ? data : (try? JSONEncoder().encode(resolved)) ?? data
    }

    /// App variables that are fixed by the screen's size: computed from `screen` or from one another.
    static func names(in definitions: [String: VariableDefinition]) -> Set<String> {
        guard definitions["screen"] == nil else { return [] }
        var known: Set<String> = ["screen"]
        var grew = true
        while grew {
            grew = false
            for (name, definition) in definitions where !known.contains(name) {
                guard let computed = definition.computed, let read = ExpressionDependencies.names(in: [computed]),
                      !read.isEmpty, read.isSubset(of: known) else { continue }
                known.insert(name)
                grew = true
            }
        }
        return known
    }

    @MainActor
    private static func resolve(_ value: JSONValue, key: String?, parent: String?, names: Set<String>, resolver: PropertyResolver, context: VariableContext) -> JSONValue {
        switch value {
        case .object(let object):
            return .object(Dictionary(uniqueKeysWithValues: object.map { ($0, resolve($1, key: $0, parent: key, names: names, resolver: resolver, context: context)) }))
        case .array(let array):
            return .array(array.map { resolve($0, key: nil, parent: nil, names: names, resolver: resolver, context: context) })
        case .string(let text):
            guard let key, keys.contains(key) || parent.flatMap({ keysInside[$0] })?.contains(key) == true, text.contains("{{"),
                  let read = ExpressionDependencies.names(in: [text]), !read.isEmpty, read.isSubset(of: names),
                  let number = (try? resolver.resolve(text, context: context)) as? NSNumber else { return value }
            return .number(number.doubleValue)
        default:
            return value
        }
    }
}
