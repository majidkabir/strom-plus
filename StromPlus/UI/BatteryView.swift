import SwiftUI
import Charts

/// "What would a home battery have saved me?" Your own past months replayed with a battery that charges
/// in the cheapest hours and covers your use in the dearest ones.
struct BatteryView: View {
    @EnvironmentObject private var store: DataStore
    @AppStorage("battery.size") private var size = 10.0
    @AppStorage("battery.kW") private var kW = 5.0
    @AppStorage("battery.roundTrip") private var roundTrip = 0.9
    @AppStorage("battery.price") private var batteryPrice = 0.0
    @AppStorage("battery.months") private var months = 12

    @State private var inputs: [BatteryDayInput] = []
    @State private var study: BatteryStudy?
    @State private var dayIndex: Int?
    @State private var pickedMonth: Date?
    @State private var pickedSize: Double?
    @FocusState private var priceFocused: Bool

    /// Screenshots show the payback chart with a sample price.
    private var price: Double { batteryPrice == 0 && Demo.screenshots ? 50_000 : batteryPrice }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    Picker("Period", selection: $months) {
                        Text("6 months").tag(6)
                        Text("12 months").tag(12)
                    }
                    .pickerStyle(.segmented)
                    if let study, study.days > 0, study.has(size) {
                        heroCard(study)
                        monthsCard(study).id("months")
                        sizeCard(study).id("size")
                        if let day = currentDay { dayCard(day).id("day") }
                        paybackCard(study).id("payback")
                        assumptionsCard.id("assumptions")
                    } else if (study?.days ?? 0) > 0 {
                        ProgressView().padding(40)
                    } else if study != nil {
                        Card {
                            EmptyNote(symbol: "battery.100percent.bolt", title: "Nothing to replay yet",
                                      text: store.hasToken
                                        ? "The battery check needs a few full days of usage from DataHub."
                                        : "Connect Eloverblik in Settings, and Strøm+ replays your own months with a home battery.")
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
        .navigationTitle("Home battery")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .task(id: "\(months)-\(kW)-\(roundTrip)-\(store.revision)") { await run() }
    }

    private func run() async {
        guard let last = store.latestUsageDay,
              let thisMonth = Time.calendar.dateInterval(of: .month, for: last)?.start,
              let from = Time.calendar.date(byAdding: .month, value: -(months - 1), to: thisMonth) else {
            study = BatteryStudy(sizes: Battery.sizes, kW: kW, roundTrip: roundTrip, months: [:], days: 0)
            return
        }
        let days = Battery.inputs(store, from: from)
        let (kW, roundTrip, size) = (self.kW, self.roundTrip, self.size)
        // The chosen size first, so the answer shows at once; then the whole size curve.
        let first = await Task.detached(priority: .userInitiated) { Battery.study(days, kW: kW, roundTrip: roundTrip, sizes: [size]) }.value
        guard !Task.isCancelled else { return }
        // Stay on the same day when only the battery changed.
        let shown = dayIndex.flatMap { inputs.indices.contains($0) ? inputs[$0].day : nil }
        inputs = days
        study = first
        dayIndex = shown.flatMap { d in days.firstIndex { $0.day == d } } ?? days.indices.last
        let rest = Battery.sizes.filter { $0 != size }
        let all = await Task.detached(priority: .userInitiated) { Battery.study(days, kW: kW, roundTrip: roundTrip, sizes: rest) }.value
        guard !Task.isCancelled else { return }
        study = first.merged(all)
    }

    private var spec: BatterySpec { BatterySpec(kWh: size, kW: kW, roundTrip: roundTrip) }

    private var currentDay: BatteryDay? {
        guard let i = dayIndex, inputs.indices.contains(i) else { return nil }
        return Battery.simulate(inputs[i], spec)
    }

    private var sizeText: String { Format.number(size, digits: size.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1) + "\u{00A0}kWh" }

    // MARK: - The answer

    private func heroCard(_ s: BatteryStudy) -> some View {
        let perMonth = s.perMonth(size)
        let before = s.costBefore(size), after = s.costAfter(size)
        let first = s.months(size).first?.month, last = s.months(size).last?.month
        return Card {
            HStack(alignment: .center, spacing: 16) {
                BatteryGlyph(fill: size / (Battery.sizes.last ?? 25), label: sizeText)
                    .frame(width: 92, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("With a \(sizeText) battery").font(.subheadline).foregroundStyle(.secondary)
                    Text(Format.krRound(perMonth))
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.saving)
                        .contentTransition(.numericText(value: perMonth))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text("less a month on your electricity").font(.subheadline.weight(.medium))
                }
            }
            Slider(value: Binding(get: { size }, set: { new in
                let snapped = (new / 2.5).rounded() * 2.5
                if snapped != size { size = snapped; Haptics.tap() }
            }), in: 2.5...25) {
                Text("Battery size")
            } minimumValueLabel: {
                Text(verbatim: "2,5").font(.caption2).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text("25 kWh").font(.caption2).foregroundStyle(.secondary)
            }
            .tint(Theme.saving)

            VStack(alignment: .leading, spacing: 8) {
                Text("In total over the \(s.months(size).count) months").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                CompareBar(label: "Without battery", value: before, max: before, color: Color(.systemGray3))
                CompareBar(label: "With battery", value: after, max: before, color: Theme.saving)
            }
            .animation(.snappy, value: size)

            HStack(spacing: 12) {
                Stat(value: before > 0 ? Format.percent((before - after) / before) : "–", label: "Lower bill", tint: Theme.saving)
                Stat(value: Format.kWh(s.fromBattery(size) / Double(max(1, s.days)) * 30.4), label: "From the battery a month")
                Stat(value: Format.number(s.cyclesPerDay(size), digits: 1), label: "Cycles a day")
            }
            if let first, let last {
                Text("Your own use and prices, \(Format.month(first)) to \(Format.month(last)). The battery only covers your own use; nothing is sold to the grid.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Month by month

    private func monthsCard(_ s: BatteryStudy) -> some View {
        let rows = s.months(size)
        let picked = rows.first { Time.calendar.isDate($0.month, equalTo: pickedMonth ?? .distantPast, toGranularity: .month) } ?? rows.last
        return Card {
            CardTitle(title: "Month by month", subtitle: "Each bar is what your use cost. The green top is what the battery takes off.")
            Chart {
                ForEach(rows) { m in
                    BarMark(x: .value("Month", m.month, unit: .month), y: .value("With battery", m.costAfter))
                        .foregroundStyle(Theme.spot.opacity(picked?.month == m.month ? 0.9 : 0.55))
                    BarMark(x: .value("Month", m.month, unit: .month), y: .value("Saved", m.saving))
                        .foregroundStyle(Theme.saving.opacity(picked?.month == m.month ? 1 : 0.75))
                        .cornerRadius(4)
                        .annotation(position: .top, spacing: 2) {
                            if rows.count <= 12 {
                                Text(Format.number(m.saving, digits: 0))
                                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Theme.saving)
                            }
                        }
                }
            }
            .chartXSelection(value: $pickedMonth)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let k = v.as(Double.self) { Text(Format.number(k, digits: 0)) } }
                }
            }
            .chartXAxis {
                AxisMarks(values: monthTicks(rows)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                }
            }
            .environment(\.timeZone, Time.zone)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(height: 180)

            HStack(spacing: 14) {
                Legend(color: Theme.spot, text: "Paid with battery")
                Legend(color: Theme.saving, text: "Saved")
            }
            if let m = picked {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Format.month(m.month).capitalized).font(.subheadline.weight(.semibold))
                        Text("\(Format.krRound(m.costBefore)) → \(Format.krRound(m.costAfter)) over \(m.days) days")
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    SavingBadge(amount: m.saving)
                }
            }
        }
    }

    /// Every month, or every other one counted back from the newest so the newest is always labelled.
    private func monthTicks(_ rows: [BatteryMonth]) -> [Date] {
        let step = rows.count > 6 ? 2 : 1
        return rows.reversed().enumerated().filter { $0.offset % step == 0 }.map(\.element.month)
    }

    // MARK: - Size

    private func sizeCard(_ s: BatteryStudy) -> some View {
        let points = [(0.0, 0.0)] + Battery.sizes.filter(s.has).map { ($0, s.perMonth($0)) }
        let now = s.perMonth(size)
        let next = Battery.sizes.first { $0 > size + 0.01 && s.has($0) }
        return Card {
            CardTitle(title: "Which size?", subtitle: "Saving a month for each battery size. Tap the curve to try a size.", info: Explain.batterySize)
            Chart {
                ForEach(points, id: \.0) { p in
                    AreaMark(x: .value("Size", p.0), y: .value("Saving", p.1))
                        .foregroundStyle(.linearGradient(colors: [Theme.saving.opacity(0.35), Theme.saving.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Size", p.0), y: .value("Saving", p.1))
                        .foregroundStyle(Theme.saving)
                        .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
                RuleMark(x: .value("Chosen", size))
                    .foregroundStyle(Theme.saving.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                PointMark(x: .value("Chosen", size), y: .value("Saving", now))
                    .symbolSize(140)
                    .foregroundStyle(Theme.saving)
                    .annotation(position: .top, spacing: 6) {
                        Text("\(sizeText): \(Format.krRound(now))")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(.white)
                            .background(Theme.saving, in: Capsule())
                    }
            }
            .chartXScale(domain: 0...25)
            .chartYScale(domain: 0...max(1, (points.map(\.1).max() ?? 0) * 1.3))
            .chartXSelection(value: $pickedSize)
            .onChange(of: pickedSize) { _, v in
                guard let v else { return }
                let snapped = min(25, max(2.5, (v / 2.5).rounded() * 2.5))
                if snapped != size { size = snapped; Haptics.tap() }
            }
            .chartXAxis {
                AxisMarks(values: [0, 5, 10, 15, 20, 25]) { v in
                    AxisGridLine()
                    AxisValueLabel { if let k = v.as(Double.self) { Text("\(Format.number(k)) kWh") } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let k = v.as(Double.self) { Text(Format.number(k, digits: 0)) } }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(height: 170)
            .animation(.snappy, value: size)

            if let next {
                let more = s.perMonth(next) - now
                let nextText = Format.number(next, digits: next.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1) + "\u{00A0}kWh"
                Label {
                    Text("Going up to \(nextText) adds \(Format.krRound(more)) a month.")
                } icon: {
                    Image(systemName: more < now * 0.05 ? "arrow.right.circle" : "arrow.up.right.circle")
                        .foregroundStyle(more < now * 0.05 ? Color.secondary : Theme.saving)
                }
                .font(.footnote)
            }
        }
    }

    // MARK: - A day

    private func dayCard(_ d: BatteryDay) -> some View {
        let rows = hours(d)
        let end = Time.addDays(1, to: d.day)
        let charged = d.charge.reduce(0, +), given = d.discharge.reduce(0, +)
        let chargePrice = charged > 0.01 ? zip(d.charge, d.price).map { $0 * $1 }.reduce(0, +) / charged : 0
        let givePrice = given > 0.01 ? zip(d.discharge, d.price).map { $0 * $1 }.reduce(0, +) / given : 0
        let best = study?.bestDay[size]
        return Card {
            HStack {
                CardTitle(title: "A day with the battery", subtitle: "\(Format.day(d.day).capitalized)")
                Spacer()
                dayButton("chevron.left", step: -1, label: "Previous day")
                dayButton("chevron.right", step: 1, label: "Next day")
            }
            HStack(spacing: 6) {
                if d.saving > 0.005 { SavingBadge(amount: d.saving) }
                if let best, best != dayIndex {
                    Button { withAnimation(.snappy) { dayIndex = best } } label: { Chip(text: "★ Best day", color: .orange) }
                        .buttonStyle(.plain)
                }
            }

            // Price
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
            .frame(height: 56)
            .overlay(alignment: .topTrailing) {
                Text("kr/kWh").font(.caption2).foregroundStyle(.secondary)
            }

            // Energy
            Chart(rows) { h in
                BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", h.discharge))
                    .foregroundStyle(Theme.saving)
                BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", max(0, h.use - h.discharge)))
                    .foregroundStyle(Color(.systemGray3))
                BarMark(x: .value("Hour", h.start, unit: .hour), y: .value("kWh", h.charge))
                    .foregroundStyle(Theme.spot)
            }
            .chartXScale(domain: d.day...end)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let k = v.as(Double.self), k > 0 { Text(Format.number(k, digits: k < 10 ? 1 : 0)) } }
                }
            }
            .frame(height: 120)
            .overlay(alignment: .topTrailing) { Text("kWh").font(.caption2).foregroundStyle(.secondary) }

            // Battery level
            Chart {
                ForEach(levelPoints(d), id: \.0) { p in
                    AreaMark(x: .value("Time", p.0), y: .value("Stored", p.1))
                        .foregroundStyle(.linearGradient(colors: [Theme.saving.opacity(0.45), Theme.saving.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Time", p.0), y: .value("Stored", p.1))
                        .foregroundStyle(Theme.saving)
                }
            }
            .chartXScale(domain: d.day...end)
            .chartYScale(domain: 0...max(size, 0.1))
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, size]) { v in
                    AxisGridLine()
                    AxisValueLabel { if let k = v.as(Double.self) { if k == 0 { Text(verbatim: "0") } else { Text("Full") } } }
                }
            }
            .chartXAxis {
                AxisMarks(values: Time.ticks(d.day, end, every: 6)) { v in
                    AxisGridLine()
                    AxisValueLabel { if let t = v.as(Date.self) { Text(Format.tick(t, days: false)) } }
                }
            }
            .environment(\.timeZone, Time.zone)
            .frame(height: 70)
            .overlay(alignment: .topTrailing) { Text("Battery level").font(.caption2).foregroundStyle(.secondary) }

            FlowLegend()

            Group {
                if charged > 0.05 {
                    Text("Charged \(Format.kWh(charged)) at \(Format.perKWh(chargePrice)) on average and covered \(Format.kWh(given)) of your use when it cost \(Format.perKWh(givePrice)).")
                } else {
                    Text("Prices were too even this day for the battery to save anything after its losses.")
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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

    private struct HourRow: Identifiable {
        var id: Int
        var start: Date
        var use, price, charge, discharge: Double
        var level: Level
    }

    private func hours(_ d: BatteryDay) -> [HourRow] {
        d.use.indices.map { h in
            HourRow(id: h, start: d.day.addingTimeInterval(TimeInterval(h) * 3600), use: d.use[h], price: d.price[h],
                    charge: d.charge[h], discharge: d.discharge[h], level: d.level[h])
        }
    }

    private func levelPoints(_ d: BatteryDay) -> [(Date, Double)] {
        [(d.day, 0)] + d.stored.indices.map { (d.day.addingTimeInterval(TimeInterval($0 + 1) * 3600), d.stored[$0]) }
    }

    // MARK: - Payback

    private func paybackCard(_ s: BatteryStudy) -> some View {
        let perYear = s.perMonth(size) * 12
        let years = price > 0 && perYear > 1 ? price / perYear : nil
        let span = Double(max(10, Int((years ?? 8).rounded(.up)) + 3))
        return Card {
            CardTitle(title: "Would it pay off?", subtitle: "Type what the battery costs installed. Strøm+ adds up the savings year by year.")
            HStack {
                Text("Price installed").font(.subheadline)
                Spacer()
                TextField("0", value: Binding<Double?>(get: { batteryPrice > 0 ? batteryPrice : nil },
                                                      set: { batteryPrice = max(0, $0 ?? 0) }), format: .number.precision(.fractionLength(0)).locale(Locale(identifier: "da_DK")))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .font(.body.monospacedDigit())
                    .focused($priceFocused)
                    .frame(maxWidth: 140)
                Text("kr").foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { priceFocused = false }
                }
            }

            if price > 0 {
                Chart {
                    ForEach(Array(stride(from: 0.0, through: span, by: 1)), id: \.self) { y in
                        AreaMark(x: .value("Year", y), y: .value("Saved", perYear * y))
                            .foregroundStyle(.linearGradient(colors: [Theme.saving.opacity(0.3), Theme.saving.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Year", y), y: .value("Saved", perYear * y))
                            .foregroundStyle(Theme.saving)
                            .lineStyle(StrokeStyle(lineWidth: 2.5))
                    }
                    RuleMark(y: .value("Price", price))
                        .foregroundStyle(Color.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            Text("Battery price").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                        }
                    if let years, years <= span {
                        PointMark(x: .value("Year", years), y: .value("Saved", price))
                            .symbolSize(120)
                            .foregroundStyle(Color.orange)
                    }
                }
                .chartXScale(domain: 0...span)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                        AxisGridLine()
                        AxisValueLabel { if let k = v.as(Double.self) { Text(Format.number(k / 1000, digits: 0) + "k") } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { v in
                        AxisGridLine()
                        AxisValueLabel { if let k = v.as(Double.self) { Text("\(Int(k))") } }
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(height: 150)
                .overlay(alignment: .bottomTrailing) { Text("years").font(.caption2).foregroundStyle(.secondary).offset(y: 2) }

                Group {
                    if let years {
                        Text("Pays for itself after about **\(Format.number(years, digits: 1)) years**, if the coming years look like the months above.")
                    } else {
                        Text("At these savings the battery never pays for itself.")
                    }
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                Text("Not counted: the battery wearing out, its own standby use, changing prices, and selling to the grid.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Assumptions

    private var assumptionsCard: some View {
        Card {
            CardTitle(title: "The battery", subtitle: "Change these to match a battery you're looking at.", info: Explain.battery)
            Stepper(value: $kW, in: 1...15, step: 0.5) {
                HStack {
                    Text("Power")
                    Spacer()
                    Text(Format.kW(kW)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Stepper(value: $roundTrip, in: 0.7...0.98, step: 0.01) {
                HStack {
                    Text("Round-trip efficiency")
                    Spacer()
                    Text(Format.percent(roundTrip)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Text("Round-trip efficiency is how much of each kWh you put in comes back out. Power limits how fast it charges and how much of your use it can cover in an hour.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Pieces

/// A battery outline, filled to show the chosen size.
struct BatteryGlyph: View {
    let fill: Double
    let label: String

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width - 8, h = geo.size.height
            HStack(spacing: 2) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Theme.saving, lineWidth: 2.5)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(LinearGradient(colors: [Theme.saving.opacity(0.75), Theme.saving], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, (w - 10) * min(1, max(0, fill))))
                        .padding(5)
                    Text(label)
                        .font(.caption.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 4)
                        .background(Color(.secondarySystemGroupedBackground).opacity(0.85), in: Capsule())
                        .frame(maxWidth: .infinity)
                }
                .frame(width: w, height: h)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.saving)
                    .frame(width: 5, height: h * 0.36)
            }
            .animation(.snappy, value: fill)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
    }
}

/// A labelled horizontal bar for comparing two totals.
private struct CompareBar: View {
    let label: LocalizedStringKey
    let value: Double
    let max: Double
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(Format.krRound(value)).font(.caption.weight(.semibold).monospacedDigit())
            }
            GeometryReader { geo in
                Capsule().fill(Color(.tertiarySystemFill))
                    .overlay(alignment: .leading) {
                        Capsule().fill(color.gradient)
                            .frame(width: geo.size.width * (max > 0 ? Swift.min(1, value / max) : 0))
                    }
            }
            .frame(height: 10)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Legend: View {
    let color: Color
    let text: LocalizedStringKey
    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// What the colours in the day's energy chart mean.
private struct FlowLegend: View {
    var body: some View {
        ViewThatFits {
            HStack(spacing: 12) { items }
            VStack(alignment: .leading, spacing: 4) { items }
        }
    }

    @ViewBuilder private var items: some View {
        Legend(color: Theme.spot, text: "Charging from the grid")
        Legend(color: Theme.saving, text: "Use from the battery")
        Legend(color: Color(.systemGray3), text: "Use from the grid")
    }
}

/// The way into the battery page, on Insights.
struct BatteryTeaser: View {
    var body: some View {
        Card {
            HStack(spacing: 14) {
                Image(systemName: "battery.100percent.bolt")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Theme.saving)
                    .frame(width: 48, height: 48)
                    .background(Theme.saving.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Would a home battery pay?").font(.headline)
                    Text("Your own months replayed with a battery that charges when power is cheap.")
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
