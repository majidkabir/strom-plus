import Foundation
import CoreLocation

/// "What would solar panels have saved me?" Your own past year, quarter by quarter, with panels on your roof:
/// the sun that really shone on your home (Open-Meteo's archive), turned into power by the panels you describe,
/// used at once where it meets your use, and the rest sold.
///
/// Danish rules since 1 January 2024 (instant settlement, "øjebliksafregning"): you only save on power used in
/// the same moment it is made. Strøm+ checks every 15 minutes. Surplus is paid the spot price minus the buyer's
/// fee; when that is below zero the surplus is assumed switched off (it neither earns nor costs).
/// Panels that face the same way at the same tilt (one roof side, say).
struct PanelGroup: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var panels = 12
    /// Peak power of one panel, in watts.
    var wattPeak = 420.0
    /// Degrees from south: −90 east, 0 south, 90 west, ±180 north.
    var azimuth = 0.0
    /// 0 flat, 90 upright.
    var tilt = 35.0

    var kWp: Double { Double(panels) * wattPeak / 1000 }
}

struct SolarSetup: Codable, Equatable, Sendable {
    /// One group per way the panels face; at least one.
    var groups = [PanelGroup()]
    /// Cables, inverter, dirt, mismatch: the part of the DC power that never reaches the house.
    var losses = 0.14
    /// What the buyer of your surplus keeps per kWh, in øre.
    var saleFeeOre = 0.0
    var latitude: Double?
    var longitude: Double?
    /// How the panels were chosen. `.roof`: from the measured roof, `plan` panels on each side (the roof's own
    /// suggestion until you change a count). `.manual`: the groups as you set them (direction, tilt, size).
    var mode = Mode.roof
    /// Roof mode: panels on each side of the roof, by side key. Nil: follow the roof's suggestion.
    var plan: [String: Int]?

    enum Mode: String, Codable, Sendable { case roof, manual }

    var kWp: Double { groups.reduce(0) { $0 + $1.kWp } }
    var panels: Int { groups.reduce(0) { $0 + $1.panels } }
    var hasPlace: Bool { latitude != nil && longitude != nil }

    init() {}

    private enum Keys: String, CodingKey {
        case groups, losses, saleFeeOre, latitude, longitude, mode, plan
        // Before groups: one way only.
        case panels, wattPeak, azimuth, tilt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let g = try c.decodeIfPresent([PanelGroup].self, forKey: .groups), !g.isEmpty {
            groups = g
        } else {
            var g = PanelGroup()
            g.panels = try c.decodeIfPresent(Int.self, forKey: .panels) ?? g.panels
            g.wattPeak = try c.decodeIfPresent(Double.self, forKey: .wattPeak) ?? g.wattPeak
            g.azimuth = try c.decodeIfPresent(Double.self, forKey: .azimuth) ?? g.azimuth
            g.tilt = try c.decodeIfPresent(Double.self, forKey: .tilt) ?? g.tilt
            groups = [g]
        }
        losses = try c.decodeIfPresent(Double.self, forKey: .losses) ?? losses
        saleFeeOre = try c.decodeIfPresent(Double.self, forKey: .saleFeeOre) ?? saleFeeOre
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        plan = try c.decodeIfPresent([String: Int].self, forKey: .plan)
        if let m = try c.decodeIfPresent(Mode.self, forKey: .mode) {
            mode = m
        } else {
            // Saved before modes: panels you changed by hand stay as they are; the untouched default follows the roof.
            let d = PanelGroup()
            let untouched = groups.count == 1 && groups[0].panels == d.panels && groups[0].wattPeak == d.wattPeak
                && groups[0].azimuth == d.azimuth && groups[0].tilt == d.tilt
            mode = untouched ? .roof : .manual
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(groups, forKey: .groups)
        try c.encode(losses, forKey: .losses)
        try c.encode(saleFeeOre, forKey: .saleFeeOre)
        try c.encodeIfPresent(latitude, forKey: .latitude)
        try c.encodeIfPresent(longitude, forKey: .longitude)
        try c.encode(mode, forKey: .mode)
        try c.encodeIfPresent(plan, forKey: .plan)
    }

    private static let key = "solar.setup"

    /// Demo mode: 8 panels south and 6 west, like many Danish houses.
    static var demo: SolarSetup {
        var s = SolarSetup()
        var west = PanelGroup(); west.panels = 6; west.azimuth = 90; west.tilt = 30
        s.groups[0].panels = 8
        s.groups.append(west)
        return s
    }

    static func load() -> SolarSetup {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(SolarSetup.self, from: data) else { return SolarSetup() }
        return s
    }

    func save() {
        guard !Demo.isOn, let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

// MARK: - The sun

/// Hourly sunshine at one place, averaged over each hour (Open-Meteo's convention).
struct SunData: Codable, Sendable {
    var latitude: Double
    var longitude: Double
    /// Hours since 1970 UTC at which the first hour starts.
    var firstHour: Int
    /// W/m²: global horizontal, diffuse horizontal, direct normal. °C: air at 2 m. `missing` where unknown
    /// (not NaN: JSON can't hold it).
    var ghi: [Double]
    var dhi: [Double]
    var dni: [Double]
    var temp: [Double]

    static let missing = -999.0
    var count: Int { ghi.count }
    func index(hourStarting date: Date) -> Int? {
        let i = Int(floor(date.timeIntervalSince1970 / 3600)) - firstHour
        return i >= 0 && i < count && ghi[i] > Self.missing + 1 ? i : nil
    }
    func covers(_ from: Date, _ to: Date) -> Bool {
        guard let a = index(hourStarting: from) else { return false }
        let last = Int(floor(to.timeIntervalSince1970 / 3600)) - 1 - firstHour
        return a >= 0 && last < count && last >= 0 && ghi[last] > Self.missing + 1
    }
    func samePlace(_ lat: Double, _ lon: Double) -> Bool {
        abs(latitude - lat) < 0.01 && abs(longitude - lon) < 0.01
    }
}

/// Where the sun stands: the NOAA solar position equations.
enum SunPosition {
    /// Zenith angle and azimuth (radians; azimuth from south, west positive) at a moment and place.
    static func at(_ t: Date, lat: Double, lon: Double) -> (zenith: Double, azimuth: Double) {
        let rad = Double.pi / 180
        let jd = t.timeIntervalSince1970 / 86400 + 2440587.5
        let T = (jd - 2451545) / 36525
        let L0 = (280.46646 + T * (36000.76983 + T * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let M = 357.52911 + T * (35999.05029 - 0.0001537 * T)
        let e = 0.016708634 - T * (0.000042037 + 0.0000001267 * T)
        let C = sin(M * rad) * (1.914602 - T * (0.004817 + 0.000014 * T)) + sin(2 * M * rad) * (0.019993 - 0.000101 * T)
            + sin(3 * M * rad) * 0.000289
        let omega = 125.04 - 1934.136 * T
        let lambda = L0 + C - 0.00569 - 0.00478 * sin(omega * rad)
        let eps0 = 23 + (26 + (21.448 - T * (46.815 + T * (0.00059 - T * 0.001813))) / 60) / 60
        let eps = eps0 + 0.00256 * cos(omega * rad)
        let dec = asin(sin(eps * rad) * sin(lambda * rad))
        let y = pow(tan(eps * rad / 2), 2)
        let eot = 4 / rad * (y * sin(2 * L0 * rad) - 2 * e * sin(M * rad) + 4 * e * y * sin(M * rad) * cos(2 * L0 * rad)
            - 0.5 * y * y * sin(4 * L0 * rad) - 1.25 * e * e * sin(2 * M * rad))
        let seconds = t.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400)
        let minutes = (seconds < 0 ? seconds + 86400 : seconds) / 60
        let ha = ((minutes + eot + 4 * lon) / 4 - 180) * rad
        let cz = sin(lat * rad) * sin(dec) + cos(lat * rad) * cos(dec) * cos(ha)
        let zenith = acos(max(-1, min(1, cz)))
        let azimuth = atan2(sin(ha), cos(ha) * sin(lat * rad) - tan(dec) * cos(lat * rad))
        return (zenith, azimuth)
    }
}

/// The sun's place in the middle of each hour of a SunData, worked out once and shared by every panel direction.
struct SunGeometry: Sendable {
    var cosZenith: [Double]
    var sinZenith: [Double]
    var azimuth: [Double]

    init(_ sun: SunData) {
        let n = sun.count
        cosZenith = .init(repeating: 0, count: n); sinZenith = cosZenith; azimuth = cosZenith
        for i in 0..<n {
            let mid = Date(timeIntervalSince1970: TimeInterval(sun.firstHour + i) * 3600 + 1800)
            let p = SunPosition.at(mid, lat: sun.latitude, lon: sun.longitude)
            cosZenith[i] = cos(p.zenith); sinZenith[i] = sin(p.zenith); azimuth[i] = p.azimuth
        }
    }
}

enum Solar {
    /// Ground reflection, as Open-Meteo assumes.
    static let albedo = 0.2
    /// Crystalline silicon: power drops 0.4 % per °C above 25 °C in the cell; the cell runs NOCT 45 °C at 800 W/m².
    static let tempCoefficient = -0.004
    static let noct = 45.0

    /// Sunlight on the panel's face (W/m²): direct beam at its angle, diffuse sky (isotropic) and ground reflection.
    static func onPanel(_ sun: SunData, _ geo: SunGeometry, _ i: Int, tilt: Double, azimuth: Double) -> Double {
        let b = tilt * .pi / 180, g = azimuth * .pi / 180
        let cz = geo.cosZenith[i]
        let cosI = cz * cos(b) + geo.sinZenith[i] * sin(b) * cos(geo.azimuth[i] - g)
        let beam = cz > 0 ? sun.dni[i] * max(0, cosI) : 0
        return beam + sun.dhi[i] * (1 + cos(b)) / 2 + sun.ghi[i] * albedo * (1 - cos(b)) / 2
    }

    /// Turns one group to another direction (for "which way should they face?").
    struct Move: Sendable { var group: Int; var azimuth: Double }

    /// kWh each group delivers to the house in hour `i`.
    static func groupEnergy(_ sun: SunData, _ geo: SunGeometry, _ i: Int, _ s: SolarSetup, move: Move? = nil) -> [Double] {
        let t = sun.temp[i] > SunData.missing + 1 ? sun.temp[i] : 10
        return s.groups.enumerated().map { k, p in
            let az = move?.group == k ? move!.azimuth : p.azimuth
            let g = onPanel(sun, geo, i, tilt: p.tilt, azimuth: az)
            guard g > 0 else { return 0 }
            let cell = t + g * (noct - 20) / 800
            let warm = max(0.5, 1 + tempCoefficient * (cell - 25))
            return p.kWp * g / 1000 * warm * (1 - s.losses)
        }
    }

    /// kWh all the panels deliver to the house in hour `i`.
    static func energy(_ sun: SunData, _ geo: SunGeometry, _ i: Int, _ s: SolarSetup, move: Move? = nil) -> Double {
        groupEnergy(sun, geo, i, s, move: move).reduce(0, +)
    }

    // MARK: Your days

    /// One past day, quarter by quarter.
    struct DayInput: Sendable {
        var day: Date
        var first: Slot
        var use: [Double]
        /// Full price of a kWh (what using your own power saves).
        var price: [Double]
        /// Spot price in kr/kWh without VAT (what a sold kWh earns before the buyer's fee).
        var spot: [Double]
        var level: [Level]
    }

    @MainActor
    static func inputs(_ store: DataStore, from: Date, to: Date) -> [DayInput] {
        var out: [DayInput] = []
        var day = Time.startOfDay(from)
        while day < to {
            let next = Time.addDays(1, to: day)
            let slots = Array(Time.slots(day, next))
            defer { day = next }
            guard slots.count >= 92, let scale = store.day(slots[0])?.scale else { continue }
            var use: [Double] = [], price: [Double] = [], spot: [Double] = [], level: [Level] = []
            var complete = true
            for s in slots {
                guard let u = store.usage[s], let p = store.price(s), let sp = store.spot[s] else { complete = false; break }
                use.append(u); price.append(p); spot.append(sp / 1000); level.append(scale.level(p))
            }
            if complete { out.append(DayInput(day: day, first: slots[0], use: use, price: price, spot: spot, level: level)) }
        }
        return out
    }

    struct Totals: Sendable, Hashable {
        var days = 0
        var used = 0.0
        var produced = 0.0
        var selfUsed = 0.0
        var sold = 0.0
        var costBefore = 0.0
        var saved = 0.0
        var earned = 0.0
        var gain: Double { saved + earned }
        static func + (a: Totals, b: Totals) -> Totals {
            Totals(days: a.days + b.days, used: a.used + b.used, produced: a.produced + b.produced,
                   selfUsed: a.selfUsed + b.selfUsed, sold: a.sold + b.sold, costBefore: a.costBefore + b.costBefore,
                   saved: a.saved + b.saved, earned: a.earned + b.earned)
        }
    }

    struct Month: Sendable, Identifiable, Hashable {
        var month: Date
        var t: Totals
        var id: Date { month }
    }

    /// One day's totals; with `hourly`, also its hours for the chart.
    static func run(_ d: DayInput, _ sun: SunData, _ geo: SunGeometry, _ s: SolarSetup,
                    move: Move? = nil) -> Totals? {
        var t = Totals(days: 1)
        var hourEnergy: [Int: Double] = [:]
        for (q, u) in d.use.enumerated() {
            let start = Time.date(d.first + q)
            guard let i = sun.index(hourStarting: start) else { return nil }
            let e: Double
            if let cached = hourEnergy[i] { e = cached } else {
                e = energy(sun, geo, i, s, move: move); hourEnergy[i] = e
            }
            let pv = e / 4
            let own = min(u, pv), surplus = pv - own
            let sale = d.spot[q] - s.saleFeeOre / 100
            t.used += u; t.produced += pv; t.selfUsed += own
            t.costBefore += u * d.price[q]
            t.saved += own * d.price[q]
            if sale > 0 { t.sold += surplus; t.earned += surplus * sale }
        }
        return t
    }

    /// A day hour by hour: what the panels cover at once (checked per quarter), what's left, and the surplus.
    struct Hours: Sendable {
        var starts: [Date] = []
        var use: [Double] = []
        var produced: [Double] = []
        /// What each group made, per hour.
        var producedBy: [[Double]] = []
        var selfUsed: [Double] = []
        var price: [Double] = []
        var level: [Level] = []
        var energy: [EnergyHour] = []
        var saved = 0.0
        var earned = 0.0
    }

    static func hours(_ d: DayInput, _ sun: SunData, _ geo: SunGeometry, _ s: SolarSetup) -> Hours? {
        var h = Hours()
        h.producedBy = Array(repeating: [], count: s.groups.count)
        var q = 0
        while q < d.use.count {
            let start = Time.date(d.first + q)
            guard let i = sun.index(hourStarting: start) else { return nil }
            let by = groupEnergy(sun, geo, i, s)
            let pv = by.reduce(0, +) / 4
            var u = 0.0, own = 0.0, cost = 0.0, plain = 0.0, left = 0.0
            var paid = 0.0, paidValue = 0.0, free = 0.0, n = 0
            for k in q..<min(q + 4, d.use.count) {
                let o = min(d.use[k], pv), surplus = pv - o
                u += d.use[k]; own += o; left += d.use[k] - o
                cost += (d.use[k] - o) * d.price[k]; plain += d.price[k]; n += 1
                h.saved += o * d.price[k]
                let sale = d.spot[k] - s.saleFeeOre / 100
                if sale > 0 { paid += surplus; paidValue += surplus * sale; h.earned += surplus * sale } else { free += surplus }
            }
            // The price a battery would save: weighted by the use still left, as that is what it covers.
            let price = left > 0.0001 ? cost / left : plain / Double(n)
            h.starts.append(start); h.use.append(u); h.produced.append(pv * Double(n)); h.selfUsed.append(own)
            for k in by.indices { h.producedBy[k].append(by[k] / 4 * Double(n)) }
            h.price.append(price); h.level.append(d.level[q])
            h.energy.append(EnergyHour(load: left, price: price, paidSurplus: paid, sale: paid > 0 ? paidValue / paid : 0, freeSurplus: free))
            q += 4
        }
        return h
    }

    /// A day with panels (and a battery, if any), for the chart.
    struct Day: Sendable, Identifiable {
        var day: Date
        var h: Hours
        var battery: BatteryPlan?
        var id: Date { day }
        var totalProduced: Double { h.produced.reduce(0, +) }
        var totalSelf: Double { h.selfUsed.reduce(0, +) }
        var fromBattery: Double { battery?.toHome.reduce(0, +) ?? 0 }
        var stored: Double { battery?.fromSun.reduce(0, +) ?? 0 }
        var gain: Double { h.saved + h.earned + (battery?.gain ?? 0) }
    }

    static func day(_ d: DayInput, _ sun: SunData, _ geo: SunGeometry, _ s: SolarSetup, battery: BatterySpec?) -> Day? {
        guard let h = hours(d, sun, geo, s) else { return nil }
        return Day(day: d.day, h: h, battery: battery.map { Battery.plan(h.energy, $0) })
    }

    // MARK: The study

    /// What a battery adds a year, for one size: next to the panels, and on its own (grid charging only).
    struct BatteryGain: Sendable, Hashable {
        var size: Double
        var withPanels: Double
        var alone: Double
    }

    struct Study: Sendable {
        var setup: SolarSetup
        var months: [Month]
        var total: Totals
        /// Gain a year for panels facing each way, at the chosen tilt.
        var directions: [(azimuth: Double, gain: Double)]
        /// The day the panels made the most.
        var sunniest: Int?
        /// The chosen battery next to the panels: kr a year, kWh a year stored from the sun and given to the home.
        var battery: BatterySpec?
        var batteryPerYear = 0.0
        var storedPerYear = 0.0
        var fromBatteryPerYear = 0.0
        var batteryCurve: [BatteryGain] = []

        var panelsPerYear: Double { total.days > 0 ? total.gain / Double(total.days) * 365 : 0 }
        var perYear: Double { panelsPerYear + batteryPerYear }
        var producedPerYear: Double { total.days > 0 ? total.produced / Double(total.days) * 365 : 0 }
    }

    static let directionSet: [Double] = [-180, -135, -90, -45, 0, 45, 90, 135]
    static let batterySizes: [Double] = [2.5, 5, 7.5, 10, 12.5, 15]

    /// `focus`: the group the direction compass turns.
    /// `full: false` leaves out the direction compass and the battery curve (the slow part), for a quick first answer.
    static func study(_ days: [DayInput], _ sun: SunData, _ s: SolarSetup, focus: Int, battery: BatterySpec?, kW: Double, roundTrip: Double,
                      full: Bool = true) -> Study {
        let geo = SunGeometry(sun)
        var byMonth: [Date: Totals] = [:]
        var total = Totals()
        var best = 0.0, sunniest: Int?
        var hourly: [Hours] = []
        for (k, d) in days.enumerated() {
            guard let t = run(d, sun, geo, s), let h = hours(d, sun, geo, s) else { continue }
            let m = Time.calendar.dateInterval(of: .month, for: d.day)?.start ?? d.day
            byMonth[m] = (byMonth[m] ?? Totals()) + t
            total = total + t
            hourly.append(h)
            if t.produced > best { best = t.produced; sunniest = k }
        }
        let days365 = Double(total.days)
        func perYear(_ x: Double) -> Double { days365 > 0 ? x / days365 * 365 : 0 }

        // Directions, and battery sizes with and without panels, side by side on all cores.
        let jobs = full ? directionSet.count + batterySizes.count : 0
        var results = [Double](repeating: 0, count: jobs), alone = [Double](repeating: 0, count: jobs)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: jobs) { j in
            if j < directionSet.count {
                var g = Totals()
                let move = Move(group: min(focus, s.groups.count - 1), azimuth: directionSet[j])
                for d in days { if let t = run(d, sun, geo, s, move: move) { g = g + t } }
                let v = g.days > 0 ? g.gain / Double(g.days) * 365 : 0
                lock.lock(); results[j] = v; lock.unlock()
            } else {
                let spec = BatterySpec(kWh: batterySizes[j - directionSet.count], kW: kW, roundTrip: roundTrip)
                var with = 0.0, without = 0.0
                for h in hourly {
                    with += Battery.plan(h.energy, spec).gain
                    // Without panels all use is load and nothing is left over.
                    let plain = zip(h.use, h.energy).map { EnergyHour(load: $0, price: $1.price, paidSurplus: 0, sale: 0, freeSurplus: 0) }
                    without += Battery.plan(plain, spec).gain
                }
                let (w, a) = (days365 > 0 ? with / days365 * 365 : 0, days365 > 0 ? without / days365 * 365 : 0)
                lock.lock(); results[j] = w; alone[j] = a; lock.unlock()
            }
        }
        var study = Study(setup: s, months: byMonth.map { Month(month: $0.key, t: $0.value) }.sorted { $0.month < $1.month },
                          total: total, directions: full ? zip(directionSet, results).map { ($0, $1) } : [], sunniest: sunniest)
        if full {
            study.batteryCurve = batterySizes.enumerated().map { k, size in
                BatteryGain(size: size, withPanels: results[directionSet.count + k], alone: alone[directionSet.count + k])
            }
        }
        if let battery, battery.kWh > 0 {
            var gain = 0.0, stored = 0.0, given = 0.0
            for h in hourly {
                let p = Battery.plan(h.energy, battery)
                gain += p.gain; stored += p.fromSun.reduce(0, +); given += p.toHome.reduce(0, +)
            }
            study.battery = battery
            study.batteryPerYear = perYear(gain)
            study.storedPerYear = perYear(stored)
            study.fromBatteryPerYear = perYear(given)
        }
        return study
    }

    // MARK: Fetching the sun

    enum Failure: LocalizedError {
        case noPlace, network(String)
        var errorDescription: String? {
            switch self {
            case .noPlace: String(localized: "Strøm+ couldn't find your home on the map. Tap the map to place it.")
            case .network(let m): m
            }
        }
    }

    /// Hourly sunshine for the place and days, from Open-Meteo's historical forecast archive, kept on the phone.
    static func sunshine(lat: Double, lon: Double, from: Date, to: Date) async throws -> SunData {
        if Demo.isOn { return demoSun(lat: lat, lon: lon, from: from, to: to) }
        if let cached = Cache.load(SunData.self, "sun"), cached.samePlace(lat, lon), cached.covers(from, to) { return cached }
        var c = URLComponents(string: "https://historical-forecast-api.open-meteo.com/v1/forecast")!
        let day = DateFormatter()
        day.calendar = Calendar(identifier: .gregorian); day.timeZone = TimeZone(identifier: "UTC"); day.dateFormat = "yyyy-MM-dd"
        c.queryItems = [
            // Rounded to about a kilometre: the weather is the same, and the exact home stays on the phone.
            .init(name: "latitude", value: String(format: "%.2f", lat)),
            .init(name: "longitude", value: String(format: "%.2f", lon)),
            .init(name: "start_date", value: day.string(from: from.addingTimeInterval(-86400))),
            .init(name: "end_date", value: day.string(from: to.addingTimeInterval(86400))),
            .init(name: "hourly", value: "shortwave_radiation,diffuse_radiation,direct_normal_irradiance,temperature_2m"),
            .init(name: "timezone", value: "GMT"),
        ]
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 90
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw Failure.network(String(localized: "The weather archive answered \(String(status))."))
        }
        struct Answer: Decodable {
            struct Hourly: Decodable {
                var time: [String]
                var shortwave_radiation: [Double?]
                var diffuse_radiation: [Double?]
                var direct_normal_irradiance: [Double?]
                var temperature_2m: [Double?]
            }
            var hourly: Hourly
        }
        let a = try JSONDecoder().decode(Answer.self, from: data)
        let iso = DateFormatter()
        iso.calendar = Calendar(identifier: .gregorian); iso.timeZone = TimeZone(identifier: "UTC"); iso.dateFormat = "yyyy-MM-dd'T'HH:mm"
        guard let firstTime = a.hourly.time.first.flatMap(iso.date(from:)) else { throw Failure.network(String(localized: "No weather data for these days.")) }
        // Each value is the average over the hour *before* its time.
        let first = Int(firstTime.timeIntervalSince1970 / 3600) - 1
        let nan = SunData.missing
        let sun = SunData(latitude: lat, longitude: lon, firstHour: first,
                          ghi: a.hourly.shortwave_radiation.map { $0 ?? nan },
                          dhi: a.hourly.diffuse_radiation.map { $0 ?? nan },
                          dni: a.hourly.direct_normal_irradiance.map { $0 ?? nan },
                          temp: a.hourly.temperature_2m.map { $0 ?? nan })
        Cache.save(sun, "sun")
        return sun
    }

    /// Sample sunshine for demo mode: clear-sky days dimmed by made-up clouds.
    static func demoSun(lat: Double, lon: Double, from: Date, to: Date) -> SunData {
        let first = Int(floor(from.timeIntervalSince1970 / 3600)) - 24
        let n = Int(ceil(to.timeIntervalSince1970 / 3600)) + 24 - first
        var ghi = [Double](), dhi = [Double](), dni = [Double](), temp = [Double]()
        var seed: UInt64 = 7
        func rnd() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        var clear = 0.6
        for i in 0..<n {
            let mid = Date(timeIntervalSince1970: TimeInterval(first + i) * 3600 + 1800)
            if i % 24 == 0 { clear = 0.15 + rnd() * 0.75 }
            let p = SunPosition.at(mid, lat: lat, lon: lon)
            let cz = cos(p.zenith)
            let dayOfYear = Double(Time.calendar.ordinality(of: .day, in: .year, for: mid) ?? 1)
            temp.append(8 - 8 * cos((dayOfYear - 20) / 365 * 2 * .pi) + 4 * max(0, cz))
            guard cz > 0.01 else { ghi.append(0); dhi.append(0); dni.append(0); continue }
            let clearSky = 1098 * cz * exp(-0.057 / cz)
            let k = clear * (0.85 + rnd() * 0.3)
            let g = clearSky * min(1, k)
            let diffuseShare = min(1, max(0.15, 1.1 - k))
            ghi.append(g); dhi.append(g * diffuseShare); dni.append(g * (1 - diffuseShare) / cz)
        }
        return SunData(latitude: lat, longitude: lon, firstHour: first, ghi: ghi, dhi: dhi, dni: dni, temp: temp)
    }

    /// Finds the home from the meter's address (Apple's geocoder, no permission needed).
    @MainActor
    static func locate(_ meter: Eloverblik.MeteringPoint?) async -> CLLocationCoordinate2D? {
        if Demo.isOn { return CLLocationCoordinate2D(latitude: 55.64, longitude: 12.47) }
        guard let m = meter else { return nil }
        let text = [m.address, [m.postcode, m.city].compactMap { $0 }.joined(separator: " "), "Denmark"]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        let found = try? await CLGeocoder().geocodeAddressString(text)
        if let c = found?.first?.location?.coordinate { return c }
        // The postcode alone still gives the right weather.
        if let pc = m.postcode, let c = try? await CLGeocoder().geocodeAddressString("\(pc), Denmark").first?.location?.coordinate { return c }
        return nil
    }
}
