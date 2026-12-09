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
                spot = [:]
                Task { await sync() }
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
        hasToken = Keychain.read("refresh") != nil
        meter = Cache.load(Eloverblik.MeteringPoint.self, "meter")
        usage = Cache.loadSeries("usage")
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
        let first = s - Time.quarterOfDay(s)
        if let d = days[first] { return d }
        let prices = (first..<(first + 96)).compactMap { price($0) }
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
        hasToken = true
        return points
    }

    func choose(_ point: Eloverblik.MeteringPoint) {
        if meter?.id != point.id {
            usage = [:]
            Cache.saveSeries(usage, "usage")
        }
        meter = point
        Cache.save(point, "meter")
        var s = setup
        s.area = PriceArea.from(postcode: point.postcode)
        setup = s
        Task { await sync(force: true) }
    }

    func disconnect() {
        Keychain.write(nil, for: "refresh")
        hasToken = false
        meter = nil
        usage = [:]
        Cache.remove("meter")
        Cache.saveSeries(usage, "usage")
        revision += 1
    }

    // MARK: - Sync

    private var syncing = false
    private var lastUsageFetch: Date?

    /// Fetches what is new. Usage is fetched at most once an hour unless `force` (pull to refresh).
    func sync(force: Bool = false) async {
        guard !Demo.isOn, !syncing else { return }
        syncing = true
        defer { syncing = false }
        let recent = lastUsageFetch.map { Date().timeIntervalSince($0) < 3600 } ?? false
        do {
            try await syncPrices()
            if force || !recent || usage.isEmpty, let token = Keychain.read("refresh"), let meter {
                let client = Eloverblik(refreshToken: token)
                state = .working(String(localized: "Fetching your tariffs…"))
                let charges = try await client.charges(meter: meter.id)
                if !charges.tariffs.isEmpty {
                    var s = setup
                    s.tariffs = charges.tariffs
                    s.gridMonthlyExVAT = charges.subscriptionsMonthly
                    setup = s
                }
                try await syncUsage(client, meter: meter.id)
                lastUsageFetch = .now
            }
            lastSync = .now
            UserDefaults.standard.set(lastSync, forKey: "lastSync")
            state = .idle
        } catch {
            state = .failed(error.localizedDescription)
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
        let fresh = try await EnergiData.spot(area: setup.area, from: from, to: end)
        spot.merge(fresh) { _, new in new }
        Cache.saveSeries(spot, "spot-\(setup.area.rawValue)")
        revision += 1
    }

    private func syncUsage(_ client: Eloverblik, meter: String) async throws {
        let today = Time.startOfDay(.now)
        var from = Time.addDays(-Self.historyDays, to: today)
        // DataHub can correct the last few days, so fetch those again.
        if let last = latestUsageDay { from = max(from, Time.addDays(-4, to: last)) }
        // DataHub has data up to yesterday; the end date is exclusive and may not be in the future.
        var chunkStart = from
        let total = max(1, Time.calendar.dateComponents([.day], from: from, to: today).day ?? 1)
        while chunkStart < today {
            let chunkEnd = min(Time.addDays(30, to: chunkStart), today)
            let done = Time.calendar.dateComponents([.day], from: from, to: chunkStart).day ?? 0
            state = .working(total > 40 ? String(localized: "Fetching your usage… \(Int(Double(done) / Double(total) * 100)) %") : String(localized: "Fetching your usage…"))
            let part: [Slot: Double]
            do {
                part = try await client.usage(meter: meter, from: chunkStart, to: chunkEnd)
            } catch Eloverblik.Failure.service {
                // E.g. a period before you moved in: skip it, keep the rest.
                chunkStart = chunkEnd
                continue
            }
            usage.merge(part) { _, new in new }
            Cache.saveSeries(usage, "usage")
            revision += 1
            chunkStart = chunkEnd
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
