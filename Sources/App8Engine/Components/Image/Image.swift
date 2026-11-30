import UIKit

extension DSL.Model.Component {

    typealias Style = DSL.Model.Style
    
    struct Image {
        
        typealias Entity = ConcreteEntity<C>
        typealias C = Content<Image.Properties, Style.Image>
        
        struct LocalAsset: Decodable {
            let name: String
        }
        
        enum `Type`: String, Decodable {
            case localAsset, remoteAsset, none
            
            enum Model {
                case asset(LocalAsset)
                case remoteAsset(DSL.Model.Asset)
                case none
            }
        }
    }
}

// MARK: - Properties

extension DSL.Model.Component.Image {
    
    struct Properties: Decodable, CustomDebugStringConvertible {
        let type: `Type`
        let model: `Type`.Model
        /// `focus` (image.md, Focus): the point kept in view by `scaleAspectFill`.
        let focus: Focus?
        
        init(type: `Type`, model: `Type`.Model, focus: Focus? = nil) {
            self.type = type
            self.model = model
            self.focus = focus
        }
        
        enum CodingKeys: String, CodingKey {
            case type, url, asset, name, focus
        }
        
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Lenient: a `focus` that is not an object is ignored.
            focus = (try? container.decodeIfPresent(Focus.self, forKey: .focus)).flatMap { $0 }
            guard let type = try container.decodeIfPresent(`Type`.self, forKey: .type) else {
                // The documented form has no `type`: `url` (remote), `asset`
                // (local asset name) or neither (an empty image, e.g. a
                // material-only placeholder).
                if container.contains(.url) {
                    self.type = .remoteAsset
                    self.model = .remoteAsset(try DSL.Model.Asset(from: decoder))
                } else if let name = try container.decodeIfPresent(String.self, forKey: .asset) {
                    self.type = .localAsset
                    self.model = .asset(LocalAsset(name: name))
                } else if let name = try container.decodeIfPresent(String.self, forKey: .name) {
                    // `name` without `type` is the same as `asset` (image.md, Image
                    // source); an http(s) value is loaded as a URL.
                    if name.hasPrefix("http://") || name.hasPrefix("https://") {
                        self.type = .remoteAsset
                        self.model = .remoteAsset(try DSL.Model.Asset(from: decoder))
                    } else {
                        self.type = .localAsset
                        self.model = .asset(LocalAsset(name: name))
                    }
                } else {
                    self.type = .none
                    self.model = .none
                }
                return
            }
            self.type = type
            switch self.type {
            case .localAsset:
                self.model = .asset(try LocalAsset(from: decoder))
            case .remoteAsset:
                self.model = .remoteAsset(try DSL.Model.Asset(from: decoder))
            default:
                self.model = .none
            }
        }
        
        var debugDescription: String {
            switch model {
            case .asset(let asset):
                return "Icon: type = \(type.rawValue), name = \(asset.name)"
            case .remoteAsset(let asset):
                return "Icon: type = \(type.rawValue), url = \(asset)"
            case .none:
                return "Icon: type = none"
            }
        }
    }
}

// MARK: - Focus

extension DSL.Model.Component.Image {

    /// `properties.focus: { x, y }`: numbers or expressions, each 0…1.
    struct Focus: Decodable, Sendable {
        let x: AnyCodableValue?
        let y: AnyCodableValue?

        private enum CodingKeys: String, CodingKey { case x, y }

        init(x: AnyCodableValue?, y: AnyCodableValue?) {
            self.x = x
            self.y = y
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            x = (try? c.decodeIfPresent(AnyCodableValue.self, forKey: .x)).flatMap { $0 }
            y = (try? c.decodeIfPresent(AnyCodableValue.self, forKey: .y)).flatMap { $0 }
        }

        /// The expressions in `x` and `y` (for change tracking).
        var expressions: [String] {
            [x?.value as? String, y?.value as? String].compactMap { $0 }
        }
    }
}

/// The `image` focus math (image.md, Focus).
enum ImageFocus {

    /// A focus coordinate: a number clamped to 0…1; null, missing or not a
    /// number (a numeric string counts as a number) is 0.5.
    static func coordinate(_ value: Any?) -> CGFloat {
        let number: Double?
        switch value {
        case let s as String:
            number = Double(s.trimmingCharacters(in: .whitespaces))
        case let n as NSNumber:
            // A JSON boolean is not a number.
            number = CFGetTypeID(n) == CFBooleanGetTypeID() ? nil : n.doubleValue
        default:
            number = nil
        }
        guard let number, number.isFinite else { return 0.5 }
        return CGFloat(min(max(number, 0), 1))
    }

    /// The offset of the scaled image in the overflowing direction:
    /// `clamp(focus × scaledSize − frameSize / 2, 0, scaledSize − frameSize)`.
    static func offset(focus: CGFloat, scaledSize: CGFloat, frameSize: CGFloat) -> CGFloat {
        let overflow = max(0, scaledSize - frameSize)
        return min(max(focus * scaledSize - frameSize / 2, 0), overflow)
    }

    /// The part of the image (unit rect, top-left origin) an aspect-fill
    /// frame of `bounds` shows with `focus`; nil when a size is empty.
    static func visibleRect(imageSize: CGSize, bounds: CGSize, focus: CGPoint) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let sw = imageSize.width * scale, sh = imageSize.height * scale
        let ox = offset(focus: focus.x, scaledSize: sw, frameSize: bounds.width)
        let oy = offset(focus: focus.y, scaledSize: sh, frameSize: bounds.height)
        return CGRect(x: ox / sw, y: oy / sh, width: min(1, bounds.width / sw), height: min(1, bounds.height / sh))
    }
}

