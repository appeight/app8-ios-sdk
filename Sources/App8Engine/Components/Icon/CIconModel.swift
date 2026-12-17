import UIKit

extension DSL.Model.Component {

    struct Icon {

        typealias Entity = ConcreteEntity<C>
        typealias C = Content<Icon.Properties, Style.Icon>
        
        struct Symbol: Decodable {
            let name: String
        }
        
        struct Asset: Decodable {
            let name: String
        }
        
        struct Remote: Decodable {
            let url: URL
        }
        
        enum `Type`: String, Decodable {
            case symbol, asset, remote, none
            
            enum Model {
                case symbol(Symbol)
                case asset(Asset)
                case remote(Remote)
                case none
            }
        }
    }
}

// MARK: - Properties

extension DSL.Model.Component.Icon {
    
    struct Properties: Decodable, CustomDebugStringConvertible {
        let type: `Type`
        let model: `Type`.Model
        /// Dynamic background color. Accepts the bare expression form or the
        /// wrapped `{ value, animation }` form for per-property animation.
        let backgroundColor: DSL.Model.AnimatedValue<String>?
        /// Dynamic tint color — supports expressions like "{{item.iconColor}}".
        /// Accepts the bare expression form or the wrapped form.
        let tintColor: DSL.Model.AnimatedValue<String>?
        /// Dynamic visibility — supports expressions like "{{!isChecked}}"
        let isHidden: String?
        /// A shadow that follows the symbol or image's shape (styles.md, Text shadow). Since 0.7.27.
        var shadow: DSL.Model.Style.GlyphShadow?

        init(type: `Type`, model: `Type`.Model, backgroundColor: DSL.Model.AnimatedValue<String>? = nil, tintColor: DSL.Model.AnimatedValue<String>? = nil, isHidden: String? = nil) {
            self.type = type
            self.model = model
            self.backgroundColor = backgroundColor
            self.tintColor = tintColor
            self.isHidden = isHidden
        }

        enum CodingKeys: String, CodingKey {
            case type, backgroundColor, tintColor, isHidden, shadow
        }

        private enum NameKey: String, CodingKey { case name }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // No `type` (or one this version does not know): a symbol when a `name` is given, as on web,
            // else nothing drawn. The icon's view stays, so constraints that name it still hold;
            // up to 0.7.26 the whole icon was dropped and a box hugging it could collapse to 0 wide.
            let named = (try? decoder.container(keyedBy: NameKey.self).decodeIfPresent(String.self, forKey: .name)) != nil
            self.type = (try? container.decodeIfPresent(`Type`.self, forKey: .type)) ?? (named ? .symbol : .none)
            self.backgroundColor = try container.decodeIfPresent(DSL.Model.AnimatedValue<String>.self, forKey: .backgroundColor)
            self.tintColor = try container.decodeIfPresent(DSL.Model.AnimatedValue<String>.self, forKey: .tintColor)
            self.isHidden = container.decodeFlagIfPresent(forKey: .isHidden)
            self.shadow = (try? container.decodeIfPresent(DSL.Model.Style.GlyphShadow.self, forKey: .shadow)).flatMap { $0 }
            switch self.type {
            case .symbol:
                self.model = (try? Symbol(from: decoder)).map { .symbol($0) } ?? .none
            case .asset:
                self.model = (try? Asset(from: decoder)).map { .asset($0) } ?? .none
            case .remote:
                self.model = (try? Remote(from: decoder)).map { .remote($0) } ?? .none
            default:
                self.model = .none
            }
        }

        var debugDescription: String {
            switch model {
            case .symbol(let symbol):
                return "Icon: type = \(type.rawValue), name = \(symbol.name)"
            case .asset(let asset):
                return "Icon: type = \(type.rawValue), name = \(asset.name)"
            case .remote(let remote):
                return "Icon: type = \(type.rawValue), url = \(remote.url)"
            case .none:
                return "Icon: type = none"
            }
        }
    }
}
