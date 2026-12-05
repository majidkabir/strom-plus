import SwiftUI
import Charts

/// How well your usage is timed, and exactly what to change to pay less.
struct InsightsView: View {
    @EnvironmentObject private var store: DataStore
    @State private var days = 30
    @State private var insights: Insights?
    @State private var showAllLoads = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        SyncBanner()
                        Picker("Period", selection: $days) {
                            Text("30 days").tag(30)
                            Text("90 days").tag(90)
                            Text("12 months").tag(365)
                        }
                        .pickerStyle(.segmented)
                        if let ins = insights, ins.days > 0 {
                            scoreCard(ins)
                            actionsCard(ins).id("tips")
                            hoursCard(ins).id("hours")
                            loadsCard(ins).id("loads")
                            trendCard(ins).id("days")
                        } else if insights != nil {
                            Card {
                                EmptyNote(symbol: "lightbulb", title: "Nothing to analyse yet",
                                          text: store.hasToken
                                            ? "Insights need a few full days of usage from DataHub."
                                            : "Connect Eloverblik in Settings, and Strøm+ shows where you can save.")
                            }
                        } else {
                            ProgressView().padding(40)
                        }
                    }
                    .padding(.top, 8)
                    .page()
                }
                .background(Color(.systemGroupedBackground))
                .modifier(DemoScroll(proxy: proxy))
            }
            .navigationTitle("Insights")
            .refreshable { await store.sync(force: true) }
            .task(id: "\(days)-\(store.revision)") { insights = Analysis.insights(store, days: days) }
        }
    }

    private var periodName: String { days == 365 ? "12 months" : "\(days) days" }

    // MARK: - Score

    @Environment(\.dynamicTypeSize) private var typeSize

    private func scoreCard(_ ins: Insights) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
        return Card {
            layout {
                ScoreRing(score: ins.score ?? 0)
                    .frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 2) {
                        Text(ins.grade).font(.title3.weight(.bold))
                        InfoButton(title: "Timing score", text: Explain.score)
                    }
                    if let paid = ins.summary.paidPrice, let market = ins.summary.marketPrice {
                        Text("You paid **\(Format.perKWh(paid))**. Using power evenly would have cost \(Format.perKWh(market)).")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if let now = ins.score, let before = ins.previousScore, now != before {
                            Chip(text: "\(now > before ? "▲" : "▼") \(abs(now - before)) vs previous \(periodName)",
                                 color: now > before ? Theme.saving : Level.expensive.color)
                        }
                        if ins.streak >= 2 {
                            Chip(text: "🔥 \(ins.streak) good days", color: .orange)
                        }
                    }
                }
            }
            if let market = ins.summary.marketPrice, ins.summary.kWh > 0 {
                // What timing was worth in money over the period, against using power evenly.
                let effect = market * ins.summary.kWh - ins.summary.cost
                Label {
                    Text(effect >= 0
                         ? "Good timing **saved you \(Format.krRound(effect))** in these \(periodName)."
                         : "Timing **cost you \(Format.krRound(-effect)) extra** in these \(periodName).")
                } icon: {
                    Image(systemName: effect >= 0 ? "hand.thumbsup.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(effect >= 0 ? Theme.saving : Level.expensive.color)
                }
                .font(.subheadline)
            }
            if let score = ins.score, let potential = ins.potentialScore, potential >= score + 3 {
                Label {
                    Text("Do the steps below and your score goes to **\(potential)**.")
                } icon: {
                    Image(systemName: "arrow.up.forward.circle.fill").foregroundStyle(Theme.saving)
                }
                .font(.subheadline)
            }
        }
    }

    // MARK: - Actions

    private func actionsCard(_ ins: Insights) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 2) {
                    Text("You could save").font(.subheadline).foregroundStyle(.secondary)
                    InfoButton(title: "How this is worked out", text: Explain.savings)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Format.krRound(ins.actionTotal))
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.saving)
                    Text("a month").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text("About \(Format.krRound(ins.actionTotal * 12)) a year, just by changing when things run.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(ins.actions) { action in
                Divider()
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: action.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(action.title).font(.subheadline.weight(.semibold))
                            Spacer(minLength: 6)
                            Text((action.maybe ? "up to " : "") + Format.krRound(action.perMonth) + "/mo")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(action.maybe ? Color.secondary : Theme.saving)
                                .fixedSize()
                        }
                        Text(action.detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if ins.events.contains(where: { $0.kind == .cooking }) {
                Text("Cooking around dinner isn't counted: it happens when you eat.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Hours

    private func hoursCard(_ ins: Insights) -> some View {
        let scale = Level.Scale(ins.hours.compactMap(\.price))
        let dear = Set(ins.dearestHours)
        return Card {
            CardTitle(title: "Your day", subtitle: "How much power you use at each hour (kWh), on an average day.", info: Explain.yourDay)
            Chart {
                ForEach(ins.hours.filter { dear.contains($0.hour) }) { h in
                    RectangleMark(xStart: .value("From", Double(h.hour)), xEnd: .value("To", Double(h.hour + 1)))
                        .foregroundStyle(Level.expensive.color.opacity(0.08))
                }
                ForEach(ins.hours) { h in
                    RectangleMark(xStart: .value("From", Double(h.hour) + 0.1), xEnd: .value("To", Double(h.hour) + 0.9),
                                  yStart: .value("Zero", 0.0), yEnd: .value("kWh", h.kWh))
                        .foregroundStyle((h.price.map { scale.level($0).color } ?? .gray).gradient)
                        .cornerRadius(3)
                }
            }
            .chartXScale(domain: 0.0...24.0)
            .chartXAxis {
                AxisMarks(values: [0.0, 3, 6, 9, 12, 15, 18, 21, 24]) { v in
                    AxisGridLine()
                    AxisValueLabel { if let h = v.as(Double.self) { Text(String(format: "%02d", Int(h) % 24)) } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartYAxisLabel("kWh", position: .topLeading)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(height: 160)
            LevelLegend(note: "usual price")
            Text("**\(Format.hourRanges(ins.dearestHours))** is the dearest time. \(Format.percent(ins.peakShareKWh)) of your power is used then, and it makes up \(Format.percent(ins.peakShareCost)) of the cost.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Big loads

    private func loadsCard(_ ins: Insights) -> some View {
        let movable = ins.events.filter { $0.movable && $0.saving >= 0.5 }
        let shown = Array(movable.prefix(showAllLoads ? 20 : 3))
        return Card {
            CardTitle(title: "Biggest missed savings",
                      subtitle: "Big runs that would have been cheaper at another time the same day.", info: Explain.bigLoads)
            if shown.isEmpty {
                Label("Nothing to move: your big loads already run at good times.", systemImage: "checkmark.seal.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.saving)
            }
            ForEach(shown) { e in
                LoadRow(event: e)
                if e != shown.last { Divider() }
            }
            if movable.count > 3 {
                Button(showAllLoads ? "Show fewer" : "Show \(min(20, movable.count) - 3) more") {
                    withAnimation { showAllLoads.toggle() }
                }
                .font(.subheadline.weight(.semibold))
            }
        }
    }

    // MARK: - Trend

    private struct TrendPoint: Identifiable {
        var start: Date
        var gain: Double
        var id: Date { start }
    }

    private func trend(_ ins: Insights) -> [TrendPoint] {
        guard days > 30 else { return ins.dayScores.map { TrendPoint(start: $0.day, gain: $0.gain) } }
        // Longer periods: one bar per week, weighted by use.
        let weeks = Dictionary(grouping: ins.dayScores) { Time.calendar.dateInterval(of: .weekOfYear, for: $0.day)?.start ?? $0.day }
        return weeks.map { start, list in
            let kWh = list.reduce(0) { $0 + $1.kWh }
            let gain = kWh > 0 ? list.reduce(0) { $0 + $1.gain * $1.kWh } / kWh : 0
            return TrendPoint(start: start, gain: gain)
        }
        .sorted { $0.start < $1.start }
    }

    private func trendCard(_ ins: Insights) -> some View {
        let points = trend(ins)
        let good = points.filter { $0.gain >= 0 }.count
        let unit = days > 30 ? "weeks" : "days"
        return Card {
            CardTitle(title: "Your timing over time",
                      subtitle: "\(good) of \(points.count) \(unit) cheaper than the average price.", info: Explain.trend)
            Chart(points) { p in
                BarMark(x: .value("When", p.start, unit: days > 30 ? .weekOfYear : .day),
                        y: .value("Gain", max(-0.5, min(0.5, p.gain)) * 100))
                    .foregroundStyle(p.gain >= 0 ? Theme.saving : Level.expensive.color)
                    .cornerRadius(2)
            }
            .chartYScale(domain: -50...50)
            .chartYAxis {
                AxisMarks(position: .leading, values: [-50, 0, 50]) { v in
                    AxisGridLine()
                    AxisValueLabel {
                        if let p = v.as(Int.self) { Text(p == 0 ? "avg" : (p > 0 ? "cheaper" : "dearer")) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .environment(\.timeZone, Time.zone)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(height: 120)
        }
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }
}

struct ScoreRing: View {
    let score: Int
    @State private var shown = 0.0

    private var color: Color {
        score >= 55 ? Level.cheap.color : (score >= 45 ? Level.normal.color : Level.expensive.color)
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 11)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(score)").font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                Text("of 100").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .onAppear { withAnimation(.easeOut(duration: Demo.isOn ? 0 : 0.8)) { shown = Double(score) / 100 } }
        .onChange(of: score) { _, new in withAnimation(.easeOut(duration: 0.5)) { shown = Double(new) / 100 } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timing score \(score) of 100")
    }
}

struct LoadRow: View {
    let event: LoadEvent

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: event.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Format.shortDay(Time.date(event.start))) · \(Format.span(event.start, event.end))")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                Text("\(event.title) · \(Format.kWh(event.kWh)) · \(Format.kr(event.cost))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("Better from \(Format.time(event.bestStart)): \(Format.kr(event.bestCost))")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.saving)
            }
            Spacer(minLength: 0)
            Text("−" + Format.krWhole(event.saving))
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.saving)
        }
        .accessibilityElement(children: .combine)
    }
}
