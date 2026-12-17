import Foundation

/// Date and number formatters the expression functions share. Making a formatter costs far
/// more than using one, and a computed list formats or parses a date for every item on
/// every evaluation, so each configuration (locale, time zone, format) is made once.
/// Formatters are not changed after they are made, which keeps them safe to share.
enum ExpressionFormatters {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var dates: [String: DateFormatter] = [:]
    nonisolated(unsafe) private static var isos: [String: ISO8601DateFormatter] = [:]
    nonisolated(unsafe) private static var numbers: [String: NumberFormatter] = [:]
    /// Formatters made so far (tests count work with it).
    nonisolated(unsafe) static var made = 0

    static func date(format: String, locale: Locale?, timeZone: TimeZone = .current, posix: Bool = false) -> DateFormatter {
        // Everything the formatter reads: pattern, locale, time zone and calendar (a
        // formatter without a locale takes the device's, which can change).
        let effective = posix ? Locale(identifier: "en_US_POSIX") : (locale ?? .current)
        let calendar = posix ? Calendar(identifier: .gregorian) : (locale?.calendar ?? Calendar.current)
        let key = "\(format)|\(posix)|\(effective.identifier)|\(timeZone.identifier)|\(calendar.identifier)"
        lock.lock(); defer { lock.unlock() }
        if let f = dates[key] { return f }
        let f = DateFormatter()
        if posix {
            f.calendar = Calendar(identifier: .gregorian)
            f.locale = Locale(identifier: "en_US_POSIX")
        } else {
            f.locale = effective
            f.calendar = calendar
        }
        f.timeZone = timeZone
        f.dateFormat = format
        dates[key] = f; made += 1
        return f
    }

    static func iso(_ options: ISO8601DateFormatter.Options, utc: Bool = false) -> ISO8601DateFormatter {
        let key = "\(options.rawValue)|\(utc)"
        lock.lock(); defer { lock.unlock() }
        if let f = isos[key] { return f }
        let f = ISO8601DateFormatter()
        f.formatOptions = options
        if utc { f.timeZone = TimeZone(identifier: "UTC") }
        isos[key] = f; made += 1
        return f
    }

    static func number(_ style: NumberFormatter.Style, locale: Locale, currencyCode: String? = nil) -> NumberFormatter {
        let key = "\(style.rawValue)|\(locale.identifier)|\(currencyCode ?? "")|\(Locale.current.identifier)"
        lock.lock(); defer { lock.unlock() }
        if let f = numbers[key] { return f }
        let f = NumberFormatter()
        f.numberStyle = style
        f.locale = locale
        if let currencyCode { f.currencyCode = currencyCode }
        numbers[key] = f; made += 1
        return f
    }
}
