import Foundation

extension DSL.Model {

    /// One API call, described once for the app (`app.operations`, operations.md).
    struct Operation: Decodable, Sendable {
        let method: String?
        /// Missing for a live source (`live: true`).
        let url: String?
        /// A live source (operations.md, "Live sources"): the host pushes values for `source` with `params`. Since 0.7.27.
        let live: Bool?
        let source: String?
        let params: [String: AnyCodableValue]?
        let headers: [String: String]?
        let body: AnyCodableValue?
        /// Expression over `response`; the whole body without it.
        let result: String?
        let paging: Paging?
        /// Key that identifies an item of an array result (default `id`).
        let itemId: String?
        /// "none": runs between `App8.endSession()` and `startSession()` (sign-in). Since 0.7.27.
        let session: String?

        struct Paging: Decodable, Sendable {
            let size: Int?
            /// Expression over `response` that gives the next page's cursor.
            let next: String?
        }
    }
}

/// `query` on a variable: the variable holds the live result of an operation.
public struct VariableQuery: Codable, Sendable {
    public let operation: String
    public let params: [String: AnyCodableValue]?
    public let load: String?
    /// Seconds a change of `params` waits before the load; a newer change restarts the wait (0.7.27).
    public let debounce: Double?
    /// Run after the variable holds an answer (operations.md, "Query callbacks"). Not encoded.
    let onSuccess: DSL.Model.ActionList?
    let onError: DSL.Model.ActionList?

    var isManual: Bool { load == "manual" }
    /// `debounce` when positive and finite (at most 10 s).
    var debounceSeconds: TimeInterval? {
        guard let debounce, debounce.isFinite, debounce > 0 else { return nil }
        return min(debounce, 10)
    }

    private enum CodingKeys: String, CodingKey { case operation, params, load, debounce, onSuccess, onError }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        operation = try c.decode(String.self, forKey: .operation)
        params = try c.decodeIfPresent([String: AnyCodableValue].self, forKey: .params)
        load = try c.decodeIfPresent(String.self, forKey: .load)
        debounce = try c.decodeIfPresent(Double.self, forKey: .debounce)
        onSuccess = try c.decodeIfPresent(DSL.Model.ActionList.self, forKey: .onSuccess)
        onError = try c.decodeIfPresent(DSL.Model.ActionList.self, forKey: .onError)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(operation, forKey: .operation)
        try c.encodeIfPresent(params, forKey: .params)
        try c.encodeIfPresent(load, forKey: .load)
        try c.encodeIfPresent(debounce, forKey: .debounce)
    }
}
