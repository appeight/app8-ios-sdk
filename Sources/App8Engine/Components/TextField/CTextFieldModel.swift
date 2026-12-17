//
//  CTextFieldModel.swift
//  App8Engine
//

import UIKit

extension DSL.Model.Component {

    /// TextField component for single-line text input
    struct TextField {

        typealias C = Content<TextField.Properties, DSL.Model.Style.TextField>
        typealias Entity = ConcreteEntity<C>

        /// TextField properties
        struct Properties: Decodable, Sendable {

            /// Placeholder text shown when field is empty
            let placeholder: String?

            /// Initial/current text value (supports {{expressions}})
            let text: String?

            /// Variable name to bind for two-way sync
            let bindVariable: String?

            /// Keyboard type
            let keyboardType: DSL.Model.Component.KeyboardType?

            /// Text content type for iOS autofill
            let textContentType: DSL.Model.Component.TextContentType?

            /// Return key type
            let returnKeyType: DSL.Model.Component.ReturnKeyType?

            /// Whether text is hidden (for passwords)
            let isSecure: Bool?

            /// Autocapitalization behavior
            let autocapitalization: DSL.Model.Component.AutocapitalizationType?

            /// Whether autocorrection is enabled
            let autocorrection: Bool?

            /// Maximum character length
            let maxLength: Int?

            /// Digit mask: `#` takes one digit, every other character is
            /// written as is (`"(###) ###-####"`). Letters typed are dropped.
            let inputMask: String?

            /// With `inputMask`: the part not typed yet, drawn after the typed
            /// text in the placeholder's colour (`"MM / DD / YYYY"`). Never in
            /// the value; the caret and the delete key do not see it.
            let inputMaskPlaceholder: String?

            /// Allowed characters (regex pattern matched against each insertion)
            let allowedCharacters: String?

            /// The characters that may be typed or pasted, as a regex character
            /// class (`"0-9A-Z"` or `"[0-9A-Z]"`); others are left out.
            let characters: String?

            /// With `maxLength`: the focus moves to the next field once the text
            /// is full (one-time-code boxes). Default false.
            let advanceWhenFull: Bool?

            /// Whether the field takes changes: a boolean or an expression,
            /// followed live. False on the focused field keeps the focus and
            /// the keyboard and refuses changes.
            let isEnabled: DSL.Model.Component.BoolOrExpression?

            /// Clear button mode
            let clearButtonMode: ClearButtonMode?

            /// Spell checking (default true). False also switches off
            /// autocorrection and the prediction bar above the keyboard.
            let spellCheck: Bool?

            /// Where the text starts and ends inside the field, numbers or
            /// expressions followed live (a text that ends before a chip or a
            /// button laid over the field). Each edge set wins over
            /// `style.padding` for that edge.
            let textInsets: TextInsets?
        }

        /// `textInsets`: `leading`, `trailing`, `top`, `bottom`, each a number
        /// or an expression.
        struct TextInsets: Decodable, Sendable {
            let leading: String?
            let trailing: String?
            let top: String?
            let bottom: String?

            enum CodingKeys: String, CodingKey { case leading, trailing, top, bottom }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                func edge(_ key: CodingKeys) -> String? { (try? c.decodeScalarOrExpressionIfPresent(forKey: key)) ?? nil }
                leading = edge(.leading)
                trailing = edge(.trailing)
                top = edge(.top)
                bottom = edge(.bottom)
            }
        }

        /// Clear button display mode
        enum ClearButtonMode: String, Decodable, Sendable {
            case never
            case whileEditing
            case unlessEditing
            case always

            var uiMode: UITextField.ViewMode {
                switch self {
                case .never: return .never
                case .whileEditing: return .whileEditing
                case .unlessEditing: return .unlessEditing
                case .always: return .always
                }
            }
        }
    }
}
