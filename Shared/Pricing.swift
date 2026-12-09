import Foundation

// Shared by the app and the widget: time slots, price areas, tariffs and the full kWh price.

/// One 15-minute slot, numbered from 1970-01-01 00:00 UTC. Every series in the app is keyed by it.
typealias Slot = Int

enum Time {
    static let slotSeconds: TimeInterval = 900
    static let zone = TimeZone(identifier: "Europe/Copenhagen")!

    static var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.locale = Locale(identifier: "en_DK")
        c.firstWeekday = 2
        return c
    }()

    static func slot(_ date: Date) -> Slot { Int(floor(date.timeIntervalSince1970 / slotSeconds)) }
    static func date(_ slot: Slot) -> Date { Date(timeIntervalSince1970: TimeInterval(slot) * slotSeconds) }

    /// Quarter of the local (Danish) day, 0...95. Fast: no calendar maths.
    static func quarterOfDay(_ slot: Slot) -> Int {
        let utc = TimeInterval(slot) * slotSeconds
        let local = Int(utc) + zone.secondsFromGMT(for: Date(timeIntervalSince1970: utc))
        let seconds = ((local % 86_400) + 86_400) % 86_400
        return seconds / 900
    }

    static func hourOfDay(_ slot: Slot) -> Int { quarterOfDay(slot) / 4 }

    static func startOfDay(_ date: Date) -> Date { calendar.startOfDay(for: date) }

    static func addDays(_ n: Int, to date: Date) -> Date { calendar.date(byAdding: .day, value: n, to: date) ?? date }

    /// Axis ticks at whole Danish hours that are multiples of `every`, between two dates.
    static func ticks(_ from: Date, _ to: Date, every: Int) -> [Date] {
        var out: [Date] = []
        var d = startOfDay(from)
        while d <= to {
            if d >= from { out.append(d) }
            d = calendar.date(byAdding: .hour, value: every, to: d) ?? to.addingTimeInterval(1)
        }
        return out
    }

    /// Slots from `from` (inclusive) to `to` (exclusive).
    static func slots(_ from: Date, _ to: Date) -> Range<Slot> {
        let a = slot(from), b = slot(to)
        return a..<max(a, b)
    }
}

enum PriceArea: String, Codable, CaseIterable, Identifiable {
    case dk1 = "DK1", dk2 = "DK2"
    var id: String { rawValue }
    var label: String { self == .dk1 ? String(localized: "DK1 · West (Jutland, Funen)") : String(localized: "DK2 · East (Zealand, Bornholm)") }

    /// Postcodes 1000–4999 are east of the Great Belt.
    static func from(postcode: String?) -> PriceArea {
        guard let code = postcode.flatMap({ Int($0.prefix(4)) }) else { return .dk2 }
        return (1000..<5000).contains(code) ? .dk2 : .dk1
    }
}

/// A tariff from the grid company, Energinet or the state, in DKK per kWh without VAT.
struct Tariff: Codable, Hashable {
    var name: String
    var owner: String
    var validFrom: Date
    var validTo: Date?
    /// 96 values, one per quarter of the day (a day tariff repeats one value).
    var quarters: [Double]

    func covers(_ date: Date) -> Bool { validFrom <= date && (validTo.map { date < $0 } ?? true) }
}

/// Everything needed to turn a spot price into what you pay.
struct PriceSetup: Codable, Equatable {
    var area: PriceArea = .dk2
    /// The supplier's add-on per kWh, in øre, VAT included.
    var supplierOrePerKWh: Double = 0
    /// The supplier's monthly fee in kr, VAT included.
    var supplierMonthly: Double = 0
    var tariffs: [Tariff] = []
    /// Grid and Energinet subscriptions per month in kr, without VAT.
    var gridMonthlyExVAT: Double = 0

    static let vat = 1.25

    /// Sum of all tariffs per quarter of day, for each period in which the set of tariffs stays the same.
    func schedule() -> TariffSchedule { TariffSchedule(tariffs: tariffs) }

    var monthlyFixed: Double { gridMonthlyExVAT * Self.vat + supplierMonthly }
}

/// Fast lookup of the summed tariff for any slot.
struct TariffSchedule {
    private struct Piece { var from: Date; var quarters: [Double] }
    private let pieces: [Piece]

    init(tariffs: [Tariff]) {
        // Every date where a tariff starts or ends opens a new piece.
        var cuts = Set(tariffs.map(\.validFrom))
        tariffs.compactMap(\.validTo).forEach { cuts.insert($0) }
        let sorted = cuts.sorted()
        var pieces: [Piece] = []
        for (i, cut) in sorted.enumerated() {
            let probe = cut.addingTimeInterval(1)
            let active = tariffs.filter { $0.covers(probe) }
            var sum = [Double](repeating: 0, count: 96)
            for t in active { for q in 0..<96 { sum[q] += t.quarters[q] } }
            // Before the first known tariff, the oldest one stands in.
            pieces.append(Piece(from: i == 0 ? .distantPast : cut, quarters: sum))
        }
        if pieces.isEmpty { pieces = [Piece(from: .distantPast, quarters: Array(repeating: 0, count: 96))] }
        // A period with no tariff at all (data gap) uses the one before it.
        for i in pieces.indices where pieces[i].quarters.allSatisfy({ $0 == 0 }) && i > 0 {
            pieces[i].quarters = pieces[i - 1].quarters
        }
        self.pieces = pieces
    }

    /// DKK per kWh without VAT.
    func tariff(at slot: Slot) -> Double {
        let date = Time.date(slot)
        var chosen = pieces[0]
        for p in pieces where p.from <= date { chosen = p }
        return chosen.quarters[Time.quarterOfDay(slot)]
    }

    var isEmpty: Bool { pieces.allSatisfy { $0.quarters.allSatisfy { $0 == 0 } } }

    /// The summed tariffs in force at `now`, then each later change: (from, 96 values without VAT).
    func pieces(from now: Date) -> [(from: Date, quarters: [Double])] {
        let current = max(0, pieces.lastIndex { $0.from <= now } ?? 0)
        var out: [(from: Date, quarters: [Double])] = [(pieces[current].from, pieces[current].quarters)]
        for p in pieces.dropFirst(current + 1) where p.quarters != out.last!.quarters { out.append((p.from, p.quarters)) }
        return out
    }
}

/// What one kWh costs in a slot, split into its parts, all in kr with VAT.
struct KWhPrice {
    var spot: Double
    var grid: Double
    var supplier: Double
    var total: Double { spot + grid + supplier }
}

struct Pricer {
    let setup: PriceSetup
    let schedule: TariffSchedule

    init(_ setup: PriceSetup) {
        self.setup = setup
        self.schedule = setup.schedule()
    }

    /// `spotPerMWh` is the day-ahead price in DKK per MWh.
    func price(spotPerMWh: Double, at slot: Slot) -> KWhPrice {
        KWhPrice(spot: spotPerMWh / 1000 * PriceSetup.vat,
                 grid: schedule.tariff(at: slot) * PriceSetup.vat,
                 supplier: setup.supplierOrePerKWh / 100)
    }

    func total(spotPerMWh: Double, at slot: Slot) -> Double {
        (spotPerMWh / 1000 + schedule.tariff(at: slot)) * PriceSetup.vat + setup.supplierOrePerKWh / 100
    }
}

/// Cheapest stretch of a given length among known future prices.
struct Window: Hashable {
    var start: Slot
    var length: Int
    var average: Double
    var end: Slot { start + length }
}

enum Windows {
    /// `prices` must be consecutive slots from `first`. Returns the cheapest window of `length` slots.
    static func cheapest(_ prices: [Double], first: Slot, length: Int) -> Window? {
        guard length > 0, prices.count >= length else { return nil }
        var sum = prices[0..<length].reduce(0, +)
        var best = (sum, 0)
        for i in stride(from: 1, through: prices.count - length, by: 1) {
            sum += prices[i + length - 1] - prices[i - 1]
            if sum < best.0 - 1e-9 { best = (sum, i) }
        }
        return Window(start: first + best.1, length: length, average: best.0 / Double(length))
    }
}

enum Level: Int, Comparable {
    case cheap, normal, expensive
    static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .cheap: String(localized: "Cheap")
        case .normal: String(localized: "Normal")
        case .expensive: String(localized: "Expensive")
        }
    }

    /// Splits values into thirds.
    struct Scale {
        let low: Double, high: Double
        init(_ values: [Double]) {
            let s = values.sorted()
            guard !s.isEmpty else { low = 0; high = 0; return }
            low = s[s.count / 3]
            high = s[min(s.count - 1, (s.count * 2) / 3)]
        }
        func level(_ v: Double) -> Level { v < low ? .cheap : (v > high ? .expensive : .normal) }
    }
}
