import SwiftUI

/// Pick the cheapest time for each appliance, set a delay timer or a reminder.
struct PlanView: View {
    @EnvironmentObject private var store: DataStore
    @EnvironmentObject private var garage: Garage
    @State private var path: [UUID] = []
    @State private var addingCar = false
    @State private var appliances = Planner.load()
    @State private var editing: Appliance?
    @State private var reminders: [String: Date] = [:]

    var body: some View {
        NavigationStack(path: $path) {
            TimelineView(.everyMinute) { context in
                ScrollView {
                    VStack(spacing: 14) {
                        SyncBanner()
                        sectionHeader("Cars", action: garage.cars.isEmpty ? nil : ("Add car", { addingCar = true }))
                        CarsSection(now: context.date)
                        sectionHeader("Appliances", action: ("Add", {
                            editing = Appliance(name: "", symbol: "bolt.fill", minutes: 60, kWh: 1)
                        }))
                        appliancesCard(now: context.date)
                    }
                    .padding(.top, 8)
                    .page()
                }
                .background(Color(.systemGroupedBackground))
            }
            .navigationTitle("Plan")
            .navigationDestination(for: UUID.self) { CarDetailView(carID: $0) }
            .sheet(isPresented: $addingCar) { CarEditor(car: nil) }
            .onAppear {
                if Demo.isOn, Demo.screen == "car", path.isEmpty, let car = garage.cars.first { path = [car.id] }
            }
            .refreshable { await store.sync(force: true) }
            .task { reminders = await Planner.pendingReminders() }
            .sheet(item: $editing) { a in
                ApplianceEditor(appliance: a, isNew: !appliances.contains { $0.id == a.id }) { result in
                    if let result {
                        if let i = appliances.firstIndex(where: { $0.id == result.id }) { appliances[i] = result }
                        else { appliances.append(result) }
                    } else {
                        appliances.removeAll { $0.id == a.id }
                        Planner.cancel(a)
                    }
                    Planner.save(appliances)
                }
            }
        }
    }

    private func sectionHeader(_ title: LocalizedStringKey, action: (LocalizedStringKey, () -> Void)?) -> some View {
        HStack {
            Text(title).font(.title3.weight(.bold))
            Spacer()
            if let action {
                Button(action.0, action: action.1).font(.subheadline.weight(.semibold))
            }
        }
        .padding(.top, 4)
    }

    private var shownAppliances: [Appliance] {
        appliances.filter { garage.cars.isEmpty || $0.symbol != "car.fill" }
    }

    /// Every appliance on one shared timeline over the prices, then one compact row each.
    @ViewBuilder private func appliancesCard(now: Date) -> some View {
        let list = shownAppliances
        let plans = list.map { Planner.plan($0, store: store, now: now) }
        let known = plans.compactMap { $0 }
        let today = known.reduce(0) { $0 + $1.saving }
        let yearly = known.reduce(0) { $0 + $1.saving * Double($1.appliance.runsPerWeek) * 52 }
        Card {
            if list.isEmpty {
                EmptyNote(symbol: "washer", title: "No appliances yet",
                          text: "Add the dishwasher, washer or dryer, and Strøm+ finds the cheapest time to run them.")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(today >= 0.5 ? "Waiting saves \(Format.kr(today)) today" : "Now is already a good time")
                        .font(.headline)
                    if yearly >= 10 {
                        Text("Run at these times every time: about **\(Format.krRound(yearly)) a year**.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if !known.isEmpty { PlanTimeline(plans: known) }
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, a in
                        if i > 0 { Divider().padding(.leading, 48) }
                        ApplianceRow(appliance: a, plan: plans[i], reminder: reminders["plan-\(a.id)"],
                                     edit: { editing = a },
                                     remind: { plan in
                                         Task {
                                             if await Planner.remind(plan) { Haptics.success() }
                                             reminders = await Planner.pendingReminders()
                                         }
                                     },
                                     cancel: {
                                         Planner.cancel(a)
                                         Task { reminders = await Planner.pendingReminders() }
                                     })
                    }
                }
                if known.contains(where: { $0.limited && $0.appliance.readyBy == nil }) {
                    Text("Tomorrow's prices come around 13:00. Times may move then.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One appliance: when to start, what it saves, and a reminder. Tap to edit.
struct ApplianceRow: View {
    let appliance: Appliance
    let plan: Plan?
    let reminder: Date?
    let edit: () -> Void
    let remind: (Plan) -> Void
    let cancel: () -> Void
    @ObservedObject private var links = LinkStore.shared
    @State private var autoFailed: String?

    /// Home Assistant starts this appliance (it has a starter and Home Assistant is connected).
    private var auto: Bool { appliance.starter != nil && links.ha != nil }
    private var autoAt: Date? { links.ha?.autoStarts[appliance.id.uuidString].flatMap { $0 > Date().addingTimeInterval(-60) ? $0 : nil } }
    private var started: Date? { links.ha?.started[appliance.id.uuidString].flatMap { Time.calendar.isDateInToday($0) ? $0 : nil } }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: edit) {
                HStack(spacing: 12) {
                    Image(systemName: appliance.symbol)
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(appliance.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(plan.map { $0.startsNow ? "Now" : Format.time($0.start) } ?? "–")
                                .font(.title3.weight(.bold).monospacedDigit())
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            (Text(detail).foregroundStyle(.secondary) + savingText)
                                .font(.caption)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            if let plan {
                                Text("done \(Format.time(plan.end))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit")
            if auto { autoButton } else { bell }
        }
        .padding(.vertical, 8)
        .alert(autoFailed ?? "", isPresented: Binding(get: { autoFailed != nil }, set: { if !$0 { autoFailed = nil } })) {
            Button("OK") {}
        }
    }

    private var detail: String {
        if auto, autoAt != nil { return String(localized: "Starts by itself") }
        if auto, let s = started { return String(localized: "Started by Home Assistant at \(Format.time(s))") }
        guard let plan else { return String(localized: "Waiting for prices") }
        if plan.startsNow { return Format.duration(minutes: appliance.minutes) }
        return appliance.symbol == "car.fill" ? String(localized: "Set start time") : String(localized: "Delay \(plan.delay)")
    }

    private var savingText: Text {
        guard let plan, plan.saving >= 0.05 else { return Text("") }
        return Text(verbatim: " · ") + Text("save \(Format.kr(plan.saving))").fontWeight(.bold).foregroundColor(Theme.saving)
    }

    /// Same round button as the bell, with a play mark: Home Assistant starts it at the planned minute.
    @ViewBuilder private var autoButton: some View {
        if autoAt != nil || (plan.map { !$0.startsNow } ?? false) {
            let on = autoAt != nil
            Button {
                Task {
                    if on || plan == nil { await links.cancelAutoStart(appliance) }
                    else if let plan {
                        do { try await links.autoStart(appliance, plan: plan); Haptics.success() } catch {
                            autoFailed = error is HomeAssistant.NeedsAdmin ? error.localizedDescription
                                : String(localized: "Home Assistant didn't take it: \(error.localizedDescription)")
                        }
                    }
                }
            } label: {
                Image(systemName: on ? "checkmark" : "play.fill")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .foregroundStyle(on ? .white : Color.accentColor)
                    .background(on ? Theme.saving : Color.accentColor.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on ? String(localized: "Starts by itself at \(Format.time(autoAt!))") : String(localized: "Start by itself at \(Format.time(plan!.start))"))
        } else {
            Color.clear.frame(width: 36, height: 36)
        }
    }

    @ViewBuilder private var bell: some View {
        if let plan, !plan.startsNow {
            let on = reminder.map { abs($0.timeIntervalSince(Time.date(plan.start))) < 60 } ?? false
            Button { on ? cancel() : remind(plan) } label: {
                Image(systemName: on ? "bell.fill" : "bell")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .foregroundStyle(on ? .white : Color.accentColor)
                    .background(on ? Theme.saving : Color.accentColor.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on ? "Cancel reminder" : "Remind me at \(Format.time(plan.start))")
        } else {
            Color.clear.frame(width: 36, height: 36)
        }
    }
}

/// Prices from now on as a coloured ribbon, with every planned run drawn on its own lane below.
struct PlanTimeline: View {
    let plans: [Plan]
    @EnvironmentObject private var store: DataStore

    var body: some View {
        let now = Time.slot(.now)
        let lastPrice = (store.lastPriceSlot ?? now) + 1
        let last = max(plans.map(\.end).max() ?? now, min(lastPrice, now + 96))
        let slots = Array(now..<max(now + 4, last))
        let prices = slots.map { store.price($0) }
        let scale = Level.Scale(prices.compactMap { $0 })
        let span = CGFloat(slots.count)
        let ticks = slots.filter { Time.quarterOfDay($0) % 12 == 0 }
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                let w = geo.size.width / span
                HStack(spacing: 0) {
                    ForEach(slots.indices, id: \.self) { i in
                        Rectangle().fill(prices[i].map { scale.level($0).color } ?? Color(.tertiarySystemFill))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(alignment: .topLeading) {
                    ForEach(ticks, id: \.self) { t in
                        Rectangle().fill(.background.opacity(0.9)).frame(width: 1).offset(x: w * CGFloat(t - now))
                    }
                }
            }
            .frame(height: 12)
            ForEach(plans, id: \.appliance.id) { plan in
                GeometryReader { geo in
                    let w = geo.size.width / span
                    let x = w * CGFloat(max(0, plan.start - now))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(.tertiarySystemFill)).frame(height: 2)
                        HStack(spacing: 4) {
                            Image(systemName: plan.appliance.symbol).font(.system(size: 10, weight: .bold))
                            if w * CGFloat(plan.end - plan.start) > 60 {
                                Text(Format.time(plan.start)).font(.caption2.weight(.bold).monospacedDigit())
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(width: max(22, w * CGFloat(plan.end - plan.start)), height: 18, alignment: .leading)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .offset(x: min(x, geo.size.width - 22))
                    }
                }
                .frame(height: 18)
            }
            GeometryReader { geo in
                let w = geo.size.width / span
                ZStack(alignment: .topLeading) {
                    Text("Now").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(ticks.filter { $0 - now >= 8 && slots.count - ($0 - now) >= 6 }, id: \.self) { t in
                        Text(Format.tick(Time.date(t), days: true))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .offset(x: w * CGFloat(t - now) - 7)
                    }
                }
            }
            .frame(height: 14)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(plans.map { "\($0.appliance.name) at \(Format.time($0.start))" }.joined(separator: ", "))
    }
}

/// Price colours from now to the deadline, with the chosen run framed.
struct PlanStrip: View {
    let plan: Plan
    @EnvironmentObject private var store: DataStore

    var body: some View {
        let now = Time.slot(.now)
        let last = max(plan.end, min((store.lastPriceSlot ?? plan.end) + 1, plan.appliance.readyBy == nil ? Int.max : deadlineSlot(now)))
        let slots = Array(now..<last)
        let prices = slots.map { store.price($0) ?? 0 }
        let scale = Level.Scale(prices)
        VStack(spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width / CGFloat(max(1, slots.count))
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        ForEach(slots.indices, id: \.self) { i in
                            Rectangle().fill(scale.level(prices[i]).color.opacity(slots[i] >= plan.start && slots[i] < plan.end ? 1 : 0.45))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary, lineWidth: 2)
                        .frame(width: max(6, w * CGFloat(plan.end - plan.start)))
                        .offset(x: w * CGFloat(plan.start - now))
                }
            }
            .frame(height: 18)
            HStack {
                Text("Now")
                Spacer()
                Text(Format.time(last) + (Time.calendar.isDateInToday(Time.date(last)) ? "" : " " + Time.date(last).relativeDay))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cheapest run from \(Format.time(plan.start)) to \(Format.time(plan.end))")
    }

    private func deadlineSlot(_ now: Slot) -> Slot {
        guard let readyBy = plan.appliance.readyBy else { return Int.max }
        var d = Time.calendar.date(byAdding: .minute, value: readyBy, to: Time.startOfDay(.now)) ?? .now
        while d.timeIntervalSinceNow < Double(plan.appliance.minutes) * 60 { d = Time.addDays(1, to: d) }
        return Time.slot(d)
    }
}

struct ApplianceEditor: View {
    @State var appliance: Appliance
    let isNew: Bool
    @ObservedObject private var links = LinkStore.shared
    /// Nil means delete.
    let done: (Appliance?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var hasDeadline = false
    @State private var deadline = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $appliance.name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Appliance.symbols, id: \.self) { s in
                                Button { appliance.symbol = s } label: {
                                    Image(systemName: s)
                                        .font(.title3)
                                        .frame(width: 44, height: 44)
                                        .background(appliance.symbol == s ? Color.accentColor.opacity(0.2) : Color(.tertiarySystemFill),
                                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(s)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section {
                    Stepper(value: $appliance.minutes, in: 15...(24 * 60), step: 15) {
                        LabeledContent("Runs for", value: Format.duration(minutes: appliance.minutes))
                    }
                    Stepper(value: $appliance.kWh, in: 0.1...150, step: appliance.kWh >= 10 ? 1 : 0.1) {
                        LabeledContent("Uses", value: Format.kWh(appliance.kWh))
                    }
                    Stepper(value: $appliance.runsPerWeek, in: 1...14) {
                        LabeledContent("Times a week", value: "\(appliance.runsPerWeek)")
                    }
                } footer: {
                    Text("Average power \(Format.kW(appliance.kW)). For a car: energy to add ÷ charger power = time. 40 kWh at 11 kW takes about 3 h 40 min.")
                }
                Section {
                    Toggle("Must be done by", isOn: $hasDeadline)
                    if hasDeadline {
                        DatePicker("Time", selection: $deadline, displayedComponents: .hourAndMinute)
                            .environment(\.locale, Locale(identifier: "en_DK"))
                    }
                } footer: {
                    Text("For the car: when you leave in the morning. Strøm+ then only looks for slots that finish in time.")
                }
                if let ha = links.ha {
                    Section {
                        Picker("Start with Home Assistant", selection: $appliance.starter) {
                            Text("Not automatic").tag(String?.none)
                            ForEach(ha.starters) { e in Text(e.name).tag(String?.some(e.id)) }
                        }
                    } footer: {
                        Text("It must be ready to start, for example loaded and set to remote start.")
                    }
                }
                if !isNew {
                    Section {
                        Button("Delete appliance", role: .destructive) { done(nil); dismiss() }
                    }
                }
            }
            .navigationTitle(isNew ? "New appliance" : appliance.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var a = appliance
                        if hasDeadline {
                            let c = Time.calendar.dateComponents([.hour, .minute], from: deadline)
                            a.readyBy = (c.hour ?? 7) * 60 + (c.minute ?? 0)
                        } else {
                            a.readyBy = nil
                        }
                        if a.name.trimmingCharacters(in: .whitespaces).isEmpty { a.name = String(localized: "Appliance") }
                        done(a)
                        dismiss()
                    }
                }
            }
            .onAppear {
                hasDeadline = appliance.readyBy != nil
                let minutes = appliance.readyBy ?? 7 * 60
                deadline = Time.calendar.date(byAdding: .minute, value: minutes, to: Time.startOfDay(.now)) ?? .now
            }
        }
        .environment(\.timeZone, Time.zone)
    }
}
