import SwiftUI
import WidgetKit

struct PriceEntry: TimelineEntry {
    var date: Date
    var price: Double?
    var level: Level = .normal
    /// The cheapest hour in the next 8 hours, same as the app's advice.
    var best: Window?
    /// The next 24 hours for the price clock, from this hour on; no price yet = nil.
    var bars: [DialBar] = []
}

struct PriceProvider: TimelineProvider {
    func placeholder(in context: Context) -> PriceEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (PriceEntry) -> Void) {
        if context.isPreview { completion(.sample); return }
        Task { completion(await entries(from: .now, count: 1).first ?? .sample) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PriceEntry>) -> Void) {
        Task {
            let list = await entries(from: .now, count: 16)
            let next = list.last.map { $0.date.addingTimeInterval(Time.slotSeconds) } ?? Date().addingTimeInterval(900)
            completion(Timeline(entries: list.isEmpty ? [PriceEntry(date: .now)] : list, policy: .after(next)))
        }
    }

    /// One entry per 15 minutes, priced exactly like the app.
    private func entries(from now: Date, count: Int) async -> [PriceEntry] {
        let setup = SharedState.loadSetup()
        var spot = SharedState.loadRecent().flatMap { $0.area == setup.area ? $0.dictionary() : nil } ?? [:]
        let today = Time.startOfDay(now)
        let tomorrowEnd = Time.slot(Time.addDays(2, to: today))
        let hour = Time.calendar.component(.hour, from: now)
        // Fetch when today is missing, or tomorrow's prices should be out but aren't here.
        if spot[Time.slot(now)] == nil || (hour >= 13 && spot[tomorrowEnd - 1] == nil) {
            if let fresh = try? await EnergiData.spot(area: setup.area, from: today, to: Time.addDays(2, to: today)) {
                spot.merge(fresh) { _, new in new }
                SharedState.saveRecent(area: setup.area, spot: spot, around: now)
            }
        }
        let pricer = Pricer(setup)
        func price(_ s: Slot) -> Double? { spot[s].map { pricer.total(spotPerMWh: $0, at: s) } }

        var out: [PriceEntry] = []
        let first = Time.slot(now)
        for i in 0..<count {
            let slot = first + i
            guard let p = price(slot) else { break }
            var ahead: [Double] = []
            var s = slot
            while let v = price(s) { ahead.append(v); s += 1 }
            let scale = Level.Scale(ahead)
            var bars: [DialBar] = []
            let thisHour = slot - Time.quarterOfDay(slot) % 4
            for k in 0..<24 {
                let h = thisHour + k * 4
                let values = (h..<(h + 4)).compactMap(price)
                let avg = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
                let start = Time.date(h)
                bars.append(DialBar(start: start, position: PriceDialFace.hour(start) + 0.5, span: 1, price: avg,
                                    level: avg.map { scale.level($0) } ?? .normal))
            }
            out.append(PriceEntry(date: i == 0 ? now : Time.date(slot), price: p, level: scale.level(p),
                                  best: Windows.cheapest(Array(ahead.prefix(32)), first: slot, length: 4), bars: bars))
        }
        return out
    }
}

extension PriceEntry {
    static var sample: PriceEntry {
        let now = Date()
        let start = Time.date(Time.slot(now) - Time.quarterOfDay(Time.slot(now)) % 4)
        let values: [Double] = [2.4, 2.9, 3.1, 2.6, 2.1, 1.8, 1.5, 1.2, 0.9, 0.8, 0.9, 1.1,
                                1.4, 1.9, 2.2, 1.7, 1.3, 1.1, 1.0, 1.2, 1.6, 2.0, 2.3, 2.5]
        let scale = Level.Scale(values)
        let bars = values.enumerated().map { item -> DialBar in
            let t = start.addingTimeInterval(Double(item.offset) * 3600)
            return DialBar(start: t, position: PriceDialFace.hour(t) + 0.5, span: 1, price: item.element, level: scale.level(item.element))
        }
        return PriceEntry(date: now, price: 2.41, level: .expensive,
                          best: Window(start: Time.slot(now) + 20, length: 4, average: 1.21), bars: bars)
    }
}

struct PriceWidgetView: View {
    let entry: PriceEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryRectangular: rectangular
            case .accessoryInline: inline
            case .accessoryCircular: circular
            case .systemMedium: medium
            default: small
            }
        }
        .containerBackground(for: .widget) { Color(.systemBackground) }
    }

    private var priceText: String {
        guard let p = entry.price else { return "–" }
        return p.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "da_DK")))
    }

    /// The hour to wait for, when waiting is worth at least 8 %.
    private var wait: Window? {
        guard let b = entry.best, let p = entry.price, p > 0, b.start > Time.slot(entry.date),
              (p - b.average) / p >= 0.08 else { return nil }
        return b
    }

    private var drop: Double {
        guard let w = wait, let p = entry.price, p > 0 else { return 0 }
        return (p - w.average) / p
    }

    /// The answer, same words as the app.
    private var adviceText: String {
        if let w = wait { return String(localized: "Wait until \(Format.time(w.start))") }
        return entry.level == .expensive ? String(localized: "Stays dear for now") : String(localized: "Good time now")
    }

    private var bestText: String? { entry.price == nil ? nil : adviceText }

    private var highlight: (start: Date, end: Date)? {
        wait.map { (start: Time.date($0.start), end: Time.date($0.end)) }
    }

    /// Good news is green: a cheaper hour to wait for, or a fine time now.
    private var good: Bool { wait != nil || entry.level != .expensive }

    private var small: some View {
        DialSmall(bars: entry.bars, now: entry.date, price: priceText, level: entry.level, highlight: highlight,
                  advice: bestText, good: good)
    }

    private var medium: some View {
        DialWide(bars: entry.bars, now: entry.date, price: priceText, level: entry.level, highlight: highlight,
                 advice: bestText, detail: wait == nil ? nil : String(localized: "\(Format.percent(drop)) cheaper then"), good: good)
    }

    private var circular: some View {
        DialTile(bars: entry.bars, now: entry.date, price: priceText, level: entry.level, monochrome: true)
            .widgetAccentable()
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("⚡︎ \(priceText) kr · \(entry.level.label)").font(.headline).widgetAccentable()
            if let bestText { Text(bestText).font(.caption) }
        }
    }

    private var inline: some View {
        Text("⚡︎ \(priceText) kr/kWh")
    }
}

@main
struct StromPlusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedState.widgetKind, provider: PriceProvider()) { entry in
            PriceWidgetView(entry: entry)
        }
        .configurationDisplayName("Electricity price")
        .description("The full price right now, and the cheapest time to use power.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
