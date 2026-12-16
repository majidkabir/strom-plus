import SwiftUI
import Charts
import MapKit

/// "What would solar panels have saved me?" The past year of your own use, with the sun that really shone on
/// your home and the panels you describe.
struct SolarView: View {
    @EnvironmentObject private var store: DataStore
    @State private var setup = Demo.isOn ? SolarSetup.demo : SolarSetup.load()
    /// Panels already on the roof, as you placed them.
    @State private var own = Demo.ownPanels ? OwnPanels.demo : OwnPanels.load()
    @StateObject private var roofs = RoofModel()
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
    /** What the shown study was worked out for; when it differs from now, the numbers are being redone. */
    @State private var studyKey: StudyKey?
    @State private var dayIndex: Int?
    /// The panel group being edited (and turned by the direction compass).
    @State private var selected = 0
    @State private var pickedMonth: String?
    @State private var problem: String?
    @State private var loading = false
    /// Open sections under "How it adds up" (a screenshot can ask for one).
    @State private var open: Set<String> = Demo.section.map { [$0] } ?? []
    @State private var tuning = false
    @State private var placingOwn = false
    @State private var typingPrice = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    if hasPanels {
                        OwnSolarCard(roof: roofs.roof, own: $own, sold: soldYear).id("own")
                    }
                    answerCard.id("answer")
                    planCard.id("plan")
                    Text("How it adds up")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                        .accessibilityAddTraits(.isHeader)
                    if let study, study.total.days > 0 {
                        fold("months", "Month by month", symbol: "chart.bar.fill", summary: monthsSummary(study)) { monthsContent(study) }
                        fold("day", "A day with the panels", symbol: "sun.horizon.fill", summary: daySummary) {
                            if let d = currentDay { dayContent(d) }
                        }
                        fold("directions", "Which way to face", symbol: "safari", summary: directionsSummary(study)) {
                            if study.directions.isEmpty { working("Trying every direction…") } else { directionsContent(study) }
                        }
                        fold("battery", "Battery sizes", symbol: "battery.75percent", summary: batterySummary(study)) { batteryContent(study) }
                        if price > 0 {
                            fold("payback", "Year by year", symbol: "chart.line.uptrend.xyaxis", summary: paybackSummary(study)) { paybackContent(study) }
                        }
                    }
                    if roofs.roof != nil || roofs.problem != nil {
                        fold("roof", "Your roof", symbol: "house.fill", summary: roofSummary) { roofContent }
                    }
                    fold("assumptions", "What it assumes", symbol: "slider.horizontal.3", summary: assumptionsSummary) { assumptionsContent }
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
        .sheet(isPresented: $tuning) { tuneSheet }
        .sheet(isPresented: $placingOwn) {
            if let roof = roofs.roof { OwnPanelsSheet(roof: roof, own: $own) }
        }
        .onChange(of: setup) { _, s in s.save() }
        .onChange(of: own) { _, o in o.save() }
        .task(id: "\(store.revision)-\(setup.saleFeeOre)") { soldYear = SoldYear.from(store, feeOre: setup.saleFeeOre) }
        // Screenshots show the page with a battery.
        .onAppear { if Demo.screenshots && batterySize == 0 { batterySize = 10 } }
        .task(id: "\(setup.latitude ?? 0)-\(setup.longitude ?? 0)-\(store.revision)") { await loadSun() }
        .task(id: "\(setup.latitude ?? 0)-\(setup.longitude ?? 0)") { await roofs.load(lat: setup.latitude, lon: setup.longitude) }
        .task(id: RoofKey(roof: roofs.roof, sunHours: sun?.count ?? 0, losses: setup.losses, use: yearlyUse ?? 0, own: own)) {
            await roofs.rate(sun: sun, losses: setup.losses, yearlyUse: yearlyUse, own: own)
            followRoof()
        }
        .onChange(of: setup.plan) { _, _ in followRoof() }
        .onChange(of: setup.mode) { _, _ in followRoof() }
        .task(id: currentKey) { await runStudy() }
    }

    private var currentKey: StudyKey {
        StudyKey(setup: setup, sunHours: sun?.count ?? 0, days: inputs.count, focus: group, battery: batterySize, kW: kW, roundTrip: roundTrip)
    }

    private struct StudyKey: Equatable {
        var setup: SolarSetup; var sunHours: Int; var days: Int; var focus: Int
        var battery: Double; var kW: Double; var roundTrip: Double
    }

    private struct RoofKey: Equatable { var roof: Roof?; var sunHours: Int; var losses: Double; var use: Double; var own: OwnPanels }

    /// kWh used in a year, from the replayed months (nil with less than a month).
    private var yearlyUse: Double? {
        guard inputs.count >= 30 else { return nil }
        return inputs.reduce(0) { $0 + $1.use.reduce(0, +) } / Double(inputs.count) * 365
    }

    /// The home already has panels: BBR has a plant registered, the meter shows power sent to the grid, or you
    /// placed some on the roof (unless you said there are none).
    private var hasPanels: Bool {
        !own.none && (own.total > 0 || roofs.roof?.solar != nil || soldYear.kWh >= 1)
    }

    private var batterySpec: BatterySpec? { batterySize > 0 ? BatterySpec(kWh: batterySize, kW: kW, roundTrip: roundTrip) : nil }

    // MARK: - Roof plan

    /// The roof is measured and the panels follow it (not set by hand).
    private var onRoof: Bool { setup.mode == .roof && roofs.roof != nil }

    /// Panels on each side: what you chose, else the roof's suggestion.
    private var plan: [String: Int] {
        // Your counts, unless the roof was measured anew and none of its sides are the ones you counted.
        if let p = setup.plan, roofs.roof.map({ r in r.usable.contains { p[$0.key] != nil } }) ?? true { return p }
        if let roof = roofs.roof, let s = roofs.suggestion { return RoofCheck.plan(roof, s) }
        return [:]
    }

    /// The plan is known: set by hand, chosen per side, or the roof has been rated.
    private var planReady: Bool {
        !onRoof || setup.plan != nil || roofs.suggestion != nil || !roofs.rated.isEmpty || roofs.roof?.usable.isEmpty == true
    }

    /// In roof mode the panel groups are the plan's.
    private func followRoof() {
        guard setup.mode == .roof, let roof = roofs.roof, setup.plan != nil || roofs.suggestion != nil || !roofs.rated.isEmpty else { return }
        var g = RoofCheck.groups(roof, plan: plan)
        if g.isEmpty { var none = PanelGroup(); none.panels = 0; g = [none] }
        let same = g.count == setup.groups.count && zip(g, setup.groups).allSatisfy {
            $0.panels == $1.panels && $0.azimuth == $1.azimuth && $0.tilt == $1.tilt && $0.wattPeak == $1.wattPeak
        }
        if !same { setup.groups = g; selected = 0 }
    }

    /// Sides you can put new panels on (none of yours there), best first.
    private var planSides: [Roof.Side] {
        guard let roof = roofs.roof else { return [] }
        return roof.usable.filter { own.on($0) == 0 }.sorted {
            (roofs.assessment($0)?.share ?? 0) > (roofs.assessment($1)?.share ?? 0)
        }
    }

    /// The roof's sides, best first: the order of the plan, then sides too small or too shaded.
    private func roofOrder(_ roof: Roof) -> [Roof.Side] {
        roof.roofSides.enumerated().sorted { a, b in
            let x = roofs.assessment(a.element)?.share ?? -1, y = roofs.assessment(b.element)?.share ?? -1
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }

    /// A side's colour: the colour of the first panel group on it, grey when it has none.
    private func sideColor(_ side: Roof.Side) -> Color {
        guard let roof = roofs.roof else { return .gray }
        var k = 0
        for s in roof.usable {
            let n = min(s.panels, plan[s.key] ?? 0)
            if s == side { return n > 0 ? PanelGroup.color(k) : Color.gray.opacity(0.75) }
            if n > 0 { k += RoofCheck.directions(s).count }
        }
        return .gray
    }

    private func planCount(_ side: Roof.Side) -> Binding<Int> {
        Binding {
            min(side.panels, plan[side.key] ?? 0)
        } set: { v in
            var p = plan
            p[side.key] = max(0, min(side.panels, v))
            setup.plan = p
        }
    }

    // MARK: - The answer

    @ViewBuilder private var answerCard: some View {
        Card {
            CardTitle(title: hasPanels ? "What more panels would add" : "What solar panels would save you")
            if !planReady {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Measuring your roof…").font(.subheadline).foregroundStyle(Color.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
                .accessibilityElement(children: .combine)
            } else if onRoof && setup.panels == 0 {
                EmptyNote(symbol: "square.grid.3x3", title: hasPanels ? "No room for more panels" : "No panels in your plan",
                          text: hasPanels ? "Every side worth using has your panels already. A battery can still help: see Home battery."
                                          : "Add panels to a side in your plan below.")
            } else if let study, study.total.days > 0 {
                answer(study)
                    .opacity(studyKey == currentKey ? 1 : 0.4)
                    .animation(.easeOut(duration: 0.2), value: studyKey == currentKey)
            } else if loading || (sun != nil && study == nil && problem == nil) || (setup.mode == .roof && roofs.loading) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(roofs.loading ? "Measuring your roof…" : sun == nil ? "Getting a year of sunshine for your home…" : "Working out your year with panels…")
                        .font(.subheadline).foregroundStyle(Color.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 60)
                .accessibilityElement(children: .combine)
            } else if let problem {
                EmptyNote(symbol: "sun.max", title: "No sun data yet", text: LocalizedStringKey(problem))
            } else if store.usage.isEmpty {
                EmptyNote(symbol: "sun.max", title: "What would panels save you?",
                          text: "Connect Eloverblik in Settings, and Strøm+ replays your own year with these panels.")
            }
        }
    }

    /// The roof from above with the planned panels, or a panel when the roof isn't measured or set by hand.
    @ViewBuilder private var picture: some View {
        if onRoof, let roof = roofs.roof {
            VStack(alignment: .leading, spacing: 6) {
                RoofPicture(roof: roof, colors: roof.usable.map { own.on($0) > 0 ? Theme.spot.opacity(0.8) : sideColor($0) },
                            used: roof.usable.map { own.on($0) > 0 ? min($0.panels, own.on($0)) : min($0.panels, plan[$0.key] ?? 0) })
                    .frame(maxHeight: 200)
                if own.total > 0 {
                    HStack(spacing: 14) {
                        Label { Text("Yours") } icon: { RoundedRectangle(cornerRadius: 2).fill(Theme.spot.opacity(0.8)).frame(width: 10, height: 10) }
                        Label { Text("New panels") } icon: { RoundedRectangle(cornerRadius: 2).fill(planSides.first.map(sideColor) ?? .gray).frame(width: 10, height: 10) }
                    }
                    .font(.caption).foregroundStyle(Color.muted)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func answer(_ s: Solar.Study) -> some View {
        let t = s.total
        let perMonth = s.perYear / 12
        let ownShare = t.produced > 0 ? t.selfUsed / t.produced : 0
        let storedShare = s.battery != nil && s.producedPerYear > 0 ? min(1 - ownShare, s.storedPerYear / s.producedPerYear) : 0
        let soldShare = max(0, 1 - ownShare - storedShare)
        let covers = t.used > 0 ? min(1, (t.selfUsed + s.fromBatteryPerYear / 365 * Double(t.days)) / t.used) : 0
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.krRound(s.perYear))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                    .foregroundStyle(Theme.saving.ink)
                    .contentTransition(.numericText(value: s.perYear))
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("a year, about \(Format.krRound(perMonth)) a month").font(.subheadline.weight(.medium))
                Text(planLine).font(.subheadline).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .accessibilityElement(children: .combine)

            picture

            VStack(alignment: .leading, spacing: 6) {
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
                .frame(height: 12)
                .animation(.snappy, value: storedShare)
                .accessibilityHidden(true)
                Text("Where the \(Format.kWh(s.producedPerYear)) they make a year go").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { flowLegend(ownShare, storedShare, soldShare) }
                    VStack(alignment: .leading, spacing: 4) { flowLegend(ownShare, storedShare, soldShare) }
                }
            }

            payback(s)

            Text("Your own use and prices over the last \(s.months.count) months, with the sun that shone on your home. The panels cover \(Format.percent(covers)) of your use.")
                .font(.caption).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func flowLegend(_ own: Double, _ stored: Double, _ sold: Double) -> some View {
        Legend(color: Theme.saving, text: "Used at once \(Format.percent(own))")
        if stored > 0.001 { Legend(color: .teal, text: "Stored \(Format.percent(stored))") }
        Legend(color: Theme.sun, text: "Sold \(Format.percent(sold))")
    }

    /// "16 panels facing south and west, and a 10 kWh battery, would have:"
    private var planLine: String {
        let panels = setup.panels
        let base = hasPanels
            ? String(localized: "\(Format.number(Double(panels))) more panels (\(kWpText)) facing \(facingText)")
            : String(localized: "\(Format.number(Double(panels))) panels (\(kWpText)) facing \(facingText)")
        return batterySize > 0 ? String(localized: "\(base) and a \(batteryText) battery") : base
    }

    /// Does it pay: from your price when you typed one, else the price at which it pays back in ten years.
    @ViewBuilder private func payback(_ s: Solar.Study) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if price > 0, let years = PaybackChart(perYear: s.perYear, price: price).years {
                Label {
                    Text("Pays for itself in about **\(Format.number(years, digits: 1)) years** at \(Format.krRound(price)).")
                } icon: { Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.saving) }
            } else if price > 0 {
                Label("At these savings it never pays for itself.", systemImage: "xmark.seal")
            } else if s.perYear > 100 {
                Label {
                    Text("Pays for itself in 10 years if it costs under **\(Format.krRound((s.perYear * 10 / 1000).rounded(.down) * 1000))** installed.")
                } icon: { Image(systemName: "seal").foregroundStyle(Theme.saving) }
            }
            if typingPrice || panelPrice > 0 || batteryPrice > 0 {
                KrField(label: "Panels installed", value: $panelPrice)
                if batterySize > 0 { KrField(label: "Battery installed", value: $batteryPrice) }
            } else {
                Button("Type the price from a quote") { withAnimation(.snappy) { typingPrice = true } }
                    .font(.subheadline.weight(.semibold))
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Your plan

    @ViewBuilder private var planCard: some View {
        Card {
            CardTitle(title: hasPanels ? "Your plan for more panels" : "Your plan",
                      subtitle: onRoof
                        ? "Panels on each side of your roof, starting with the best sides, until they make about what you use in a year."
                        : "The panels you describe. Change them, and everything above and below updates.",
                      info: onRoof ? Explain.roof : Explain.solar)
            if onRoof {
                if planSides.isEmpty {
                    Text("No side of your roof has room for more of today's panels.")
                        .font(.subheadline).foregroundStyle(Color.muted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(planSides.enumerated()), id: \.element.key) { k, side in
                            if k > 0 { Divider().padding(.leading, 26) }
                            PlanRow(side: side, color: sideColor(side), assessment: roofs.assessment(side), count: planCount(side))
                        }
                    }
                }
                if setup.panels > 0 {
                    Text("Together \(Format.number(Double(setup.panels))) panels, \(kWpText).")
                        .font(.footnote).foregroundStyle(Color.muted)
                }
                if setup.plan != nil, roofs.suggestion != nil {
                    Button {
                        withAnimation(.snappy) { setup.plan = nil }
                        Haptics.tap()
                    } label: {
                        Label("Back to the suggestion", systemImage: "arrow.uturn.backward")
                    }
                    .font(.subheadline.weight(.semibold))
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(setup.groups.enumerated()), id: \.element.id) { k, g in
                        if k > 0 { Divider().padding(.leading, 26) }
                        HStack(spacing: 10) {
                            Circle().fill(PanelGroup.color(k)).frame(width: 12, height: 12)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(Format.number(Double(g.panels))) panels facing \(Compass.name(g.azimuth))").font(.subheadline.weight(.semibold))
                                Text("\(Int(g.tilt))° · \(Format.number(g.wattPeak)) W each").font(.footnote).foregroundStyle(Color.muted)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 8)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            Divider()
            batteryRow
            Divider()
            HStack(spacing: 10) {
                Button {
                    if setup.mode == .roof { setup.mode = .manual }
                    tuning = true
                } label: {
                    Label(onRoof ? "Direction, tilt or panel size" : "Change the panels", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                if setup.mode == .manual && roofs.roof != nil {
                    Button {
                        withAnimation(.snappy) { setup.mode = .roof; setup.plan = nil }
                        Haptics.tap()
                    } label: {
                        Label("Use my roof", systemImage: "house").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.subheadline.weight(.semibold))
        }
    }

    /// A home battery next to the panels: none or a common size.
    private var batteryRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Home battery").font(.subheadline.weight(.semibold))
            Picker("Home battery", selection: Binding(get: { [0, 5, 10, 15].min { abs($0 - batterySize) < abs($1 - batterySize) } ?? 0 },
                                                      set: { batterySize = $0; Haptics.tap() })) {
                Text("None").tag(0.0)
                Text("5 kWh").tag(5.0)
                Text("10 kWh").tag(10.0)
                Text("15 kWh").tag(15.0)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel(Text("Home battery"))
        }
    }

    // MARK: - Your roof

    @ViewBuilder private var roofContent: some View {
        if let roof = roofs.roof {
            VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 0) {
                    ForEach(Array(roofOrder(roof).enumerated()), id: \.offset) { k, side in
                        if k > 0 { Divider().padding(.leading, 26) }
                        SideRow(side: side, color: own.on(side) > 0 ? Theme.spot.opacity(0.8) : (roof.usable.contains(side) ? sideColor(side) : Color.gray.opacity(0.5)), assessment: roofs.assessment(side), yours: own.on(side))
                    }
                }
                if let line = noRoomLine(roof) {
                    Text(line).font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    placingOwn = true
                } label: {
                    Label(own.total > 0 ? "Change where your panels are" : "Already have panels? Show where", systemImage: "square.grid.3x3.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .font(.subheadline.weight(.semibold))
                Text("Panels of \(Format.number(roof.panel.width_m, digits: 2)) × \(Format.number(roof.panel.height_m, digits: 2)) m, \(Format.number(Double(roof.edgeCm))) cm free at every edge and around skylights. Trees and chimneys aren't checked: an installer measures before giving a price.")
                    .font(.footnote).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Demo.isOn ? "Example roof (demo)." : "Outline, heights and photo: Klimadatastyrelsen (GeoDanmark).")
                    .font(.caption2).foregroundStyle(Color.muted)
            }
        } else if let problem = roofs.problem {
            EmptyNote(symbol: problem == .noBuilding ? "house" : "wifi.exclamationmark", title: "Roof not measured",
                      text: LocalizedStringKey(problem.localizedDescription))
            if problem != .noBuilding && problem != .tooBig {
                Button("Try again") { Task { await roofs.load(lat: setup.latitude, lon: setup.longitude, force: true) } }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// Sides with no room for today's panels and none of yours, said once.
    private func noRoomLine(_ roof: Roof) -> String? {
        let n = roof.roofSides.filter { $0.panels == 0 && own.on($0) == 0 }.count
        guard n > 0 else { return nil }
        return n == 1
            ? String(localized: "One side has no room for today's panels. Smaller or older panels can still fit there.")
            : String(localized: "\(Format.number(Double(n))) sides have no room for today's panels. Smaller or older panels can still fit there.")
    }

    // MARK: - Fine-tuning

    private var tuneSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Set each group of panels by hand: how many, how big, which way and how steep. Everything on the page follows.")
                        .font(.subheadline).foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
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
                            .accessibilityLabel(Text("Tilt"))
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
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Change the panels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { tuning = false } }
            }
        }
        .onAppear { if setup.groups.allSatisfy({ $0.panels == 0 }) { setup.groups = [PanelGroup()] } }
    }

    // MARK: - How it adds up

    /// One section under "How it adds up": its name and a one-line answer; tap to see the detail.
    private func fold<Content: View>(_ id: String, _ title: LocalizedStringKey, symbol: String, summary: String?,
                                     @ViewBuilder content: () -> Content) -> some View {
        let isOpen = open.contains(id)
        return Card {
            Button {
                withAnimation(.snappy) { if isOpen { open.remove(id) } else { open.insert(id) } }
                Haptics.tap()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(Theme.sun.ink)
                        .frame(width: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).foregroundStyle(Color.primary)
                        if let summary {
                            Text(summary).font(.subheadline).foregroundStyle(Color.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(Text(isOpen ? "Open" : "Closed"))
            .accessibilityHint(Text(isOpen ? "Hides the detail" : "Shows the detail"))
            if isOpen { content() }
        }
        .id(id)
    }

    private func working(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 100)
    }

    private func monthsSummary(_ s: Solar.Study) -> String? {
        guard let best = s.months.max(by: { $0.t.produced < $1.t.produced }), let low = s.months.min(by: { $0.t.produced < $1.t.produced }) else { return nil }
        return String(localized: "Most in \(Format.monthName(best.month)) (\(Format.kWh(best.t.produced))), least in \(Format.monthName(low.month)) (\(Format.kWh(low.t.produced))).")
    }

    private var daySummary: String? {
        guard let d = currentDay else { return nil }
        return String(localized: "Hour by hour on \(Format.day(d.day)): sun, battery and your use.")
    }

    private func directionsSummary(_ s: Solar.Study) -> String? {
        guard let best = s.directions.max(by: { $0.gain < $1.gain }) else { return String(localized: "Trying every direction…") }
        return String(localized: "\(Compass.name(best.azimuth).capitalized) is the best way here.")
    }

    private func batterySummary(_ s: Solar.Study) -> String? {
        if batterySize > 0 {
            return String(localized: "The \(batteryText) battery adds \(Format.krRound(s.batteryPerYear)) a year.")
        }
        if let ten = s.batteryCurve.first(where: { $0.size == 10 }) {
            return String(localized: "A 10 kWh battery would add \(Format.krRound(ten.withPanels)) a year.")
        }
        return String(localized: "Trying every battery size…")
    }

    private func paybackSummary(_ s: Solar.Study) -> String? {
        guard let years = PaybackChart(perYear: s.perYear, price: price).years else { return String(localized: "Never pays for itself at these savings.") }
        return String(localized: "Paid back after about \(Format.number(years, digits: 1)) years.")
    }

    private var roofSummary: String? {
        guard let roof = roofs.roof else { return String(localized: "Not measured") }
        let worth = roofs.rated.filter { $0.rating != .poor }.count
        return String(localized: "\(Format.number(Double(roof.roofSides.count))) sides, \(Format.number(Double(worth))) worth using. Measured from Denmark's laser scan.")
    }

    private var assumptionsSummary: String? {
        String(localized: "Your home's pin, \(Format.percent(setup.losses)) losses, buyer's fee \(Format.number(setup.saleFeeOre, digits: 1)) øre/kWh.")
    }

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
        let key = currentKey
        // The answer first; the compass and the battery curve follow.
        let quick = await Task.detached(priority: .userInitiated) { Solar.study(days, sun, s, focus: focus, battery: b, kW: kW, roundTrip: rt, full: false) }.value
        guard !Task.isCancelled else { return }
        if study == nil || study?.directions.isEmpty == true { study = quick } else {
            var kept = quick
            kept.directions = study!.directions; kept.batteryCurve = study!.batteryCurve
            study = kept
        }
        studyKey = key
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

    private func monthsContent(_ s: Solar.Study) -> some View {
        let rows = s.months
        let picked = rows.first { Format.monthKey($0.month) == pickedMonth } ?? rows.last
        return VStack(alignment: .leading, spacing: 12) {
            Text(s.battery != nil ? LocalizedStringKey("What the panels made: green you used at once, yellow went to the battery or was sold. The dots are your own use. Tap a month.") : "What the panels made: green you used at once, yellow was sold. The dots are your own use. Tap a month.")
                .font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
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
                Legend(color: Theme.saving, text: "Used at once")
                Legend(color: Theme.sun, text: s.battery != nil ? "Stored or sold" : "Sold")
                HStack(spacing: 5) {
                    Circle().fill(Color.secondary).frame(width: 7, height: 7)
                    Text("Your use").font(.caption).foregroundStyle(Color.muted)
                }
            }
            if let m = picked {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Format.month(m.month).capitalized).font(.subheadline.weight(.semibold))
                        Text("Made \(Format.kWh(m.t.produced)), used \(Format.kWh(m.t.selfUsed)) of it at once")
                            .font(.footnote.monospacedDigit()).foregroundStyle(Color.muted)
                    }
                    Spacer()
                    SavingBadge(amount: m.t.gain)
                }
            }
        }
    }

    // MARK: - With a battery

    private var batteryText: String {
        Format.number(batterySize, digits: batterySize.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1) + "\u{00A0}kWh"
    }

    private func batteryContent(_ s: Solar.Study) -> some View {
        let curve = s.batteryCurve
        let chosen = curve.first { abs($0.size - batterySize) < 0.01 }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("It keeps surplus sun for the evening instead of selling it cheap, and charges from the grid when that pays.")
                    .font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                InfoButton(title: "Battery sizes", text: Explain.solarBattery)
            }
            HStack(alignment: .center, spacing: 16) {
                BatteryGlyph(fill: batterySize / 15, label: batterySize > 0 ? batteryText : String(localized: "None"), color: .teal)
                    .frame(width: 92, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    if batterySize > 0 {
                        Text("+ \(Format.krRound(s.batteryPerYear))")
                            .font(.system(.title, design: .rounded, weight: .bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(Color.teal.ink)
                            .contentTransition(.numericText(value: s.batteryPerYear))
                        Text("a year on top of the panels").font(.subheadline.weight(.medium))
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
                Text("What each battery size adds, kr a year").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
                Chart {
                    ForEach(curve, id: \.size) { g in
                        LineMark(x: .value("Size", g.size), y: .value("kr", g.withPanels), series: .value("Kind", "with"))
                            .foregroundStyle(Color.teal)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .interpolationMethod(.monotone)
                            .symbol(.circle)
                        LineMark(x: .value("Size", g.size), y: .value("kr", g.alone), series: .value("Kind", "alone"))
                            .foregroundStyle(Color.muted)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                            .interpolationMethod(.monotone)
                    }
                    if let chosen {
                        RuleMark(x: .value("Chosen", chosen.size))
                            .foregroundStyle(Color.teal.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        PointMark(x: .value("Chosen", chosen.size), y: .value("kr", chosen.withPanels))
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
                Text("A 10 kWh battery adds \(Format.krRound(ten.withPanels)) a year next to these panels, against \(Format.krRound(ten.alone)) on its own.")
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

    private func directionsContent(_ s: Solar.Study) -> some View {
        let best = s.directions.max { $0.gain < $1.gain }
        let focus = min(group, setup.groups.count - 1)
        let az = setup.groups[focus].azimuth
        let mine = s.directions.min { abs(angleGap($0.azimuth, az)) < abs(angleGap($1.azimuth, az)) }
        return VStack(alignment: .leading, spacing: 12) {
            Group {
                if setup.groups.count > 1 {
                    Text("What all your panels would bring in a year if the \(setup.groups[focus].panels) panels now facing \(Compass.name(az)) faced each way.")
                } else {
                    Text("What the same panels would bring in a year, facing each way at \(Int(setup.groups[focus].tilt))°.")
                }
            }
            .font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            Text(onRoof ? "Your roof decides the way in your plan. Tap a direction to try it by hand." : "Tap a direction to try it.")
                .font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            DirectionRose(values: s.directions, chosen: az) { new in
                withAnimation(.snappy) { setup.mode = .manual; setup.groups[focus].azimuth = new }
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

    private func dayContent(_ d: Solar.Day) -> some View {
        let end = Time.addDays(1, to: d.day)
        let h = d.h, b = d.battery
        let rows = h.starts.indices.map {
            DayRow(id: $0, start: h.starts[$0], use: h.use[$0], made: h.produced[$0], own: h.selfUsed[$0], price: h.price[$0], level: h.level[$0],
                   battery: b?.toHome[$0] ?? 0, gridCharge: b?.fromGrid[$0] ?? 0, stored: b?.stored[$0] ?? 0)
        }
        let scene = energyDay(d)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(Format.day(d.day).capitalized).font(.subheadline.weight(.semibold))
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

    private func paybackContent(_ s: Solar.Study) -> some View {
        let perYear = s.perYear
        let chart = PaybackChart(perYear: perYear, price: price)
        return VStack(alignment: .leading, spacing: 12) {
            Text("The savings added up year by year, against the price you typed.")
                .font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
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

    @ViewBuilder private var assumptionsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let lat = setup.latitude, let lon = setup.longitude {
                HomeMap(latitude: lat, longitude: lon) { c in
                    setup.latitude = c.latitude; setup.longitude = c.longitude
                }
                .frame(height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text("Your home, from the meter's address. Tap the map if the pin is wrong: the roof and the sun data come from this spot.")
                    .font(.footnote).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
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
