//
//  ExpressionEvaluator.swift
//  App8Engine
//

import Foundation

/// Evaluates parsed expression nodes against a variable context
@MainActor
public final class ExpressionEvaluator {
    private let allowedFunctions = Set([
        "length", "includes", "match", "filter", "map", "find", "first", "last",
        "parseInt", "parseFloat", "toString",
        "isArray", "keys", "values",
        "round", "floor", "ceil", "abs", "min", "max",
        "formatDate", "formatTime", "formatDuration", "formatMinutes",
        "ageInYears", "daysBetween", "timeAgo", "daysUntil",
        "formatCurrency", "formatNumber", "plural",
        "i18n",
        // String manipulation
        "uppercase", "lowercase", "trim", "replace", "split",
        "substring", "startsWith", "endsWith",
        // Array manipulation
        "sort", "reverse", "join", "concat", "slice", "sum",
        "prepend", "append", "uniqueBy", "remove",
        "sortBy", "merge", "groupRows",
        // Clock + date arithmetic
        "now", "today", "addDays", "addHours", "startOfDay",
        // Locale week (0.7.16)
        "startOfWeek", "weekdayIndex",
        // Regions (0.7.27)
        "regionName", "regionFlag",
        // JSON text (0.7.27)
        "parseJSON"
    ])

    public init() {}

    /// `system.region`: the device's region (ISO 3166 code, "GB"), "" when it has none.
    static func systemValues(locale: Locale = .current, keyboardHeight: Double = 0) -> [String: Any] {
        ["region": locale.region?.identifier ?? "",
         "keyboard": ["isVisible": keyboardHeight > 0, "height": keyboardHeight]]
    }

    /// Two letters A–Z (a region code: "GB"; "UN" numeric codes are not flags).
    static func isRegionCode(_ code: String) -> Bool {
        code.count == 2 && code.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    /// The flag emoji: each letter as its regional indicator symbol.
    static func flag(_ code: String) -> String {
        String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
    }

    /// Locale used by `formatDate`/`formatTime`/`formatCurrency`/`formatNumber`.
    /// Defaults to `Locale.current`; `PropertyResolver` overrides it from
    /// `TranslationStore.activeLocaleObject` before each resolve so that the
    /// SDK's `setLocale(...)` override also drives number/date formatting.
    public var locale: Locale = .current

    /// Locale whose first weekday drives `startOfWeek` / `weekdayIndex`.
    /// nil (the default) follows the device: `Calendar.autoupdatingCurrent`,
    /// i.e. the region and the user's "First Day of Week" setting. Not
    /// `locale`: an app's language override ("en") must not move the week
    /// start away from the device's region. Tests set it (en_US, de_AT).
    public var firstWeekdayLocale: Locale?

    /// Backs the `i18n(key)` function. Populated by `PropertyResolver` before
    /// each evaluate so the active-locale chain (incl. `Bundle.main` fallback)
    /// applies inside template expressions like `"{{i18n(title)}}"`.
    public var translationLookup: ((String) -> String?)?

    /// AST recursion depth — `evaluate` is the recursion point. The class is
    /// `@MainActor`, so a single counter is safe (no concurrent re-entry).
    private var evalDepth = 0

    /// Heuristic ReDoS guard: true when `pattern` has a quantified group whose
    /// body is also quantified (`(a+)+`, `(.*)*`) — the catastrophic-backtracking shape.
    static func hasNestedQuantifier(_ pattern: String) -> Bool {
        let chars = Array(pattern)
        var groupHasQuantifier: [Bool] = []   // one flag per open '('
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" { i += 2; continue }   // skip an escaped char
            switch c {
            case "(":
                groupHasQuantifier.append(false)
            case "+", "*", "{":
                if !groupHasQuantifier.isEmpty {
                    groupHasQuantifier[groupHasQuantifier.count - 1] = true
                }
            case ")":
                let innerQuantified = groupHasQuantifier.popLast() ?? false
                let next = i + 1 < chars.count ? chars[i + 1] : nil
                if innerQuantified, let next, next == "+" || next == "*" || next == "{" {
                    return true
                }
            default:
                break
            }
            i += 1
        }
        return false
    }

    public func evaluate(_ node: ExpressionNode, context: VariableContext) throws -> Any? {
        evalDepth += 1
        defer { evalDepth -= 1 }
        guard evalDepth <= EngineLimits.maxExpressionDepth else {
            throw ExpressionError.parseError("expression too deeply nested to evaluate")
        }

        switch node {
        case .literal(let value):
            return value.anyValue

        case .variable(let name):
            if let value = context.getValue(for: name) {
                return value
            }

            // Variable is defined but its value is nil — return nil rather than throwing.
            // This handles computed variables (e.g. first() with no match) and object
            // variables whose value hasn't been populated yet.
            if context.variableExists(name) {
                return nil
            }

            // Check for special variables
            if name == "event" {
                return nil
            }
            // `system` (variables.md, System values): the device's settings.
            if name == "system" {
                return Self.systemValues()
            }

            throw VariableError.undefinedVariable(name)

        case .binaryOperation(let op, let left, let right):
            return try evaluateBinaryOperation(op, left: left, right: right, context: context)

        case .unaryOperation(let op, let operand):
            return try evaluateUnaryOperation(op, operand: operand, context: context)

        case .functionCall(let name, let arguments):
            return try evaluateFunctionCall(name, arguments: arguments, context: context)

        case .memberAccess(let object, let member):
            return try evaluateMemberAccess(object: object, member: member, context: context)

        case .arrayAccess(let array, let index):
            return try evaluateArrayAccess(array: array, index: index, context: context)

        case .ternary(let condition, let trueValue, let falseValue):
            let conditionValue = try evaluate(condition, context: context)
            let isTrue = toBool(conditionValue)
            return try evaluate(isTrue ? trueValue : falseValue, context: context)

        case .arrayLiteral(let elements):
            // nil elements become NSNull so positions are preserved.
            return try elements.map { try evaluate($0, context: context) ?? NSNull() }

        case .objectLiteral(let entries):
            var object: [String: Any] = [:]
            for entry in entries { object[entry.key] = try evaluate(entry.value, context: context) ?? NSNull() }
            return object
        }
    }

    // MARK: - Binary Operations
    private func evaluateBinaryOperation(_ op: String, left: ExpressionNode, right: ExpressionNode, context: VariableContext) throws -> Any? {
        let leftValue = try evaluate(left, context: context)

        // Short-circuit evaluation for logical operators
        switch op {
        case "&&":
            if !toBool(leftValue) {
                return false
            }
            let rightValue = try evaluate(right, context: context)
            return toBool(rightValue)

        case "||":
            if toBool(leftValue) {
                return true
            }
            let rightValue = try evaluate(right, context: context)
            return toBool(rightValue)

        default:
            let rightValue = try evaluate(right, context: context)

            switch op {
            case "===":
                return isStrictlyEqual(leftValue, rightValue)
            case "!==":
                return !isStrictlyEqual(leftValue, rightValue)
            case "==":
                return isLooselyEqual(leftValue, rightValue)
            case "!=":
                return !isLooselyEqual(leftValue, rightValue)
            case ">":
                return try compare(leftValue, rightValue) > 0
            case ">=":
                return try compare(leftValue, rightValue) >= 0
            case "<":
                return try compare(leftValue, rightValue) < 0
            case "<=":
                return try compare(leftValue, rightValue) <= 0
            case "+":
                return try add(leftValue, rightValue)
            case "-":
                return try subtract(leftValue, rightValue)
            case "*":
                return try multiply(leftValue, rightValue)
            case "/":
                return try divide(leftValue, rightValue)
            case "%":
                return try modulo(leftValue, rightValue)
            default:
                throw ExpressionError.parseError("Unknown operator: \(op)")
            }
        }
    }

    // MARK: - Unary Operations
    private func evaluateUnaryOperation(_ op: String, operand: ExpressionNode, context: VariableContext) throws -> Any? {
        let value = try evaluate(operand, context: context)

        switch op {
        case "!":
            return !toBool(value)
        case "-":
            if let num = toNumber(value) {
                let result = -num
                return result.wholeIntOrSelf
            }
            throw ExpressionError.parseError("Cannot negate non-numeric value")
        default:
            throw ExpressionError.parseError("Unknown unary operator: \(op)")
        }
    }

    // MARK: - Function Calls
    private func evaluateFunctionCall(_ name: String, arguments: [ExpressionNode], context: VariableContext) throws -> Any? {
        guard allowedFunctions.contains(name) else {
            throw ExpressionError.parseError("Function '\(name)' is not allowed")
        }

        switch name {
        case "length":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("length() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)

            if let string = value as? String {
                return string.count
            } else if let array = value as? [Any] {
                return array.count
            } else if let array = value as? [Any?] {
                return array.count
            } else if let dict = value as? [String: Any] {
                return dict.count
            } else if let dict = value as? [String: Any?] {
                return dict.count
            }
            return 0

        case "includes":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("includes() expects 2 arguments")
            }
            let collection = try evaluate(arguments[0], context: context)
            let searchValue = try evaluate(arguments[1], context: context)

            if let string = collection as? String, let searchString = searchValue as? String {
                // Empty search string matches everything (matches JavaScript/Python semantics,
                // and makes live-search expressions trivially work when query is empty).
                if searchString.isEmpty { return true }
                return string.contains(searchString)
            } else if let array = collection as? [Any] {
                return array.contains { isLooselyEqual($0, searchValue) }
            } else if let array = collection as? [Any?] {
                return array.contains { isLooselyEqual($0, searchValue) }
            }
            return false

        case "match":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("match() expects 2 arguments")
            }
            let string = try evaluate(arguments[0], context: context) as? String ?? ""
            let pattern = try evaluate(arguments[1], context: context) as? String ?? ""

            // Bound the ReDoS surface before compiling an untrusted pattern.
            guard pattern.count <= EngineLimits.maxRegexPatternLength,
                  string.utf16.count <= EngineLimits.maxRegexInputLength else {
                return false
            }
            if Self.hasNestedQuantifier(pattern) { return false }

            do {
                let regex = try NSRegularExpression(pattern: pattern)
                let range = NSRange(location: 0, length: string.utf16.count)
                return regex.firstMatch(in: string, options: [], range: range) != nil
            } catch {
                return false
            }

        case "filter":
            guard arguments.count >= 1 else {
                throw ExpressionError.parseError("filter() expects at least 1 argument")
            }
            let array = try evaluate(arguments[0], context: context) as? [Any] ?? []
            guard arguments.count >= 2 else { return array }
            return try array.filter { element in
                toBool(try evaluate(arguments[1], context: context.overlaying("item", value: element)))
            }

        case "map":
            guard arguments.count >= 1 else {
                throw ExpressionError.parseError("map() expects at least 1 argument")
            }
            let array = try evaluate(arguments[0], context: context) as? [Any] ?? []
            guard arguments.count >= 2 else { return array }
            return try array.map { element in
                try evaluate(arguments[1], context: context.overlaying("item", value: element))
            }

        case "find", "first":
            guard arguments.count >= 1 else {
                throw ExpressionError.parseError("\(name)() expects at least 1 argument")
            }
            let array = try evaluate(arguments[0], context: context) as? [Any] ?? []
            guard arguments.count >= 2 else { return array.first }
            return try array.first { element in
                toBool(try evaluate(arguments[1], context: context.overlaying("item", value: element)))
            }

        case "last":
            guard arguments.count >= 1 else {
                throw ExpressionError.parseError("last() expects at least 1 argument")
            }
            let array = try evaluate(arguments[0], context: context) as? [Any] ?? []
            guard arguments.count >= 2 else { return array.last }
            return try array.last { element in
                toBool(try evaluate(arguments[1], context: context.overlaying("item", value: element)))
            }

        case "parseInt":
            guard arguments.count >= 1 else {
                throw ExpressionError.parseError("parseInt() expects at least 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)

            if let num = value as? Int {
                return num
            } else if let num = value as? Double {
                return Int(saturating: num)
            } else if let string = value as? String {
                return Int(string) ?? 0
            }
            return 0

        case "parseFloat":
            guard arguments.count >= 1 else {
                throw ExpressionError.parseError("parseFloat() expects at least 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)

            if let num = value as? Double {
                return num
            } else if let num = value as? Int {
                return Double(num)
            } else if let string = value as? String {
                return Double(string) ?? 0.0
            }
            return 0.0

        case "toString":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("toString() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)
            return toString(value)

        case "isArray":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("isArray() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)
            return value is [Any]

        case "keys":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("keys() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)

            if let dict = value as? [String: Any] {
                return Array(dict.keys)
            }
            return [] as [String]

        case "values":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("values() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)

            if let dict = value as? [String: Any] {
                return Array(dict.values)
            }
            return [] as [Any]

        // MARK: - String functions

        case "uppercase":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("uppercase() expects 1 argument")
            }
            return (try evaluate(arguments[0], context: context) as? String)?.uppercased() ?? ""

        case "lowercase":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("lowercase() expects 1 argument")
            }
            return (try evaluate(arguments[0], context: context) as? String)?.lowercased() ?? ""

        case "trim":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("trim() expects 1 argument")
            }
            return (try evaluate(arguments[0], context: context) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        case "replace":
            guard arguments.count == 3 else {
                throw ExpressionError.parseError("replace() expects 3 arguments (string, from, to)")
            }
            let s = try evaluate(arguments[0], context: context) as? String ?? ""
            let from = try evaluate(arguments[1], context: context) as? String ?? ""
            let to = try evaluate(arguments[2], context: context) as? String ?? ""
            guard !from.isEmpty else { return s }
            return s.replacingOccurrences(of: from, with: to)

        case "split":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("split() expects 2 arguments (string, separator)")
            }
            let s = try evaluate(arguments[0], context: context) as? String ?? ""
            let sep = try evaluate(arguments[1], context: context) as? String ?? ""
            if sep.isEmpty {
                return s.map { String($0) }
            }
            return s.components(separatedBy: sep)

        case "substring":
            guard (2...3).contains(arguments.count) else {
                throw ExpressionError.parseError("substring() expects 2 or 3 arguments (string, start, length?)")
            }
            let s = try evaluate(arguments[0], context: context) as? String ?? ""
            guard let start = toNumber(try evaluate(arguments[1], context: context)) else { return "" }
            let count = s.count
            // Clamp before `Int(...)` — NaN/infinity/out-of-range would trap.
            let startIdx = start.isNaN ? 0 : Int(min(max(start, 0), Double(count)))
            let from = s.index(s.startIndex, offsetBy: startIdx)
            if arguments.count == 3 {
                guard let length = toNumber(try evaluate(arguments[2], context: context)) else { return "" }
                let safeLength = (length.isNaN || length < 0) ? 0 : Int(min(length, Double(count)))
                let endIdx = min(startIdx + safeLength, count)
                let to = s.index(s.startIndex, offsetBy: endIdx)
                return String(s[from..<to])
            }
            return String(s[from...])

        case "startsWith":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("startsWith() expects 2 arguments")
            }
            let s = try evaluate(arguments[0], context: context) as? String ?? ""
            let prefix = try evaluate(arguments[1], context: context) as? String ?? ""
            return s.hasPrefix(prefix)

        case "endsWith":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("endsWith() expects 2 arguments")
            }
            let s = try evaluate(arguments[0], context: context) as? String ?? ""
            let suffix = try evaluate(arguments[1], context: context) as? String ?? ""
            return s.hasSuffix(suffix)

        // MARK: - Array functions

        case "sort":
            guard (1...2).contains(arguments.count) else {
                throw ExpressionError.parseError("sort() expects 1 or 2 arguments (array, ascending?)")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            let ascending: Bool = arguments.count == 2
                ? (try evaluate(arguments[1], context: context) as? Bool ?? true)
                : true
            return arr.sorted { a, b in
                let cmp = compareForSort(a, b)
                return ascending ? cmp < 0 : cmp > 0
            }

        case "sortBy":
            guard (2...3).contains(arguments.count) else {
                throw ExpressionError.parseError("sortBy() expects 2 or 3 arguments (array, key, ascending?)")
            }
            let source = try evaluate(arguments[0], context: context)
            guard let arr = source as? [Any] else { return source as Any }
            let key = try evaluate(arguments[1], context: context).map { "\($0)" } ?? ""
            let ascending = arguments.count == 3
                ? !((try evaluate(arguments[2], context: context) as? Bool) == false)
                : true
            return Self.sortBy(arr, key: key, ascending: ascending)

        case "merge":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("merge() expects 2 arguments")
            }
            let a = try evaluate(arguments[0], context: context)
            let b = try evaluate(arguments[1], context: context)
            if let da = a as? [String: Any], let db = b as? [String: Any] {
                return da.merging(db) { _, new in new }
            }
            if let aa = a as? [Any], let ab = b as? [Any] { return aa + ab }
            return a ?? NSNull()

        case "reverse":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("reverse() expects 1 argument")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            return Array(arr.reversed())

        case "join":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("join() expects 2 arguments (array, separator)")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            let sep = try evaluate(arguments[1], context: context) as? String ?? ""
            return arr.map { stringify($0) }.joined(separator: sep)

        case "sum":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("sum() expects 1 argument (array of numbers)")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            let total = arr.compactMap { toNumber($0) }.reduce(0, +)
            return total.truncatingRemainder(dividingBy: 1) == 0 && abs(total) < Double(Int.max) ? Int(total) as Any : total as Any

        case "concat":
            guard arguments.count >= 2 else {
                throw ExpressionError.parseError("concat() expects at least 2 arguments")
            }
            var result: [Any] = []
            for arg in arguments {
                if let arr = try evaluate(arg, context: context) as? [Any] {
                    result.append(contentsOf: arr)
                }
            }
            return result

        case "prepend", "append":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("\(name)() expects 2 arguments (array, value)")
            }
            var arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            let value = try evaluate(arguments[1], context: context) ?? NSNull()
            if name == "prepend" { arr.insert(value, at: 0) } else { arr.append(value) }
            return arr

        case "uniqueBy":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("uniqueBy() expects 2 arguments (array, key)")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            let key = toString(try evaluate(arguments[1], context: context))
            var seen: [Any?] = []
            var result: [Any] = []
            for element in arr {
                let raw = (element as? [String: Any])?[key]
                let keyValue: Any? = raw is NSNull ? nil : raw
                if seen.contains(where: { isStrictlyEqual($0, keyValue) || ($0 == nil && keyValue == nil) }) { continue }
                seen.append(keyValue)
                result.append(element)
            }
            return result

        case "groupRows":
            // groupRows(list, 'key') -> [{ key, items }] in order of first appearance (0.7.27).
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("groupRows() expects 2 arguments (array, key)")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            let key = toString(try evaluate(arguments[1], context: context))
            var keys: [Any?] = []
            var groups: [[Any]] = []
            for element in arr {
                let raw = (element as? [String: Any])?[key]
                let keyValue: Any? = raw is NSNull ? nil : raw
                if let i = keys.firstIndex(where: { isStrictlyEqual($0, keyValue) || ($0 == nil && keyValue == nil) }) {
                    groups[i].append(element)
                } else {
                    keys.append(keyValue)
                    groups.append([element])
                }
            }
            return zip(keys, groups).map { ["key": $0.0 ?? NSNull(), "items": $0.1] as [String: Any] }

        case "remove":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("remove() expects 2 arguments (array, value)")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            let value = try evaluate(arguments[1], context: context)
            return arr.filter { !isStrictlyEqual($0, value) && !isLooselyScalarEqual($0, value) }

        case "slice":
            guard (2...3).contains(arguments.count) else {
                throw ExpressionError.parseError("slice() expects 2 or 3 arguments (array, start, end?)")
            }
            let arr = try evaluate(arguments[0], context: context) as? [Any] ?? []
            guard let start = toNumber(try evaluate(arguments[1], context: context)) else { return [] as [Any] }
            let startIdx = max(0, min(Int(saturating: start), arr.count))
            let endIdx: Int
            if arguments.count == 3 {
                guard let e = toNumber(try evaluate(arguments[2], context: context)) else { return [] as [Any] }
                endIdx = max(startIdx, min(Int(saturating: e), arr.count))
            } else {
                endIdx = arr.count
            }
            return Array(arr[startIdx..<endIdx])

        case "round":
            guard (1...2).contains(arguments.count) else {
                throw ExpressionError.parseError("round() expects 1 or 2 arguments")
            }
            let value = try evaluate(arguments[0], context: context)
            if arguments.count == 2 {
                let decimalsValue = try evaluate(arguments[1], context: context)
                if let num = toNumber(value), let decimals = toNumber(decimalsValue) {
                    let factor = pow(10.0, decimals)
                    return (num * factor).rounded() / factor
                }
                return value
            }
            if let num = toNumber(value) {
                return Int(saturating: num.rounded())
            }
            return 0

        case "floor":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("floor() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)
            if let num = toNumber(value) {
                return Int(saturating: floor(num))
            }
            return 0

        case "ceil":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("ceil() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)
            if let num = toNumber(value) {
                return Int(saturating: ceil(num))
            }
            return 0

        case "abs":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("abs() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)
            if let num = toNumber(value) {
                let result = Swift.abs(num)
                return result.wholeIntOrSelf
            }
            return 0

        case "min":
            guard arguments.count >= 2 else {
                throw ExpressionError.parseError("min() expects at least 2 arguments")
            }
            var minValue: Double?
            for arg in arguments {
                let value = try evaluate(arg, context: context)
                if let num = toNumber(value) {
                    if let current = minValue {
                        minValue = Swift.min(current, num)
                    } else {
                        minValue = num
                    }
                }
            }
            if let result = minValue {
                return result.wholeIntOrSelf
            }
            return 0

        case "max":
            guard arguments.count >= 2 else {
                throw ExpressionError.parseError("max() expects at least 2 arguments")
            }
            var maxValue: Double?
            for arg in arguments {
                let value = try evaluate(arg, context: context)
                if let num = toNumber(value) {
                    if let current = maxValue {
                        maxValue = Swift.max(current, num)
                    } else {
                        maxValue = num
                    }
                }
            }
            if let result = maxValue {
                return result.wholeIntOrSelf
            }
            return 0

        // MARK: Formatting — Date & Time
        // Every date function gives null for an input that does not parse (variables.md).

        case "formatDate":
            guard (1...2).contains(arguments.count) else {
                throw ExpressionError.parseError("formatDate() expects 1 or 2 arguments")
            }
            let dateVal = try evaluate(arguments[0], context: context)
            guard let date = parseDate(dateVal) else { return nil }
            let style = arguments.count == 2 ? toString(try evaluate(arguments[1], context: context)) : "medium"
            let format: String
            switch style {
            case "short":        format = "MMM d"
            case "medium":       format = "MMM d, yyyy"
            case "long":         format = "MMMM d, yyyy"
            case "weekday":      format = "EEEE, MMM d"
            case "weekdayShort": format = "EEE"
            default:             format = style
            }
            return ExpressionFormatters.date(format: format, locale: self.locale).string(from: date)

        case "formatTime":
            guard (1...2).contains(arguments.count) else {
                throw ExpressionError.parseError("formatTime() expects 1 or 2 arguments")
            }
            let dateVal = try evaluate(arguments[0], context: context)
            guard let date = parseDate(dateVal) else { return nil }
            let timeFormat = arguments.count == 2 ? toString(try evaluate(arguments[1], context: context)) : "12h"
            return ExpressionFormatters.date(format: timeFormat == "24h" ? "HH:mm" : "h:mm a", locale: self.locale).string(from: date)

        case "formatDuration":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("formatDuration() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)
            let totalSeconds = Int(saturating: toNumber(value) ?? 0)
            let h = totalSeconds / 3600
            let m = (totalSeconds % 3600) / 60
            let s = totalSeconds % 60
            if h > 0 {
                return String(format: "%d:%02d:%02d", h, m, s)
            }
            return String(format: "%d:%02d", m, s)

        case "formatMinutes":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("formatMinutes() expects 1 argument")
            }
            let value = try evaluate(arguments[0], context: context)
            let total = Int(saturating: toNumber(value) ?? 0)
            let h = total / 60
            let m = total % 60
            if h == 0 { return "\(total) min" }
            if m == 0 { return "\(h)h" }
            return "\(h)h \(m)min"

        case "ageInYears":
            ClockReads.day = true
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("ageInYears() expects 1 argument")
            }
            let dateVal = try evaluate(arguments[0], context: context)
            guard let birthdate = parseDate(dateVal) else { return nil }
            let years = Calendar.current.dateComponents([.year], from: birthdate, to: Date()).year ?? 0
            return max(0, years)

        case "daysBetween":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("daysBetween() expects 2 arguments")
            }
            let startVal = try evaluate(arguments[0], context: context)
            let endVal   = try evaluate(arguments[1], context: context)
            guard let start = parseDate(startVal), let end = parseDate(endVal) else { return nil }
            let days = Calendar.current.dateComponents([.day], from: start, to: end).day ?? 0
            return Swift.abs(days)

        case "timeAgo":
            ClockReads.time = true
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("timeAgo() expects 1 argument")
            }
            let dateVal = try evaluate(arguments[0], context: context)
            guard let date = parseDate(dateVal) else { return nil }
            let seconds = Int(Date().timeIntervalSince(date))
            if seconds < 60 { return "just now" }
            let minutes = seconds / 60
            if minutes < 60 { return "\(minutes) minute\(minutes == 1 ? "" : "s") ago" }
            let hours = minutes / 60
            if hours < 24 { return "\(hours) hour\(hours == 1 ? "" : "s") ago" }
            let days = hours / 24
            if days == 1 { return "yesterday" }
            return "\(days) days ago"

        case "now":
            ClockReads.time = true
            return Self.isoString(Date())

        case "today":
            ClockReads.day = true
            return Self.dateOnlyString(Date())

        case "addDays", "addHours":
            guard arguments.count == 2 else {
                throw ExpressionError.parseError("\(name)() expects 2 arguments (date, n)")
            }
            let raw = try evaluate(arguments[0], context: context)
            guard let date = parseDate(raw), let n = toNumber(try evaluate(arguments[1], context: context)) else { return nil }
            if name == "addHours" {
                return Self.isoString(date.addingTimeInterval(n * 3600))
            }
            let days = Int(n)   // whole days, truncated toward zero
            if let s = raw as? String, Self.isDateOnly(s) {
                guard let moved = Calendar.current.date(byAdding: .day, value: days, to: date) else { return nil }
                return Self.dateOnlyString(moved)
            }
            return Self.isoString(date.addingTimeInterval(Double(days) * 86_400))

        case "startOfDay":
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("startOfDay() expects 1 argument")
            }
            guard let date = parseDate(try evaluate(arguments[0], context: context)) else { return nil }
            return Self.isoString(Calendar.current.startOfDay(for: date))

        case "regionName", "regionFlag":
            // A region's name in the user's language, or its flag (variables.md, Regions).
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("\(name)() expects 1 argument")
            }
            let code = toString(try evaluate(arguments[0], context: context)).trimmingCharacters(in: .whitespaces).uppercased()
            guard Self.isRegionCode(code) else { return "" }
            if name == "regionFlag" { return Self.flag(code) }
            return locale.localizedString(forRegionCode: code) ?? code

        case "parseJSON":
            // The value a JSON text holds (variables.md, parseJSON), nil when the
            // argument is no text or no JSON. Plain data: strings in it are never
            // evaluated as expressions.
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("parseJSON() expects 1 argument")
            }
            guard let text = try evaluate(arguments[0], context: context) as? String,
                  let data = text.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])

        case "startOfWeek", "weekdayIndex":
            // The week of `date` in the device time zone, starting on the
            // locale's first weekday. weekdayIndex: 0 = that first weekday.
            // startOfWeek keeps the input's shape like addDays: a date gives
            // a date, a date-time the start of that day as UTC (startOfDay).
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("\(name)() expects 1 argument")
            }
            let raw = try evaluate(arguments[0], context: context)
            guard let date = parseDate(raw) else { return nil }
            let calendar = weekCalendar()
            let index = (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
            if name == "weekdayIndex" { return index }
            guard let first = calendar.date(byAdding: .day, value: -index, to: calendar.startOfDay(for: date)) else { return nil }
            if let s = raw as? String, Self.isDateOnly(s) {
                return Self.dateOnlyString(first)
            }
            return Self.isoString(calendar.startOfDay(for: first))

        case "daysUntil":
            ClockReads.day = true
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("daysUntil() expects 1 argument")
            }
            let dateVal = try evaluate(arguments[0], context: context)
            guard let future = parseDate(dateVal) else { return nil }
            let today = Calendar.current.startOfDay(for: Date())
            let target = Calendar.current.startOfDay(for: future)
            return Calendar.current.dateComponents([.day], from: today, to: target).day ?? 0

        // MARK: Formatting — Number & Currency

        case "formatCurrency":
            guard (1...2).contains(arguments.count) else {
                throw ExpressionError.parseError("formatCurrency() expects 1 or 2 arguments")
            }
            let value = try evaluate(arguments[0], context: context)
            guard let num = toNumber(value) else { return "" }
            let code = arguments.count == 2 ? toString(try evaluate(arguments[1], context: context)) : nil
            let currFmt = ExpressionFormatters.number(.currency, locale: self.locale, currencyCode: code)
            return currFmt.string(from: NSNumber(value: num)) ?? ""

        case "formatNumber":
            guard (1...2).contains(arguments.count) else {
                throw ExpressionError.parseError("formatNumber() expects 1 or 2 arguments")
            }
            let value = try evaluate(arguments[0], context: context)
            guard let num = toNumber(value) else { return "" }
            let numStyle = arguments.count == 2 ? toString(try evaluate(arguments[1], context: context)) : "decimal"
            if numStyle == "percent" {
                return "\(Int((num * 100).rounded()))%"
            }
            let numFmt = ExpressionFormatters.number(.decimal, locale: self.locale)
            return numFmt.string(from: NSNumber(value: num)) ?? toString(value)

        // MARK: Formatting — String

        case "plural":
            guard arguments.count == 3 else {
                throw ExpressionError.parseError("plural() expects 3 arguments: count, singular, plural")
            }
            let countVal    = try evaluate(arguments[0], context: context)
            let singularVal = toString(try evaluate(arguments[1], context: context))
            let pluralVal   = toString(try evaluate(arguments[2], context: context))
            let count = Int(saturating: toNumber(countVal) ?? 0)
            return count == 1 ? "\(count) \(singularVal)" : "\(count) \(pluralVal)"

        case "i18n":
            // Inline form of the `{"$i18n": "key"}` marker — same lookup chain.
            // On miss returns the key itself so unlocalised values are visible.
            guard arguments.count == 1 else {
                throw ExpressionError.parseError("i18n() expects 1 argument: key")
            }
            let key = toString(try evaluate(arguments[0], context: context))
            return translationLookup?(key) ?? key

        default:
            throw ExpressionError.parseError("Unknown function: \(name)")
        }
    }

    // MARK: - Member Access
    private func evaluateMemberAccess(object: ExpressionNode, member: String, context: VariableContext) throws -> Any? {
        let objectValue = try evaluate(object, context: context)

        // Handle dictionary access (both [String: Any] and [String: Any?] from getAllValues())
        if let dict = objectValue as? [String: Any] {
            return dict[member]
        } else if let dict = objectValue as? [String: Any?] {
            return dict[member] ?? nil
        }

        // Handle special properties
        if let string = objectValue as? String {
            switch member {
            case "length":
                return string.count
            default:
                break
            }
        } else if let array = objectValue as? [Any] {
            switch member {
            case "length":
                return array.count
            default:
                break
            }
        }

        return nil
    }

    // MARK: - Array Access
    private func evaluateArrayAccess(array: ExpressionNode, index: ExpressionNode, context: VariableContext) throws -> Any? {
        let arrayValue = try evaluate(array, context: context)
        let indexValue = try evaluate(index, context: context)

        // Object key access: `map[key]`. A string key reads the property; a
        // number reads the key of that number as a string. Missing → null.
        if let object = arrayValue as? [String: Any] {
            let key: String
            if let s = indexValue as? String {
                key = s
            } else if let n = toNumber(indexValue) {
                key = n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
            } else {
                return nil
            }
            guard let value = object[key], !(value is NSNull) else { return nil }
            return value
        }

        guard let array = arrayValue as? [Any] else {
            return nil
        }

        guard let index = toNumber(indexValue).map({ Int($0) }) else {
            throw ExpressionError.parseError("Array index must be a number")
        }

        guard index >= 0 && index < array.count else {
            return nil
        }

        return array[index]
    }

    // MARK: - Helper Methods
    private func toBool(_ value: Any?) -> Bool {
        if let bool = value as? Bool {
            return bool
        }
        if let num = value as? NSNumber {
            return num.boolValue
        }
        if let string = value as? String {
            return !string.isEmpty
        }
        if let array = value as? [Any] {
            return !array.isEmpty
        }
        if let dict = value as? [String: Any] {
            return !dict.isEmpty
        }
        if value == nil || value is NSNull {
            return false
        }
        return true
    }

    private func stringify(_ value: Any?) -> String {
        guard let value = value else { return "" }
        if let s = value as? String { return s }
        if let i = value as? Int { return String(i) }
        if let d = value as? Double {
            // Drop trailing ".0" for whole-number doubles
            return d.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(d))
                : String(d)
        }
        if let b = value as? Bool { return b ? "true" : "false" }
        if value is NSNull { return "" }
        return "\(value)"
    }

    /// Loose comparison for sort: returns -1 if a<b, 0 if equal, 1 if a>b.
    /// Numbers compare numerically, strings compare lexicographically,
    /// mixed types fall back to stringified comparison.
    private func compareForSort(_ a: Any, _ b: Any) -> Int {
        if let na = toNumber(a), let nb = toNumber(b) {
            if na < nb { return -1 }
            if na > nb { return 1 }
            return 0
        }
        let sa = stringify(a)
        let sb = stringify(b)
        if sa < sb { return -1 }
        if sa > sb { return 1 }
        return 0
    }

    private func toNumber(_ value: Any?) -> Double? {
        if let num = value as? Double {
            return num
        }
        if let num = value as? Int {
            return Double(num)
        }
        if let num = value as? NSNumber {
            return num.doubleValue
        }
        if let string = value as? String {
            // "nan" / "inf" parse as Double but are not DSL numbers.
            return Double(string).flatMap { $0.isFinite ? $0 : nil }
        }
        return nil
    }

    private func toString(_ value: Any?) -> String {
        if let string = value as? String {
            return string
        }
        if let bool = value as? Bool {
            return bool ? "true" : "false"
        }
        if let num = value as? Int {
            return String(num)
        }
        if let num = value as? Double {
            return String(num)
        }
        guard let value, !(value is NSNull) else {
            return ""
        }
        // Arrays / objects → compact JSON with sorted keys (JS `JSON.stringify`
        // shape), e.g. `[1,"a",true]`, `{"a":"x","b":1}`. Never Swift's
        // `Optional([...])` / `["k": v]` debug descriptions.
        if value is [Any] || value is [String: Any],
           let json = Self.compactJSON(value) {
            return json
        }
        return String(describing: value)
    }

    /// Compact, key-sorted JSON for collection values; nil when the value
    /// holds something JSONSerialization can't encode.
    static func compactJSON(_ value: Any) -> String? {
        let sanitized = jsonSafe(value)
        guard JSONSerialization.isValidJSONObject(sanitized),
              let data = try? JSONSerialization.data(
                withJSONObject: sanitized,
                options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
              ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Bool must stay Bool (not 1/0) and nested optionals collapse to null.
    private static func jsonSafe(_ value: Any) -> Any {
        if let array = value as? [Any] { return array.map(jsonSafe) }
        if let dict = value as? [String: Any] { return dict.mapValues(jsonSafe) }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let wrapped = mirror.children.first?.value else { return NSNull() }
            return jsonSafe(wrapped)
        }
        return value
    }

    /// `YYYY-MM-DDTHH:mm:ssZ` in UTC, whole seconds.
    static func isoString(_ date: Date) -> String {
        let fmt = ExpressionFormatters.iso([.withInternetDateTime], utc: true)
        return fmt.string(from: Date(timeIntervalSince1970: floor(date.timeIntervalSince1970)))
    }

    /// `YYYY-MM-DD` in the device's time zone.
    static func dateOnlyString(_ date: Date) -> String {
        return ExpressionFormatters.date(format: "yyyy-MM-dd", locale: nil, timeZone: Calendar.current.timeZone, posix: true).string(from: date)
    }

    /// Gregorian, in the device time zone, with the first weekday of
    /// `firstWeekdayLocale` (or the device's).
    private func weekCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Calendar.current.timeZone
        if let firstWeekdayLocale {
            var localized = Calendar(identifier: .gregorian)
            localized.locale = firstWeekdayLocale
            calendar.firstWeekday = localized.firstWeekday
        } else {
            calendar.firstWeekday = Calendar.autoupdatingCurrent.firstWeekday
        }
        return calendar
    }

    static func isDateOnly(_ s: String) -> Bool {
        // `yyyy-MM-dd`, checked by hand: a regular expression per date cost more than the date.
        let u = Array(s.utf8)
        guard u.count == 10, u[4] == 45, u[7] == 45 else { return false }
        return [0, 1, 2, 3, 5, 6, 8, 9].allSatisfy { (48...57).contains(u[$0]) }
    }

    /// `==` for strings, numbers and booleans (used by `remove`).
    private func isLooselyScalarEqual(_ left: Any?, _ right: Any?) -> Bool {
        guard let left, let right, !(left is [Any]), !(left is [String: Any]),
              !(right is [Any]), !(right is [String: Any]) else { return false }
        return isLooselyEqual(left, right)
    }

    private func parseDate(_ value: Any?) -> Date? {
        // A number is milliseconds since 1970 (UTC). Since 0.7.27. Not a boolean.
        if !(value is Bool), let n = value as? NSNumber ?? (value as? Int).map({ NSNumber(value: $0) }) ?? (value as? Double).map({ NSNumber(value: $0) }) {
            let ms = n.doubleValue
            guard ms.isFinite, abs(ms) <= 8.64e15, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return Date(timeIntervalSince1970: ms.rounded(.towardZero) / 1000)
        }
        guard let str = value as? String else { return nil }
        // Full datetime with timezone — ISO8601 handles this correctly
        // Date-only (yyyy-MM-dd): parse in local timezone so that
        // Calendar.startOfDay gives the correct local date, not a UTC-shifted one
        if str.utf8.count == 10, Self.isDateOnly(str) {
            return ExpressionFormatters.date(format: "yyyy-MM-dd", locale: nil, timeZone: Calendar.current.timeZone).date(from: str)
        }
        if let d = ExpressionFormatters.iso([.withInternetDateTime, .withFractionalSeconds]).date(from: str) { return d }
        if let d = ExpressionFormatters.iso([.withInternetDateTime]).date(from: str) { return d }
        let dateFmt = ExpressionFormatters.date(format: "yyyy-MM-dd", locale: nil, timeZone: Calendar.current.timeZone)
        if let d = dateFmt.date(from: str) { return d }
        return nil
    }

    private func isStrictlyEqual(_ left: Any?, _ right: Any?) -> Bool {
        if left == nil && right == nil { return true }
        if left is NSNull && right is NSNull { return true }
        if left == nil || right == nil { return false }
        if left is NSNull || right is NSNull { return false }

        if let leftString = left as? String, let rightString = right as? String {
            return leftString == rightString
        }
        if let leftBool = left as? Bool, let rightBool = right as? Bool {
            return leftBool == rightBool
        }
        if let leftInt = left as? Int, let rightInt = right as? Int {
            return leftInt == rightInt
        }
        if let leftDouble = left as? Double, let rightDouble = right as? Double {
            return leftDouble == rightDouble
        }
        if let leftArray = left as? [Any], let rightArray = right as? [Any] {
            return leftArray.count == rightArray.count &&
                   zip(leftArray, rightArray).allSatisfy { isStrictlyEqual($0.0, $0.1) }
        }
        if let leftDict = left as? [String: Any], let rightDict = right as? [String: Any] {
            return leftDict.count == rightDict.count &&
                   leftDict.allSatisfy { key, value in
                       rightDict[key].map { isStrictlyEqual(value, $0) } ?? false
                   }
        }

        return false
    }

    private func isLooselyEqual(_ left: Any?, _ right: Any?) -> Bool {
        if left == nil && right == nil { return true }
        if left is NSNull && right is NSNull { return true }
        if (left == nil && right is NSNull) || (left is NSNull && right == nil) { return true }

        if let leftNum = toNumber(left), let rightNum = toNumber(right) {
            return leftNum == rightNum
        }

        if left is String || right is String {
            let leftString = toString(left)
            let rightString = toString(right)
            return leftString == rightString
        }

        if let leftBool = left as? Bool, let rightBool = right as? Bool {
            return leftBool == rightBool
        }

        return false
    }

    private func compare(_ left: Any?, _ right: Any?) throws -> Int {
        if let leftNum = toNumber(left), let rightNum = toNumber(right) {
            if leftNum < rightNum { return -1 }
            if leftNum > rightNum { return 1 }
            return 0
        }

        let leftString = toString(left)
        let rightString = toString(right)
        return leftString.compare(rightString).rawValue
    }

    private func add(_ left: Any?, _ right: Any?) throws -> Any {
        if left is String || right is String {
            return toString(left) + toString(right)
        }

        if let leftNum = toNumber(left), let rightNum = toNumber(right) {
            let result = leftNum + rightNum
            return result.wholeIntOrSelf
        }

        if let leftArray = left as? [Any], let rightArray = right as? [Any] {
            return leftArray + rightArray
        }

        throw ExpressionError.parseError("Cannot add values of incompatible types")
    }

    private func subtract(_ left: Any?, _ right: Any?) throws -> Any {
        guard let leftNum = toNumber(left), let rightNum = toNumber(right) else {
            throw ExpressionError.parseError("Cannot subtract non-numeric values")
        }

        let result = leftNum - rightNum
        return result.wholeIntOrSelf
    }

    private func multiply(_ left: Any?, _ right: Any?) throws -> Any {
        guard let leftNum = toNumber(left), let rightNum = toNumber(right) else {
            throw ExpressionError.parseError("Cannot multiply non-numeric values")
        }

        let result = leftNum * rightNum
        return result.wholeIntOrSelf
    }

    private func divide(_ left: Any?, _ right: Any?) throws -> Any {
        guard let leftNum = toNumber(left), let rightNum = toNumber(right) else {
            throw ExpressionError.parseError("Cannot divide non-numeric values")
        }

        guard rightNum != 0 else {
            throw ExpressionError.parseError("Division by zero")
        }

        return leftNum / rightNum
    }

    private func modulo(_ left: Any?, _ right: Any?) throws -> Any {
        guard let leftNum = toNumber(left), let rightNum = toNumber(right) else {
            throw ExpressionError.parseError("Cannot modulo non-numeric values")
        }

        guard rightNum != 0 else {
            throw ExpressionError.parseError("Modulo by zero")
        }

        let result = leftNum.truncatingRemainder(dividingBy: rightNum)
        return result.wholeIntOrSelf
    }
}

// MARK: - sortBy (variables.md, sortBy)

extension ExpressionEvaluator {
    private enum SortKey {
        case number(Double)
        case string(String)
    }

    /// A number (not a JSON boolean), a string, or nil (missing).
    private static func sortKey(_ value: Any?) -> SortKey? {
        switch value {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.doubleValue.isFinite ? .number(n.doubleValue) : nil
        case is Bool: return nil
        case let i as Int: return .number(Double(i))
        case let d as Double: return d.isFinite ? .number(d) : nil
        case let s as String: return .string(s)
        default: return nil
        }
    }

    private static func value(at path: String, in element: Any) -> Any? {
        var current: Any? = element
        for part in path.split(separator: ".", omittingEmptySubsequences: false) {
            guard let dict = current as? [String: Any] else { return nil }
            current = dict[String(part)]
        }
        return current
    }

    /// Stable: numbers numerically before strings (ascending), strings by
    /// Unicode code point; descending reverses that; missing values last.
    static func sortBy(_ array: [Any], key: String, ascending: Bool) -> [Any] {
        let keyed = array.enumerated().map { (index: $0.offset, element: $0.element, key: sortKey(value(at: key, in: $0.element))) }
        let sorted = keyed.sorted { a, b in
            guard let ka = a.key, let kb = b.key else {
                if (a.key == nil) == (b.key == nil) { return a.index < b.index }
                return a.key != nil
            }
            var c: Int
            switch (ka, kb) {
            case let (.number(x), .number(y)): c = x < y ? -1 : (x > y ? 1 : 0)
            case let (.string(x), .string(y)):
                c = x.unicodeScalars.lexicographicallyPrecedes(y.unicodeScalars) ? -1
                    : (y.unicodeScalars.lexicographicallyPrecedes(x.unicodeScalars) ? 1 : 0)
            case (.number, .string): c = -1
            case (.string, .number): c = 1
            }
            if !ascending { c = -c }
            return c != 0 ? c < 0 : a.index < b.index
        }
        return sorted.map(\.element)
    }
}
