//
//  CWebViewModel.swift
//  App8Engine
//
//  `webView` (components/web-view.md, 0.7.27): a web page inside a screen.
//

import Foundation

extension DSL.Model.Component {

    struct WebView {
        typealias C = Content<WebView.Properties, DSL.Model.Style.WebView>
        typealias Entity = ConcreteEntity<C>

        struct Properties: Decodable, Sendable {
            /// The page: an `https` address or an expression. `http` only for a
            /// local host (localhost, 127.0.0.1, *.local) in a debug build.
            let url: String?
            /// Hosts the view itself may open (`"example.com"`, `"*.example.com"`).
            /// Links to any other host open in the in-app browser. Default: the
            /// host of `url` alone.
            let allowedHosts: [String]?
            /// Addresses not loaded at all (`"https://example.com/done*"`, `*`
            /// for any characters): `onNavigate` runs for them with
            /// `navigation.prevented` true, to close the screen on a return link.
            let prevent: [String]?
            /// A number variable the load progress (0…1) is written to.
            let progressVariable: String?
            /// A string variable the page title is written to.
            let titleVariable: String?
            /// Share cookies and site data with the other shared web views.
            /// Default false: each web view keeps its own, gone when it closes.
            let shared: Bool?

            private enum CodingKeys: String, CodingKey {
                case url, allowedHosts, prevent, progressVariable, titleVariable, shared
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                url = try c.decodeScalarOrExpressionIfPresent(forKey: .url)
                allowedHosts = try c.decodeIfPresent([String].self, forKey: .allowedHosts)
                prevent = try c.decodeIfPresent([String].self, forKey: .prevent)
                progressVariable = try c.decodeIfPresent(String.self, forKey: .progressVariable)
                titleVariable = try c.decodeIfPresent(String.self, forKey: .titleVariable)
                shared = try c.decodeIfPresent(Bool.self, forKey: .shared)
            }
        }

        /// The rules on addresses, kept apart from WebKit so they are tested alone.
        enum Rules {
            /// The address the view may load: https, or http on a local host in debug builds.
            static func loadable(_ url: URL, debug: Bool) -> Bool {
                switch url.scheme?.lowercased() {
                case "https": return url.host?.isEmpty == false
                case "http": return debug && isLocalHost(url.host)
                default: return false
                }
            }

            static func isLocalHost(_ host: String?) -> Bool {
                guard let host = host?.lowercased() else { return false }
                return host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local")
            }

            /// `example.com` matches that host; `*.example.com` its subdomains and itself.
            static func hostAllowed(_ host: String?, patterns: [String]) -> Bool {
                guard let host = host?.lowercased() else { return false }
                return patterns.contains { raw in
                    let p = raw.lowercased().trimmingCharacters(in: .whitespaces)
                    if p.hasPrefix("*.") {
                        let base = String(p.dropFirst(2))
                        return host == base || host.hasSuffix("." + base)
                    }
                    return host == p
                }
            }

            /// A pattern with `*` for any characters, matched against the whole address.
            static func matches(_ url: String, pattern: String) -> Bool {
                let parts = pattern.components(separatedBy: "*").map(NSRegularExpression.escapedPattern(for:))
                let regex = "^" + parts.joined(separator: ".*") + "$"
                return url.range(of: regex, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
    }
}

extension DSL.Model.Style {

    struct WebView: Decodable, BaseStyleProtocol, StylePointerResolvable {
        let contentMode: View.ContentMode?
        @Wrapped var material: Material?
        @Alpha var alpha: CGFloat?
        let transform: View.Transform?

        mutating func resolveStylePointers(resolver: (String) -> (any Entity)?) {
            _material.resolvePointer(type: .key(.material), resolver: resolver)
        }

        func isResolved() -> Bool {
            material?.isResolved() ?? true
        }
    }
}

extension DSL.Model.Style.WebView: DSL.Model.Style.AlphaExpressionHolder {
    var alphaSlot: DSL.Model.Style.Alpha {
        get { _alpha }
        set { _alpha = newValue }
    }
}
