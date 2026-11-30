//
//  Menu.swift
//  App8Engine
//
//  `content.menu`: a menu that opens on a tap, anchored to the component
//  (button, view, stackView, image). See app8-dsl docs/menu.md.
//

import Foundation

extension DSL.Model {

    /// A reference type, like `ContextMenu`, so `Component.Content` stays small.
    final class Menu: Decodable, @unchecked Sendable {
        /// A small header above the items (string/expression).
        let title: String?
        let items: [Item]
        /// Bool or expression. Default true; false runs the `tap` actions again.
        let isEnabled: String?

        private enum CodingKeys: String, CodingKey { case title, items, isEnabled }

        init(title: String? = nil, items: [Item], isEnabled: String? = nil) {
            self.title = title
            self.items = items
            self.isEnabled = isEnabled
        }

        /// Lenient: a mistyped field is ignored, an item without a title is
        /// dropped. Without an `items` array there is no menu (the tap runs).
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            _ = try c.nestedUnkeyedContainer(forKey: .items)
            title = (try? c.decodeIfPresent(String.self, forKey: .title)).flatMap { $0 }
            items = (try? c.decodeIfPresent(SafeArrayDecodable<Item>.self, forKey: .items)).flatMap { $0 }?.wrappedValue ?? []
            isEnabled = (try? c.decodeLenientBoolExpression(forKey: .isEnabled)).flatMap { $0 }
        }

        /// A menu item: the same fields as a context menu item, `id` optional
        /// (default: the item's index).
        struct Item: Decodable, Sendable {
            let id: String?
            let title: String
            let subtitle: String?
            let icon: String?
            let destructive: Bool
            let isEnabled: String?
            let hidden: String?
            let actions: [Action]

            private enum CodingKeys: String, CodingKey {
                case id, title, subtitle, icon, destructive, isEnabled, hidden, actions
            }

            init(id: String? = nil, title: String, subtitle: String? = nil, icon: String? = nil,
                 destructive: Bool = false, isEnabled: String? = nil, hidden: String? = nil, actions: [Action] = []) {
                self.id = id
                self.title = title
                self.subtitle = subtitle
                self.icon = icon
                self.destructive = destructive
                self.isEnabled = isEnabled
                self.hidden = hidden
                self.actions = actions
            }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                title = try c.decode(String.self, forKey: .title)
                id = (try? c.decodeIfPresent(String.self, forKey: .id)).flatMap { $0 }
                    ?? (try? c.decodeIfPresent(Int.self, forKey: .id)).flatMap { $0 }.map(String.init)
                subtitle = (try? c.decodeIfPresent(String.self, forKey: .subtitle)).flatMap { $0 }
                icon = (try? c.decodeIfPresent(String.self, forKey: .icon)).flatMap { $0 }
                destructive = (try? c.decodeIfPresent(Bool.self, forKey: .destructive)).flatMap { $0 } ?? false
                isEnabled = (try? c.decodeLenientBoolExpression(forKey: .isEnabled)).flatMap { $0 }
                hidden = (try? c.decodeLenientBoolExpression(forKey: .hidden)).flatMap { $0 }
                actions = (try c.decodeIfPresent(ActionList.self, forKey: .actions))?.actions ?? []
            }
        }
    }
}
