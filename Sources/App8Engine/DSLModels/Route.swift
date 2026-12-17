import Foundation

extension DSL.Model {

    /// One entry of `routes` in app.json (routes.md): a path pattern and what
    /// a link to it does. Since 0.7.27.
    struct Route: Decodable, Sendable {
        let path: String
        /// Expression (or plain boolean) over app variables and `route`.
        let condition: AnyCodableValue?
        let pending: Bool
        let tab: String?
        let popToRoot: Bool
        let push: [Push]
        let present: Present?
        let action: ActionList?

        /// The parsed `path`; nil when the pattern is unusable (a `{name*}` not last).
        let pattern: RoutePattern?

        struct Push: Decodable, Sendable {
            let screen: String
            let params: [String: AnyCodableValue]?
            let transition: ScreenTransition?
            /// "tabs": pushed on the flow's stack, over the tab bar screen (navigation.md, Push above the tab bar).
            let over: String?
        }

        struct Present: Decodable, Sendable {
            let screen: String
            let params: [String: AnyCodableValue]?
            let presentation: Action.PresentationStyle?
            let detents: [Action.SheetDetent]?
            let grabber: Bool?
            let transition: ScreenTransition?
        }

        private enum CodingKeys: String, CodingKey {
            case path, condition, pending, tab, popToRoot, push, present, action
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = try c.decode(String.self, forKey: .path)
            condition = try? c.decodeIfPresent(AnyCodableValue.self, forKey: .condition)
            pending = ((try? c.decodeIfPresent(Bool.self, forKey: .pending)) ?? nil) ?? false
            tab = (try? c.decodeIfPresent(String.self, forKey: .tab)) ?? nil
            popToRoot = ((try? c.decodeIfPresent(Bool.self, forKey: .popToRoot)) ?? nil) ?? false
            push = ((try? c.decodeIfPresent(SafeArray<Push>.self, forKey: .push)) ?? nil)?.elements ?? []
            present = (try? c.decodeIfPresent(Present.self, forKey: .present)) ?? nil
            action = (try? c.decodeIfPresent(ActionList.self, forKey: .action)) ?? nil
            pattern = RoutePattern(path)
        }

        /// The screen a link through this route ends on, if it opens one.
        var lastScreen: String? { present?.screen ?? push.last?.screen }

        /// True when the route moves between screens (anything but an action alone).
        var navigates: Bool { tab != nil || popToRoot || !push.isEmpty || present != nil }
    }

    /// Decodes an array, skipping elements that fail to decode.
    struct SafeArray<Element: Decodable>: Decodable {
        let elements: [Element]
        init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            var out: [Element] = []
            while !c.isAtEnd {
                if let e = try? c.decode(Element.self) { out.append(e) } else { _ = try? c.decode(AnyCodableValue.self) }
            }
            elements = out
        }
    }
}

/// A route path pattern: literal segments, `{name}` (one segment) and a last
/// `{name*}` (the rest). routes.md, Paths.
struct RoutePattern: Sendable, Equatable {
    enum Segment: Sendable, Equatable {
        case literal(String)
        case value(String)
        case rest(String)
    }

    let segments: [Segment]

    init?(_ path: String) {
        var out: [Segment] = []
        let parts = RouteLink.segments(of: path)
        for (i, part) in parts.enumerated() {
            if part.hasPrefix("{"), part.hasSuffix("}"), part.count > 2 {
                var name = String(part.dropFirst().dropLast())
                if name.hasSuffix("*") {
                    name.removeLast()
                    guard i == parts.count - 1, !name.isEmpty else { return nil }
                    out.append(.rest(name))
                } else {
                    out.append(.value(name))
                }
            } else {
                out.append(.literal(part))
            }
        }
        segments = out
    }

    /// The values of the pattern's names for `path` segments (already
    /// percent-decoded), or nil when the path does not match.
    func match(_ path: [String]) -> [String: String]? {
        var values: [String: String] = [:]
        for (i, segment) in segments.enumerated() {
            switch segment {
            case .literal(let text):
                guard i < path.count, path[i] == text else { return nil }
            case .value(let name):
                guard i < path.count else { return nil }
                values[name] = path[i]
            case .rest(let name):
                values[name] = path.count > i ? path[i...].joined(separator: "/") : ""
                return values
            }
        }
        return path.count == segments.count ? values : nil
    }
}

/// A link reduced to what routes read: path segments and query values.
struct RouteLink: Sendable, Equatable {
    let path: [String]
    let query: [String: String]

    /// The raw text of the link, for logs.
    let text: String

    /// The parts of `path` between `/`, without empty ones (raw, not decoded).
    static func segments(of path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// A link handed to the engine (routes.md, Opening links from the host):
    /// an http(s) URL of `linkHosts`, a custom-scheme URL (its host is the
    /// first segment) or a bare path. Nil for anything else.
    init?(url: URL, linkHosts: [String], allowCustomScheme: Bool) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var rawPath = components.percentEncodedPath
        switch components.scheme?.lowercased() {
        case nil:
            guard components.host == nil, rawPath.hasPrefix("/") || rawPath.isEmpty else { return nil }
        case "http", "https":
            guard let host = components.host?.lowercased(),
                  linkHosts.contains(where: { $0.lowercased() == host }) else { return nil }
        default:
            guard allowCustomScheme else { return nil }
            if let host = components.percentEncodedHost, !host.isEmpty { rawPath = "/" + host + rawPath }
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
        self.path = Self.segments(of: rawPath).map { $0.removingPercentEncoding ?? $0 }
        self.query = query
        self.text = url.absoluteString
    }

    /// A bare path with an optional query (`openRoute`).
    init?(path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), let url = URL(string: trimmed) ?? URL(string: trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") else { return nil }
        self.init(url: url, linkHosts: [], allowCustomScheme: false)
    }

    /// The `route` value in scope: path values plus `query`.
    func scopeValue(values: [String: String]) -> [String: Any] {
        var route: [String: Any] = values
        route["query"] = query
        return route
    }
}
