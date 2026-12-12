import Foundation
import UserNotifications

/// Something you can run at a time of your choosing.
struct Appliance: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var symbol: String
    var minutes: Int
    var kWh: Double
    /// Latest time it must be done, as minutes after midnight (e.g. 7:00 for the car). Nil means "any time".
    var readyBy: Int?
    var runsPerWeek: Int = 3
    /// A Home Assistant entity that starts it (a switch, script or button), for Auto-start.
    var starter: String?

    var slots: Int { max(1, Int((Double(minutes) / 15).rounded(.up))) }
    var kW: Double { minutes > 0 ? kWh / (Double(minutes) / 60) : 0 }

    static let presets: [Appliance] = [
        Appliance(name: "EV charging", symbol: "car.fill", minutes: 225, kWh: 40, readyBy: 7 * 60, runsPerWeek: 3),
        Appliance(name: String(localized: "Dishwasher"), symbol: "dishwasher.fill", minutes: 150, kWh: 1.0, runsPerWeek: 5),
        Appliance(name: String(localized: "Washing machine"), symbol: "washer.fill", minutes: 120, kWh: 0.9, runsPerWeek: 3),
        Appliance(name: String(localized: "Tumble dryer"), symbol: "dryer.fill", minutes: 100, kWh: 2.2, runsPerWeek: 2),
    ]

    static let symbols = ["car.fill", "dishwasher.fill", "washer.fill", "dryer.fill", "oven.fill",
                          "heater.vertical.fill", "bathtub.fill", "bolt.fill", "fan.fill", "powerplug.fill"]
}

struct Plan: Hashable {
    var appliance: Appliance
    var start: Slot
    var cost: Double
    var nowCost: Double?
    var worstCost: Double
    var averagePrice: Double
    /// True when the deadline or missing prices cut the search short.
    var limited: Bool

    var end: Slot { start + appliance.slots }
    var saving: Double { max(0, (nowCost ?? cost) - cost) }
    var startsNow: Bool { start <= Time.slot(.now) }

    /// "4 h 15 min" — what to dial into a delay-start timer.
    var delay: String {
        let minutes = max(0, Int(Time.date(start).timeIntervalSince(.now) / 60))
        let rounded = Int((Double(minutes) / 15).rounded()) * 15
        let h = rounded / 60, m = rounded % 60
        if rounded == 0 { return String(localized: "Start now") }
        return Format.duration(minutes: rounded)
    }
}

@MainActor
enum Planner {
    private static let key = "appliances"

    static func load() -> [Appliance] {
        if Demo.smart {
            // Pictures of Home Assistant's auto-start: the dishwasher is started by a switch.
            return Appliance.presets.map { var a = $0; if a.symbol == "dishwasher.fill" { a.starter = "switch.dishwasher" }; return a }
        }
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Appliance].self, from: data) else { return Appliance.presets }
        return list
    }

    static func save(_ list: [Appliance]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// The next time the clock shows `readyBy` (minutes after midnight), at least `minutes` from now.
    static func deadline(readyBy: Int, minutes: Int, now: Date = .now) -> Date {
        // Wall-clock time, so "ready by 07:00" stays 07:00 on the days the clocks change.
        func at(_ day: Date) -> Date {
            Time.calendar.date(bySettingHour: readyBy / 60 % 24, minute: readyBy % 60, second: 0, of: day) ?? day
        }
        var day = Time.startOfDay(now)
        var deadline = at(day)
        while deadline.timeIntervalSince(now) < Double(minutes) * 60 {
            day = Time.addDays(1, to: day)
            deadline = at(day)
        }
        return deadline
    }

    /// Cheapest start from now, finishing before the deadline if there is one.
    static func plan(_ a: Appliance, store: DataStore, now: Date = .now) -> Plan? {
        let first = Time.slot(now)
        guard let last = store.lastPriceSlot, last >= first else { return nil }
        var limit = last + 1
        var limited = false
        if let readyBy = a.readyBy {
            let d = Time.slot(deadline(readyBy: readyBy, minutes: a.minutes, now: now))
            if d < limit { limit = d } else { limited = true }
        }
        let n = limit - first
        guard n >= a.slots else { return nil }
        let prices = (first..<limit).map { store.price($0) }
        guard prices.allSatisfy({ $0 != nil }) else { return nil }
        let values = prices.map { $0! }
        let perSlot = a.kWh / Double(a.slots)
        guard let best = Windows.cheapest(values, first: first, length: a.slots) else { return nil }
        let nowAvg = values.prefix(a.slots).reduce(0, +) / Double(a.slots)
        var worst = 0.0
        for i in 0...(n - a.slots) {
            worst = max(worst, values[i..<(i + a.slots)].reduce(0, +) / Double(a.slots))
        }
        if a.readyBy == nil, last - first < 96 { limited = true }
        return Plan(appliance: a, start: best.start, cost: best.average * perSlot * Double(a.slots),
                    nowCost: nowAvg * perSlot * Double(a.slots), worstCost: worst * perSlot * Double(a.slots),
                    averagePrice: best.average, limited: limited)
    }

    // MARK: - Reminders

    static func remind(_ plan: Plan) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return false }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Time to start: \(plan.appliance.name)")
        content.body = String(localized: "Power is at its cheapest for the next \(Format.duration(minutes: plan.appliance.minutes)): \(Format.perKWh(plan.averagePrice)). You save about \(Format.kr(plan.saving)).")
        content.sound = .default
        let date = Time.date(plan.start)
        let parts = Time.calendar.dateComponents(in: Time.zone, from: date)
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(timeZone: Time.zone, year: parts.year, month: parts.month, day: parts.day,
                                         hour: parts.hour, minute: parts.minute),
            repeats: false)
        let request = UNNotificationRequest(identifier: "plan-\(plan.appliance.id)", content: content, trigger: trigger)
        do { try await center.add(request); return true } catch { return false }
    }

    static func pendingReminders() async -> [String: Date] {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        var out: [String: Date] = [:]
        for r in requests {
            if let t = r.trigger as? UNCalendarNotificationTrigger, let d = t.nextTriggerDate() { out[r.identifier] = d }
        }
        return out
    }

    static func cancel(_ appliance: Appliance) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["plan-\(appliance.id)"])
    }
}
