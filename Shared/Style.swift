import SwiftUI

extension Level {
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
    private static func number(_ v: Double, _ digits: Int) -> String {
        v.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: "da_DK")))
    }

    /// "2,34 kr"
    static func kr(_ v: Double, digits: Int = 2) -> String { number(v, digits) + " kr" }
    /// "1.234 kr" for bigger amounts.
    static func krWhole(_ v: Double) -> String { abs(v) >= 100 ? number(v, 0) + " kr" : kr(v) }
    /// "2,34 kr/kWh"
    static func perKWh(_ v: Double) -> String { number(v, 2) + " kr/kWh" }
    /// "12,3 kWh"
    static func kWh(_ v: Double) -> String {
        let a = abs(v)
        return number(v, a >= 100 ? 0 : (a >= 10 ? 1 : 2)) + " kWh"
    }
    /// "3 h 15 min", "45 min"
    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
    static func kW(_ v: Double) -> String { number(v, 1) + " kW" }
    static func percent(_ v: Double) -> String { number(v * 100, 0) + " %" }

    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = Time.zone
        f.setLocalizedDateFormatFromTemplate(pattern)
        return f
    }

    private static let hm = formatter("HH:mm")
    private static let dayLong = formatter("EEEE d MMMM")
    private static let dayShort = formatter("EEE d MMM")
    private static let monthYear = formatter("MMMM yyyy")

    static func time(_ slot: Slot) -> String { hm.string(from: Time.date(slot)) }
    static func time(_ date: Date) -> String { hm.string(from: date) }
    static func span(_ from: Slot, _ to: Slot) -> String { time(from) + "–" + time(to) }
    static func day(_ date: Date) -> String { dayLong.string(from: date) }
    static func shortDay(_ date: Date) -> String { dayShort.string(from: date) }
    static func month(_ date: Date) -> String { monthYear.string(from: date) }
}
