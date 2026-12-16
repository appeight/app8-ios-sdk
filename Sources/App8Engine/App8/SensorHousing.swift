import UIKit

/// `screen.sensorHousing` (variables.md, "Sensor housing"): the box of the
/// camera and sensor housing at the top of the screen (the Dynamic Island or
/// the notch), in points, from public facts only: the window's size and its
/// top safe area. The same table is in the spec; keep them in step.
enum SensorHousing {
    struct Row { let width, height, safeTop, housingWidth, housingHeight, top: CGFloat }

    /// Known screens, portrait. A size and safe area that several models
    /// share gives the housing they share or, where they differ, the more
    /// common one.
    static let table: [Row] = [
        Row(width: 375, height: 812, safeTop: 50, housingWidth: 174, housingHeight: 37.33, top: 0),
        Row(width: 390, height: 844, safeTop: 47, housingWidth: 161.33, housingHeight: 33.67, top: 0),
        Row(width: 428, height: 926, safeTop: 47, housingWidth: 161.33, housingHeight: 33.67, top: 0),
        Row(width: 393, height: 852, safeTop: 59, housingWidth: 125, housingHeight: 36.67, top: 11.33),
        Row(width: 430, height: 932, safeTop: 59, housingWidth: 125.33, housingHeight: 36.67, top: 11.33),
        Row(width: 402, height: 874, safeTop: 62, housingWidth: 125.33, housingHeight: 36.67, top: 14),
        Row(width: 440, height: 956, safeTop: 62, housingWidth: 125.33, housingHeight: 36.67, top: 14),
        Row(width: 420, height: 912, safeTop: 68, housingWidth: 125.33, housingHeight: 36.67, top: 20),
    ]

    /// The housing's box in the window: zeros with none (a home button
    /// screen, a window wider than tall).
    static func frame(size: CGSize, safeTop: CGFloat) -> CGRect {
        guard size.width > 0, size.width < size.height else { return .zero }
        let close = { (a: CGFloat, b: CGFloat) in abs(a - b) < 0.5 }
        if let row = table.first(where: { close($0.width, size.width) && close($0.height, size.height) && close($0.safeTop, safeTop) }) {
            return CGRect(x: (size.width - row.housingWidth) / 2, y: row.top, width: row.housingWidth, height: row.housingHeight)
        }
        return estimate(width: size.width, safeTop: safeTop)
    }

    /// An unknown screen, from its top safe area: under 30 points no
    /// housing, up to 54 a notch, from 55 a Dynamic Island.
    static func estimate(width: CGFloat, safeTop: CGFloat) -> CGRect {
        if safeTop < 30 { return .zero }
        if safeTop < 55 {
            let w: CGFloat = 162
            return CGRect(x: (width - w) / 2, y: 0, width: w, height: safeTop - 13)
        }
        let w: CGFloat = 125.33
        return CGRect(x: (width - w) / 2, y: safeTop - 48, width: w, height: 36.67)
    }

    static func value(size: CGSize, safeTop: CGFloat) -> [String: Any] {
        let f = frame(size: size, safeTop: safeTop)
        return ["x": Double(f.minX), "y": Double(f.minY), "width": Double(f.width), "height": Double(f.height)]
    }
}
