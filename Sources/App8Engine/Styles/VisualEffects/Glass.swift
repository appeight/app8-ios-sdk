enum Glass: String, Codable {
    case normal
    case clear

    /// `regular` (UIGlassEffect's own name, which the web renderer always
    /// read as `normal`) is `normal`; it failed to decode and the layer drew a
    /// plain blur. Other values still fail.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "normal", "regular": self = .normal
        case "clear": self = .clear
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown glass \(raw)"))
        }
    }
}
