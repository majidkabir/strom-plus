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
                        sectionHeader("Appliances", action: nil)
                        summary(now: context.date)
                        ForEach(appliances.filter { garage.cars.isEmpty || $0.symbol != "car.fill" }) { a in
                            ApplianceCard(appliance: a, plan: Planner.plan(a, store: store, now: context.date),
                                          reminder: reminders["plan-\(a.id)"],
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
                        Button {
                            editing = Appliance(name: "", symbol: "bolt.fill", minutes: 60, kWh: 1)
                        } label: {
                            Label("Add appliance", systemImage: "plus.circle.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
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

    private func sectionHeader(_ title: String, action: (String, () -> Void)?) -> some View {
        HStack {
            Text(title).font(.title3.weight(.bold))
            Spacer()
            if let action {
                Button(action.0, action: action.1).font(.subheadline.weight(.semibold))
            }
        }
        .padding(.top, 4)
    }

    /// What following every plan saves, today and over a year.
    @ViewBuilder private func summary(now: Date) -> some View {
        let plans = appliances.filter { garage.cars.isEmpty || $0.symbol != "car.fill" }.compactMap { Planner.plan($0, store: store, now: now) }
        let today = plans.reduce(0) { $0 + $1.saving }
        let yearly = plans.reduce(0) { $0 + $1.saving * Double($1.appliance.runsPerWeek) * 52 }
        if !plans.isEmpty {
            Card {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "leaf.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(Theme.saving.gradient, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(today >= 0.5 ? "Save \(Format.kr(today)) by waiting" : "Now is already a good time")
                            .font(.headline)
                        if yearly >= 10 {
                            Text("Compared with starting everything now. Doing this every time saves about \(Format.krWhole(yearly)) a year.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

struct ApplianceCard: View {
    let appliance: Appliance
    let plan: Plan?
    let reminder: Date?
    let edit: () -> Void
    let remind: (Plan) -> Void
    let cancel: () -> Void
    @EnvironmentObject private var store: DataStore

    var body: some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: appliance.symbol)
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(appliance.name).font(.headline)
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: edit) {
                    Image(systemName: "slider.horizontal.3").font(.body.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Edit \(appliance.name)")
            }
            if let plan {
                planBody(plan)
            } else {
                Text("Not enough prices known yet to fit this in. Tomorrow's prices come around 13:00.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var details: String {
        var parts = [Format.duration(minutes: appliance.minutes), Format.kWh(appliance.kWh)]
        if let r = appliance.readyBy { parts.append(String(format: "ready by %02d:%02d", r / 60, r % 60)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func planBody(_ plan: Plan) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom) { startBlock(plan).fixedSize(); Spacer(); costBlock(plan, align: .trailing).fixedSize() }
            VStack(alignment: .leading, spacing: 10) { startBlock(plan); costBlock(plan, align: .leading) }
        }
        PlanStrip(plan: plan)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { delayLabel(plan).fixedSize(); Spacer(); reminderButton(plan) }
            VStack(alignment: .leading, spacing: 10) { delayLabel(plan); reminderButton(plan) }
        }
        .controlSize(.small)
        if plan.limited && appliance.readyBy == nil {
            Text("Based on prices known until \(store.lastPriceSlot.map { Format.time($0 + 1) + " " + Time.date($0).relativeDay } ?? "now"). Check again after 13:00.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func startBlock(_ plan: Plan) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text((plan.startsNow ? "Start now" : "Start " + Time.date(plan.start).relativeDay) + " · done " + Format.time(plan.end))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(Format.time(plan.start))
                .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
        }
    }

    private func costBlock(_ plan: Plan, align: HorizontalAlignment) -> some View {
        VStack(alignment: align, spacing: 4) {
            if plan.saving >= 0.05 { SavingBadge(amount: plan.saving) }
            Text(Format.kr(plan.cost)).font(.title3.weight(.semibold).monospacedDigit())
            if let now = plan.nowCost, plan.saving >= 0.05 {
                Text("instead of \(Format.kr(now)) now")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func delayLabel(_ plan: Plan) -> some View {
        if !plan.startsNow {
            // Cars are scheduled by clock time; machines usually have a delay-start button.
            Label(plan.appliance.symbol == "car.fill" ? "Set the car to \(Format.time(plan.start))" : "Delay timer \(plan.delay)",
                  systemImage: plan.appliance.symbol == "car.fill" ? "clock" : "timer")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func reminderButton(_ plan: Plan) -> some View {
        if !plan.startsNow {
            if let reminder, abs(reminder.timeIntervalSince(Time.date(plan.start))) < 60 {
                Button { cancel() } label: {
                    Label("Reminder " + Format.time(reminder), systemImage: "bell.fill")
                }
                .buttonStyle(.bordered)
                .tint(Theme.saving)
            } else {
                Button { remind(plan) } label: {
                    Label("Remind me", systemImage: "bell")
                }
                .buttonStyle(.borderedProminent)
            }
        }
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
                        if a.name.trimmingCharacters(in: .whitespaces).isEmpty { a.name = "Appliance" }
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
