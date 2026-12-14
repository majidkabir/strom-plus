import Foundation
import SwiftUI
import WidgetKit

/// All data the app shows: your usage and the spot prices per 15 minutes, your tariffs and price settings.
/// Everything is cached on the phone; a sync only fetches what is new.
@MainActor
final class DataStore: ObservableObject {
    static let shared = DataStore()

    enum SyncState: Equatable {
        case idle, working(String), failed(String)
        var isWorking: Bool { if case .working = self { return true } else { return false } }
    }

    @Published private(set) var usage: [Slot: Double] = [:]
    /// kWh your own panels sent to the grid, per slot (empty without panels, or when DataHub doesn't show it).
    @Published private(set) var sold: [Slot: Double] = [:]
    @Published private(set) var spot: [Slot: Double] = [:]
    @Published private(set) var meter: Eloverblik.MeteringPoint?
    @Published private(set) var state: SyncState = .idle
    @Published private(set) var lastSync: Date?
    @Published private(set) var hasToken = false
    /// Showing sample data instead of your own.
    @Published private(set) var isDemo = Demo.isOn
    @Published var setup: PriceSetup {
        didSet {
            guard setup != oldValue else { return }
            pricer = Pricer(setup)
            // Sample data never replaces your own price setup.
            guard !Demo.isOn else { return }
            SharedState.save(setup)
            WidgetCenter.shared.reloadAllTimelines()
            if setup.area != oldValue.area {
                // A running sync drops what it fetched for the old area; this one fetches the new area's history.
                generation += 1
                spot = Cache.loadSeries("spot-\(setup.area.rawValue)")
                revision += 1
                Task { await sync(force: true) }
            }
        }
    }
    private(set) var pricer: Pricer
    /// Bumped whenever data changes, so views can cache derived results.
    @Published private(set) var revision = 0 { didSet { days = [:] } }

    /// How far back the first sync goes.
    static let historyDays = 400

    private init() {
        let setup = SharedState.loadSetup()
        self.setup = setup
        pricer = Pricer(setup)
        if Demo.isOn {
            Demo.fill(self)
            return
        }
        loadSaved()
    }

    /// Your own data from this phone.
    private func loadSaved() {
        meter = Cache.load(Eloverblik.MeteringPoint.self, "meter")
        // Connected = a token and a chosen meter (a token alone, e.g. "Skip" at the meter list or after a
        // reinstall, which keeps the Keychain, isn't).
        hasToken = Keychain.read("refresh") != nil && meter != nil
        usage = Cache.loadSeries("usage")
        sold = Cache.loadSeries("sold")
        spot = Cache.loadSeries("spot-\(setup.area.rawValue)")
        lastSync = UserDefaults.standard.object(forKey: "lastSync") as? Date
        revision += 1
    }

    // MARK: - Reading

    /// Full price of a kWh in this slot, in kr with VAT, or nil if the spot price is unknown.
    func price(_ slot: Slot) -> Double? {
        spot[slot].map { pricer.total(spotPerMWh: $0, at: slot) }
    }

    func parts(_ slot: Slot) -> KWhPrice? {
        spot[slot].map { pricer.price(spotPerMWh: $0, at: slot) }
    }

    /// Price facts for one day, cached by the day's first slot.
    struct DayPrices {
        var scale: Level.Scale
        var average: Double
    }
    private var days: [Slot: DayPrices] = [:]

    func day(_ s: Slot) -> DayPrices? {
        // The real day: 92 or 100 quarters when the clocks change.
        let start = Time.startOfDay(Time.date(s))
        let first = Time.slot(start)
        if let d = days[first] { return d }
        let prices = Time.slots(start, Time.addDays(1, to: start)).compactMap { price($0) }
        guard !prices.isEmpty else { return nil }
        let d = DayPrices(scale: Level.Scale(prices), average: prices.reduce(0, +) / Double(prices.count))
        days[first] = d
        return d
    }

    /// Where this slot's price sits within its own day: the cheapest, middle or dearest third.
    /// Comparing within the day keeps winter and summer fair: it is about timing, not the season.
    func dayLevel(_ s: Slot) -> Level? {
        guard let p = price(s), let d = day(s) else { return nil }
        return d.scale.level(p)
    }

    var lastUsageSlot: Slot? { usage.keys.max() }
    var firstUsageSlot: Slot? { usage.keys.min() }
    var lastPriceSlot: Slot? { spot.keys.max() }

    /// The day with the newest complete usage data.
    var latestUsageDay: Date? {
        lastUsageSlot.map { Time.startOfDay(Time.date($0)) }
    }

    // MARK: - Setup

    func connect(token: String) async throws -> [Eloverblik.MeteringPoint] {
        let client = Eloverblik(refreshToken: token)
        let points = try await client.meteringPoints()
        if isDemo { stopDemo(sync: false) }
        Keychain.write(token.trimmingCharacters(in: .whitespacesAndNewlines), for: "refresh")
        return points
    }

    func choose(_ point: Eloverblik.MeteringPoint) {
        generation += 1
        hasToken = true
        if meter?.id != point.id {
            usage = [:]
            Cache.saveSeries(usage, "usage")
            sold = [:]
            Cache.saveSeries(sold, "sold")
            UserDefaults.standard.removeObject(forKey: "gridPointCheck")
        }
        meter = point
        Cache.save(point, "meter")
        var s = setup
        s.area = PriceArea.from(postcode: point.postcode)
        setup = s
        Task { await sync(force: true) }
    }

    func disconnect() {
        generation += 1
        Keychain.write(nil, for: "refresh")
        hasToken = false
        meter = nil
        usage = [:]
        sold = [:]
        Cache.remove("meter")
        Cache.saveSeries(usage, "usage")
        Cache.saveSeries(sold, "sold")
        UserDefaults.standard.removeObject(forKey: "gridPointCheck")
        revision += 1
    }

    // MARK: - Sync

    private var syncing = false
    /// A sync asked for while one was running: run again when it ends (it may be for an old meter or area).
    private var pending = false
    /// Changes when the meter or price area changes: a running sync throws away what it fetched for the old one.
    private var generation = 0
    private var lastUsageFetch: Date?

    /// Fetches what is new. Usage is fetched at most once an hour unless `force` (pull to refresh).
    func sync(force: Bool = false) async {
        guard !Demo.isOn else { return }
        if syncing {
            if force { pending = true }
            return
        }
        syncing = true
        var force = force
        repeat {
            pending = false
            await runSync(force: force)
            force = true
        } while pending
        syncing = false
    }

    private func runSync(force: Bool) async {
        let recent = lastUsageFetch.map { Date().timeIntervalSince($0) < 3600 } ?? false
        var failure: Error?
        // Each step on its own: prices or tariffs failing must not stop the usage.
        do { try await syncPrices() } catch { failure = error }
        if force || !recent || usage.isEmpty, let token = Keychain.read("refresh"), let meter {
            let client = Eloverblik(refreshToken: token)
            let gen = generation
            state = .working(String(localized: "Fetching your tariffs…"))
            do {
                let charges = try await client.charges(meter: meter.id)
                if !charges.tariffs.isEmpty, gen == generation {
                    var s = setup
                    s.tariffs = charges.tariffs
                    s.gridMonthlyExVAT = charges.subscriptionsMonthly
                    setup = s
                }
            } catch Eloverblik.Failure.badToken {
                failure = Eloverblik.Failure.badToken
            } catch {
                // The saved tariffs are used until it works again.
            }
            if case Eloverblik.Failure.badToken? = failure {} else {
                do {
                    try await syncUsage(client, meter: meter.id)
                    lastUsageFetch = .now
                } catch {
                    failure = error
                }
            }
        }
        if let failure {
            state = .failed(failure.localizedDescription)
        } else {
            lastSync = .now
            UserDefaults.standard.set(lastSync, forKey: "lastSync")
            state = .idle
        }
        SharedState.saveRecent(area: setup.area, spot: spot)
        WidgetCenter.shared.reloadAllTimelines()
        await LinkStore.shared.refresh(store: self)
    }

    private func syncPrices() async throws {
        let today = Time.startOfDay(.now)
        let end = Time.addDays(2, to: today)
        let wanted = Time.addDays(-Self.historyDays, to: today)
        var from = wanted
        if let first = spot.keys.min(), let last = spot.keys.max(), Time.date(first) <= Time.addDays(1, to: wanted) {
            // Only what is new; tomorrow's prices arrive around 13:00.
            from = Time.startOfDay(Time.date(last))
            if Time.date(last + 1) >= end { return }
        }
        state = .working(String(localized: "Fetching prices…"))
        let area = setup.area
        let fresh = try await EnergiData.spot(area: area, from: from, to: end)
        // The area changed meanwhile: these are the old area's prices.
        guard setup.area == area else { return }
        spot.merge(fresh) { _, new in new }
        Cache.saveSeries(spot, "spot-\(setup.area.rawValue)")
        revision += 1
    }

    private func syncUsage(_ client: Eloverblik, meter: String) async throws {
        let today = Time.startOfDay(.now)
        // Missing days inside the history are asked for again once a day: a request that failed once
        // (Eloverblik busy or briefly broken) must not leave a hole for good.
        let gen = generation
        let lastCheck = UserDefaults.standard.object(forKey: "lastHoleCheck") as? Date
        let holes = lastCheck.map { Date().timeIntervalSince($0) > 20 * 3600 } ?? true
        let ranges = UsageGaps.ranges(usage.keys, historyStart: Time.addDays(-Self.historyDays, to: today), today: today, holes: holes)
        for (i, (from, to)) in ranges.enumerated() {
            state = .working(ranges.count > 1 ? String(localized: "Fetching your usage… \(i * 100 / ranges.count) %") : String(localized: "Fetching your usage…"))
            let newest = to >= today
            let part: [Slot: Double]
            let partSold: [Slot: Double]
            do {
                let both = try await client.series(meter: meter, from: from, to: to)
                part = both.bought; partSold = both.sold
            } catch Eloverblik.Failure.service {
                // E.g. a period before you moved in: skip it, keep the rest (a hole is tried again tomorrow).
                continue
            } catch {
                // Only a bad token, or the newest days failing, stops the sync; a hole is tried again tomorrow.
                if newest { throw error }
                if case Eloverblik.Failure.badToken = error { throw error }
                continue
            }
            // Another meter was chosen (or it was disconnected) meanwhile: this is the old one's data.
            guard gen == generation, self.meter?.id == meter else { return }
            if !partSold.isEmpty {
                sold.merge(partSold) { _, new in new }
                Cache.saveSeries(sold, "sold")
            }
            guard !part.isEmpty else { continue }
            usage.merge(part) { _, new in new }
            Cache.saveSeries(usage, "usage")
            revision += 1
        }
        if holes { UserDefaults.standard.set(Date(), forKey: "lastHoleCheck") }
        await syncSold(client, meter: meter, gen: gen)
    }

    /// Power sent to the grid, from the meter's own "supply to grid" point when DataHub has one (households with
    /// panels). Looked for once a week; never stops the rest of the sync.
    private func syncSold(_ client: Eloverblik, meter: String, gen: Int) async {
        let d = UserDefaults.standard
        var point = d.string(forKey: "gridPoint")
        let checked = d.object(forKey: "gridPointCheck") as? Date
        if checked == nil || Date().timeIntervalSince(checked!) > 7 * 86400 {
            let found: String?
            do { found = try await client.gridPoint(of: meter) } catch { return }
            point = found ?? ""
            d.set(point, forKey: "gridPoint")
            d.set(Date(), forKey: "gridPointCheck")
        }
        guard let point, !point.isEmpty else { return }
        let today = Time.startOfDay(.now)
        let ranges = UsageGaps.ranges(sold.keys, historyStart: Time.addDays(-370, to: today), today: today, holes: true)
        for (from, to) in ranges {
            guard let part = try? await client.series(meter: point, from: from, to: to, allSold: true) else { continue }
            guard gen == generation, self.meter?.id == meter else { return }
            let all = part.sold
            guard !all.isEmpty else { continue }
            sold.merge(all) { _, new in new }
            Cache.saveSeries(sold, "sold")
            revision += 1
        }
    }

    // MARK: - Demo

    /// Fills the app with sample data, so anyone can try it without a meter.
    func startDemo() {
        Demo.set(true)
        isDemo = true
        state = .idle
        Demo.fill(self)
        Garage.shared.startDemo()
    }

    /// Back to your own data.
    func stopDemo(sync: Bool = true) {
        Demo.set(false)
        isDemo = false
        setup = SharedState.loadSetup()
        pricer = Pricer(setup)
        loadSaved()
        Garage.shared.stopDemo()
        if sync { Task { await self.sync(force: true) } }
    }

    func load(demoUsage: [Slot: Double], spot: [Slot: Double], setup: PriceSetup, meter: Eloverblik.MeteringPoint) {
        usage = demoUsage
        sold = [:]
        self.spot = spot
        self.setup = setup
        pricer = Pricer(setup)
        self.meter = meter
        hasToken = true
        lastSync = .now
        revision += 1
    }
}

/// Small files in Application Support.
enum Cache {
    private static var folder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private struct Series: Codable { var keys: [Int]; var values: [Double] }

    static func loadSeries(_ name: String) -> [Slot: Double] {
        guard let s = load(Series.self, name), s.keys.count == s.values.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(s.keys, s.values))
    }

    static func saveSeries(_ series: [Slot: Double], _ name: String) {
        let keys = series.keys.sorted()
        save(Series(keys: keys, values: keys.map { series[$0]! }), name)
    }

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name + ".json")) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: folder.appendingPathComponent(name + ".json"), options: .atomic)
    }

    static func remove(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + ".json"))
    }
}
