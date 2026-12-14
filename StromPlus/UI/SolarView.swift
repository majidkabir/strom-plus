import SwiftUI
import Charts
import MapKit

/// "What would solar panels have saved me?" The past year of your own use, with the sun that really shone on
/// your home and the panels you describe.
struct SolarView: View {
    @EnvironmentObject private var store: DataStore
    @State private var setup = Demo.isOn ? SolarSetup.demo : SolarSetup.load()
    /// Panels already on the roof, as you placed them.
    @State private var own = OwnPanels.load()
    @State private var roof: Roof?
    @State private var soldYear = SoldYear()
    @AppStorage("solar.price") private var panelPrice = 0.0
    /// A battery next to the panels (0 = none); its power and efficiency are the Home battery page's.
    @AppStorage("solar.battery") private var batterySize = 0.0
    @AppStorage("battery.kW") private var kW = 5.0
    @AppStorage("battery.roundTrip") private var roundTrip = 0.9
    @AppStorage("battery.price") private var batteryPrice = 0.0

    @State private var sun: SunData?
    @State private var inputs: [Solar.DayInput] = []
    @State private var study: Solar.Study?
    @State private var dayIndex: Int?
    /// The panel group being edited (and turned by the direction compass).
    @State private var selected = 0
    @State private var pickedMonth: String?
    @State private var problem: String?
    @State private var loading = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    if hasPanels {
                        OwnSolarCard(roof: roof, own: $own, sold: soldYear).id("own")
                    }
                    if let study, study.total.days > 0 {
                        heroCard(study)
                    } else if loading || (sun != nil && study == nil && problem == nil) {
                        Card {
                            VStack(spacing: 10) {
                                Image(systemName: "sun.max.fill")
                                    .font(.system(size: 40))
                                    .foregroundStyle(Theme.sun)
                                    .symbolEffect(.pulse)
                                Text(sun == nil ? "Getting a year of sunshine for your home…" : "Working out your year with panels…")
                                    .font(.subheadline).foregroundStyle(Color.muted)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                        }
                    } else if let problem {
                        Card { EmptyNote(symbol: "sun.max", title: "No sun data yet", text: LocalizedStringKey(problem)) }
                    } else if store.usage.isEmpty {
                        Card {
                            EmptyNote(symbol: "sun.max", title: "Nothing to replay yet",
                                      text: "Connect Eloverblik in Settings, and Strøm+ replays your own year with solar panels.")
                        }
                    }
                    if setup.hasPlace {
                        RoofCard(setup: $setup, sun: sun, yearlyUse: yearlyUse, own: own, onRoof: { roof = $0 }).id("roof")
                    }
                    panelsCard.id("panels")
                    if let study, study.total.days > 0 {
                        monthsCard(study).id("months")
                        batteryCard(study).id("battery")
                        if study.directions.isEmpty { workingCard(title: "Which way should they face?") } else { directionsCard(study).id("directions") }
                        if let d = currentDay { dayCard(d).id("day") }
                        paybackCard(study).id("payback")
                    }
                    moreCard.id("more")
                    Text("Weather data by Open-Meteo.com (CC BY 4.0).")
                        .font(.caption2).foregroundStyle(Color.muted)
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
        .onChange(of: own) { _, o in o.save() }
        .task(id: "\(store.revision)-\(setup.saleFeeOre)") { soldYear = SoldYear.from(store, feeOre: setup.saleFeeOre) }
        // Screenshots show the page with a battery.
        .onAppear { if Demo.screenshots && batterySize == 0 { batterySize = 10 } }
        .task(id: "\(setup.latitude ?? 0)-\(setup.longitude ?? 0)-\(store.revision)") { await loadSun() }
        .task(id: StudyKey(setup: setup, sunHours: sun?.count ?? 0, days: inputs.count, focus: group, battery: batterySize, kW: kW, roundTrip: roundTrip)) { await runStudy() }
    }

    private struct StudyKey: Equatable {
        var setup: SolarSetup; var sunHours: Int; var days: Int; var focus: Int
        var battery: Double; var kW: Double; var roundTrip: Double
    }

    /// kWh used in a year, from the replayed months (nil with less than a month).
    private var yearlyUse: Double? {
        guard inputs.count >= 30 else { return nil }
        return inputs.reduce(0) { $0 + $1.use.reduce(0, +) } / Double(inputs.count) * 365
    }

    /// The home already has panels: BBR has a plant registered, the meter shows power sent to the grid, or you
    /// placed some on the roof (unless you said there are none).
    private var hasPanels: Bool {
        !own.none && (own.total > 0 || roof?.solar != nil || soldYear.kWh >= 1)
    }

    private var batterySpec: BatterySpec? { batterySize > 0 ? BatterySpec(kWh: batterySize, kW: kW, roundTrip: roundTrip) : nil }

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
        let (days, s, b, kW, rt, focus) = (inputs, setup, batterySpec, kW, roundTrip, group)
        // The answer first; the compass and the battery curve follow.
        let quick = await Task.detached(priority: .userInitiated) { Solar.study(days, sun, s, focus: focus, battery: b, kW: kW, roundTrip: rt, full: false) }.value
        guard !Task.isCancelled else { return }
        if study == nil || study?.directions.isEmpty == true { study = quick } else {
            var kept = quick
            kept.directions = study!.directions; kept.batteryCurve = study!.batteryCurve
            study = kept
        }
        let result = await Task.detached(priority: .userInitiated) { Solar.study(days, sun, s, focus: focus, battery: b, kW: kW, roundTrip: rt) }.value
        guard !Task.isCancelled else { return }
        study = result
        if dayIndex == nil || !(inputs.indices.contains(dayIndex!)) { dayIndex = result.sunniest ?? inputs.indices.last }
    }

    private var currentDay: Solar.Day? {
        guard let sun, let i = dayIndex, inputs.indices.contains(i) else { return nil }
        return Solar.day(inputs[i], sun, SunGeometryCache.shared.geometry(sun), setup, battery: batterySpec)
    }

    /// The chosen group, always a valid index.
    private var group: Int { min(selected, setup.groups.count - 1) }
    private var current: Binding<PanelGroup> { $setup.groups[group] }

    /// "south and west" for the hero line.
    private var facingText: String {
        var names: [String] = []
        for g in setup.groups { let n = Compass.name(g.azimuth); if !names.contains(n) { names.append(n) } }
        return ListFormatter.localizedString(byJoining: names)
    }

    private var kWpText: String { Format.number(setup.kWp, digits: 1) + "\u{00A0}kWp" }

    // MARK: - The answer

    private func heroCard(_ s: Solar.Study) -> some View {
        let t = s.total
        let perMonth = s.perYear / 365 * 30.4
        let ownShare = t.produced > 0 ? t.selfUsed / t.produced : 0
        let storedShare = s.battery != nil && s.producedPerYear > 0 ? min(1 - ownShare, s.storedPerYear / s.producedPerYear) : 0
        let soldShare = max(0, 1 - ownShare - storedShare)
        return Card {
            HStack(alignment: .center, spacing: 16) {
                PanelGlyph(tilt: setup.groups[0].tilt)
                    .frame(width: 84, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if hasPanels {
                            Text("\(setup.panels) more panels, \(kWpText), facing \(facingText)")
                        } else {
                            Text("\(setup.panels) panels, \(kWpText), facing \(facingText)")
                        }
                    }
                        .font(.subheadline).foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if s.battery != nil {
                        Text("and a \(batteryText) battery").font(.subheadline.weight(.semibold)).foregroundStyle(Color.teal.ink)
                    }
                    Text(Format.krRound(perMonth))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                        .foregroundStyle(Theme.saving.ink)
                        .contentTransition(.numericText(value: perMonth))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("less a month on your electricity").font(.subheadline.weight(.medium))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Where the power goes").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        RoundedRectangle(cornerRadius: 4).fill(Theme.saving.gradient)
                            .frame(width: max(4, geo.size.width * ownShare))
                        if storedShare > 0.001 {
                            RoundedRectangle(cornerRadius: 4).fill(Color.teal.gradient)
                                .frame(width: max(4, geo.size.width * storedShare))
                        }
                        RoundedRectangle(cornerRadius: 4).fill(Theme.sun.gradient)
                    }
                }
                .frame(height: 14)
                .animation(.snappy, value: storedShare)
                HStack {
                    Legend(color: Theme.saving, text: "Used at once \(Format.percent(ownShare))")
                    if storedShare > 0.001 {
                        Spacer()
                        Legend(color: .teal, text: "Stored \(Format.percent(storedShare))")
                    }
                    Spacer()
                    Legend(color: Theme.sun, text: "Sold \(Format.percent(soldShare))")
                }
            }

            HStack(spacing: 12) {
                Stat(value: Format.kWh(s.producedPerYear), label: "Made a year")
                if s.battery != nil {
                    Stat(value: Format.krRound(s.panelsPerYear), label: "Panels a year", tint: Theme.saving)
                    Stat(value: Format.krRound(s.batteryPerYear), label: "Battery a year", tint: .teal)
                } else {
                    Stat(value: Format.krRound(t.days > 0 ? t.saved / Double(t.days) * 365 : 0), label: "Saved a year", tint: Theme.saving)
                    Stat(value: Format.krRound(t.days > 0 ? t.earned / Double(t.days) * 365 : 0), label: "Sold a year")
                }
            }
            Text("Covers \(Format.percent(t.used > 0 ? min(1, (t.selfUsed + s.fromBatteryPerYear / 365 * Double(t.days)) / t.used) : 0)) of your own use. Your use and prices, with the sun that shone on your home over the same \(s.months.count) months.")
                .font(.footnote).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - The panels

    private var panelsCard: some View {
        Card {
            if hasPanels {
                CardTitle(title: "New panels", subtitle: "Describe the panels you're thinking of adding. Everything updates as you change it.", info: Explain.solar)
            } else {
                CardTitle(title: "Your panels", subtitle: "Describe the panels you're thinking of. Everything updates as you change it.", info: Explain.solar)
            }
            groupPicker
            Stepper(value: current.panels, in: 1...80) {
                HStack {
                    Text("Panels")
                    Spacer()
                    Text("\(setup.groups[group].panels)").monospacedDigit().foregroundStyle(Color.muted)
                }
            }
            Stepper(value: current.wattPeak, in: 200...700, step: 10) {
                HStack {
                    Text("Each panel")
                    Spacer()
                    Text("\(Format.number(setup.groups[group].wattPeak)) W").monospacedDigit().foregroundStyle(Color.muted)
                }
            }
            Text("Together \(setup.panels) panels, \(kWpText). The watt figure is on the panel's data sheet (often 400–450 W).")
                .font(.footnote).foregroundStyle(Color.muted)

            Divider()
            HStack(alignment: .center, spacing: 18) {
                DirectionDial(groups: setup.groups, selected: group, azimuth: current.azimuth)
                    .frame(width: 150, height: 150)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Facing").font(.caption).foregroundStyle(Color.muted)
                    Text(Compass.name(setup.groups[group].azimuth).capitalized).font(.title3.weight(.semibold))
                    Text("Drag the panel around the house.").font(.footnote).foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)

            Divider()
            HStack(spacing: 14) {
                PanelGlyph(tilt: setup.groups[group].tilt)
                    .frame(width: 70, height: 50)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Tilt")
                        Spacer()
                        Text("\(Int(setup.groups[group].tilt))°").monospacedDigit().foregroundStyle(Color.muted)
                    }
                    Slider(value: Binding(get: { setup.groups[group].tilt }, set: { v in
                        let snapped = (v / 5).rounded() * 5
                        if snapped != setup.groups[group].tilt { setup.groups[group].tilt = snapped; Haptics.tap() }
                    }), in: 0...90)
                    .tint(Theme.sun)
                }
            }
            Text("Most Danish roofs are 25–45°. 0° is flat, 90° is a wall.")
                .font(.footnote).foregroundStyle(Color.muted)
            if setup.groups.count > 1 {
                Button(role: .destructive) {
                    withAnimation(.snappy) {
                        setup.groups.remove(at: group)
                        selected = max(0, group - 1)
                    }
                } label: {
                    Label("Remove these panels", systemImage: "trash").font(.footnote)
                }
            }

            if let lat = setup.latitude, let lon = setup.longitude {
                Divider()
                HomeMap(latitude: lat, longitude: lon) { c in
                    setup.latitude = c.latitude; setup.longitude = c.longitude
                }
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text("Your home, from the meter's address. Tap the map if the pin is wrong: the sun data comes from this spot.")
                    .font(.footnote).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One chip per group, plus one to add a group.
    private var groupPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(setup.groups.enumerated()), id: \.element.id) { k, g in
                    Button {
                        withAnimation(.snappy) { selected = k }
                        Haptics.tap()
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(PanelGroup.color(k)).frame(width: 9, height: 9)
                            Text("\(g.panels) × \(Compass.short(g.azimuth))").font(.subheadline.weight(.semibold).monospacedDigit())
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(k == group ? PanelGroup.color(k).opacity(0.22) : Color(.tertiarySystemFill), in: Capsule())
                        .overlay(Capsule().stroke(k == group ? PanelGroup.color(k) : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(g.panels) panels facing \(Compass.name(g.azimuth))"))
                }
                if setup.groups.count < 4 {
                    Button {
                        var g = setup.groups[group]
                        g.id = UUID()
                        g.panels = max(1, g.panels / 2)
                        g.azimuth = g.azimuth + 90 > 180 ? g.azimuth - 90 : g.azimuth + 90
                        withAnimation(.snappy) {
                            setup.groups.append(g)
                            selected = setup.groups.count - 1
                        }
                        Haptics.tap()
                    } label: {
                        Label("Another direction", systemImage: "plus")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Month by month

    private func monthsCard(_ s: Solar.Study) -> some View {
        let rows = s.months
        let picked = rows.first { Format.monthKey($0.month) == pickedMonth } ?? rows.last
        return Card {
            CardTitle(title: "Month by month", subtitle: "What the panels made: green you used at once, yellow was sold. The dots are your own use.")
            Chart {
                ForEach(rows) { m in
                    BarMark(x: .value("Month", Format.monthKey(m.month)), y: .value("kWh", m.t.selfUsed))
                        .foregroundStyle(Theme.saving.opacity(picked?.month == m.month ? 1 : 0.8))
                    BarMark(x: .value("Month", Format.monthKey(m.month)), y: .value("kWh", m.t.produced - m.t.selfUsed))
                        .foregroundStyle(Theme.sun.opacity(picked?.month == m.month ? 1 : 0.75))
                        .cornerRadius(4)
                    PointMark(x: .value("Month", Format.monthKey(m.month)), y: .value("Use", m.t.used))
                        .foregroundStyle(Color.muted)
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
                // One category per month: a date axis groups months in UTC and slips a month.
                AxisMarks(values: monthTicks(rows)) { v in
                    AxisValueLabel { if let k = v.as(String.self), let m = rows.first(where: { Format.monthKey($0.month) == k }) { Text(Format.monthShort(m.month)) } }
                }
            }
            .environment(\.timeZone, Time.zone)
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .frame(height: 180)
            .overlay(alignment: .topTrailing) { Text("kWh").font(.caption2).foregroundStyle(Color.muted) }

            HStack(spacing: 12) {
                Legend(color: Theme.saving, text: "Used at home")
                Legend(color: Theme.sun, text: "Sold")
                HStack(spacing: 5) {
                    Circle().fill(Color.secondary).frame(width: 7, height: 7)
                    Text("Your use").font(.caption).foregroundStyle(Color.muted)
                }
            }
            if let m = picked {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Format.month(m.month).capitalized).font(.subheadline.weight(.semibold))
                        Text("Made \(Format.kWh(m.t.produced)), used \(Format.kWh(m.t.selfUsed)) of it at home")
                            .font(.footnote.monospacedDigit()).foregroundStyle(Color.muted)
                    }
                    Spacer()
                    SavingBadge(amount: m.t.gain)
                }
            }
        }
    }

    /// A card that says it's still working, where a slower result will appear.
    private func workingCard(title: LocalizedStringKey) -> some View {
        Card {
            CardTitle(title: title)
            HStack(spacing: 10) {
                ProgressView()
                Text("Trying every direction…").font(.subheadline).foregroundStyle(Color.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    // MARK: - With a battery

    private var batteryText: String {
        Format.number(batterySize, digits: batterySize.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1) + "\u{00A0}kWh"
    }

    private func batteryCard(_ s: Solar.Study) -> some View {
        let curve = s.batteryCurve
        let chosen = curve.first { abs($0.size - batterySize) < 0.01 }
        return Card {
            CardTitle(title: "Add a home battery", subtitle: "It keeps surplus sun for the evening instead of selling it cheap, and charges from the grid when that pays.", info: Explain.solarBattery)
            HStack(alignment: .center, spacing: 16) {
                BatteryGlyph(fill: batterySize / 15, label: batterySize > 0 ? batteryText : String(localized: "None"), color: .teal)
                    .frame(width: 92, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    if batterySize > 0 {
                        Text("+ \(Format.krRound(s.batteryPerYear / 12))")
                            .font(.system(.title, design: .rounded, weight: .bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(Color.teal.ink)
                            .contentTransition(.numericText(value: s.batteryPerYear))
                        Text("a month on top of the panels").font(.subheadline.weight(.medium))
                    } else {
                        Text("No battery yet").font(.title3.weight(.semibold))
                        Text("Slide to add one.").font(.subheadline).foregroundStyle(Color.muted)
                    }
                }
            }
            Slider(value: Binding(get: { batterySize }, set: { new in
                let snapped = (new / 2.5).rounded() * 2.5
                if snapped != batterySize { batterySize = snapped; Haptics.tap() }
            }), in: 0...15) {
                Text("Battery size")
            } minimumValueLabel: {
                Text("None").font(.caption2).foregroundStyle(Color.muted)
            } maximumValueLabel: {
                Text("15 kWh").font(.caption2).foregroundStyle(Color.muted)
            }
            .tint(.teal)

            if batterySize > 0 {
                HStack(spacing: 12) {
                    Stat(value: Format.kWh(s.storedPerYear), label: "Sun stored a year", tint: .teal)
                    Stat(value: Format.kWh(s.fromBatteryPerYear), label: "Given to your use a year")
                }
            }

            if curve.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Trying every battery size…").font(.subheadline).foregroundStyle(Color.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                Text("What each battery size adds, kr a month").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                Chart {
                    ForEach(curve, id: \.size) { g in
                        LineMark(x: .value("Size", g.size), y: .value("kr", g.withPanels / 12), series: .value("Kind", "with"))
                            .foregroundStyle(Color.teal)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .interpolationMethod(.monotone)
                            .symbol(.circle)
                        LineMark(x: .value("Size", g.size), y: .value("kr", g.alone / 12), series: .value("Kind", "alone"))
                            .foregroundStyle(Color.muted)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                            .interpolationMethod(.monotone)
                    }
                    if let chosen {
                        RuleMark(x: .value("Chosen", chosen.size))
                            .foregroundStyle(Color.teal.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        PointMark(x: .value("Chosen", chosen.size), y: .value("kr", chosen.withPanels / 12))
                            .symbolSize(140)
                            .foregroundStyle(Color.teal)
                    }
                }
                .chartXScale(domain: 0...15)
                .chartXAxis {
                    AxisMarks(values: [0, 5, 10, 15]) { v in
                        AxisGridLine()
                        AxisValueLabel { if let k = v.as(Double.self) { Text("\(Format.number(k)) kWh") } }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine()
                        AxisValueLabel { if let k = v.as(Double.self) { Text(Format.number(k)) } }
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)
                .frame(height: 150)

                HStack(spacing: 12) {
                    Legend(color: .teal, text: "Battery with these panels")
                    Legend(color: .secondary, text: "Battery alone")
                }
            }
            if let ten = curve.first(where: { $0.size == 10 }) {
                Text("A 10 kWh battery adds \(Format.krRound(ten.withPanels / 12)) a month next to these panels, against \(Format.krRound(ten.alone / 12)) on its own.")
                    .font(.footnote).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Power \(Format.kW(kW)) and round trip \(Format.percent(roundTrip)), as on the Home battery page.")
                .font(.caption).foregroundStyle(Color.muted)
        }
    }

    private func monthTicks(_ rows: [Solar.Month]) -> [String] {
        let step = rows.count > 6 ? 2 : 1
        return rows.reversed().enumerated().filter { $0.offset % step == 0 }.map { Format.monthKey($0.element.month) }
    }

    // MARK: - Which way

    private func directionsCard(_ s: Solar.Study) -> some View {
        let best = s.directions.max { $0.gain < $1.gain }
        let focus = min(group, setup.groups.count - 1)
        let az = setup.groups[focus].azimuth
        let mine = s.directions.min { abs(angleGap($0.azimuth, az)) < abs(angleGap($1.azimuth, az)) }
        return Card {
            if setup.groups.count > 1 {
                CardTitle(title: "Which way should they face?", subtitle: "What all your panels would bring in a year if the \(setup.groups[focus].panels) panels now facing \(Compass.name(az)) faced each way. Tap a direction to try it.")
            } else {
                CardTitle(title: "Which way should they face?", subtitle: "What the same panels would bring in a year, facing each way at \(Int(setup.groups[focus].tilt))°. Tap a direction to try it.")
            }
            DirectionRose(values: s.directions, chosen: az) { new in
                withAnimation(.snappy) { setup.groups[focus].azimuth = new }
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
        let h = d.h, b = d.battery
        let rows = h.starts.indices.map {
            DayRow(id: $0, start: h.starts[$0], use: h.use[$0], made: h.produced[$0], own: h.selfUsed[$0], price: h.price[$0], level: h.level[$0],
                   battery: b?.toHome[$0] ?? 0, gridCharge: b?.fromGrid[$0] ?? 0, stored: b?.stored[$0] ?? 0)
        }
        let scene = energyDay(d)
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

            DayStage(day: scene) { moment in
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
                .timeMarker(moment)
                .overlay(alignment: .topTrailing) { Text("kr/kWh").font(.caption2).foregroundStyle(Color.muted) }
                .padding(.bottom, 8)

                Chart {
                    ForEach(rows) { h in
                        BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", h.own))
                            .foregroundStyle(Theme.saving)
                        BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", h.battery))
                            .foregroundStyle(Color.teal)
                        BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", max(0, h.use - h.own - h.battery)))
                            .foregroundStyle(Color(.systemGray3))
                        BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", h.gridCharge))
                            .foregroundStyle(Theme.spot)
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
                    // Each group's own curve: south peaks at noon, west in the afternoon.
                    if h.producedBy.count > 1 {
                        ForEach(h.producedBy.indices, id: \.self) { k in
                            ForEach(rows) { row in
                                LineMark(x: .value("Hour", row.start.addingTimeInterval(1800)), y: .value("Made", h.producedBy[k][row.id]),
                                         series: .value("s", "group \(k)"))
                                    .foregroundStyle(PanelGroup.color(k))
                                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                                    .interpolationMethod(.monotone)
                            }
                        }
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
                .timeMarker(moment)
                .overlay(alignment: .topTrailing) { Text("kWh").font(.caption2).foregroundStyle(Color.muted) }

                if b != nil {
                    Chart {
                        ForEach([(d.day, 0.0)] + rows.map { ($0.start.addingTimeInterval(3600), $0.stored) }, id: \.0) { p in
                            AreaMark(x: .value("Time", p.0), y: .value("Stored", p.1))
                                .foregroundStyle(.linearGradient(colors: [Color.teal.opacity(0.45), Color.teal.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                            LineMark(x: .value("Time", p.0), y: .value("Stored", p.1)).foregroundStyle(Color.teal)
                        }
                    }
                    .chartXScale(domain: d.day...end)
                    .chartYScale(domain: 0...max(batterySize, 0.1))
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [0, batterySize]) { v in
                            AxisGridLine()
                            AxisValueLabel { if let k = v.as(Double.self) { if k == 0 { Text(verbatim: "0") } else { Text("Full") } } }
                        }
                    }
                    .frame(height: 56)
                    .timeMarker(moment)
                    .overlay(alignment: .topTrailing) { Text("Battery level").font(.caption2).foregroundStyle(Color.muted) }
                }
            }
            .id(d.day)

            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 5) { dayLegend }
            Text("Made \(Format.kWh(d.totalProduced)), of which \(Format.kWh(d.totalSelf)) went straight into your own use. Saved \(Format.kr(h.saved)) and sold for \(Format.kr(h.earned)).")
                .font(.footnote).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let b {
                Text("The battery stored \(Format.kWh(d.stored)) of sun and gave \(Format.kWh(d.fromBattery)) to your use later, adding \(Format.kr(b.gain)).")
                    .font(.footnote).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }

    /// The day as the picture wants it: where the sun's power and the grid's power go, hour by hour.
    private func energyDay(_ d: Solar.Day) -> EnergyDay {
        let h = d.h, b = d.battery
        var hours: [EnergyFlows] = []
        for i in h.starts.indices {
            var f = EnergyFlows()
            f.solar = h.produced[i]
            f.use = h.use[i]
            f.sunToHome = h.selfUsed[i]
            f.sunToBattery = b?.fromSun[i] ?? 0
            f.batteryToHome = b?.toHome[i] ?? 0
            f.gridToBattery = b?.fromGrid[i] ?? 0
            f.sunToGrid = max(0, f.solar - f.sunToHome - f.sunToBattery)
            f.gridToHome = max(0, f.use - f.sunToHome - f.batteryToHome)
            f.stored = b?.stored[i] ?? 0
            f.cloud = sun.map { cloud(h.starts[i], $0) } ?? 0
            hours.append(f)
        }
        return EnergyDay(day: d.day, hours: hours, hasPanels: true, battery: b == nil ? nil : batterySize,
                         latitude: sun?.latitude ?? 56, longitude: sun?.longitude ?? 10.5)
    }

    /// 0...1: how much of a clear sky's sun the clouds took in the hour starting at `start` (Haurwitz clear sky).
    private func cloud(_ start: Date, _ sun: SunData) -> Double {
        guard let i = sun.index(hourStarting: start) else { return 0 }
        let zenith = SunPosition.at(start.addingTimeInterval(1800), lat: sun.latitude, lon: sun.longitude).zenith
        let c = cos(zenith)
        guard c > 0.1 else { return 0 }
        let clear = 1098 * c * exp(-0.057 / c)
        return min(1, max(0, 1 - sun.ghi[i] / clear))
    }

    @ViewBuilder private var dayLegend: some View {
        Legend(color: Theme.sun, text: "Made by the panels")
        if setup.groups.count > 1 {
            ForEach(Array(setup.groups.enumerated()), id: \.element.id) { k, g in
                Legend(color: PanelGroup.color(k), text: "\(g.panels) facing \(Compass.name(g.azimuth))")
            }
        }
        Legend(color: Theme.saving, text: "Your use from the panels")
        if batterySize > 0 { Legend(color: .teal, text: "Your use from the battery") }
        Legend(color: Color(.systemGray3), text: "Your use from the grid")
        if batterySize > 0 { Legend(color: Theme.spot, text: "Charging from the grid") }
    }

    private struct DayRow: Identifiable {
        var id: Int
        var start: Date
        var use, made, own, price: Double
        var level: Level
        var battery, gridCharge, stored: Double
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
    private var price: Double {
        let panels = panelPrice == 0 && Demo.screenshots ? 60_000 : panelPrice
        let battery = batterySize > 0 ? (batteryPrice == 0 && Demo.screenshots ? 45_000 : batteryPrice) : 0
        return panels + battery
    }

    private func paybackCard(_ s: Solar.Study) -> some View {
        let perYear = s.perYear
        let chart = PaybackChart(perYear: perYear, price: price)
        return Card {
            CardTitle(title: "Does it pay?", subtitle: "Type what the panels cost installed. Strøm+ adds up the savings year by year.")
            KrField(label: "Panels installed", value: $panelPrice)
            if batterySize > 0 { KrField(label: "Battery installed", value: $batteryPrice) }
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
                Text(batterySize > 0
                     ? "Not counted: panels and battery slowly losing capacity, repairs (an inverter may need replacing), and changing prices."
                     : "Not counted: panels slowly losing power, repairs (an inverter may need replacing), changing prices, and a home battery.")
                    .font(.footnote).foregroundStyle(Color.muted)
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
                    Text(Format.percent(setup.losses)).monospacedDigit().foregroundStyle(Color.muted)
                }
            }
            Stepper(value: $setup.saleFeeOre, in: 0...20, step: 0.5) {
                HStack {
                    Text("Buyer's fee for surplus")
                    Spacer()
                    Text("\(Format.number(setup.saleFeeOre, digits: 1)) øre/kWh").monospacedDigit().foregroundStyle(Color.muted)
                }
            }
            Text("System losses cover cables, the inverter, dirt and shade; 14 % is the usual starting point. Surplus is paid the spot price minus the fee of whoever buys it.")
                .font(.footnote).foregroundStyle(Color.muted)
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

extension PanelGroup {
    /// A colour per group, so the dial, chips and day chart match.
    static func color(_ k: Int) -> Color {
        [Theme.sun, Color(red: 0.93, green: 0.45, blue: 0.15), Color(red: 0.84, green: 0.30, blue: 0.56), Color(red: 0.20, green: 0.70, blue: 0.62)][k % 4]
    }
}

/// A house seen from above with every panel group on a ring around it; drag the chosen one to turn it.
struct DirectionDial: View {
    var groups: [PanelGroup] = []
    var selected = 0
    @Binding var azimuth: Double

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let r = size / 2 - 24
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let angle = (180 + azimuth) * .pi / 180
            ZStack {
                Circle().stroke(Color(.tertiaryLabel), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .frame(width: r * 2, height: r * 2)
                ForEach(0..<4) { k in
                    let a = Double(k) * .pi / 2
                    Text(Compass.letters[k]).font(.caption2.weight(.bold)).foregroundStyle(Color.muted)
                        .position(x: c.x + sin(a) * (r + 20), y: c.y - cos(a) * (r + 20))
                }
                Image(systemName: "house.fill").font(.system(size: 30)).foregroundStyle(Color(.secondaryLabel))
                    .position(c)
                // The other groups, faint.
                ForEach(Array(groups.enumerated()), id: \.element.id) { k, g in
                    if k != selected {
                        let a = (180 + g.azimuth) * .pi / 180
                        panel(PanelGroup.color(k)).opacity(0.45)
                            .rotationEffect(.radians(a))
                            .position(x: c.x + sin(a) * r, y: c.y - cos(a) * r)
                    }
                }
                Path { p in
                    p.move(to: c)
                    p.addLine(to: CGPoint(x: c.x + sin(angle) * r, y: c.y - cos(angle) * r))
                }
                .stroke(PanelGroup.color(selected).opacity(0.6), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                panel(PanelGroup.color(selected))
                    .rotationEffect(.radians(angle))
                    .position(x: c.x + sin(angle) * r, y: c.y - cos(angle) * r)
                    .shadow(color: PanelGroup.color(selected).opacity(0.5), radius: 6)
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

    private func panel(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.15, green: 0.25, blue: 0.55), Color(red: 0.25, green: 0.40, blue: 0.75)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(color, lineWidth: 2))
            .frame(width: 34, height: 22)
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
                        Text(Compass.short(v.azimuth)).font(.system(size: 9, weight: .heavy)).foregroundStyle(on ? Color.orange.ink : Color.muted)
                        Text(short(v.gain)).font(.caption2.weight(on ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(on ? Color.primary : Color.muted)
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
                        .font(.subheadline).foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Color.muted)
            }
        }
        .contentShape(Rectangle())
    }
}
