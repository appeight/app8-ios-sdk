//
//  ContextMenu.swift
//  App8Engine
//
//  `content.contextMenu`: a long-press preview plus menu items (iOS
//  `UIContextMenuInteraction`). See app8-dsl docs/context-menu.md.
//

import Foundation

extension DSL.Model {

    /// A reference type so `Component.Content` (copied by value into every view
    /// model) stays small: the preview embeds a whole component tree.
    final class ContextMenu: Decodable, @unchecked Sendable {
        let preview: Preview?
        /// `preview` without a `component` (0.7.27): the component itself lifts
        /// on this platter. `preview` is nil then.
        let platter: Platter?
        let items: [Item]
        let onPreviewTap: [Action]
        /// Bool or expression. Default true.
        let isEnabled: String?
        /// `"tap"` (0.7.27): a tap opens the items as the system's button menu,
        /// with no preview; `"longPress"` (default) the context menu.
        let opensOnTap: Bool

        private enum CodingKeys: String, CodingKey {
            case preview, items, onPreviewTap, isEnabled, trigger
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A preview object with no `component` describes the platter
            // around the component itself (insets, corner, material).
            let rawPreview = try? c.decodeIfPresent([String: JSONValue].self, forKey: .preview)
            if let rawPreview, rawPreview["component"] == nil {
                preview = nil
                platter = Platter(rawPreview)
            } else {
                preview = try c.decodeIfPresent(Preview.self, forKey: .preview)
                platter = nil
            }
            items = (try c.decodeIfPresent(SafeArrayDecodable<Item>.self, forKey: .items))?.wrappedValue ?? []
            onPreviewTap = (try c.decodeIfPresent(ActionList.self, forKey: .onPreviewTap))?.actions ?? []
            isEnabled = try c.decodeLenientBoolExpression(forKey: .isEnabled)
            opensOnTap = (try? c.decodeIfPresent(String.self, forKey: .trigger)) == "tap"
        }

        struct Preview: Decodable, Sendable {
            let component: Component.`Any`
            let width: Double?
            let height: Double?
            /// The preview platter's corner radius (`0`: square). Since 0.7.11.
            let cornerRadius: Double?

            private enum CodingKeys: String, CodingKey { case component, width, height, cornerRadius, corner }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                width = try c.decodeIfPresent(Double.self, forKey: .width)
                height = try c.decodeIfPresent(Double.self, forKey: .height)
                // `corner` (0.7.27) is the short name and wins.
                let corner = (try? c.decodeIfPresent(Double.self, forKey: .corner)).flatMap { $0 }
                    ?? (try? c.decodeIfPresent(Double.self, forKey: .cornerRadius)).flatMap { $0 }
                cornerRadius = corner.map { max(0, $0) }
                if let decoded = try? c.decode(Component.`Any`.self, forKey: .component) {
                    component = decoded
                    return
                }
                // `{ "templateId": "X" }` (no `id`, maybe no `type`): give it a
                // stable id and decode it as a pointer the renderer resolves.
                var raw = try c.decode([String: JSONValue].self, forKey: .component)
                if raw["id"] == nil { raw["id"] = .string("contextMenuPreview") }
                if raw["type"] == nil { raw["type"] = .string("view") }
                let data = try JSONEncoder().encode(JSONValue.object(raw))
                component = try LenientDocumentDecoding.decodeNested(
                    Component.`Any`.self, from: data, userInfo: decoder.userInfo, at: c.codingPath + [CodingKeys.component])
            }
        }

        /// The platter around the lifted component (preview without component, 0.7.27).
        struct Platter: Sendable {
            let insets: Double
            let cornerRadius: Double?
            /// A hex colour or a colour expression: the material's first `fill`
            /// `solid`, or the material given as a colour string.
            let color: String?

            init(_ raw: [String: JSONValue]) {
                func number(_ v: JSONValue?) -> Double? { if case .number(let n)? = v { return n } else { return nil } }
                insets = max(0, number(raw["insets"]) ?? 0)
                cornerRadius = (number(raw["corner"]) ?? number(raw["cornerRadius"])).map { max(0, $0) }
                color = Self.fillColor(raw["material"])
            }

            static func fillColor(_ material: JSONValue?) -> String? {
                switch material {
                case .string(let s)?: return s
                case .array(let layers)?:
                    for case .object(let layer) in layers {
                        guard case .string("fill")? = layer["type"], case .object(let content)? = layer["content"] else { continue }
                        if case .string(let solid)? = content["solid"] { return solid }
                        if case .string(let color)? = content["color"] { return color }
                    }
                    return nil
                default: return nil
                }
            }
        }

        struct Item: Decodable, Sendable {
            /// `{ "type": "divider" }` (0.7.27): a line between groups; no title or actions.
            let isDivider: Bool
            let id: String
            let title: String
            let subtitle: String?
            let icon: String?
            let destructive: Bool
            let isEnabled: String?
            let hidden: String?
            /// Bool or expression (0.7.27): the row carries the checkmark.
            let selected: String?
            let actions: [Action]

            private enum CodingKeys: String, CodingKey {
                case id, title, subtitle, icon, destructive, isEnabled, hidden, selected, actions, type
            }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if (try? c.decodeIfPresent(String.self, forKey: .type)) == "divider" {
                    isDivider = true
                    id = (try? c.decodeIfPresent(String.self, forKey: .id)).flatMap { $0 } ?? "divider"
                    title = ""; subtitle = nil; icon = nil; destructive = false
                    isEnabled = nil; hidden = nil; selected = nil; actions = []
                    return
                }
                isDivider = false
                id = try c.decode(String.self, forKey: .id)
                title = try c.decode(String.self, forKey: .title)
                subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
                icon = try c.decodeIfPresent(String.self, forKey: .icon)
                destructive = try c.decodeIfPresent(Bool.self, forKey: .destructive) ?? false
                isEnabled = try c.decodeLenientBoolExpression(forKey: .isEnabled)
                hidden = try c.decodeLenientBoolExpression(forKey: .hidden)
                selected = try c.decodeLenientBoolExpression(forKey: .selected)
                actions = (try c.decodeIfPresent(ActionList.self, forKey: .actions))?.actions ?? []
            }
        }
    }
}

extension KeyedDecodingContainer {
    /// A `boolean/expression` field: a JSON bool becomes `"true"` / `"false"`.
    func decodeLenientBoolExpression(forKey key: Key) throws -> String? {
        if let bool = try? decodeIfPresent(Bool.self, forKey: key) {
            return bool ? "true" : "false"
        }
        return try decodeIfPresent(String.self, forKey: key)
    }
}
