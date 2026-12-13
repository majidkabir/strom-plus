import SwiftUI
import Charts

/// One bar of a price chart.
struct PricePoint: Identifiable, Hashable {
    var start: Date
    var end: Date
    var price: Double
    var level: Level
    var id: Date { start }
}

/// Prices over time as coloured bars: green is cheap, amber normal, red expensive.
/// Marks now, midnight and an optional highlighted window; drag to read any bar.
struct PriceChart: View {
    let points: [PricePoint]
    var now: Date? = nil
    var highlight: (Date, Date, String)? = nil
    var height: CGFloat = 220
    @State private var selected: Date?

    private var selectedPoint: PricePoint? {
        guard let selected else { return nil }
        return points.first { $0.start <= selected && selected < $0.end }
    }

    private func bar(_ p: PricePoint) -> some ChartContent {
        let gap: TimeInterval = p.end.timeIntervalSince(p.start) * 0.18
        let end: Date = p.end.addingTimeInterval(-gap)
        let dimmed: Bool = selectedPoint != nil && selectedPoint != p
        return RectangleMark(xStart: .value("From", p.start), xEnd: .value("To", end),
                       yStart: .value("Zero", 0.0), yEnd: .value("Price", p.price))
            .foregroundStyle(p.level.color.gradient)
            .opacity(dimmed ? 0.45 : 1)
    }

    private var ticks: [Date] {
        guard let first = points.first?.start, let last = points.last?.end else { return [] }
        return Time.ticks(first, last, every: last.timeIntervalSince(first) > 30 * 3600 ? 6 : 3)
    }

    private var midnights: [Date] {
        guard let first = points.first?.start, let last = points.last?.end else { return [] }
        var out: [Date] = []
        var d = Time.addDays(1, to: Time.startOfDay(first))
        while d < last { out.append(d); d = Time.addDays(1, to: d) }
        return out
    }

    var body: some View {
        Chart {
            if let highlight {
                RectangleMark(xStart: .value("From", highlight.0), xEnd: .value("To", highlight.1))
                    .foregroundStyle(Theme.saving.opacity(0.18))
                    // Inside the plot, at the top of the band: cheap bars are short, so there's room, and it
                    // never meets the "Now" label above the plot.
                    .annotation(position: .overlay, alignment: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        if selectedPoint == nil {
                            Text(highlight.2)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.saving.deep, in: Capsule())
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
            }
            ForEach(points) { p in bar(p) }
            ForEach(midnights, id: \.self) { m in
                RuleMark(x: .value("Midnight", m))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            if let now, selectedPoint == nil {
                RuleMark(x: .value("Now", now))
                    .foregroundStyle(.primary)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        Text("Now").font(.caption2.weight(.bold))
                    }
            }
            if let p = selectedPoint {
                RuleMark(x: .value("Selected", p.start.addingTimeInterval(p.end.timeIntervalSince(p.start) / 2)))
                    .foregroundStyle(.primary.opacity(0.6))
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack(spacing: 1) {
                            Text(Format.time(p.start) + "–" + Format.time(p.end)).font(.caption2).foregroundStyle(Color.muted)
                            Text(Format.perKWh(p.price)).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(p.level.ink)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
            }
        }
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: ticks) { v in
                AxisGridLine()
                AxisValueLabel {
                    if let d = v.as(Date.self) {
                        let midnight = Time.calendar.component(.hour, from: d) == 0
                        Text(Format.tick(d, days: true)).fontWeight(midnight ? .bold : .regular)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(v.formatted(.number.precision(.fractionLength(v.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1)))) }
                }
            }
        }
        .chartYAxisLabel("kr/kWh", position: .topLeading)
        .environment(\.timeZone, Time.zone)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .frame(height: height)
        .accessibilityLabel("Price chart")
        .accessibilityValue(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        guard let low = points.min(by: { $0.price < $1.price }), let high = points.max(by: { $0.price < $1.price }) else { return "" }
        return String(localized: "Lowest \(Format.perKWh(low.price)) at \(Format.time(low.start)). Highest \(Format.perKWh(high.price)) at \(Format.time(high.start)).")
    }
}

/// A row of the three colours with what they mean.
struct LevelLegend: View {
    var note: LocalizedStringKey? = nil

    var body: some View {
        // One line when it fits; with large text the colours and the note stack instead of clipping.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                items
                if let note {
                    Spacer(minLength: 4)
                    Text(note)
                }
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) { items }.lineLimit(1)
                if let note { Text(note).fixedSize(horizontal: false, vertical: true) }
            }
            VStack(alignment: .leading, spacing: 4) {
                items
                if let note { Text(note).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .font(.caption)
        .foregroundStyle(Color.muted)
    }

    @ViewBuilder private var items: some View {
        item(.cheap)
        item(.normal)
        item(.expensive)
    }

    private func item(_ level: Level) -> some View {
        HStack(spacing: 4) {
            Circle().fill(level.color).frame(width: 8, height: 8)
            Text(level.label)
        }
    }
}

/// Horizontal bar showing what a kWh is made of.
struct PriceBreakdown: View {
    let parts: KWhPrice

    var body: some View {
        let items: [(LocalizedStringKey, Double, Color)] = [
            ("Electricity", parts.spot, Theme.spot),
            ("Grid & tax", parts.grid, Theme.grid),
            ("Supplier", parts.supplier, Theme.supplier),
        ]
        let total = max(0.0001, items.reduce(0) { $0 + max(0, $1.1) })
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(items.indices, id: \.self) { i in
                        let item = items[i]
                        if item.1 > 0 {
                            Rectangle().fill(item.2).frame(width: max(2, geo.size.width * item.1 / total - 2))
                        }
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { legend(items) }
                VStack(alignment: .leading, spacing: 4) { legend(items) }
            }
            .font(.caption2)
            .foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Spot \(Format.kr(parts.spot)), grid and tax \(Format.kr(parts.grid)), supplier \(Format.kr(parts.supplier)) per kWh")
    }

    @ViewBuilder private func legend(_ items: [(LocalizedStringKey, Double, Color)]) -> some View {
        ForEach(items.indices, id: \.self) { i in
            HStack(spacing: 4) {
                Circle().fill(items[i].2).frame(width: 7, height: 7)
                (Text(items[i].0) + Text(verbatim: " " + Format.kr(items[i].1))).monospacedDigit().fixedSize()
            }
        }
    }
}

/// Stacked bar and rows: what a period's bill is made of.
struct CostBreakdown: View {
    let spot: Double
    let grid: Double
    let supplier: Double
    let fixed: Double

    private var items: [(LocalizedStringKey, LocalizedStringKey, Double, Color)] {
        [("Electricity", "spot price", spot, Theme.spot),
         ("Grid & tax", "tariffs, elafgift", grid, Theme.grid),
         ("Supplier", "add-on", supplier, Theme.supplier),
         ("Fixed fees", "subscriptions", fixed, Color.gray)]
            .filter { $0.2 > 0.005 }
    }

    var body: some View {
        let total = max(0.01, items.reduce(0) { $0 + $1.2 })
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(items.indices, id: \.self) { i in
                        Rectangle()
                            .fill(items[i].3)
                            .frame(width: max(3, geo.size.width * items[i].2 / total - 2))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            VStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    HStack(spacing: 8) {
                        Circle().fill(items[i].3).frame(width: 8, height: 8)
                        Text(items[i].0).font(.subheadline)
                        Text(items[i].1).font(.caption).foregroundStyle(Color.muted)
                        Spacer()
                        Text(Format.krWhole(items[i].2)).font(.subheadline.weight(.semibold).monospacedDigit())
                        Text(Format.percent(items[i].2 / total))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color.muted)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                Divider()
                HStack {
                    Text(fixed > 0.005 ? "Total with fixed fees" : "Total incl. VAT").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(Format.krWhole(total)).font(.subheadline.weight(.bold).monospacedDigit())
                        .padding(.trailing, 48)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Green, amber and red parts of one capsule: how much power ran at cheap, normal and expensive times.
struct ShareBar: View {
    let split: LevelSplit
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: split.totalKWh > 0 ? 2 : 0) {
                if split.totalKWh > 0 {
                    ForEach([Level.cheap, .normal, .expensive], id: \.self) { l in
                        let w = geo.size.width * split.share(l)
                        if w > 0.5 { Rectangle().fill(l.color).frame(width: max(2, w - 2)) }
                    }
                } else {
                    Rectangle().fill(Color(.tertiarySystemFill))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel("\(Format.percent(split.share(.cheap))) cheap, \(Format.percent(split.share(.normal))) normal, \(Format.percent(split.share(.expensive))) expensive")
    }
}
