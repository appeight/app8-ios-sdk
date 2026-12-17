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

    var isManual: Bool { load == "manual" }
}
