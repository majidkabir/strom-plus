import SwiftUI

/// The widgets as they look on the home screen and the lock screen, with the demo prices.
/// Only the screenshot workflow opens this (`-screen widgets`).
struct WidgetGallery: View {
    @EnvironmentObject private var store: DataStore

    private struct Model {
        var bars: [DialBar]
        var price: String
        var level: Level
        var highlight: (start: Date, end: Date)?
        var advice: String
        var detail: String?
        var good: Bool
    }

    private func model(_ now: Date) -> Model? {
        let slot = Time.slot(now)
        guard let price = store.price(slot) else { return nil }
        let end = (store.lastPriceSlot ?? slot) + 1
        let scale = Level.Scale((slot..<end).compactMap { store.price($0) })
        let level = scale.level(price)
        let thisHour = slot - Time.quarterOfDay(slot) % 4
        var bars: [DialBar] = []
        for k in 0..<24 {
            let h = thisHour + k * 4
            let values = (h..<(h + 4)).compactMap { store.price($0) }
            let avg = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            let start = Time.date(h)
            bars.append(DialBar(start: start, position: PriceDialFace.hour(start) + 0.5, span: 1, price: avg,
                                level: avg.map { scale.level($0) } ?? .normal))
        }
        let ahead = (slot..<min(end, slot + 32)).map { store.price($0) ?? 1000 }
        let best = Windows.cheapest(ahead, first: slot, length: 4)
        let drop = best.map { price > 0 ? (price - $0.average) / price : 0 } ?? 0
        let wait = best.flatMap { $0.start > slot && drop >= 0.08 ? $0 : nil }
        let advice: String
        if let wait {
            advice = String(localized: "Wait until \(Format.time(wait.start))")
        } else {
            advice = level == .expensive ? String(localized: "Stays dear for now") : String(localized: "Good time now")
        }
        return Model(bars: bars, price: Format.number(price, digits: 2), level: level,
                     highlight: wait.map { (start: Time.date($0.start), end: Time.date($0.end)) },
                     advice: advice, detail: wait == nil ? nil : String(localized: "\(Format.percent(drop)) cheaper then"),
                     good: wait != nil || level != .expensive)
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            ZStack {
                LinearGradient(colors: [Color(red: 0.16, green: 0.20, blue: 0.42), Color(red: 0.10, green: 0.42, blue: 0.47)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
                let now = Demo.now(context.date)
                if let m = model(now) {
                    VStack(spacing: 26) {
                        DialTile(bars: m.bars, now: now, price: m.price, level: m.level, monochrome: true)
                            .frame(width: 76, height: 76)
                            .background(Color.white.opacity(0.16), in: Circle())
                            .environment(\.colorScheme, .dark)
                        DialSmall(bars: m.bars, now: now, price: m.price, level: m.level, highlight: m.highlight,
                                  advice: m.advice, good: m.good)
                            .padding(14)
                            .frame(width: 158, height: 158)
                            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        DialWide(bars: m.bars, now: now, price: m.price, level: m.level, highlight: m.highlight,
                                 advice: m.advice, detail: m.detail, good: m.good)
                            .padding(14)
                            .frame(width: 338, height: 158)
                            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                }
            }
        }
    }
}
