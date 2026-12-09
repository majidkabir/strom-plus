import Foundation

// Working with evcc and Home Assistant: what Strøm+ hands them, and how it checks what they do.
// Same logic as the Android app's core/SmartHome.kt. The network calls are in Evcc.swift and HomeAssistant.swift.

/// A price from another system for a stretch of time: kr per kWh, everything included.
struct Rate: Hashable {
    var start: Date
    var end: Date
    var value: Double
}

/// How another system's prices compare with Strøm+'s own, slot by slot.
struct PriceCheck: Hashable {
    /// Stretches both sides have a price for.
    var compared: Int
    /// Largest difference, kr per kWh.
    var maxDiff: Double
    /// Average of (theirs − ours), kr per kWh.
    var meanDiff: Double

    static let tolerance = 0.01
    /// Within 1 øre everywhere: rounding only.
    var same: Bool { compared > 0 && maxDiff <= Self.tolerance }

    /// Compares each of their stretches with Strøm+'s average over the same quarters. Nil if none overlap.
    static func of(_ rates: [Rate], price: (Slot) -> Double?) -> PriceCheck? {
        var n = 0, maxDiff = 0.0, sum = 0.0
        for r in rates {
            let slots = Time.slots(r.start, r.end)
            guard !slots.isEmpty else { continue }
            let ours = slots.map(price)
            guard ours.allSatisfy({ $0 != nil }) else { continue }
            let diff = r.value - ours.reduce(0) { $0 + $1! } / Double(ours.count)
            n += 1
            maxDiff = max(maxDiff, abs(diff))
            sum += diff
        }
        return n == 0 ? nil : PriceCheck(compared: n, maxDiff: maxDiff, meanDiff: sum / Double(n))
    }
}

/// Your exact price for evcc: its Energinet spot price plus your own tariffs from Eloverblik, your supplier's
/// add-on and VAT, as a formula evcc runs for every quarter. evcc's `price` is the spot price in kr per kWh
/// without VAT. The formula works out Danish time itself, so it is right whatever time zone evcc runs in.
enum EvccPrices {
    static func ready(_ setup: PriceSetup) -> Bool { !setup.schedule().isEmpty }

    static func formula(_ setup: PriceSetup, now: Date = .now) -> String {
        let pieces = setup.schedule().pieces(from: now)
        let hourly = pieces.allSatisfy { p in (0..<96).allSatisfy { p.quarters[$0] == p.quarters[$0 - $0 % 4] } }
        func values(_ q: [Double]) -> String {
            (hourly ? (0..<24).map { q[$0 * 4] } : q).map { plainNumber($0, 5) }.joined(separator: ", ")
        }
        let index = hourly ? "g[q/4]" : "g[q]"
        var lines = [
            "// Strøm+: spot + your tariffs (Eloverblik) + VAT + supplier add-on, per Danish quarter",
            "u := ts.UTC()",
            "s := time.Date(u.Year(), 3, 31, 1, 0, 0, 0, time.UTC)",
            "s = s.AddDate(0, 0, -int(s.Weekday()))",
            "e := time.Date(u.Year(), 10, 31, 1, 0, 0, 0, time.UTC)",
            "e = e.AddDate(0, 0, -int(e.Weekday()))",
            "l := u.Add(time.Hour)",
            "if !u.Before(s) && u.Before(e) { l = u.Add(2 * time.Hour) }",
            "q := l.Hour()*4 + l.Minute()/15",
            "g := []float64{\(values(pieces[0].quarters))}",
        ]
        for p in pieces.dropFirst() {
            lines.append("if u.Unix() >= \(Int(p.from.timeIntervalSince1970)) { g = []float64{\(values(p.quarters))} }")
        }
        lines.append("(price + \(index)) * \(plainNumber(PriceSetup.vat, 2)) + \(plainNumber(setup.supplierOrePerKWh / 100, 4))")
        return lines.joined(separator: "\n")
    }

    /// The whole block for evcc.yaml.
    static func yaml(_ setup: PriceSetup, now: Date = .now) -> String {
        var out = ["tariffs:", "  currency: DKK", "  grid:", "    type: template", "    template: energinet-price",
                   "    region: \(setup.area.rawValue.lowercased())", "    formula: |"]
        out += formula(setup, now: now).split(separator: "\n", omittingEmptySubsequences: false).map { "      " + $0 }
        return out.joined(separator: "\n") + "\n"
    }

    /// The formula's tariffs stop being right when the grid company's next price change is not in it yet.
    static func goodUntil(_ setup: PriceSetup, now: Date = .now) -> Date? {
        guard let end = setup.tariffs.compactMap(\.validTo).filter({ $0 > now }).min() else { return nil }
        return setup.tariffs.contains { $0.validFrom >= end } ? nil : end
    }
}

/// The Energi Data Service add-on for Home Assistant adds the spot price and the tariffs itself, then VAT.
/// What it can't know is your supplier's add-on: it goes in its "additional costs" template, without VAT.
enum EdsSetup {
    static func template(_ setup: PriceSetup) -> String { "{{ \(plainNumber(setup.supplierOrePerKWh / 100 / PriceSetup.vat, 4)) }}" }
}

/// A meter total read from Home Assistant: a cumulative kWh counter at a moment.
struct Reading: Hashable {
    var at: Date
    var kWh: Double
}

/// Today so far, from your own meter reader.
struct TodaySoFar: Hashable {
    var kWh: Double
    var cost: Double
    var perSlot: [Slot: Double]
    var averagePrice: Double? { kWh > 0.05 ? cost / kWh : nil }
}

enum MeterReadings {
    /// kWh per quarter between two moments from a cumulative counter. Each step between two readings is
    /// spread over the time between them. A counter that goes back (a reset) starts again from its new value.
    static func perSlot(_ readings: [Reading], from: Date, to: Date) -> [Slot: Double] {
        var out: [Slot: Double] = [:]
        let sorted = readings.sorted { $0.at < $1.at }
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            var delta = b.kWh - a.kWh
            if delta < 0 { delta = b.kWh < 1_000 ? b.kWh : 0 }
            guard delta > 0 else { continue }
            let span = b.at.timeIntervalSince(a.at)
            guard span > 0 else { continue }
            let start = max(a.at, from), end = min(b.at, to)
            guard start < end else { continue }
            var s = Time.slot(start)
            while Time.date(s) < end {
                let lo = max(Time.date(s), start), hi = min(Time.date(s + 1), end)
                let part = hi.timeIntervalSince(lo)
                if part > 0 { out[s, default: 0] += delta * part / span }
                s += 1
            }
        }
        return out
    }

    static func today(_ readings: [Reading], now: Date, price: (Slot) -> Double?) -> TodaySoFar {
        let slots = perSlot(readings, from: Time.startOfDay(now), to: now)
        var cost = 0.0, priced = 0.0
        for (s, k) in slots { if let p = price(s) { cost += k * p; priced += k } }
        let kWh = slots.values.reduce(0, +)
        // Quarters without a price yet (very rare) count at the average of the rest.
        if priced > 0, kWh > priced { cost *= kWh / priced }
        return TodaySoFar(kWh: kWh, cost: cost, perSlot: slots)
    }

    static func kWh(_ value: Double, unit: String?) -> Double? {
        switch unit?.trimmingCharacters(in: .whitespaces) {
        case "kWh": value
        case "Wh": value / 1000
        case "MWh": value * 1000
        default: nil
        }
    }

    static func kW(_ value: Double, unit: String?) -> Double? {
        switch unit?.trimmingCharacters(in: .whitespaces) {
        case "W": value / 1000
        case "kW": value
        case "MW": value * 1000
        default: nil
        }
    }
}

/// A finished charge as evcc saved it.
struct EvccSession: Hashable {
    var start: Date
    var end: Date
    var kWh: Double
    var vehicle: String?
    /// Time the car actually took power, in minutes, when evcc knows it.
    var chargeMinutes: Int?
    /// What evcc itself thinks it cost, with the tariff evcc was given.
    var price: Double?
}

/// A charging plan evcc made: the stretches it will charge in.
struct EvccPlan: Hashable {
    var slots: [Rate]

    /// Strøm+'s price of the plan for `kWh` at `kW`, filling the plan's stretches in order.
    func cost(kWh: Double, kW: Double, price: (Slot) -> Double?) -> Double? {
        var left = kWh, cost = 0.0
        for r in slots.sorted(by: { $0.start < $1.start }) {
            for s in Time.slots(r.start, r.end) {
                if left <= 1e-9 { return cost }
                guard let p = price(s) else { return nil }
                let k = min(left, kW / 4)
                cost += k * p
                left -= k
            }
        }
        return cost
    }

    var start: Date? { slots.map(\.start).min() }
    var end: Date? { slots.map(\.end).max() }
}

enum EvccCharges {
    /// A charge priced by Strøm+. The kWh are evcc's. They are spread over the quarters the meter shows the car
    /// charging (use above the house's usual level), or over the charging time when the meter has no data yet.
    static func session(_ s: EvccSession, usage: (Slot) -> Double?, price: (Slot) -> Double?) -> ChargeSession? {
        guard s.kWh >= 0.05 else { return nil }
        let window = Array(Time.slots(s.start, s.end))
        guard !window.isEmpty else { return nil }
        let use = window.map(usage)
        let weights: [Double]
        if use.compactMap({ $0 }).count >= window.count * 3 / 4 {
            let known = use.compactMap { $0 }.sorted()
            let base = known[known.count / 5]
            weights = use.map { max(0, ($0 ?? base) - base) }
        } else {
            let n = min(window.count, max(1, Int((Double(s.chargeMinutes ?? window.count * 15) / 15).rounded(.up))))
            weights = window.indices.map { $0 < n ? 1 : 0 }
        }
        let total = weights.reduce(0, +)
        guard total > 0 else { return nil }
        let kWh = weights.map { $0 / total * s.kWh }
        var cost = 0.0
        for (i, k) in kWh.enumerated() where k > 0 {
            guard let p = price(window[i]) else { return nil }
            cost += k * p
        }
        let active = kWh.indices.filter { kWh[$0] > 1e-6 }
        guard let firstIndex = active.first, let lastIndex = active.last else { return nil }
        let first = window[firstIndex]
        let profile = Array(kWh[firstIndex...lastIndex])
        // Same charge at the cheapest start within 12 hours of when it began.
        var bestStart = first, bestCost = cost
        for shift in 1...48 {
            var c = 0.0, ok = true
            for (k, v) in profile.enumerated() {
                guard let p = price(first + shift + k) else { ok = false; break }
                c += v * p
            }
            if ok, c < bestCost - 0.005 { bestCost = c; bestStart = first + shift }
        }
        return ChargeSession(start: first, end: window[lastIndex] + 1, kWh: s.kWh, cost: cost,
                             bestStart: bestStart, bestCost: bestCost, vehicle: s.vehicle, exact: true)
    }

    /// evcc's charges, and the meter's where evcc has none at the same time.
    static func merge(_ meter: [ChargeSession], _ evcc: [ChargeSession]) -> [ChargeSession] {
        let kept = meter.filter { m in !evcc.contains { e in m.start < e.end + 2 && e.start < m.end + 2 } }
        return (kept + evcc).sorted { $0.start > $1.start }
    }
}

/// "Start it at the cheap time" through Home Assistant: one automation per appliance that Strøm+ rewrites each
/// time you plan. It fires once, at the planned minute on the planned day, in Home Assistant's own time zone.
enum HaAutomation {
    static func id(_ applianceID: String) -> String {
        "stromplus_" + String(applianceID.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(24))
    }

    /// The action that starts an entity: buttons are pressed, everything else is turned on.
    static func action(_ entity: String) -> String {
        entity.hasPrefix("button.") || entity.hasPrefix("input_button.")
            ? String(entity.prefix { $0 != "." }) + ".press" : "homeassistant.turn_on"
    }

    struct Config: Hashable {
        var alias, description, at, date, action, entity: String
    }

    static func config(name: String, entity: String, start: Date, zone: TimeZone) -> Config {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: start)
        return Config(alias: "Strøm+: \(name)",
                      description: "Planned by Strøm+ for the cheapest time. Strøm+ changes it when you plan again.",
                      at: String(format: "%02d:%02d:00", c.hour ?? 0, c.minute ?? 0),
                      date: String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0),
                      action: action(entity), entity: entity)
    }

    /// The same automation as YAML, for pasting by hand when Strøm+ can't write it.
    static func yaml(_ c: Config) -> String {
        """
        alias: "\(c.alias)"
        description: "\(c.description)"
        mode: single
        triggers:
          - trigger: time
            at: "\(c.at)"
        conditions:
          - condition: template
            value_template: "{{ now().date() | string == '\(c.date)' }}"
        actions:
          - action: \(c.action)
            target:
              entity_id: \(c.entity)

        """
    }
}

/// Numbers as plain text with a dot and no trailing zeros, the way YAML and Go read them.
func plainNumber(_ v: Double, _ decimals: Int) -> String {
    let f = pow(10, Double(decimals))
    var s = String(format: "%.\(decimals)f", (v * f).rounded() / f)
    if s.contains(".") { while s.hasSuffix("0") { s.removeLast() }; if s.hasSuffix(".") { s.removeLast() } }
    return s == "-0" ? "0" : s
}
