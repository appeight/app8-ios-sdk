//
//  PropertyResolver.swift
//  App8Engine
//

import Foundation

/// Resolves `{{expression}}` placeholders and `LocalizedString` lookups. When
/// constructed with a `TranslationStore`, the same active locale also drives
/// `ExpressionEvaluator`'s number/date formatters.
@MainActor
public final class PropertyResolver {
    private let parser = ExpressionParser()
    private let evaluator = ExpressionEvaluator()
    private weak var translationStore: TranslationStore?

    public init(translationStore: TranslationStore? = nil) {
        self.translationStore = translationStore
    }

    /// Check if a string contains expression placeholders
    public func containsExpression(_ string: String) -> Bool {
        return string.contains("{{") && string.contains("}}")
    }

    /// Resolve all expressions in a string value
    /// - Parameters:
    ///   - value: The string potentially containing {{expression}} placeholders
    ///   - context: Variable context for evaluation
    /// - Returns: Resolved string with expressions evaluated
    public func resolve(_ value: String, context: VariableContext) throws -> Any {
        try resolve(value, context: context, blankUndefined: false)
    }

    private func resolve(_ value: String, context: VariableContext, blankUndefined: Bool) throws -> Any {
        syncEvaluatorLocale()
        let trimmed = value.trimmingCharacters(in: .whitespaces)

        // A single whole-string expression returns the raw result, not stringified
        if trimmed.hasPrefix("{{") && trimmed.hasSuffix("}}") {
            let innerContent = String(trimmed.dropFirst(2).dropLast(2))
            // One expression when its closing `}}` (outside quotes and braces) ends the string.
            if !innerContent.contains("{{"),
               let close = ExpressionText.closingBraces(in: trimmed.dropFirst(2)),
               trimmed.distance(from: close, to: trimmed.endIndex) == 2 {
                let node = try parser.parse(value)
                return try evaluator.evaluate(node, context: context) ?? NSNull()
            }
        }

        return try resolveInterpolated(value, context: context, blankUndefined: blankUndefined)
    }

    /// An action's value: a name that is not defined inside a text reads as empty;
    /// a whole `{{expr}}` that fails still throws (variables.md, Expressions that fail).
    public func resolveBlankingUndefinedParts(_ value: String, context: VariableContext) throws -> Any {
        try resolve(value, context: context, blankUndefined: true)
    }

    /// Resolve expressions and always return a string (for text properties)
    public func resolveToString(_ value: String, context: VariableContext) throws -> String {
        let result = try resolve(value, context: context)
        return stringify(result)
    }

    /// A text shown to the user (a label's text): a name that is not defined
    /// at all (a screen parameter that was not given) reads as empty instead of
    /// leaving the raw `{{…}}` on screen. Other errors keep the expression.
    public func resolveDisplayText(_ value: String, context: VariableContext) throws -> String {
        do {
            return stringify(try resolve(value, context: context, blankUndefined: true))
        } catch VariableError.undefinedVariable {
            return ""
        }
    }

    /// Pipeline: i18n lookup (for `.key`) → `{{var}}` interpolation on the
    /// looked-up text. A missed key resolves to the key itself.
    public func resolveLocalizedToString(_ value: LocalizedString, context: VariableContext) throws -> String {
        switch value {
        case .literal(let s):
            return try resolveDisplayText(s, context: context)
        case .key(let k):
            let raw = translationStore?.lookup(key: k) ?? k
            return try resolveDisplayText(raw, context: context)
        }
    }

    /// Resolve a value that might be Any type
    public func resolveAny(_ value: Any, context: VariableContext) throws -> Any {
        if let stringValue = value as? String {
            if containsExpression(stringValue) {
                return try resolve(stringValue, context: context)
            }
            return stringValue
        }

        if let arrayValue = value as? [Any] {
            return try arrayValue.map { try resolveAny($0, context: context) }
        }

        if let dictValue = value as? [String: Any] {
            return try dictValue.mapValues { try resolveAny($0, context: context) }
        }

        return value
    }

    // MARK: - Private

    /// Push active locale and translation closure into the evaluator before
    /// each evaluate so `formatDate`/`formatCurrency`/`i18n(...)` see the
    /// current `setLocale(...)` override.
    private func syncEvaluatorLocale() {
        guard let store = translationStore else { return }
        evaluator.locale = store.activeLocaleObject
        evaluator.translationLookup = { [weak store] key in store?.lookup(key: key) }
    }

    private func resolveInterpolated(_ value: String, context: VariableContext, blankUndefined: Bool) throws -> String {
        var result = ""
        var remaining = value[...]

        while let startRange = remaining.range(of: "{{") {
            result += remaining[..<startRange.lowerBound]

            let afterStart = remaining[startRange.upperBound...]
            guard let close = ExpressionText.closingBraces(in: afterStart) else {
                // No closing }}, treat rest as literal
                result += remaining[startRange.lowerBound...]
                remaining = remaining[remaining.endIndex...]
                break
            }
            let endRange = close..<afterStart.index(close, offsetBy: 2)

            let expression = String(afterStart[..<endRange.lowerBound])
            let fullExpression = "{{\(expression)}}"

            do {
                let node = try parser.parse(fullExpression)
                let evaluated = try evaluator.evaluate(node, context: context)
                result += stringify(evaluated)
            } catch VariableError.undefinedVariable where blankUndefined {
                // A name that is not defined (a parameter not given) shows nothing.
            } catch {
                // On error, keep the original expression
                result += fullExpression
            }

            remaining = afterStart[endRange.upperBound...]
        }

        result += remaining

        return result
    }

    private func stringify(_ value: Any?) -> String {
        guard let value = value else { return "" }

        if value is NSNull { return "" }

        if let string = value as? String {
            return string
        }

        // An `NSNumber` from JSON bridges to `Bool` for 0 / 1; only a real
        // boolean prints as true / false.
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let d = number.doubleValue
            if d.isFinite, d.truncatingRemainder(dividingBy: 1) == 0, abs(d) < 9e15 { return String(Int(d)) }
            return String(d)
        }

        if let bool = value as? Bool {
            return bool ? "true" : "false"
        }

        if let int = value as? Int {
            return String(int)
        }

        if let double = value as? Double {
            if double.isFinite, double.truncatingRemainder(dividingBy: 1) == 0, abs(double) < 9e15 {
                return String(Int(double))
            }
            return String(double)
        }

        return String(describing: value)
    }
}
