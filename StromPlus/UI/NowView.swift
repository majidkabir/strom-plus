import SwiftUI

extension DataStore {
    /// Price bars from `from` to `to`, per quarter or averaged per hour, coloured within the range.
    func pricePoints(_ from: Slot, _ to: Slot, hourly: Bool) -> [PricePoint] {
        var raw: [(Slot, Int, Double)] = []
        if hourly {
            var s = from - ((Time.quarterOfDay(from) % 4))
            while s < to {
                let values = (s..<(s + 4)).compactMap { price($0) }
                if !values.isEmpty { raw.append((s, 4, values.reduce(0, +) / Double(values.count))) }
                s += 4
            }
        } else {
            for s in from..<to { if let p = price(s) { raw.append((s, 1, p)) } }
        }
        let scale = Level.Scale(raw.map(\.2))
        return raw.map { PricePoint(start: Time.date($0.0), end: Time.date($0.0 + $0.1), price: $0.2, level: scale.level($0.2)) }
    }
}

struct NowView: View {
    @EnvironmentObject private var store: DataStore
    @Binding var tab: Int
    @AppStorage("chart.hourly") private var hourly = true
    @State private var appliances = Planner.load()

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { context in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 14) {
                            SyncBanner()
                            content(now: context.date)
                        }
                        .padding(.top, 8)
                        .page()
                    }
                    .background(Color(.systemGroupedBackground))
                    .modifier(DemoScroll(proxy: proxy))
                }
            }
            .navigationTitle("Now")
            .refreshable { await store.sync(force: true) }
            .onAppear { appliances = Planner.load() }
        }
    }

    @ViewBuilder private func content(now: Date) -> some View {
        let nowSlot = Time.slot(now)
        let today = Time.slot(Time.startOfDay(now))
        let end = (store.lastPriceSlot ?? nowSlot) + 1
        if let parts = store.parts(nowSlot) {
            let ahead = (nowSlot..<end).compactMap { store.price($0) }
            let scale = Level.Scale(ahead)
            hero(now: now, slot: nowSlot, parts: parts, level: scale.level(parts.total), end: end)
            chartCard(from: today, to: end, nowSlot: nowSlot, now: now).id("chart")
            plansCard(now: now).id("plans")
            usageCard
        } else if store.state.isWorking {
            Card { ProgressView("Fetching prices…").frame(maxWidth: .infinity).padding(.vertical, 40) }
        } else {
            Card {
                EmptyNote(symbol: "bolt.slash", title: "No prices yet",
                          text: "Strøm+ gets prices from Energinet. Check your connection and pull down to try again.",
                          action: ("Try again", { Task { await store.sync() } }))
            }
        }
    }

    // MARK: - Hero

    private func hero(now: Date, slot: Slot, parts: KWhPrice, level: Level, end: Slot) -> some View {
        let prices = (slot..<end).map { store.price($0) ?? 1000 }
        let best = Windows.cheapest(prices, first: slot, length: 4)
        return Card {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Right now · " + Format.span(slot, slot + 1))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Spacer()
                    LevelChip(level: level).fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Right now · " + Format.span(slot, slot + 1))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    LevelChip(level: level)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(parts.total.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "da_DK"))))
                    .font(.system(size: 54, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(level.color)
                    .contentTransition(.numericText())
                Text("kr/kWh").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            PriceBreakdown(parts: parts)
            if let best {
                Divider()
                advice(now: now, current: parts.total, best: best, level: level)
            }
        }
    }

    @ViewBuilder private func advice(now: Date, current: Double, best: Window, level: Level) -> some View {
        let drop = current > 0 ? (current - best.average) / current : 0
        if best.start <= Time.slot(now) || drop < 0.08 {
            Label {
                Text("Good time to use power. It won't get much cheaper in the prices known so far.")
            } icon: {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(Level.cheap.color)
            }
            .font(.subheadline)
        } else {
            let wait = Int(Time.date(best.start).timeIntervalSince(now) / 60)
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Can it wait? In \(Format.duration(minutes: wait)) it's \(Format.percent(drop)) cheaper")
                        .font(.subheadline.weight(.semibold))
                    Text("\(Format.perKWh(best.average)) from \(Format.time(best.start)) \(Time.date(best.start).relativeDay) for an hour")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.saving)
            }
        }
    }

    // MARK: - Chart

    private func chartCard(from: Slot, to: Slot, nowSlot: Slot, now: Date) -> some View {
        let points = store.pricePoints(from, to, hourly: hourly)
        let ahead = (nowSlot..<to).map { store.price($0) ?? 1000 }
        let window = Windows.cheapest(ahead, first: nowSlot, length: 12)
        let scale = Level.Scale(points.map(\.price))
        let hasTomorrow = to > from + 96 + 4
        return Card {
            let title = CardTitle(title: hasTomorrow ? "Today and tomorrow" : "Today",
                                  subtitle: hasTomorrow ? nil : "Tomorrow's prices come around 13:00")
            let picker = Picker("Detail", selection: $hourly) {
                Text("15 min").tag(false)
                Text("Hour").tag(true)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            ViewThatFits(in: .horizontal) {
                HStack { title.fixedSize(horizontal: true, vertical: false); Spacer(); picker }
                VStack(alignment: .leading, spacing: 8) { title; picker }
            }
            PriceChart(points: points, now: now,
                       highlight: window.map { (Time.date($0.start), Time.date($0.end), "Cheapest 3 h") })
            LevelLegend(scale: scale)
            if let window {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.saving.opacity(0.3)).frame(width: 14, height: 10)
                    Text("Cheapest 3 hours ahead: \(Format.span(window.start, window.end)), \(Format.perKWh(window.average))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let low = points.filter({ $0.end > now }).min(by: { $0.price < $1.price }),
               let high = points.filter({ $0.end > now }).max(by: { $0.price < $1.price }) {
                HStack {
                    Stat(value: Format.time(low.start), label: "Lowest ahead · " + Format.kr(low.price), tint: Level.cheap.color)
                    Stat(value: Format.time(high.start), label: "Highest ahead · " + Format.kr(high.price), tint: Level.expensive.color)
                }
            }
        }
    }

    // MARK: - Plans

    private func plansCard(now: Date) -> some View {
        let plans = appliances.compactMap { Planner.plan($0, store: store, now: now) }
            .sorted { $0.saving > $1.saving }
            .prefix(3)
        return Card {
            CardTitle(title: "Best time to run", symbol: "calendar.badge.clock")
            if plans.isEmpty {
                Text("Add your appliances in Plan to see when to run them.").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(Array(plans), id: \.appliance.id) { plan in
                Button { tab = 1 } label: {
                    HStack(spacing: 12) {
                        Image(systemName: plan.appliance.symbol)
                            .font(.title3)
                            .frame(width: 40, height: 40)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plan.appliance.name).font(.subheadline.weight(.semibold))
                            Text(plan.startsNow ? "Start now" : "Start \(Format.time(plan.start)) \(Time.date(plan.start).relativeDay)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if plan.saving >= 0.5 { SavingBadge(amount: plan.saving) }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Usage

    @ViewBuilder private var usageCard: some View {
        if let day = store.latestUsageDay {
            let b = Analysis.bucket(store, day, Time.addDays(1, to: day))
            let gain = b.marketPrice.flatMap { m in b.paidPrice.map { (m - $0) / m } }
            Button { tab = 2 } label: {
                Card {
                    HStack {
                        CardTitle(title: "Your latest day", subtitle: Format.day(day).capitalized, symbol: "house.fill")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    HStack {
                        Stat(value: Format.kWh(b.kWh), label: "Used")
                        Stat(value: Format.krWhole(b.cost), label: "Cost")
                        if let gain {
                            Stat(value: (gain >= 0 ? "−" : "+") + Format.percent(abs(gain)),
                                 label: gain >= 0 ? "Below average" : "Above average",
                                 tint: gain >= 0 ? Theme.saving : Level.expensive.color)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        } else if !store.hasToken {
            Card {
                EmptyNote(symbol: "house", title: "See your own usage",
                          text: "Connect Eloverblik in Settings to see what you use and what it costs, every 15 minutes.",
                          action: ("Open Settings", { tab = 4 }))
            }
        }
    }
}
