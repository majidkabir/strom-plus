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
    @EnvironmentObject private var garage: Garage
    @Binding var tab: Int
    @AppStorage("chart.hourly") private var hourly = true
    @State private var appliances = Planner.load()
    /// The quarter picked on the price clock; nil = now.
    @State private var picked: Slot?
    /// 0...1: how far the clock's rays have grown out.
    @State private var grown = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { context in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 14) {
                            SyncBanner()
                            content(now: Demo.now(context.date))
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
            hero(now: now, slot: nowSlot, parts: parts, scale: scale, end: end)
            chartCard(from: today, to: end, nowSlot: nowSlot, now: now).id("chart")
            plansCard(now: now).id("plans")
            TodayCard(now: now).id("today")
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

    /// The answer first (use it now, or wait until when), then the price clock that shows why.
    private func hero(now: Date, slot: Slot, parts: KWhPrice, scale: Level.Scale, end: Slot) -> some View {
        let level = scale.level(parts.total)
        // Advice is about the next few hours: nobody waits 17 hours to boil water.
        let prices = (slot..<min(end, slot + 32)).map { store.price($0) ?? 1000 }
        let best = Windows.cheapest(prices, first: slot, length: 4)
        let drop = best.map { parts.total > 0 ? (parts.total - $0.average) / parts.total : 0 } ?? 0
        let wait = best.flatMap { $0.start > slot && drop >= 0.08 ? $0 : nil }
        let bars = dialBars(from: slot, scale: scale)
        let shown = picked.flatMap { s in store.parts(s).map { (s, $0) } }
        return Card {
            let time = HStack(spacing: 0) {
                Text("Now \(Format.span(slot, slot + 1))")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.muted)
                InfoButton(title: "The price clock", text: Explain.priceNow + "\n\n" + Explain.priceClock)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center) { LevelChip(level: level).fixedSize(); Spacer(); time.fixedSize() }
                VStack(alignment: .leading, spacing: 6) { LevelChip(level: level); time }
            }
            VStack(alignment: .leading, spacing: 4) {
                if let wait {
                    Text("Wait until \(Format.time(wait.start)) if you can")
                        .font(.title2.weight(.bold))
                    Text("Then it's **\(Format.percent(drop)) cheaper**: \(Format.number(wait.average, digits: 2)) instead of \(Format.number(parts.total, digits: 2)) kr/kWh.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                } else {
                    Text(level == .expensive ? "Use what you need now" : "Good time to use power")
                        .font(.title2.weight(.bold))
                    Text(level == .expensive
                         ? "It stays this dear for the next 8 hours."
                         : "It won't get much cheaper in the next 8 hours.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if typeSize.isAccessibilitySize {
                // The middle of the clock stays small to fit; with large text the price is also written out here.
                Text("Now \(Format.perKWh(parts.total))")
                    .font(.title.weight(.bold).monospacedDigit())
                    .foregroundStyle(level.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            priceClock(now: now, slot: slot, bars: bars, parts: shown?.1 ?? parts,
                       level: shown.map { scale.level($0.1.total) } ?? level, shown: shown?.0,
                       highlight: wait.map { (start: Time.date($0.start), end: Time.date($0.end)) })
            Text("The next 24 hours. Longer rays cost more.")
                .font(.caption)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            extremes(bars)
            PriceBreakdown(parts: shown?.1 ?? parts)
        }
        .task {
            // A preview recording touches the cheapest and the dearest quarter, then goes back to now.
            guard Demo.video else { return }
            let known = bars.filter { $0.price != nil }
            guard let low = known.min(by: { ($0.price ?? 0) < ($1.price ?? 0) }),
                  let high = known.max(by: { ($0.price ?? 0) < ($1.price ?? 0) }) else { return }
            for (wait, bar) in [(2.6, Optional(low)), (2.4, Optional(high)), (2.4, nil)] {
                try? await Task.sleep(for: .seconds(wait))
                withAnimation(.snappy) { picked = bar.map { Time.slot($0.start) } }
            }
        }
        .task(id: picked) {
            // A picked time goes back to now by itself.
            guard picked != nil else { return }
            do {
                try await Task.sleep(for: .seconds(8))
                withAnimation(.snappy) { picked = nil }
            } catch {}
        }
        .onAppear {
            if reduceMotion || (Demo.screenshots && !Demo.video) { grown = 1 } else if grown == 0 {
                withAnimation(.easeOut(duration: 1.2)) { grown = 1 }
            }
        }
    }

    /// The lowest and the highest quarter on the clock. Touching one shows it on the clock.
    @ViewBuilder private func extremes(_ bars: [DialBar]) -> some View {
        let known = bars.filter { $0.price != nil }
        if let low = known.min(by: { ($0.price ?? 0) < ($1.price ?? 0) }),
           let high = known.max(by: { ($0.price ?? 0) < ($1.price ?? 0) }) {
            HStack(alignment: .top, spacing: 12) {
                extreme(low, "arrow.down", Text("Lowest, at \(Format.time(low.start))"), Level.cheap.ink)
                Spacer(minLength: 0)
                extreme(high, "arrow.up", Text("Highest, at \(Format.time(high.start))"), Level.expensive.ink)
            }
        }
    }

    private func extreme(_ bar: DialBar, _ symbol: String, _ caption: Text, _ color: Color) -> some View {
        Button {
            withAnimation(.snappy) { picked = Time.slot(bar.start) }
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: symbol)
                    .font(.footnote.weight(.heavy))
                    .foregroundStyle(color)
                    .frame(width: 26, height: 26)
                    .background(color.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: Format.number(bar.price ?? 0, digits: 2) + " kr")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    caption
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.muted)
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// One ray per quarter for the next 24 hours; no price yet = a stub.
    private func dialBars(from slot: Slot, scale: Level.Scale) -> [DialBar] {
        (slot..<(slot + 96)).map { s in
            let start = Time.date(s)
            let price = store.price(s)
            return DialBar(start: start, position: PriceDialFace.hour(start) + 0.125, span: 0.25, price: price,
                           level: price.map { scale.level($0) } ?? .normal)
        }
    }

    /// The clock with the price in its middle. Touch a ray, or hold and slide, to read another time.
    private func priceClock(now: Date, slot: Slot, bars: [DialBar], parts: KWhPrice, level: Level, shown: Slot?,
                            highlight: (start: Date, end: Date)?) -> some View {
        let selected = shown.flatMap { s in bars.first { Time.slot($0.start) == s } }
        let glow = RadialGradient(colors: [level.color.opacity(scheme == .dark ? 0.30 : 0.16), level.color.opacity(0)],
                                  center: .center, startRadius: 10, endRadius: 150)
        let middle = VStack(spacing: -2) {
            Group {
                if let shown { Text(verbatim: Format.span(shown, shown + 1)) } else { Text("Now") }
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(Color.muted)
            Text(Format.number(parts.total, digits: 2))
                .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(level.ink)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("kr/kWh")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.muted)
        }
        .frame(maxWidth: 100)
        .dynamicTypeSize(...DynamicTypeSize.large)
        return PriceDialFace(bars: bars, now: now, highlight: highlight, selected: selected, progress: grown)
            .background { Circle().fill(glow).padding(18) }
            .overlay { middle }
            .frame(maxWidth: 340)
            .frame(maxWidth: .infinity)
        .overlay {
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        LongPressGesture(minimumDuration: 0.15)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { value in
                                if case .second(true, let drag?) = value, let s = pick(drag.location, geo.size, bars), s != picked {
                                    picked = s
                                }
                            }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture().onEnded { tap in
                            let s = pick(tap.location, geo.size, bars)
                            withAnimation(.snappy) { picked = s == picked || s == slot ? nil : s }
                        }
                    )
            }
        }
        .sensoryFeedback(.selection, trigger: picked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Price clock"))
        .accessibilityValue(Text("Now \(Format.perKWh(parts.total)), \(level.label)"))
    }

    /// The quarter under a touch on the clock; nil in the middle or where no price is known.
    private func pick(_ p: CGPoint, _ size: CGSize, _ bars: [DialBar]) -> Slot? {
        let side = min(size.width, 340)
        let frame = CGSize(width: side, height: side)
        let origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
        let g = DialGeometry(size: frame, compact: false)
        let q = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
        let reach = hypot(q.x - g.center.x, q.y - g.center.y)
        guard reach > g.track - 6 else { return nil }
        let hour = g.hour(at: q)
        var best: DialBar?
        var gap = 0.4
        for b in bars where b.price != nil {
            var d = abs(b.position - hour).truncatingRemainder(dividingBy: 24)
            if d > 12 { d = 24 - d }
            if d < gap { gap = d; best = b }
        }
        return best.map { Time.slot($0.start) }
    }

    // MARK: - Chart

    private func chartCard(from: Slot, to: Slot, nowSlot: Slot, now: Date) -> some View {
        let points = store.pricePoints(from, to, hourly: hourly)
        // The same window the advice above uses: the cheapest hour in the next 8 hours.
        let ahead = (nowSlot..<min(to, nowSlot + 32)).map { store.price($0) ?? 1000 }
        let window = Windows.cheapest(ahead, first: nowSlot, length: 4)
        let hasTomorrow = to > from + 96 + 4
        return Card {
            let title = CardTitle(title: hasTomorrow ? "Today and tomorrow" : "Today",
                                  subtitle: hasTomorrow ? "Full price per kWh" : "Tomorrow's prices come around 13:00",
                                  info: Explain.priceChart)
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
                       highlight: window.map { (Time.date($0.start), Time.date($0.end), String(localized: "Cheapest")) })
            LevelLegend(note: hourly ? "per hour" : "per 15 min")
            if let window {
                Label {
                    Text("Cheapest hour in the next 8 hours: **\(Format.span(window.start, window.end))** at \(Format.perKWh(window.average))")
                } icon: {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.saving.opacity(0.35)).frame(width: 14, height: 10)
                }
                .font(.footnote)
                .foregroundStyle(Color.muted)
            }
        }
    }

    // MARK: - Plans

    private func plansCard(now: Date) -> some View {
        let runs = garage.cars.map(\.charge) + appliances.filter { garage.cars.isEmpty || $0.symbol != "car.fill" }
        let plans = runs.compactMap { Planner.plan($0, store: store, now: now) }
            .sorted { $0.saving > $1.saving }
            .prefix(3)
        return Card {
            CardTitle(title: "Best time to run", symbol: "calendar.badge.clock")
            if plans.isEmpty {
                Text("Add your appliances in Plan to see when to run them.").font(.subheadline).foregroundStyle(Color.muted)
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
                                .foregroundStyle(Color.muted)
                        }
                        Spacer()
                        if plan.saving >= 0.5 { SavingBadge(amount: plan.saving) }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Usage

    /// The month so far and where the bill is heading.
    @ViewBuilder private var usageCard: some View {
        if let m = Analysis.month(store) {
            Button { tab = 2 } label: {
                Card {
                    HStack {
                        CardTitle(title: "\(Format.monthName(m.month).capitalized) so far",
                                  subtitle: "\(m.days) of \(m.daysInMonth) days · from your meter", symbol: "doc.text.fill",
                                  info: Explain.monthBill)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Stat(value: Format.krWhole(m.cost), label: "Used so far")
                        Stat(value: "≈ " + Format.krWhole(m.forecast), label: "Expected bill")
                        if let change = m.change {
                            Stat(value: (change <= 0 ? "−" : "+") + Format.percent(abs(change)),
                                 label: "a day vs last month",
                                 tint: change <= 0 ? Theme.saving.ink : Level.expensive.ink)
                        }
                    }
                    if m.split.totalKWh > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            ShareBar(split: m.split, height: 8)
                            Text("**\(Format.percent(m.split.cheapShare))** of it at cheap hours · bill includes \(Format.krWhole(m.fixedPerMonth)) fixed fees")
                                .font(.caption)
                                .foregroundStyle(Color.muted)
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

/// Today so far from your own meter reader (Home Assistant), and what the power you use right now costs.
struct TodayCard: View {
    let now: Date
    @EnvironmentObject private var store: DataStore
    @ObservedObject private var links = LinkStore.shared

    var body: some View {
        if let ha = links.ha, ha.meter != nil || ha.power != nil, !store.isDemo || links.sample {
            Card {
                CardTitle(title: "Today so far", subtitle: "From your meter reader", symbol: "gauge.with.dots.needle.bottom.50percent")
                if let t = ha.today, t.kWh > 0.01 {
                    HStack(alignment: .firstTextBaseline) {
                        Stat(value: Format.kWh(t.kWh), label: "Used")
                        Stat(value: Format.kr(t.cost), label: "Cost")
                        if let avg = t.averagePrice { Stat(value: Format.perKWh(avg), label: "Average price") }
                    }
                    let split = t.perSlot.reduce(into: LevelSplit()) { acc, e in if let l = store.dayLevel(e.key) { acc.add(l, kWh: e.value) } }
                    if split.totalKWh > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            ShareBar(split: split, height: 8)
                            Text("**\(Format.percent(split.cheapShare))** of it at cheap hours").font(.caption).foregroundStyle(Color.muted)
                        }
                    }
                }
                if let kW = ha.powerKW, let price = store.price(Time.slot(now)) {
                    Label {
                        Text("Using **\(Format.kW(kW))** now: **\(Format.kr(kW * price))** an hour")
                    } icon: {
                        Image(systemName: "bolt.fill").foregroundStyle(.tint)
                    }
                    .font(.subheadline)
                }
            }
            .task(id: ha.power) {
                guard ha.power != nil, !links.sample else { return }
                while !Task.isCancelled {
                    await links.refreshPower()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }
}
