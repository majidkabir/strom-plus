import SwiftUI
import Charts

/// Your usage and its cost per 15 minutes, hour, day, month or year, coloured by price.
struct UsageView: View {
    enum Metric: String, CaseIterable { case kWh = "kWh", kr = "kr" }

    @EnvironmentObject private var store: DataStore
    @State private var res: Resolution = Demo.isOn ? Resolution(demoScreen: Demo.screen) : .hour
    @State private var pageStart: Date?
    @State private var metric: Metric = .kWh
    @State private var selected: Date?
    @State private var data: PageData?

    struct PageData {
        var buckets: [Bucket]
        var summary: PageSummary
        var scale: Level.Scale
        var domain: ClosedRange<Date>
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    SyncBanner()
                    if store.usage.isEmpty && !store.state.isWorking {
                        Card {
                            EmptyNote(symbol: "chart.bar.xaxis", title: store.hasToken ? "No usage yet" : "Connect Eloverblik",
                                      text: store.hasToken
                                        ? "DataHub usually has yesterday's usage in the morning. Pull down to check."
                                        : "Strøm+ reads your meter through Eloverblik. Add your token in Settings.")
                        }
                    } else {
                        Picker("Resolution", selection: $res) {
                            ForEach(Resolution.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        pager
                        if let data { charts(data); summary(data); list(data) } else { ProgressView().padding(40) }
                    }
                }
                .padding(.top, 8)
                .page()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Usage")
            .refreshable { await store.sync(force: true) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("Show", selection: $metric) {
                        ForEach(Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            .onChange(of: res) { _, new in
                selected = nil
                pageStart = defaultStart(for: new, near: pageStart)
            }
            .task(id: TaskKey(res: res, page: currentStart, revision: store.revision)) { compute() }
        }
    }

    private struct TaskKey: Equatable { var res: Resolution; var page: Date; var revision: Int }

    // MARK: - Paging

    private var currentStart: Date { pageStart ?? defaultStart(for: res, near: nil) }

    private func defaultStart(for res: Resolution, near: Date?) -> Date {
        let anchor = near ?? store.latestUsageDay ?? Time.startOfDay(.now)
        guard let page = res.page else { return anchor }
        return Time.calendar.dateInterval(of: page, for: anchor)?.start ?? anchor
    }

    private func move(_ by: Int) {
        guard let page = res.page else { return }
        selected = nil
        pageStart = Time.calendar.date(byAdding: page, value: by, to: currentStart)
        Haptics.tap()
    }

    private var title: String {
        let d = currentStart
        switch res {
        case .quarter, .hour: return Format.day(d).capitalized
        case .day: return Format.month(d).capitalized
        case .month: return String(Time.calendar.component(.year, from: d))
        case .year: return "All years"
        }
    }

    private var canGoBack: Bool {
        guard res.page != nil, let first = store.firstUsageSlot else { return false }
        return currentStart > Time.date(first)
    }

    private var canGoForward: Bool {
        guard let page = res.page, let next = Time.calendar.date(byAdding: page, value: 1, to: currentStart) else { return false }
        let limit = store.lastPriceSlot.map(Time.date) ?? .now
        return next < limit
    }

    private var pager: some View {
        HStack {
            Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 36) }
                .disabled(!canGoBack)
                .accessibilityLabel("Previous")
            Spacer()
            Text(title).font(.headline).monospacedDigit()
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 36) }
                .disabled(!canGoForward)
                .accessibilityLabel("Next")
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .opacity(res.page == nil ? 0.0 : 1)
        .overlay { if res.page == nil { Text(title).font(.headline) } }
    }

    // MARK: - Data

    private func compute() {
        let buckets = Analysis.buckets(store, res, pageStart: currentStart)
        let summary = Analysis.summary(buckets, store: store)
        let prices = buckets.compactMap { $0.hasUsage ? ($0.paidPrice ?? $0.marketPrice) : $0.marketPrice }
        let first = buckets.first?.start ?? currentStart
        let last = buckets.last?.end ?? currentStart.addingTimeInterval(86_400)
        data = PageData(buckets: buckets, summary: summary, scale: Level.Scale(prices), domain: first...last)
    }

    private func value(_ b: Bucket) -> Double { metric == .kWh ? b.kWh : b.cost }

    private func level(_ b: Bucket, _ scale: Level.Scale) -> Level? {
        guard let p = b.hasUsage ? (b.paidPrice ?? b.marketPrice) : b.marketPrice else { return nil }
        return scale.level(p)
    }

    private func selectedBucket(_ data: PageData) -> Bucket? {
        guard let selected else { return nil }
        return data.buckets.first { $0.start <= selected && selected < $0.end }
    }

    private func label(_ b: Bucket) -> String {
        switch res {
        case .quarter, .hour: return Format.time(b.start) + "–" + Format.time(b.end)
        case .day: return Format.day(b.start).capitalized
        case .month: return Format.month(b.start).capitalized
        case .year: return String(Time.calendar.component(.year, from: b.start))
        }
    }

    // MARK: - Charts

    @ViewBuilder private func charts(_ data: PageData) -> some View {
        let pick = selectedBucket(data)
        let noUsage = !data.buckets.contains { $0.hasUsage }
        Card {
            // What you are looking at: the selected bar, or the page total.
            VStack(alignment: .leading, spacing: 2) {
                Text(pick.map(label) ?? (metric == .kWh ? "Used" : "Cost"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    let b = pick
                    let v = b.map(value) ?? (metric == .kWh ? data.summary.kWh : data.summary.cost)
                    Text(metric == .kWh ? Format.kWh(v) : Format.krWhole(v))
                        .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                    if let b, let p = b.paidPrice ?? b.marketPrice {
                        Text("at " + Format.perKWh(p))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(level(b, data.scale)?.color ?? .secondary)
                    }
                }
                if let b = pick, b.hasUsage {
                    Text(metric == .kWh ? Format.krWhole(b.cost) : Format.kWh(b.kWh))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 76, alignment: .topLeading)
            .accessibilityElement(children: .combine)

            Chart {
                ForEach(data.buckets) { b in
                    if let p = b.marketPrice {
                        LineMark(x: .value("Time", b.start.addingTimeInterval(b.end.timeIntervalSince(b.start) / 2)),
                                 y: .value("Price", p))
                            .interpolationMethod(res == .quarter || res == .hour ? .stepCenter : .monotone)
                            .foregroundStyle(Theme.spot)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                if let pick {
                    RuleMark(x: .value("Selected", pick.start.addingTimeInterval(pick.end.timeIntervalSince(pick.start) / 2)))
                        .foregroundStyle(.primary.opacity(0.4))
                }
            }
            .chartXScale(domain: data.domain)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartYAxisLabel("Price kr/kWh", position: .topLeading)
            .frame(height: 80)
            .environment(\.timeZone, Time.zone)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)

            Chart {
                ForEach(data.buckets) { b in bar(b, data: data, pick: pick) }
            }
            .chartXScale(domain: data.domain)
            .chartXSelection(value: $selected)
            .chartXAxis {
                if res == .quarter || res == .hour {
                    AxisMarks(values: Time.ticks(data.domain.lowerBound, data.domain.upperBound, every: 3)) { v in
                        AxisGridLine()
                        AxisValueLabel { if let d = v.as(Date.self) { Text(Format.tick(d, days: false)) } }
                    }
                } else {
                    xAxis
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartYAxisLabel(metric == .kWh ? "kWh" : "kr", position: .topLeading)
            .frame(height: 220)
            .environment(\.timeZone, Time.zone)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .overlay {
                if noUsage {
                    Text("Usage for this period isn't in DataHub yet. It usually arrives the next day.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            LevelLegend(scale: data.scale)
            Text("Bars are coloured by the price you paid. The blue line is the price.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func bar(_ b: Bucket, data: PageData, pick: Bucket?) -> some ChartContent {
        let gap: TimeInterval = b.end.timeIntervalSince(b.start) * (res == .quarter ? 0.15 : 0.12)
        let from: Date = b.start.addingTimeInterval(gap / 2)
        let to: Date = b.end.addingTimeInterval(-gap / 2)
        let color: Color = level(b, data.scale)?.color ?? .gray
        let dimmed: Bool = pick != nil && pick != b
        let radius: CGFloat = res == .quarter ? 1 : 3
        let amount: Double = value(b)
        let mark = RectangleMark(xStart: PlottableValue.value("From", from), xEnd: PlottableValue.value("To", to),
                           yStart: PlottableValue.value("Zero", 0.0), yEnd: PlottableValue.value("Amount", amount))
        return mark
            .foregroundStyle(color.gradient)
            .cornerRadius(radius)
            .opacity(dimmed ? 0.4 : 1)
    }

    private var xAxis: some AxisContent {
        let step: (Calendar.Component, Int)
        let format: Date.FormatStyle
        switch res {
        case .quarter, .hour:
            step = (.hour, 3); format = .dateTime.hour(.twoDigits(amPM: .omitted))
        case .day:
            step = (.day, 7); format = .dateTime.day()
        case .month:
            step = (.month, 1); format = .dateTime.month(.narrow)
        case .year:
            step = (.year, 1); format = .dateTime.year()
        }
        return AxisMarks(values: .stride(by: step.0, count: step.1)) { _ in
            AxisGridLine()
            AxisValueLabel(format: format, centered: res == .month || res == .year)
        }
    }

    // MARK: - Summary

    @ViewBuilder private func summary(_ data: PageData) -> some View {
        let s = data.summary
        if s.kWh > 0 {
            Card {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 14) {
                    Stat(value: Format.kWh(s.kWh), label: "Used")
                    Stat(value: Format.krWhole(s.cost), label: "Energy cost incl. VAT")
                    if let paid = s.paidPrice { Stat(value: Format.perKWh(paid), label: "You paid on average") }
                    if let gain = s.timingGain {
                        Stat(value: (gain >= 0 ? "−" : "+") + Format.percent(abs(gain)),
                             label: gain >= 0 ? "Below the average price" : "Above the average price",
                             tint: gain >= 0 ? Theme.saving : Level.expensive.color)
                    }
                }
                if let gain = s.timingGain, let market = s.marketPrice {
                    Text(gain >= 0
                         ? "Good timing: using power evenly would have cost \(Format.krWhole(market * s.kWh)), \(Format.krWhole(market * s.kWh - s.cost)) more."
                         : "Using power evenly would have cost \(Format.krWhole(market * s.kWh)), \(Format.krWhole(s.cost - market * s.kWh)) less. See Insights for what to move.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if res == .month || res == .year, store.setup.monthlyFixed > 0 {
                    Divider()
                    Text("Plus fixed fees of about \(Format.krWhole(store.setup.monthlyFixed)) a month (grid subscription and supplier fee).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func list(_ data: PageData) -> some View {
        if res == .day || res == .month || res == .year {
            let rows = data.buckets.filter(\.hasUsage).reversed()
            if !rows.isEmpty {
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(rows)) { b in
                            Button {
                                drill(into: b)
                            } label: {
                                HStack(spacing: 10) {
                                    Circle().fill(level(b, data.scale)?.color ?? .gray).frame(width: 10, height: 10)
                                    Text(label(b)).font(.subheadline)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(Format.krWhole(b.cost)).font(.subheadline.weight(.semibold).monospacedDigit())
                                        Text(Format.kWh(b.kWh) + (b.paidPrice.map { " · " + Format.kr($0) + "/kWh" } ?? ""))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if b != rows.last { Divider().padding(.leading, 36) }
                        }
                    }
                }
            }
        }
    }

    private func drill(into b: Bucket) {
        selected = nil
        switch res {
        case .day: res = .hour
        case .month: res = .day
        case .year: res = .month
        default: return
        }
        // onChange(of: res) runs after this; set the page it should keep.
        DispatchQueue.main.async { pageStart = defaultStart(for: res, near: b.start) }
    }
}

extension Resolution {
    init(demoScreen: String) {
        switch demoScreen {
        case "usage-quarter": self = .quarter
        case "usage-day": self = .day
        case "usage-month": self = .month
        case "usage-year": self = .year
        default: self = .hour
        }
    }
}
