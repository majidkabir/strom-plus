import Foundation

/// Sample data for trying the app (and for App Review), or for screenshots: launch with `-demo YES -screen <name>`.
/// In demo mode nothing touches the network, the Keychain or the cache.
enum Demo {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "demo") }
    static func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: "demo") }
    /// Started by the screenshot workflow (a launch argument), so no sample-data banner.
    static var screenshots: Bool { UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["demo"] != nil }
    static let screen = UserDefaults.standard.string(forKey: "screen") ?? "now"
    /// A card id to scroll to, for screenshots of long pages.
    static let section = UserDefaults.standard.string(forKey: "section")
    /// A pretend time for screenshots, in hours since today's midnight (30.5 = tomorrow 06:30).
    static let clock = UserDefaults.standard.string(forKey: "clock").flatMap { Double($0) }
    static func now(_ real: Date) -> Date {
        guard screenshots, let clock else { return real }
        return Time.startOfDay(real).addingTimeInterval(clock * 3600)
    }
    /// Pictures of the Home Assistant and evcc features (`-smart YES`): sample devices, nothing contacted.
    static var smart: Bool { screenshots && UserDefaults.standard.bool(forKey: "smart") }
    /// Recording an App Store preview (`-video YES`): things move and play by themselves.
    static var video: Bool { screenshots && UserDefaults.standard.bool(forKey: "video") }
    /// A home that already has panels (`-demoOwn YES`): BBR lists a plant, 12 panels on the west side.
    static var ownPanels: Bool { isOn && UserDefaults.standard.bool(forKey: "demoOwn") }
    /// The time of day a day's picture opens on (hours since midnight), for screenshots.
    static let hour = UserDefaults.standard.string(forKey: "hour").flatMap { Double($0) }

    /// Same numbers on every run.
    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func chance(_ p: Double) -> Bool { next() < p }
    }

    @MainActor static func fill(_ store: DataStore) {
        var rng = Random(state: 42)
        let today = Time.startOfDay(.now)
        let from = Time.addDays(-DataStore.historyDays, to: today)
        let priceEnd = Time.addDays(2, to: today)

        // Prices: cheap nights, a solar dip at noon, an evening peak; windy days are cheaper.
        var spot: [Slot: Double] = [:]
        var day = from
        while day < priceEnd {
            let month = Time.calendar.component(.month, from: day)
            let seasons: [Double] = [1.25, 1.15, 0.95, 0.8, 0.65, 0.6, 0.6, 0.7, 0.85, 1.0, 1.15, 1.3]
            let season: Double = seasons[max(0, min(11, month - 1))]
            let wind = 0.45 + rng.next() * 1.1
            let next = Time.addDays(1, to: day)
            for s in Time.slots(day, next) {
                let h = Double(Time.quarterOfDay(s)) / 4
                var shape = 1.0
                shape += 0.35 * bump(h, 8, 1.3)
                shape += 0.75 * bump(h, 18.5, 1.7)
                shape -= 0.30 * bump(h, 3.5, 2.2)
                let solar: Double = season < 0.9 ? 0.45 : 0.2
                shape -= solar * bump(h, 13, 2.0)
                let noise: Double = (rng.next() - 0.5) * 60
                let value: Double = 780 * season * wind * shape + noise
                spot[s] = max(-40, value)
            }
            day = next
        }

        // Usage until the end of yesterday, like DataHub.
        var usage: [Slot: Double] = [:]
        day = from
        while day < today {
            let next = Time.addDays(1, to: day)
            let weekday = Time.calendar.component(.weekday, from: day)
            // Mostly well timed, with a few habits left to fix: one evening charge a week,
            // the dishwasher often right after dinner, laundry at the evening peak.
            let evEvening = weekday == 3 && rng.chance(0.45)
            let evNight = [5, 7].contains(weekday) && rng.chance(0.85)
            let dishwasher = rng.chance(0.75)
            let dishwasherAt = rng.chance(0.55) ? 23.0 : 19.75
            let laundry = rng.chance(0.35)
            let laundryAt = rng.chance(0.5) ? 12.0 : 18.0
            let cooking = rng.chance(0.85)
            for s in Time.slots(day, next) {
                let h = Double(Time.quarterOfDay(s)) / 4
                var kW = 0.28 + rng.next() * 0.12
                if h >= 6.5 && h < 8 { kW += 0.6 + rng.next() * 0.5 }
                if h >= 19 && h < 23 { kW += 0.35 + rng.next() * 0.3 }
                if cooking && h >= 17.25 && h < 18.5 { kW += 1.8 + rng.next() * 0.8 }
                if dishwasher && h >= dishwasherAt && h < dishwasherAt + 1.5 { kW += 1.4 }
                if laundry && h >= laundryAt && h < laundryAt + 2 { kW += 1.0 + rng.next() * 0.4 }
                if evEvening && h >= 17.5 && h < 21 { kW += 11 }
                if evNight && h >= 1 && h < 4.5 { kW += 11 }
                usage[s] = kW / 4
            }
            day = next
        }

        let all = Time.calendar.date(from: DateComponents(year: 2020, month: 1, day: 1))!
        let night = [Double](repeating: 0.13, count: 24)
        var grid = night
        for h in 6..<17 { grid[h] = 0.39 }
        for h in 17..<21 { grid[h] = 1.17 }
        for h in 21..<24 { grid[h] = 0.39 }
        func quarters(_ hours: [Double]) -> [Double] { (0..<96).map { hours[$0 / 4] } }
        let setup = PriceSetup(
            area: .dk2, supplierOrePerKWh: 2.5, supplierMonthly: 29,
            tariffs: [
                Tariff(name: "Nettarif C time", owner: "Radius Elnet A/S", validFrom: all, validTo: nil, quarters: quarters(grid)),
                Tariff(name: "Transmissions nettarif", owner: "Energinet", validFrom: all, validTo: nil, quarters: Array(repeating: 0.043, count: 96)),
                Tariff(name: "Systemtarif", owner: "Energinet", validFrom: all, validTo: nil, quarters: Array(repeating: 0.072, count: 96)),
                Tariff(name: "Elafgift", owner: "Skatteministeriet", validFrom: all, validTo: nil, quarters: Array(repeating: 0.008, count: 96)),
            ],
            gridMonthlyExVAT: 47.2)
        let meter = Eloverblik.MeteringPoint(id: "571313100000123456", type: "E17", address: "Demovej 12",
                                             postcode: "2650", city: "Hvidovre", supplier: "Strømlinet A/S",
                                             gridOperator: "Radius Elnet A/S")
        store.load(demoUsage: usage, spot: spot, setup: setup, meter: meter)
    }

    private static func bump(_ x: Double, _ centre: Double, _ width: Double) -> Double {
        let d = (x - centre) / width
        return exp(-d * d)
    }
}
