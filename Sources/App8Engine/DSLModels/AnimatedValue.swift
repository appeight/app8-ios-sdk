import Foundation

extension DSL.Model {

    /// Wraps a value of type `T` with an optional `Animation`. Accepts two JSON
    /// shapes: a bare `T` (legacy, no animation) or `{ "value": ..., "animation": ... }`.
    struct AnimatedValue<T: Decodable & Sendable>: Decodable, Sendable {
        let value: T
        let animation: Animation?

        init(value: T, animation: Animation? = nil) {
            self.value = value
            self.animation = animation
        }

        private enum CodingKeys: String, CodingKey { case value, animation }

        init(from decoder: any Decoder) throws {
            // Detect the wrapped form by the `value` key (`animation` is optional
            // so can't be probed). Otherwise decode T directly.
            if let keyed = try? decoder.container(keyedBy: CodingKeys.self),
               keyed.contains(.value) {
                self.value = try Self.lenient(try keyed.superDecoder(forKey: .value))
                self.animation = try keyed.decodeIfPresent(Animation.self, forKey: .animation)
                return
            }

            self.value = try Self.lenient(decoder)
            self.animation = nil
        }

        /// A String value also takes a JSON number or bool (`"value": -820`), as
        /// the bare form's numbers did: a number in the wrapped form failed to
        /// decode, so the property (and a `repeat` loop on it) was dropped.
        private static func lenient(_ decoder: any Decoder) throws -> T {
            let single = try decoder.singleValueContainer()
            if T.self == String.self, (try? single.decode(String.self)) == nil {
                if let number = try? single.decode(Double.self) {
                    // As the rotation's number form writes it (`90` reads "90.0").
                    if let v = String(number) as? T { return v }
                }
                if let bool = try? single.decode(Bool.self), let v = (bool ? "true" : "false") as? T { return v }
            }
            return try single.decode(T.self)
        }
    }
}
