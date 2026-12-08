import SwiftUI
import Charts
import MapKit

/// "What would solar panels have saved me?" The past year of your own use, with the sun that really shone on
/// your home and the panels you describe.
struct SolarView: View {
    @EnvironmentObject private var store: DataStore
    @State private var setup = SolarSetup.load()
    @AppStorage("solar.price") private var panelPrice = 0.0

    @State private var sun: SunData?
    @State private var inputs: [Solar.DayInput] = []
    @State private var study: Solar.Study?
    @State private var dayIndex: Int?
    @State private var pickedMonth: Date?
    @State private var problem: String?
    @State private var loading = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    if let study, study.total.days > 0 {
                        heroCard(study)
                    } else if loading {
                        Card {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("Getting a year of sunshine for your home…").font(.subheadline).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 20)
                        }
                    } else if let problem {
                        Card { EmptyNote(symbol: "sun.max", title: "No sun data yet", text: LocalizedStringKey(problem)) }
                    } else if store.usage.isEmpty {
                        Card {
                            EmptyNote(symbol: "sun.max", title: "Nothing to replay yet",
                                      text: "Connect Eloverblik in Settings, and Strøm+ replays your own year with solar panels.")
                        }
                    }
                    panelsCard.id("panels")
                    if let study, study.total.days > 0 {
                        monthsCard(study).id("months")
                        directionsCard(study).id("directions")
                        if let d = currentDay { dayCard(d).id("day") }
                        paybackCard(study).id("payback")
                    }
                    moreCard.id("more")
                    Text("Weather data by Open-Meteo.com (CC BY 4.0).")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.top, 8)
                .page()
            }
            .background(Color(.systemGroupedBackground))
            .modifier(DemoScroll(proxy: proxy))
        }
        .navigationTitle("Solar panels")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: setup) { _, s in s.save() }
        .task(id: "\(setup.latitude ?? 0)-\(setup.longitude ?? 0)-\(store.revision)") { await loadSun() }
        .task(id: StudyKey(setup: setup, sunHours: sun?.count ?? 0, days: inputs.count)) { await runStudy() }
    }

    private struct StudyKey: Equatable { var setup: SolarSetup; var sunHours: Int; var days: Int }

    // MARK: - Work

    /// The last 12 whole months with usage.
    private var period: (Date, Date)? {
        guard let last = store.latestUsageDay,
              let thisMonth = Time.calendar.dateInterval(of: .month, for: last) else { return nil }
        // A month that ends with the data counts as whole.
        let end = Time.addDays(1, to: last) >= thisMonth.end ? thisMonth.end : thisMonth.start
        guard let from = Time.calendar.date(byAdding: .month, value: -12, to: end) else { return nil }
        let first = store.firstUsageSlot.map { Time.startOfDay(Time.date($0)) } ?? from
        return (max(from, first), end)
    }

    private func loadSun() async {
        guard let (from, to) = period else { return }
        if !setup.hasPlace {
            loading = true
            if let c = await Solar.locate(store.meter) {
                setup.latitude = c.latitude; setup.longitude = c.longitude
            } else {
                loading = false
                problem = Solar.Failure.noPlace.localizedDescription
            }
            return // the task restarts with the place
        }
        loading = true; problem = nil
        defer { loading = false }
        inputs = Solar.inputs(store, from: from, to: to)
        do {
            sun = try await Solar.sunshine(lat: setup.latitude!, lon: setup.longitude!, from: from, to: to)
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func runStudy() async {
        guard let sun, !inputs.isEmpty else { return }
        let (days, s) = (inputs, setup)
        let result = await Task.detached(priority: .userInitiated) { Solar.study(days, sun, s) }.value
        guard !Task.isCancelled else { return }
        study = result
        if dayIndex == nil || !(inputs.indices.contains(dayIndex!)) { dayIndex = result.sunniest ?? inputs.indices.last }
    }

    private var currentDay: Solar.Day? {
        guard let sun, let i = dayIndex, inputs.indices.contains(i) else { return nil }
        return Solar.day(inputs[i], sun, SunGeometryCache.shared.geometry(sun), setup)
    }

    private var kWpText: String { Format.number(setup.kWp, digits: 1) + "\u{00A0}kWp" }

    // MARK: - The answer

    private func heroCard(_ s: Solar.Study) -> some View {
        let t = s.total
        let perMonth = t.days > 0 ? t.gain / Double(t.days) * 30.4 : 0
        let ownShare = t.produced > 0 ? t.selfUsed / t.produced : 0
        return Card {
            HStack(alignment: .center, spacing: 16) {
                PanelGlyph(tilt: setup.tilt)
                    .frame(width: 84, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(setup.panels) panels, \(kWpText), facing \(Compass.name(setup.azimuth))")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Format.krRound(perMonth))
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.saving)
                        .contentTransition(.numericText(value: perMonth))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("less a month on your electricity").font(.subheadline.weight(.medium))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Where the power goes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        RoundedRectangle(cornerRadius: 4).fill(Theme.saving.gradient)
                            .frame(width: max(4, geo.size.width * ownShare))
                        RoundedRectangle(cornerRadius: 4).fill(Theme.sun.gradient)
                    }
                }
                .frame(height: 14)
                .animation(.snappy, value: ownShare)
                HStack {
                    Legend(color: Theme.saving, text: "Used at home \(Format.percent(ownShare))")
                    Spacer()
                    Legend(color: Theme.sun, text: "Sold \(Format.percent(1 - ownShare))")
                }
            }

            HStack(spacing: 12) {
                Stat(value: Format.kWh(s.producedPerYear), label: "Made a year")
                Stat(value: Format.krRound(t.days > 0 ? t.saved / Double(t.days) * 365 : 0), label: "Saved a year", tint: Theme.saving)
                Stat(value: Format.krRound(t.days > 0 ? t.earned / Double(t.days) * 365 : 0), label: "Sold a year")
            }
            Text("Covers \(Format.percent(t.used > 0 ? t.selfUsed / t.used : 0)) of your own use. Your use and prices, with the sun that shone on your home over the same \(s.months.count) months.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - The panels

    private var panelsCard: some View {
        Card {
            CardTitle(title: "Your panels", subtitle: "Describe the panels you're thinking of. Everything updates as you change it.", info: Explain.solar)
            Stepper(value: $setup.panels, in: 1...80) {
                HStack {
                    Text("Panels")
                    Spacer()
                    Text("\(setup.panels)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Stepper(value: $setup.wattPeak, in: 200...700, step: 10) {
                HStack {
                    Text("Each panel")
                    Spacer()
                    Text("\(Format.number(setup.wattPeak)) W").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Text("Together \(kWpText). The watt figure is on the panel's data sheet (often 400–450 W).")
                .font(.footnote).foregroundStyle(.secondary)

            Divider()
            HStack(alignment: .center, spacing: 18) {
                DirectionDial(azimuth: $setup.azimuth)
                    .frame(width: 150, height: 150)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Facing").font(.caption).foregroundStyle(.secondary)
                    Text(Compass.name(setup.azimuth).capitalized).font(.title3.weight(.semibold))
                    Text("Drag the panel around the house.").font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)

            Divider()
            HStack(spacing: 14) {
                PanelGlyph(tilt: setup.tilt)
                    .frame(width: 70, height: 50)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Tilt")
                        Spacer()
                        Text("\(Int(setup.tilt))°").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(get: { setup.tilt }, set: { v in
                        let snapped = (v / 5).rounded() * 5
                        if snapped != setup.tilt { setup.tilt = snapped; Haptics.tap() }
                    }), in: 0...90)
                    .tint(Theme.sun)
                }
            }
            Text("Most Danish roofs are 25–45°. 0° is flat, 90° is a wall.")
                .font(.footnote).foregroundStyle(.secondary)

            if let lat = setup.latitude, let lon = setup.longitude {
                Divider()
                HomeMap(latitude: lat, longitude: lon) { c in
                    setup.latitude = c.latitude; setup.longitude = c.longitude
                }
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text("Your home, from the meter's address. Tap the map if the pin is wrong: the sun data comes from this spot.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Month by month

    private func monthsCard(_ s: Solar.Study) -> some View {
        let rows = s.months
        let picked = rows.first { Time.calendar.isDate($0.month, equalTo: pickedMonth ?? .distantPast, toGranularity: .month) } ?? rows.last
        return Card {
            CardTitle(title: "Month by month", subtitle: "What the panels made: green you used at once, yellow was sold. The dots are your own use.")
            Chart {
                ForEach(rows) { m in
                    BarMark(x: .value("Month", m.month, unit: .month), y: .value("kWh", m.t.selfUsed))
                        .foregroundStyle(Theme.saving.opacity(picked?.month == m.month ? 1 : 0.8))
                    BarMark(x: .value("Month", m.month, unit: .month), y: .value("kWh", m.t.produced - m.t.selfUsed))
                        .foregroundStyle(Theme.sun.opacity(picked?.month == m.month ? 1 : 0.75))
                        .cornerRadius(4)
                    PointMark(x: .value("Month", m.month, unit: .month), y: .value("Use", m.t.used))
                        .foregroundStyle(Color.secondary)
                        .symbolSize(28)
                }
            }
            .chartXSelection(value: $pickedMonth)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let k = v.as(Double.self) { Text(Format.number(k)) } }
                }
            }
            .chartXAxis {
                // Mid-month, labelled in Danish time: month starts are a UTC day earlier and slip back a month.
                AxisMarks(values: monthTicks(rows)) { v in
                    AxisValueLabel { if let d = v.as(Date.self) { Text(Format.monthShort(d)) } }
                }
            }
            .environment(\.timeZone, Time.zone)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(height: 180)
            .overlay(alignment: .topTrailing) { Text("kWh").font(.caption2).foregroundStyle(.secondary) }

            HStack(spacing: 12) {
                Legend(color: Theme.saving, text: "Used at home")
                Legend(color: Theme.sun, text: "Sold")
                HStack(spacing: 5) {
                    Circle().fill(Color.secondary).frame(width: 7, height: 7)
                    Text("Your use").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let m = picked {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Format.month(m.month).capitalized).font(.subheadline.weight(.semibold))
                        Text("Made \(Format.kWh(m.t.produced)), used \(Format.kWh(m.t.selfUsed)) of it at home")
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    SavingBadge(amount: m.t.gain)
                }
            }
        }
    }

    private func monthTicks(_ rows: [Solar.Month]) -> [Date] {
        let step = rows.count > 6 ? 2 : 1
        return rows.reversed().enumerated().filter { $0.offset % step == 0 }.map { $0.element.month.addingTimeInterval(15 * 86400) }
    }

    // MARK: - Which way

    private func directionsCard(_ s: Solar.Study) -> some View {
        let best = s.directions.max { $0.gain < $1.gain }
        let mine = s.directions.min { abs(angleGap($0.azimuth, setup.azimuth)) < abs(angleGap($1.azimuth, setup.azimuth)) }
        return Card {
            CardTitle(title: "Which way should they face?", subtitle: "What the same panels would bring in a year, facing each way at \(Int(setup.tilt))°. Tap a direction to try it.")
            DirectionRose(values: s.directions, chosen: setup.azimuth) { az in
                withAnimation(.snappy) { setup.azimuth = az }
                Haptics.tap()
            }
            .frame(height: 270)
            if let best, let mine {
                let gap = best.gain - mine.gain
                Label {
                    if gap < 1 {
                        Text("\(Compass.name(best.azimuth).capitalized) is the best way for your home.")
                    } else {
                        Text("\(Compass.name(best.azimuth).capitalized) would bring \(Format.krRound(gap)) more a year than \(Compass.name(mine.azimuth)).")
                    }
                } icon: {
                    Image(systemName: "safari").foregroundStyle(Theme.sun)
                }
                .font(.footnote)
            }
        }
    }

    private func angleGap(_ a: Double, _ b: Double) -> Double {
        var d = (a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    // MARK: - A day

    private func dayCard(_ d: Solar.Day) -> some View {
        let end = Time.addDays(1, to: d.day)
        let rows = d.hours.indices.map { DayRow(id: $0, start: d.hours[$0], use: d.use[$0], made: d.produced[$0], own: d.selfUsed[$0], price: d.price[$0], level: d.level[$0]) }
        return Card {
            HStack {
                CardTitle(title: "A day with the panels", subtitle: "\(Format.day(d.day).capitalized)")
                Spacer()
                dayButton("chevron.left", step: -1, label: "Previous day")
                dayButton("chevron.right", step: 1, label: "Next day")
            }
            HStack(spacing: 6) {
                if d.gain > 0.005 { SavingBadge(amount: d.gain) }
                Chip(text: "☀︎ \(Format.kWh(d.totalProduced))", color: .orange)
                if let best = study?.sunniest, best != dayIndex {
                    Button { withAnimation(.snappy) { dayIndex = best } } label: { Chip(text: "★ Sunniest day", color: .orange) }
                        .buttonStyle(.plain)
                }
            }

            Chart(rows) { h in
                BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("Price", h.price))
                    .foregroundStyle(h.level.color.gradient)
                    .cornerRadius(2)
            }
            .chartXScale(domain: d.day...end)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 2)) { v in
                    AxisValueLabel { if let k = v.as(Double.self), k > 0 { Text(Format.number(k, digits: 1)) } }
                }
            }
            .frame(height: 50)
            .overlay(alignment: .topTrailing) { Text("kr/kWh").font(.caption2).foregroundStyle(.secondary) }

            Chart {
                ForEach(rows) { h in
                    BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", h.own))
                        .foregroundStyle(Theme.saving)
                    BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", max(0, h.use - h.own)))
                        .foregroundStyle(Color(.systemGray3))
                }
                ForEach(rows) { h in
                    AreaMark(x: .value("Hour", h.start.addingTimeInterval(1800)), y: .value("Made", h.made), series: .value("s", "made"))
                        .foregroundStyle(.linearGradient(colors: [Theme.sun.opacity(0.45), Theme.sun.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Hour", h.start.addingTimeInterval(1800)), y: .value("Made", h.made), series: .value("s", "made"))
                        .foregroundStyle(Theme.sun)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: d.day...end)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let k = v.as(Double.self), k > 0 { Text(Format.number(k, digits: k < 10 ? 1 : 0)) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: Time.ticks(d.day, end, every: 6)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let t = v.as(Date.self) { Text(Format.tick(t, days: false)) } }
                }
            }
            .environment(\.timeZone, Time.zone)
            .frame(height: 160)
            .overlay(alignment: .topTrailing) { Text("kWh").font(.caption2).foregroundStyle(.secondary) }

            ViewThatFits {
                HStack(spacing: 12) { dayLegend }
                VStack(alignment: .leading, spacing: 4) { dayLegend }
            }
            Text("Made \(Format.kWh(d.totalProduced)), of which \(Format.kWh(d.totalSelf)) went straight into your own use. Saved \(Format.kr(d.saved)) and sold for \(Format.kr(d.earned)).")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    @ViewBuilder private var dayLegend: some View {
        Legend(color: Theme.sun, text: "Made by the panels")
        Legend(color: Theme.saving, text: "Your use from the panels")
        Legend(color: Color(.systemGray3), text: "Your use from the grid")
    }

    private struct DayRow: Identifiable {
        var id: Int
        var start: Date
        var use, made, own, price: Double
        var level: Level
    }

    private func dayButton(_ symbol: String, step: Int, label: LocalizedStringKey) -> some View {
        let target = (dayIndex ?? 0) + step
        return Button {
            Haptics.tap()
            withAnimation(.snappy) { dayIndex = target }
        } label: {
            Image(systemName: symbol).font(.body.weight(.semibold)).frame(width: 36, height: 36)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!inputs.indices.contains(target))
        .accessibilityLabel(Text(label))
    }

    // MARK: - Payback

    /// Screenshots show the payback chart with a sample price.
    private var price: Double { panelPrice == 0 && Demo.screenshots ? 60_000 : panelPrice }

    private func paybackCard(_ s: Solar.Study) -> some View {
        let perYear = s.perYear
        let chart = PaybackChart(perYear: perYear, price: price)
        return Card {
            CardTitle(title: "Does it pay?", subtitle: "Type what the panels cost installed. Strøm+ adds up the savings year by year.")
            KrField(label: "Price installed", value: $panelPrice)
            if price > 0 {
                chart
                Group {
                    if let years = chart.years {
                        Text("Pays for itself after about **\(Format.number(years, digits: 1)) years**, if the coming years look like the last \(s.months.count) months.")
                    } else {
                        Text("At these savings the panels never pay for themselves.")
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                Text("Not counted: panels slowly losing power, repairs (an inverter may need replacing), changing prices, and a home battery.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - More settings

    private var moreCard: some View {
        Card {
            CardTitle(title: "The fine print", subtitle: "Change these if you know better.")
            Stepper(value: $setup.losses, in: 0.05...0.30, step: 0.01) {
                HStack {
                    Text("System losses")
                    Spacer()
                    Text(Format.percent(setup.losses)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Stepper(value: $setup.saleFeeOre, in: 0...20, step: 0.5) {
                HStack {
                    Text("Buyer's fee for surplus")
                    Spacer()
                    Text("\(Format.number(setup.saleFeeOre, digits: 1)) øre/kWh").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Text("System losses cover cables, the inverter, dirt and shade; 14 % is the usual starting point. Surplus is paid the spot price minus the fee of whoever buys it.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The sun's place for a SunData, worked out once.
@MainActor
final class SunGeometryCache {
    static let shared = SunGeometryCache()
    private var key: (Int, Int, Double, Double)?
    private var value: SunGeometry?

    func geometry(_ sun: SunData) -> SunGeometry {
        let k = (sun.firstHour, sun.count, sun.latitude, sun.longitude)
        if let value, let key, key == k { return value }
        let g = SunGeometry(sun)
        key = k; value = g
        return g
    }
}

// MARK: - Directions

enum Compass {
    /// "south-east" for −45 (degrees from south, west positive).
    static func name(_ azimuth: Double) -> String {
        let compass = (180 + azimuth).truncatingRemainder(dividingBy: 360)
        let i = Int(((compass < 0 ? compass + 360 : compass) / 45).rounded()) % 8
        return [String(localized: "north"), String(localized: "north-east"), String(localized: "east"), String(localized: "south-east"),
                String(localized: "south"), String(localized: "south-west"), String(localized: "west"), String(localized: "north-west")][i]
    }

    /// "SE" for −45.
    static func short(_ azimuth: Double) -> String {
        let compass = (180 + azimuth).truncatingRemainder(dividingBy: 360)
        let i = Int(((compass < 0 ? compass + 360 : compass) / 45).rounded()) % 8
        return [String(localized: "N", comment: "North"), String(localized: "NE", comment: "North-east"),
                String(localized: "E", comment: "East"), String(localized: "SE", comment: "South-east"),
                String(localized: "S", comment: "South"), String(localized: "SW", comment: "South-west"),
                String(localized: "W", comment: "West"), String(localized: "NW", comment: "North-west")][i]
    }

    /// Letters at north, east, south, west.
    static var letters: [String] {
        [String(localized: "N", comment: "North"), String(localized: "E", comment: "East"),
         String(localized: "S", comment: "South"), String(localized: "W", comment: "West")]
    }
}

/// A house seen from above with the panel on a ring around it; drag the panel to turn it.
struct DirectionDial: View {
    @Binding var azimuth: Double

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let r = size / 2 - 16
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let angle = (180 + azimuth) * .pi / 180
            ZStack {
                Circle().stroke(Color(.tertiaryLabel), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .frame(width: r * 2, height: r * 2)
                ForEach(0..<4) { k in
                    let a = Double(k) * .pi / 2
                    Text(Compass.letters[k]).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        .position(x: c.x + sin(a) * (r + 11), y: c.y - cos(a) * (r + 11))
                }
                Image(systemName: "house.fill").font(.system(size: 30)).foregroundStyle(Color(.secondaryLabel))
                    .position(c)
                Path { p in
                    p.move(to: c)
                    p.addLine(to: CGPoint(x: c.x + sin(angle) * r, y: c.y - cos(angle) * r))
                }
                .stroke(Theme.sun.opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.15, green: 0.25, blue: 0.55), Color(red: 0.25, green: 0.40, blue: 0.75)], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.sun, lineWidth: 2))
                    .frame(width: 34, height: 22)
                    .rotationEffect(.radians(angle))
                    .position(x: c.x + sin(angle) * r, y: c.y - cos(angle) * r)
                    .shadow(color: Theme.sun.opacity(0.5), radius: 6)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let dx = v.location.x - c.x, dy = v.location.y - c.y
                guard hypot(dx, dy) > 12 else { return }
                var compass = atan2(dx, -dy) * 180 / .pi
                if compass < 0 { compass += 360 }
                var az = (compass - 180).truncatingRemainder(dividingBy: 360)
                if az > 180 { az -= 360 }
                if az <= -180 { az += 360 }
                let snapped = (az / 15).rounded() * 15
                if snapped != azimuth { azimuth = snapped == -180 ? 180 : snapped; Haptics.tap() }
            })
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Facing \(Compass.name(azimuth))"))
        .accessibilityAdjustableAction { dir in
            azimuth += dir == .increment ? 45 : -45
            if azimuth > 180 { azimuth -= 360 }
            if azimuth <= -180 { azimuth += 360 }
        }
    }
}

/// What the same panels bring in a year facing each way: a bar per direction around the house.
struct DirectionRose: View {
    let values: [(azimuth: Double, gain: Double)]
    let chosen: Double
    var pick: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let outer = min(geo.size.width, geo.size.height) / 2 - 34
            let inner: CGFloat = 26
            let top = max(1, values.map(\.gain).max() ?? 1)
            let low = values.map(\.gain).min() ?? 0
            ZStack {
                Circle().fill(Theme.sun.opacity(0.06)).frame(width: outer * 2, height: outer * 2)
                Circle().stroke(Color(.separator), lineWidth: 0.5).frame(width: outer * 2, height: outer * 2)
                Image(systemName: "house.fill").font(.system(size: 22)).foregroundStyle(Color(.secondaryLabel)).position(c)
                ForEach(values.indices, id: \.self) { k in
                    let v = values[k]
                    let a = (180 + v.azimuth) * .pi / 180
                    // Lengths from the weakest to the strongest, so the differences show.
                    let share = top > low ? 0.25 + 0.75 * (v.gain - low) / (top - low) : 1
                    let len = (outer - inner) * share
                    let on = abs(((v.azimuth - chosen).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180) < 22.5
                    Capsule()
                        .fill(on ? AnyShapeStyle(Theme.sun.gradient) : AnyShapeStyle(Theme.sun.opacity(0.35)))
                        .frame(width: 18, height: len)
                        .offset(y: -(inner + len / 2))
                        .rotationEffect(.radians(a))
                        .position(c)
                    VStack(spacing: 0) {
                        Text(Compass.short(v.azimuth)).font(.system(size: 9, weight: .heavy)).foregroundStyle(on ? Color.orange : Color.secondary)
                        Text(short(v.gain)).font(.caption2.weight(on ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(on ? Color.primary : Color.secondary)
                    }
                    .position(x: c.x + sin(a) * (inner + len + 20), y: c.y - cos(a) * (inner + len + 20))
                    // A bigger invisible target for tapping.
                    Circle().fill(Color.clear).contentShape(Circle()).frame(width: 44, height: 44)
                        .position(x: c.x + sin(a) * (inner + len * 0.6), y: c.y - cos(a) * (inner + len * 0.6))
                        .onTapGesture { pick(v.azimuth == -180 ? 180 : v.azimuth) }
                        .accessibilityElement()
                        .accessibilityLabel(Text("\(Compass.name(v.azimuth)): \(Format.krRound(v.gain)) a year"))
                        .accessibilityAddTraits(.isButton)
                }
            }
        }
    }

    private func short(_ v: Double) -> String {
        v >= 1000 ? Format.number(v / 1000, digits: 1) + "k" : Format.number(v)
    }
}

/// A roof edge with a panel at the chosen tilt.
struct PanelGlyph: View {
    let tilt: Double

    var body: some View {
        Canvas { ctx, size in
            let base = CGPoint(x: 6, y: size.height - 6)
            let len = min(size.width - 14, (size.height - 12) / max(0.2, sin(tilt * .pi / 180)))
            let a = tilt * .pi / 180
            let top = CGPoint(x: base.x + cos(a) * len, y: base.y - sin(a) * len)
            var ground = Path(); ground.move(to: CGPoint(x: 0, y: base.y)); ground.addLine(to: CGPoint(x: size.width, y: base.y))
            ctx.stroke(ground, with: .color(.secondary.opacity(0.5)), lineWidth: 1.5)
            var panel = Path(); panel.move(to: base); panel.addLine(to: top)
            ctx.stroke(panel, with: .color(Color(red: 0.2, green: 0.33, blue: 0.68)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
            var arc = Path()
            arc.addArc(center: base, radius: 18, startAngle: .degrees(0), endAngle: .degrees(-tilt), clockwise: true)
            ctx.stroke(arc, with: .color(Theme.sun), lineWidth: 1.5)
            var sunImage = ctx.resolve(Image(systemName: "sun.max.fill"))
            sunImage.shading = .color(Theme.sun)
            ctx.draw(sunImage, at: CGPoint(x: size.width - 10, y: 10))
        }
        .foregroundStyle(Theme.sun)
        .animation(.snappy, value: tilt)
        .accessibilityHidden(true)
    }
}

/// A small map of the home; tap to move the pin.
struct HomeMap: View {
    let latitude: Double
    let longitude: Double
    var moved: (CLLocationCoordinate2D) -> Void
    @State private var position: MapCameraPosition = .automatic

    var body: some View {
        let c = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        MapReader { proxy in
            Map(position: $position, interactionModes: [.pan, .zoom]) {
                Marker("Home", systemImage: "house.fill", coordinate: c).tint(Theme.sun)
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .onTapGesture { p in if let new = proxy.convert(p, from: .local) { moved(new) } }
        }
        .onAppear { position = .region(MKCoordinateRegion(center: c, latitudinalMeters: 1500, longitudinalMeters: 1500)) }
    }
}

/// The way into the solar page, on Insights.
struct SolarTeaser: View {
    var body: some View {
        Card {
            HStack(spacing: 14) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.sun)
                    .frame(width: 48, height: 48)
                    .background(Theme.sun.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Would solar panels pay?").font(.headline)
                    Text("Your own year replayed with panels on your roof and the sun that really shone there.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}
