import SwiftUI

#if canImport(UIKit)
import UIKit

/// Text colours with at least 4.5:1 contrast on the app's backgrounds (WCAG AA), in light and dark.
extension Color {
    /// Secondary text: darker than the system's .secondary, which only nearly passes on grouped backgrounds.
    static let muted = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.64, green: 0.64, blue: 0.67, alpha: 1)
        : UIColor(red: 0.37, green: 0.37, blue: 0.40, alpha: 1) })

    /// The same hue, darkened (light) or lightened (dark) until text in it reads at 4.5:1 on cards and pages.
    var ink: Color {
        let base = UIColor(self)
        return Color(UIColor { tc in
            let dark = tc.userInterfaceStyle == .dark
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            base.resolvedColor(with: tc).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            // Worst case behind text: the grouped page in light (F2F2F7), the raised card in dark (2C2C2E).
            let bg = dark ? Ink.luminance(UIColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1))
                          : Ink.luminance(UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1))
            var c = UIColor(hue: h, saturation: s, brightness: b, alpha: 1)
            for _ in 0..<60 where Ink.contrast(Ink.luminance(c), bg) < 4.6 {
                if dark {
                    if b < 1 { b = min(1, b + 0.02) } else { s = max(0, s - 0.03) }
                } else {
                    b = max(0, b - 0.02)
                }
                c = UIColor(hue: h, saturation: s, brightness: b, alpha: 1)
            }
            return c
        })
    }
}

extension Color {
    /// The same hue, darkened until white text on it reads at 4.5:1, in light and dark.
    var deep: Color {
        let base = UIColor(self)
        return Color(UIColor { tc in
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            base.resolvedColor(with: tc).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            var c = UIColor(hue: h, saturation: s, brightness: b, alpha: 1)
            for _ in 0..<60 where Ink.contrast(Ink.luminance(c), 1) < 4.6 {
                b = max(0, b - 0.02)
                c = UIColor(hue: h, saturation: s, brightness: b, alpha: 1)
            }
            return c
        })
    }
}

enum Ink {
    static func luminance(_ c: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ x: CGFloat) -> CGFloat { x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    static func contrast(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
}
#endif

extension Level {
    /// For text and icons drawn in the level's colour.
    var ink: Color { color.ink }

    var color: Color {
        switch self {
        case .cheap: Color(red: 0.13, green: 0.66, blue: 0.42)
        case .normal: Color(red: 0.95, green: 0.65, blue: 0.15)
        case .expensive: Color(red: 0.90, green: 0.29, blue: 0.24)
        }
    }

    var symbol: String {
        switch self {
        case .cheap: "arrow.down.circle.fill"
        case .normal: "equal.circle.fill"
        case .expensive: "arrow.up.circle.fill"
        }
    }
}

enum Format {
    /// Dates in the app's language: Danish when the phone is Danish, otherwise British English.
    static let locale = Locale(identifier: Bundle.main.preferredLocalizations.first == "da" ? "da_DK" : "en_GB")

    private static func number(_ v: Double, _ digits: Int) -> String {
        v.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "da_DK")))
    }

    /// "1.234" or "12,5" in Danish style.
    static func number(_ v: Double, digits: Int = 0) -> String { number(v, digits) }

    /// "2,34 kr"
    static func kr(_ v: Double, digits: Int = 2) -> String { number(v, digits) + "\u{00A0}kr" }
    /// "1.234 kr" for bigger amounts.
    static func krWhole(_ v: Double) -> String { abs(v) >= 100 ? number(v, 0) + "\u{00A0}kr" : kr(v) }
    /// "61 kr", never decimals.
    static func krRound(_ v: Double) -> String { number(v, 0) + "\u{00A0}kr" }
    /// "2,34 kr/kWh"
    static func perKWh(_ v: Double) -> String { number(v, 2) + "\u{00A0}kr/kWh" }
    /// "12,3 kWh"
    static func kWh(_ v: Double) -> String {
        let a = abs(v)
        return number(v, a >= 100 ? 0 : (a >= 10 ? 1 : 2)) + "\u{00A0}kWh"
    }
    /// "3 h 15 min", "45 min"
    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        let hour = String(localized: "h", comment: "Short for hours, as in 3 h")
        if h == 0 { return "\(m)\u{00A0}min" }
        return m == 0 ? "\(h)\u{00A0}\(hour)" : "\(h)\u{00A0}\(hour) \(m)\u{00A0}min"
    }
    /// [1, 2, 3, 13] → "01–04, 13–14"
    static func hourRanges(_ hours: [Int]) -> String {
        guard !hours.isEmpty else { return "–" }
        var ranges: [(Int, Int)] = []
        for h in hours.sorted() {
            if let last = ranges.last, last.1 == h { ranges[ranges.count - 1].1 = h + 1 } else { ranges.append((h, h + 1)) }
        }
        return ranges.map { String(format: "%02d–%02d", $0.0, $0.1) }.joined(separator: ", ")
    }
    static func kW(_ v: Double) -> String { number(v, 1) + "\u{00A0}kW" }
    static func percent(_ v: Double) -> String { number(v * 100, 0) + "\u{00A0}%" }

    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Format.locale
        f.timeZone = Time.zone
        f.setLocalizedDateFormatFromTemplate(pattern)
        return f
    }

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Time.zone
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let dayLong = formatter("EEEE d MMMM")
    private static let dayShort = formatter("EEE d MMM")
    private static let monthYear = formatter("MMMM yyyy")

    private static let weekday = formatter("EEE")
    private static let hh: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Time.zone
        f.dateFormat = "HH"
        return f
    }()
    /// Axis label: "Fri" at midnight when `days` is set, otherwise the 24-hour clock hour.
    static func tick(_ date: Date, days: Bool) -> String {
        days && Time.calendar.component(.hour, from: date) == 0 ? weekday.string(from: date) : hh.string(from: date)
    }

    static func time(_ slot: Slot) -> String { hm.string(from: Time.date(slot)) }
    static func time(_ date: Date) -> String { hm.string(from: date) }
    static func span(_ from: Slot, _ to: Slot) -> String { time(from) + "–" + time(to) }
    static func day(_ date: Date) -> String { dayLong.string(from: date) }
    static func shortDay(_ date: Date) -> String { dayShort.string(from: date) }
    static func month(_ date: Date) -> String { monthYear.string(from: date) }
    private static let monthOnly = formatter("MMMM")
    private static let monthAbbr = formatter("MMM")
    /// "Jan", in Danish time (chart axes).
    static func monthShort(_ date: Date) -> String { monthAbbr.string(from: date) }
    private static let monthKeyFormat = formatter("yyyy-MM")
    /// "2026-03", in Danish time: a month as a chart category.
    static func monthKey(_ date: Date) -> String { monthKeyFormat.string(from: date) }
    /// "December"
    static func monthName(_ date: Date) -> String { monthOnly.string(from: date) }
}
