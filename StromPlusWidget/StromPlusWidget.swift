import SwiftUI
import WidgetKit
import Charts

struct PriceEntry: TimelineEntry {
    var date: Date
    var price: Double?
    var level: Level = .normal
    /// The cheapest hour in the next 8 hours, same as the app's advice.
    var best: Window?
    /// Hourly prices from this hour on, for the chart.
    var hours: [HourPrice] = []
}

struct HourPrice: Identifiable {
    var start: Date
    var price: Double
    var level: Level
    var id: Date { start }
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
            var hours: [HourPrice] = []
            var h = slot - Time.quarterOfDay(slot) % 4
            while hours.count < 12 {
                let values = (h..<(h + 4)).compactMap(price)
                if values.isEmpty { break }
                let avg = values.reduce(0, +) / Double(values.count)
                hours.append(HourPrice(start: Time.date(h), price: avg, level: scale.level(avg)))
                h += 4
            }
            out.append(PriceEntry(date: i == 0 ? now : Time.date(slot), price: p, level: scale.level(p),
                                  best: Windows.cheapest(Array(ahead.prefix(32)), first: slot, length: 4), hours: hours))
        }
        return out
    }
}

extension PriceEntry {
    static var sample: PriceEntry {
        let now = Date()
        let start = Time.date(Time.slot(now) - Time.quarterOfDay(Time.slot(now)) % 4)
        let values: [Double] = [2.4, 2.9, 3.1, 2.6, 2.1, 1.8, 1.5, 1.2, 0.9, 0.8, 0.9, 1.1]
        let scale = Level.Scale(values)
        return PriceEntry(date: now, price: 2.41, level: .expensive,
                          best: Window(start: Time.slot(now) + 20, length: 4, average: 1.21),
                          hours: values.enumerated().map { HourPrice(start: start.addingTimeInterval(Double($0.offset) * 3600), price: $0.element, level: scale.level($0.element)) })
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

    @ViewBuilder private var advice: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(adviceText, systemImage: wait == nil ? (entry.level == .expensive ? "hourglass" : "checkmark.circle.fill") : "clock.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(wait != nil || entry.level != .expensive ? Level.cheap.color : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if wait != nil {
                Text("\(Format.percent(drop)) cheaper then")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill")
                Text("Now")
                Spacer()
                Image(systemName: entry.level.symbol).foregroundStyle(entry.level.color)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(priceText)
                .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(entry.level.color)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text("kr/kWh · " + entry.level.label).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if entry.price != nil { advice }
        }
    }

    private var medium: some View {
        HStack(spacing: 14) {
            small.frame(maxWidth: 130)
            Chart {
                if let w = wait {
                    RectangleMark(xStart: .value("From", Time.date(w.start)), xEnd: .value("To", Time.date(w.end)))
                        .foregroundStyle(Level.cheap.color.opacity(0.18))
                }
                ForEach(entry.hours) { h in
                    BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kr", h.price))
                        .foregroundStyle(h.level.color.gradient)
                        .cornerRadius(2)
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                    AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)))
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .environment(\.timeZone, Time.zone)
        }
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
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}
