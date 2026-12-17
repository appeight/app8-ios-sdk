import Foundation

/// Whether any expression has read the clock yet, and at which grain: a clock pulse
/// (a screen appearing, a `timer` tick) tells only readers that exist.
enum ClockReads {
    /// `now()`, `timeAgo()` evaluated at least once.
    nonisolated(unsafe) static var time = false
    /// `today()`, `daysUntil()`, `ageInYears()` evaluated at least once.
    nonisolated(unsafe) static var day = false

    /// The calendar day in the device's time zone and locale: day readers are computed
    /// again when it changes.
    static func dayKey(_ date: Date = Date()) -> String {
        let start = Calendar.current.startOfDay(for: date).timeIntervalSince1970
        return "\(Int(start))|\(TimeZone.current.identifier)|\(Locale.current.identifier)"
    }
}
