import Foundation

extension DSL.Model {

    /// One API call, described once for the app (`app.operations`, operations.md).
    struct Operation: Decodable, Sendable {
        let method: String?
        let url: String
        let headers: [String: String]?
        let body: AnyCodableValue?
        /// Expression over `response`; the whole body without it.
        let result: String?
        let paging: Paging?
        /// Key that identifies an item of an array result (default `id`).
        let itemId: String?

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
