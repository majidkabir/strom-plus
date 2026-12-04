import SwiftUI
import Charts

/// How well your usage is timed, and exactly what to move to pay less.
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
                            savingCard(ins)
                            tipsCard(ins).id("tips")
                            hoursCard(ins).id("hours")
                            loadsCard(ins).id("loads")
                            daysCard(ins).id("days")
                            baseCard(ins).id("base")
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

    // MARK: - Score

    private func scoreCard(_ ins: Insights) -> some View {
        Card {
            HStack(spacing: 18) {
                ScoreRing(score: ins.score ?? 0)
                    .frame(width: 104, height: 104)
                VStack(alignment: .leading, spacing: 6) {
                    Text(ins.grade).font(.title3.weight(.bold))
                    if let paid = ins.summary.paidPrice, let market = ins.summary.marketPrice {
                        Text("You paid \(Format.perKWh(paid)). The average price was \(Format.perKWh(market)).")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if ins.streak >= 2 {
                        Label("\(ins.streak) days in a row below average", systemImage: "flame.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
            }
            Text("50 means you pay the plain average price. Every 4 % below average adds 10 points.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Saving

    private func savingCard(_ ins: Insights) -> some View {
        Card {
            CardTitle(title: "What you could save", symbol: "banknote.fill")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.krWhole(ins.savingsPerMonth))
                    .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.saving)
                Text("a month").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text("By starting your \(ins.events.count) big loads in this period at the cheapest time within 12 hours. That's about \(Format.krWhole(ins.savingsPerMonth * 12)) a year.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Tips

    private func tipsCard(_ ins: Insights) -> some View {
        let tips = Tip.make(ins)
        return Card {
            CardTitle(title: "Do this", symbol: "checklist")
            ForEach(tips) { tip in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: tip.symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(tip.tint)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tip.title).font(.subheadline.weight(.semibold))
                        Text(tip.text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Hours

    private func hoursCard(_ ins: Insights) -> some View {
        let scale = Level.Scale(ins.hours.compactMap(\.price))
        let dear = Set(ins.dearestHours)
        return Card {
            CardTitle(title: "When you use power",
                      subtitle: "Average use per hour of the day, coloured by the average price at that hour.")
            Chart {
                ForEach(ins.hours) { h in
                    if dear.contains(h.hour) {
                        RectangleMark(xStart: .value("From", Double(h.hour)), xEnd: .value("To", Double(h.hour + 1)))
                            .foregroundStyle(Level.expensive.color.opacity(0.08))
                    }
                }
                ForEach(ins.hours) { h in
                    BarMark(xStart: .value("From", Double(h.hour) + 0.1), xEnd: .value("To", Double(h.hour) + 0.9),
                            y: .value("kWh", h.kWh))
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
            .chartYAxisLabel("kWh per hour", position: .topLeading)
            .frame(height: 190)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(Level.expensive.color.opacity(0.2)).frame(width: 14, height: 10)
                Text("The 4 dearest hours: \(hourRanges(ins.dearestHours))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack {
                Stat(value: Format.percent(ins.peakShareKWh), label: "of your use falls in each day's 4 dearest hours")
                Stat(value: Format.percent(ins.peakShareCost), label: "of your cost", tint: Level.expensive.color)
            }
        }
    }

    // MARK: - Big loads

    private func loadsCard(_ ins: Insights) -> some View {
        let shown = showAllLoads ? Array(ins.events.prefix(30)) : Array(ins.events.prefix(5))
        return Card {
            CardTitle(title: "Your big loads",
                      subtitle: "Times you used over 1,2 kW extra, and what the same run would have cost at the best time within 12 hours.")
            if shown.isEmpty {
                Text("No big loads found in this period.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(shown) { e in
                LoadRow(event: e)
                if e != shown.last { Divider() }
            }
            if ins.events.count > 5 {
                Button(showAllLoads ? "Show fewer" : "Show more (\(min(30, ins.events.count)))") {
                    withAnimation { showAllLoads.toggle() }
                }
                .font(.subheadline.weight(.semibold))
            }
        }
    }

    // MARK: - Days

    private func daysCard(_ ins: Insights) -> some View {
        let good = ins.dayScores.filter { $0.gain >= 0 }.count
        return Card {
            CardTitle(title: "Your timing day by day",
                      subtitle: "\(good) of \(ins.dayScores.count) days below the day's average price.")
            Chart(ins.dayScores) { d in
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("Below average", d.gain * 100))
                    .foregroundStyle(d.gain >= 0 ? Theme.saving : Level.expensive.color)
            }
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine()
                    AxisValueLabel { if let p = v.as(Double.self) { Text("\(Int(p)) %") } }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
            .environment(\.timeZone, Time.zone)
            .frame(height: 150)
            Text("Above the line: you paid less than the day's average. Below: more.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Always on

    private func baseCard(_ ins: Insights) -> some View {
        let price = ins.summary.marketPrice ?? 2
        return Card {
            CardTitle(title: "Always on", symbol: "powerplug.fill")
            HStack {
                Stat(value: Format.kW(ins.baseloadKW), label: "Running day and night")
                Stat(value: Format.kWh(ins.baseloadPerYear), label: "A year")
                Stat(value: Format.krWhole(ins.baseloadPerYear * price), label: "About, a year")
            }
            Text("Fridge, freezer, router, standby and pumps. This can't be moved in time, but every 100 W less saves about \(Format.krWhole(0.1 * 24 * 365 * price)) a year.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func hourRanges(_ hours: [Int]) -> String {
        guard !hours.isEmpty else { return "–" }
        var ranges: [(Int, Int)] = []
        for h in hours.sorted() {
            if let last = ranges.last, last.1 == h { ranges[ranges.count - 1].1 = h + 1 } else { ranges.append((h, h + 1)) }
        }
        return ranges.map { String(format: "%02d–%02d", $0.0, $0.1 % 24 == 0 ? 24 : $0.1) }.joined(separator: ", ")
    }
}

struct ScoreRing: View {
    let score: Int
    @State private var shown = 0.0

    private var color: Color {
        score >= 60 ? Level.cheap.color : (score >= 40 ? Level.normal.color : Level.expensive.color)
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 12)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(score)").font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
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
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: event.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(event.guess).font(.subheadline.weight(.semibold))
                Text("\(Format.shortDay(Time.date(event.start))) · \(Format.span(event.start, event.end)) · \(Format.kWh(event.kWh))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if event.saving >= 0.5 {
                    Text("From \(Format.time(event.bestStart)): \(Format.kr(event.bestCost)) instead of \(Format.kr(event.cost))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Well timed: \(Format.kr(event.cost))")
                        .font(.caption)
                        .foregroundStyle(Theme.saving)
                }
            }
            Spacer(minLength: 0)
            if event.saving >= 0.5 { SavingBadge(amount: event.saving, prefix: "−") }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Plain advice written from your own numbers.
struct Tip: Identifiable {
    var id: String { title }
    var symbol: String
    var tint: Color
    var title: String
    var text: String

    static func make(_ ins: Insights) -> [Tip] {
        var tips: [Tip] = []
        let cheap = ins.cheapestHours
        let dear = Set(ins.dearestHours)
        let cheapText = cheap.isEmpty ? "the night" : hourList(cheap)

        let ev = ins.events.filter { $0.guess == "EV charging" }
        if !ev.isEmpty {
            let saving = ev.reduce(0) { $0 + $1.saving } / Double(max(1, ins.days)) * 30.4
            tips.append(Tip(symbol: "car.fill", tint: .accentColor,
                            title: "Charge the car at night",
                            text: saving >= 5
                                ? "Charging at the cheapest time would save about \(Format.krWhole(saving)) a month. Set a scheduled start in the car app, or use Plan with \"ready by\" so it's full when you leave."
                                : "Your charging is already well timed. Keep using a scheduled start."))
        }
        if let h = ins.commonEventHour, dear.contains(h) {
            tips.append(Tip(symbol: "clock.badge.exclamationmark", tint: Level.expensive.color,
                            title: "Most big loads start around \(String(format: "%02d:00", h))",
                            text: "That's one of the dearest hours. Use the delay timer on the dishwasher and washing machine so they run around \(cheapText)."))
        }
        if ins.peakShareKWh > 0.2 {
            tips.append(Tip(symbol: "chart.pie.fill", tint: Level.normal.color,
                            title: "\(Format.percent(ins.peakShareKWh)) of your use is in the dearest hours",
                            text: "Those hours are only 17 % of the day. Moving even one daily load out of them makes a difference."))
        }
        tips.append(Tip(symbol: "moon.stars.fill", tint: Level.cheap.color,
                        title: "Cheapest hours: \(cheapText)",
                        text: "On average over this period. Check Plan each day for the exact cheapest start."))
        if ins.baseloadKW > 0.4 {
            tips.append(Tip(symbol: "powerplug.fill", tint: .secondary,
                            title: "High always-on use",
                            text: "\(Format.kW(ins.baseloadKW)) runs all the time. Look for old freezers, heaters or devices left on."))
        }
        return Array(tips.prefix(4))
    }

    private static func hourList(_ hours: [Int]) -> String {
        hours.sorted().map { String(format: "%02d", $0) }.joined(separator: ", ")
    }
}
