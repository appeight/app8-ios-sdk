import Foundation

/// Deep equality of JSON-shaped values (what variables hold): the type counts (`1` is not
/// `"1"`, `true` is not `1`), lists in order, objects by keys (a key holding null is not a
/// missing key), nested all the way. Anything else is never equal (safe: it is sent on).
enum ValueEquality {
    static func equal(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (unwrap(lhs), unwrap(rhs)) {
        case (nil, nil): return true
        case (nil, _), (_, nil): return false
        case (let l?, let r?): return equalValues(l, r)
        }
    }

    private static func unwrap(_ v: Any?) -> Any? {
        guard let v else { return nil }
        let mirror = Mirror(reflecting: v)
        if mirror.displayStyle == .optional { return mirror.children.first.map { $0.value } }
        return v
    }

    private static func isBool(_ v: Any) -> Bool {
        if v is Bool { return true }
        if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() }
        return false
    }

    private static func equalValues(_ l: Any, _ r: Any) -> Bool {
        if l is NSNull || r is NSNull { return l is NSNull && r is NSNull }
        if isBool(l) || isBool(r) {
            guard isBool(l), isBool(r), let a = l as? Bool, let b = r as? Bool else { return false }
            return a == b
        }
        if let a = l as? String { return (r as? String) == a }
        if r is String { return false }
        if let a = l as? [Any] {
            guard let b = r as? [Any], a.count == b.count else { return false }
            return zip(a, b).allSatisfy { equal($0, $1) }
        }
        if let a = l as? [String: Any] {
            guard let b = r as? [String: Any], a.count == b.count else { return false }
            return a.allSatisfy { key, value in b.keys.contains(key) && equal(value, b[key] ?? nil) }
        }
        if let a = l as? NSNumber, let b = r as? NSNumber { return a == b }
        if let a = l as? Int, let b = r as? Int { return a == b }
        if let a = l as? Double, let b = r as? Double { return a == b }
        return false
    }
}
