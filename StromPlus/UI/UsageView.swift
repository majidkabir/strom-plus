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
        var domain: ClosedRange<Date>
        /// The page before, for "vs last month".
        var previous: PageSummary?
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
        var anchor = near ?? store.latestUsageDay ?? Time.startOfDay(.now)
        guard let page = res.page else { return anchor }
        // Early in a month the month view would be nearly empty: start on the last full month.
        if near == nil, res == .day, Time.calendar.component(.day, from: anchor) < 7,
           let prev = Time.calendar.date(byAdding: .month, value: -1, to: anchor),
           let first = store.firstUsageSlot, Time.date(first) <= prev {
            anchor = prev
        }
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
        case .year: return String(localized: "All years")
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
            Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .disabled(!canGoBack)
                .accessibilityLabel("Previous")
            Spacer()
            VStack(spacing: 2) {
                Text(title).font(.headline).monospacedDigit()
                // Back to the latest page after browsing.
                if let page = res.page, let today = Time.calendar.dateInterval(of: page, for: .now)?.start, currentStart != today {
                    Button {
                        selected = nil
                        pageStart = today
                        Haptics.tap()
                    } label: {
                        Text("Today").padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .buttonBorderShape(.automatic)
                    .font(.subheadline.weight(.semibold))
                }
            }
            Spacer()
            Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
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
        let first = buckets.first?.start ?? currentStart
        let last = buckets.last?.end ?? currentStart.addingTimeInterval(86_400)
        var previous: PageSummary?
        if let page = res.page, let prevStart = Time.calendar.date(byAdding: page, value: -1, to: currentStart) {
            let p = Analysis.summary(Analysis.buckets(store, res, pageStart: prevStart), store: store)
            // Compare like with like: only when the earlier page has as many days of data.
            if p.kWh > 0, p.days >= summary.days { previous = p }
        }
        data = PageData(buckets: buckets, summary: summary, domain: first...last, previous: previous)
    }

    private func value(_ b: Bucket) -> Double { metric == .kWh ? b.kWh : b.cost }

    /// One coloured piece of a stacked bar.
    private struct Segment: Identifiable {
        var id: String
        var from: Date
        var to: Date
        var low: Double
        var high: Double
        var color: Color
        var dimmed: Bool
    }

    /// Each bar stacked from green (used at the day's cheap hours) to red (dear hours).
    private func segments(_ data: PageData, pick: Bucket?) -> [Segment] {
        var out: [Segment] = []
        for b in data.buckets where b.hasUsage {
            let gap: TimeInterval = b.end.timeIntervalSince(b.start) * (res == .quarter ? 0.15 : 0.12)
            let from = b.start.addingTimeInterval(gap / 2)
            let to = b.end.addingTimeInterval(-gap / 2)
            let dimmed = pick != nil && pick != b
            let parts = metric == .kWh ? b.split.kWh : b.split.cost
            let known = parts.reduce(0, +)
            var y = 0.0
            for l in [Level.cheap, .normal, .expensive] where parts[l.rawValue] > 0 {
                let v = parts[l.rawValue]
                out.append(Segment(id: "\(b.start.timeIntervalSince1970)-\(l.rawValue)", from: from, to: to,
                                   low: y, high: y + v, color: l.color, dimmed: dimmed))
                y += v
            }
            // Usage without a known price yet.
            let rest = value(b) - known
            if rest > 0.0001 {
                out.append(Segment(id: "\(b.start.timeIntervalSince1970)-x", from: from, to: to,
                                   low: y, high: y + rest, color: .gray, dimmed: dimmed))
            }
        }
        return out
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
            header(data, pick: pick)
            let ahead = expected(data)
            Chart {
                // The rest of this month, at your daily average so far.
                ForEach(ahead.days) { b in
                    let gap = b.end.timeIntervalSince(b.start) * 0.12
                    RectangleMark(xStart: .value("From", b.start.addingTimeInterval(gap / 2)), xEnd: .value("To", b.end.addingTimeInterval(-gap / 2)),
                                  yStart: .value("Low", 0.0), yEnd: .value("High", ahead.perDay))
                        .foregroundStyle(Color.secondary.opacity(0.13))
                        .cornerRadius(2)
                }
                if let today = ahead.today {
                    RuleMark(x: .value("Today", today))
                        .foregroundStyle(Color.muted)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .center, spacing: 2) {
                            Text("Today").font(.caption2.weight(.bold)).foregroundStyle(Color.muted)
                        }
                }
                ForEach(segments(data, pick: pick)) { seg in bar(seg) }
                if res == .year {
                    ForEach(data.buckets.filter { $0.hasUsage && $0.daysWithUsage < 360 }) { b in
                        RuleMark(x: .value("Year", b.start.addingTimeInterval(b.end.timeIntervalSince(b.start) / 2)),
                                 yStart: .value("Zero", 0.0), yEnd: .value("Top", value(b)))
                            .foregroundStyle(.clear)
                            .annotation(position: .top, spacing: 4) {
                                Text("\(max(1, b.daysWithUsage / 30)) mo").font(.caption2).foregroundStyle(Color.muted)
                            }
                    }
                }
            }
            .chartXScale(domain: data.domain)
            .chartXSelection(value: $selected)
            // A slow drag moves the selection along the bars; a quick swipe goes to the previous or next page.
            .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
                let flick = v.predictedEndTranslation.width - v.translation.width
                guard abs(v.translation.width) > 48, abs(v.translation.width) > 2 * abs(v.translation.height), abs(flick) > 60 else { return }
                if v.translation.width < 0, canGoForward { move(1) } else if v.translation.width > 0, canGoBack { move(-1) }
            })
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
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let k = v.as(Double.self) { Text(Format.number(k, digits: k != 0 && abs(k) < 10 && k != k.rounded() ? 1 : 0)) }
                    }
                }
            }
            .chartYAxisLabel(metric == .kWh ? "kWh" : "kr", position: .topLeading)
            .frame(height: 210)
            .environment(\.timeZone, Time.zone)
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .overlay {
                if noUsage {
                    Text("Usage for this period isn't in DataHub yet. It usually arrives the next day.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            LevelLegend(note: "hours of each day")
            if !ahead.days.isEmpty {
                Text("Faint bars: the rest of the month at your average so far, \(metric == .kWh ? Format.kWh(ahead.perDay) : Format.kr(ahead.perDay)) a day.")
                    .font(.caption).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Days of this month still to come, and the daily average they're drawn at. Only for the current month.
    private func expected(_ data: PageData) -> (days: [Bucket], perDay: Double, today: Date?) {
        let now = Date()
        guard res == .day, data.domain.contains(now) else { return ([], 0, nil) }
        let used = data.buckets.filter { $0.hasUsage }
        guard let last = used.last else { return ([], 0, nil) }
        let ahead = data.buckets.filter { !$0.hasUsage && $0.start > last.start }
        let perDay = used.map(value).reduce(0, +) / Double(used.count)
        return (ahead, perDay, Time.startOfDay(now).addingTimeInterval(43_200))
    }

    /// The selected bar, or the page total, in one compact block.
    @ViewBuilder private func header(_ data: PageData, pick: Bucket?) -> some View {
        let kWh = pick?.kWh ?? data.summary.kWh
        let cost = pick?.cost ?? data.summary.cost
        let paid = pick.map(\.paidPrice) ?? data.summary.paidPrice
        let split = pick?.split ?? data.summary.split
        VStack(alignment: .leading, spacing: 6) {
            Text(pick.map(label) ?? String(localized: "Total"))
                .font(.subheadline)
                .foregroundStyle(Color.muted)
                .lineLimit(1)
            AdaptiveStack(spacing: 10) {
                Text(metric == .kWh ? Format.kWh(kWh) : Format.krWhole(cost))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(metric == .kWh ? Format.krWhole(cost) : Format.kWh(kWh))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Color.muted)
                    .lineLimit(1)
            }
            if split.totalKWh > 0 {
                ShareBar(split: split, height: 8)
                AdaptiveStack(spacing: 6) {
                    Text("**\(Format.percent(split.cheapShare))** at cheap hours")
                        .foregroundStyle(split.cheapShare >= 0.4 ? Theme.saving.ink : .primary)
                    if let paid { Text("· avg. \(Format.perKWh(paid))").foregroundStyle(Color.muted) }
                }
                .font(.subheadline.monospacedDigit())
            }
        }
        .frame(minHeight: 96, alignment: .topLeading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 28)
        .overlay(alignment: .topTrailing) { InfoButton(title: "How to read this", text: Explain.usage).offset(x: 6, y: -4) }
        .accessibilityElement(children: .combine)
    }

    private func bar(_ seg: Segment) -> some ChartContent {
        let mark = RectangleMark(xStart: PlottableValue.value("From", seg.from), xEnd: PlottableValue.value("To", seg.to),
                                 yStart: PlottableValue.value("Low", seg.low), yEnd: PlottableValue.value("High", seg.high))
        return mark
            .foregroundStyle(seg.color)
            .cornerRadius(res == .quarter ? 1 : 2)
            .opacity(seg.dimmed ? 0.35 : 1)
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

    /// Where the money went, and how it compares with the period before.
    @ViewBuilder private func summary(_ data: PageData) -> some View {
        let s = data.summary
        if s.kWh > 0 {
            let fixed = store.setup.monthlyFixed * Double(s.days) / 30.4
            Card {
                CardTitle(title: "Where the money went", symbol: "chart.pie.fill", info: Explain.breakdown)
                CostBreakdown(spot: s.spotCost, grid: s.gridCost, supplier: s.supplierCost, fixed: fixed)
                if let p = data.previous, p.cost > 0 {
                    let change = (s.cost - p.cost) / p.cost
                    let kWhChange = p.kWh > 0 ? (s.kWh - p.kWh) / p.kWh : 0
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: change <= 0 ? "arrow.down.right.circle.fill" : "arrow.up.right.circle.fill")
                            .font(.title2)
                            .foregroundStyle(change <= 0 ? Theme.saving.ink : Level.expensive.ink)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change <= 0 ? "\(Format.percent(abs(change))) less than \(previousName)" : "\(Format.percent(abs(change))) more than \(previousName)")
                                .font(.subheadline.weight(.semibold))
                            Text(kWhChange <= 0 ? "\(Format.krWhole(p.cost)) then · use down \(Format.percent(abs(kWhChange)))" : "\(Format.krWhole(p.cost)) then · use up \(Format.percent(abs(kWhChange)))")
                                .font(.caption)
                                .foregroundStyle(Color.muted)
                        }
                    }
                }
            }
        }
    }

    private var previousName: String {
        switch res {
        case .quarter, .hour: String(localized: "the day before")
        case .day: String(localized: "the month before")
        case .month: String(localized: "the year before")
        case .year: String(localized: "before")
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
                                    Text(label(b)).font(.subheadline).lineLimit(1)
                                    ShareBar(split: b.split, height: 6).frame(width: 48)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text(Format.krWhole(b.cost)).font(.subheadline.weight(.semibold).monospacedDigit())
                                        Text(Format.kWh(b.kWh) + (b.paidPrice.map { " · " + Format.kr($0) + "/kWh" } ?? ""))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(Color.muted)
                                    }
                                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Color.muted)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if b != rows.last { Divider().padding(.leading, 16) }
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
