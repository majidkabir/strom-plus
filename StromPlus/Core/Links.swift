import Foundation

/// What Strøm+ knows about your evcc right now.
struct EvccStatus: Hashable {
    var address: String
    var state: Evcc.State?
    /// Set when evcc can't be reached; the rest is from the last time it could.
    var offline = false
    /// evcc's grid price compared with Strøm+'s, for the hours both know.
    var prices: PriceCheck?
    var sessions: [EvccSession] = []
}

/// What Strøm+ knows about your Home Assistant right now.
struct HaStatus: Hashable {
    var address: String
    var name: String?
    var zone = Time.zone
    var offline = false
    /// The sign-in no longer works: sign in again.
    var signedOut = false
    var counters: [HomeAssistant.Entity] = []
    var powers: [HomeAssistant.Entity] = []
    var starters: [HomeAssistant.Entity] = []
    var meter: String?
    var power: String?
    var today: TodaySoFar?
    var powerKW: Double?
    /// The Energi Data Service add-on's current price minus Strøm+'s, if the add-on is there.
    var edsDiff: Double?
    var edsName: String?
    /// Appliance id → when Home Assistant will start it.
    var autoStarts: [String: Date] = [:]
    /// Appliance id → the last time Home Assistant started it for Strøm+.
    var started: [String: Date] = [:]
}

/// Your evcc and Home Assistant, on your own network. Addresses and choices are kept in the app's settings, the
/// Home Assistant sign-in in the Keychain. Nothing goes anywhere else.
@MainActor
final class LinkStore: ObservableObject {
    static let shared = LinkStore()

    @Published private(set) var evcc: EvccStatus?
    @Published private(set) var ha: HaStatus?
    /// Set by the screenshot workflow (`-smart YES`): sample evcc and Home Assistant, nothing contacted.
    private(set) var sample = false

    private let defaults = UserDefaults.standard
    private var refreshing = false
    private static let tokensKey = "ha.tokens"

    private init() {
        if Demo.smart {
            sample = true
            return
        }
        evcc = defaults.string(forKey: "evcc.address").map { EvccStatus(address: $0) }
        if let a = defaults.string(forKey: "ha.address") {
            let autos = (defaults.dictionary(forKey: "ha.autostarts") as? [String: Double] ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
            ha = HaStatus(address: a, meter: defaults.string(forKey: "ha.meter"), power: defaults.string(forKey: "ha.power"), autoStarts: autos)
        }
    }

    /// Sample devices for pictures of these features, filled from the sample data.
    func startSample(store: DataStore, now: Date) {
        guard sample else { return }
        evcc = EvccStatus(address: "http://evcc.local:7070",
                          state: Evcc.State(version: "0.320.0", title: "Home",
                                            loadpoints: [Evcc.Loadpoint(id: 1, title: "Garage", mode: "pv", connected: true, charging: false, chargePowerW: 0, vehicleName: "model_y", vehicleSoc: 42)],
                                            vehicles: [Evcc.Vehicle(name: "model_y", title: "Model Y", capacityKWh: 75)]),
                          prices: PriceCheck(compared: 96, maxDiff: 0.0004, meanDiff: 0.0001))
        let slots = Dictionary(uniqueKeysWithValues: Time.slots(Time.startOfDay(now), now).map { ($0, store.usage[$0 - 96 * 7] ?? 0.15) })
        let today = TodaySoFar(kWh: slots.values.reduce(0, +), cost: slots.reduce(0) { $0 + $1.value * (store.price($1.key) ?? 0) }, perSlot: slots)
        let dishwasher = Planner.load().first { $0.symbol == "dishwasher.fill" } ?? Appliance.presets[1]
        let start = Planner.plan(dishwasher, store: store, now: now).map { Time.date($0.start) } ?? now.addingTimeInterval(3 * 3600)
        ha = HaStatus(address: "http://homeassistant.local:8123", name: "Home",
                      counters: [.init(id: "sensor.house_energy", state: "", name: "House energy", unit: "kWh", deviceClass: "energy")],
                      powers: [.init(id: "sensor.house_power", state: "", name: "House power", unit: "W", deviceClass: "power")],
                      starters: [.init(id: "switch.dishwasher", state: "off", name: "Dishwasher")],
                      meter: "sensor.house_energy", power: "sensor.house_power", today: today, powerKW: 1.8,
                      autoStarts: [dishwasher.id.uuidString: start])
    }

    // MARK: evcc

    /// Checks the address answers like evcc, then keeps it.
    func connectEvcc(_ address: String) async throws {
        let client = Evcc(address)
        let s = try await client.state()
        defaults.set(client.base, forKey: "evcc.address")
        evcc = EvccStatus(address: client.base, state: s)
    }

    func disconnectEvcc() {
        defaults.removeObject(forKey: "evcc.address")
        evcc = nil
    }

    /// Sends the car's goal to evcc: charge to the target by the ready time. evcc picks the quarters.
    func send(_ car: Car, readyBy: Date) async throws {
        guard !sample, let e = evcc.map({ Evcc($0.address) }) else { return }
        switch Evcc.Target(car.evcc) {
        case .car(let name):
            let s = try await e.state()
            if s.plansBySoc(name) {
                try await e.planSoc(vehicle: name, soc: Int(car.targetPercent), time: readyBy)
            } else {
                // A car evcc can't read: the same goal as kWh at the charger it is at.
                guard let lp = s.loadpoints.first(where: { $0.vehicleName == name }) ?? (s.loadpoints.count == 1 ? s.loadpoints[0] : nil)
                else { throw Evcc.NoCharger() }
                try await e.planEnergy(loadpoint: lp.id, kWh: car.charge.kWh, time: readyBy)
            }
        case .charger(let n): try await e.planEnergy(loadpoint: n, kWh: car.charge.kWh, time: readyBy)
        case nil: return
        }
    }

    /// evcc's plan for the car, read back after sending.
    func plan(for car: Car, store: DataStore, now: Date) async -> EvccPlan? {
        if sample {
            guard let p = Planner.plan(car.charge, store: store, now: now) else { return nil }
            return EvccPlan(slots: [Rate(start: Time.date(p.start), end: Time.date(p.end), value: 0)])
        }
        guard let status = evcc else { return nil }
        let e = Evcc(status.address)
        let lp: Int?
        switch Evcc.Target(car.evcc) {
        case .car(let name): lp = status.state?.loadpoint(for: name)?.id
        case .charger(let n): lp = n
        case nil: lp = nil
        }
        guard let lp else { return nil }
        return try? await e.plan(loadpoint: lp)
    }

    /// The evcc loadpoint a car charges at, for its mode and battery level.
    func loadpoint(for car: Car) -> Evcc.Loadpoint? {
        guard let s = evcc?.state else { return nil }
        switch Evcc.Target(car.evcc) {
        case .car(let name): return s.loadpoints.first { $0.vehicleName == name } ?? (s.loadpoints.count == 1 ? s.loadpoints[0] : nil)
        case .charger(let n): return s.loadpoints.first { $0.id == n }
        case nil: return nil
        }
    }

    // MARK: Home Assistant

    /// Signs in on Home Assistant's own page (in a browser sheet) and keeps the token.
    func signIn(_ address: String) async throws {
        let base = HomeAssistant.normalise(address)
        let nonce = UUID().uuidString
        guard let url = HomeAssistant.Auth.authorizeURL(base, state: nonce) else { throw HomeAssistant.Failure(message: "Bad address") }
        let back = try await WebSignIn.run(url: url, scheme: "stromplus")
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == nonce,
              let code = items.first(where: { $0.name == "code" })?.value else {
            throw HomeAssistant.Failure(message: String(localized: "Sign-in was cancelled."))
        }
        save(try await HomeAssistant.Auth.exchange(base, code: code))
        defaults.set(base, forKey: "ha.address")
        ha = HaStatus(address: base, meter: ha?.meter, power: ha?.power, autoStarts: ha?.autoStarts ?? [:])
        await refresh(store: DataStore.shared)
    }

    /// A long-lived token typed in by hand, for those who prefer it.
    func connectToken(_ address: String, token: String) async throws {
        let base = HomeAssistant.normalise(address)
        let t = HomeAssistant.Tokens(access: token.trimmingCharacters(in: .whitespacesAndNewlines), expires: nil, refresh: nil)
        _ = try await HomeAssistant(base, tokens: t).config()
        save(t)
        defaults.set(base, forKey: "ha.address")
        ha = HaStatus(address: base)
        await refresh(store: DataStore.shared)
    }

    func disconnectHa() {
        let ids = ha.map { Array($0.autoStarts.keys) } ?? []
        if let client = client() {
            Task { for id in ids { try? await client.deleteAutomation(id: HaAutomation.id(id)) } }
        }
        for k in ["ha.address", "ha.meter", "ha.power", "ha.autostarts"] { defaults.removeObject(forKey: k) }
        Keychain.write(nil, for: Self.tokensKey)
        ha = nil
    }

    func setMeter(_ id: String?) {
        defaults.set(id, forKey: "ha.meter")
        ha?.meter = id
        ha?.today = nil
        Task { await refresh(store: DataStore.shared) }
    }

    func setPower(_ id: String?) {
        defaults.set(id, forKey: "ha.power")
        ha?.power = id
        ha?.powerKW = nil
        Task { await refreshPower() }
    }

    private func client() -> HomeAssistant? {
        guard let h = ha, let text = Keychain.read(Self.tokensKey), let data = text.data(using: .utf8),
              let t = try? JSONDecoder().decode(HomeAssistant.Tokens.self, from: data) else { return nil }
        return HomeAssistant(h.address, tokens: t) { [weak self] in self?.save($0) }
    }

    private nonisolated func save(_ t: HomeAssistant.Tokens) {
        if let data = try? JSONEncoder().encode(t) { Keychain.write(String(decoding: data, as: UTF8.self), for: Self.tokensKey) }
    }

    /// Lets Home Assistant start the appliance at the plan's start. Needs an administrator sign-in.
    func autoStart(_ a: Appliance, plan: Plan) async throws {
        guard let entity = a.starter else { return }
        let start = Time.date(plan.start)
        if !sample {
            guard let client = client() else { return }
            try await client.saveAutomation(id: HaAutomation.id(a.id.uuidString),
                                            HaAutomation.config(name: a.name, entity: entity, start: start, zone: ha?.zone ?? Time.zone))
        }
        var map = ha?.autoStarts ?? [:]
        map[a.id.uuidString] = start
        saveAutos(map)
    }

    func cancelAutoStart(_ a: Appliance) async {
        if !sample { try? await client()?.deleteAutomation(id: HaAutomation.id(a.id.uuidString)) }
        var map = ha?.autoStarts ?? [:]
        map[a.id.uuidString] = nil
        saveAutos(map)
    }

    private func saveAutos(_ map: [String: Date]) {
        ha?.autoStarts = map
        if !sample { defaults.set(map.mapValues(\.timeIntervalSince1970), forKey: "ha.autostarts") }
    }

    // MARK: refresh

    /// Reads both again. Quiet: a device that doesn't answer is marked offline and keeps its last values.
    func refresh(store: DataStore) async {
        guard !sample, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await refreshEvcc(store: store)
        await refreshHa(store: store)
    }

    /// Only the live power, for the Now page while it is open.
    func refreshPower() async {
        guard !sample, let id = ha?.power, let client = client() else { return }
        guard let e = try? await client.state(id) else { return }
        ha?.powerKW = e.number.flatMap { MeterReadings.kW($0, unit: e.unit) }
    }

    private func refreshEvcc(store: DataStore) async {
        guard let status = evcc else { return }
        let client = Evcc(status.address)
        let now = Date()
        do {
            let s = try await client.state()
            let rates = (try? await client.gridTariff()) ?? []
            let soon = rates.filter { $0.end > now && $0.start < now.addingTimeInterval(36 * 3600) }
            let check = PriceCheck.of(soon) { store.price($0) }
            let sessions = (try? await client.sessions()) ?? status.sessions
            evcc = EvccStatus(address: status.address, state: s, offline: false, prices: check ?? status.prices, sessions: sessions)
            // Cars linked to an evcc vehicle take its battery level, as a Tesla does.
            let garage = Garage.shared
            for car in garage.cars {
                guard case .car(let name)? = Evcc.Target(car.evcc),
                      let soc = s.loadpoints.first(where: { $0.vehicleName == name })?.vehicleSoc, soc > 0,
                      abs(soc - car.batteryPercent) >= 0.5 || car.batteryUpdated == nil else { continue }
                var c = car
                c.batteryPercent = soc
                c.batteryUpdated = now
                garage.update(c)
            }
        } catch {
            evcc?.offline = true
        }
    }

    private func refreshHa(store: DataStore) async {
        guard let h = ha, let client = client() else { return }
        let now = Date()
        do {
            let config = try await client.config()
            let all = try await client.states()
            let counters = all.filter { $0.deviceClass == "energy" && MeterReadings.kWh(1, unit: $0.unit) != nil }.sorted { $0.name.lowercased() < $1.name.lowercased() }
            let powers = all.filter { $0.deviceClass == "power" && MeterReadings.kW(1, unit: $0.unit) != nil }.sorted { $0.name.lowercased() < $1.name.lowercased() }
            var today: TodaySoFar?
            if let id = h.meter {
                let unit = all.first { $0.id == id }?.unit
                let readings = try await client.readings(id, from: Time.startOfDay(now).addingTimeInterval(-3600), to: now)
                    .compactMap { r in MeterReadings.kWh(r.kWh, unit: unit).map { Reading(at: r.at, kWh: $0) } }
                today = MeterReadings.today(readings, now: now) { store.price($0) }
            }
            let power = h.power.flatMap { id in all.first { $0.id == id } }.flatMap { e in e.number.flatMap { MeterReadings.kW($0, unit: e.unit) } }
            // The Energi Data Service add-on, if it is there: its price now against Strøm+'s.
            let eds = all.first { $0.domain == "sensor" && $0.isPriceSensor }
            let edsDiff: Double? = eds?.number.flatMap { v in
                let unit = (eds?.unit ?? "").lowercased()
                let kr = unit.contains("øre") || unit.contains("ore") || unit.contains("cent") ? v / 100 : v
                return store.price(Time.slot(now)).map { kr - $0 }
            }
            // Automations Strøm+ wrote: once fired, the appliance shows as started.
            var started = h.started
            for (id, at) in h.autoStarts {
                if let a = all.first(where: { $0.domain == "automation" && $0.automationID == HaAutomation.id(id) }),
                   let last = a.lastTriggered, last >= at.addingTimeInterval(-120) {
                    started[id] = last
                }
            }
            let stillPlanned = h.autoStarts.filter { started[$0.key] == nil || started[$0.key]! < $0.value.addingTimeInterval(-120) }
                .filter { $0.value > now.addingTimeInterval(-15 * 60) }
            if stillPlanned != h.autoStarts {
                // Done or past: take Strøm+'s automation out of Home Assistant's list again.
                for id in Set(h.autoStarts.keys).subtracting(stillPlanned.keys) {
                    try? await client.deleteAutomation(id: HaAutomation.id(id))
                }
                saveAutos(stillPlanned)
            }
            ha?.name = config.name
            ha?.zone = config.zone
            ha?.offline = false
            ha?.signedOut = false
            ha?.counters = counters
            ha?.powers = powers
            ha?.starters = HomeAssistant.starters(all)
            ha?.today = today
            ha?.powerKW = power
            ha?.edsDiff = edsDiff
            ha?.edsName = eds?.name
            ha?.started = started
        } catch let e as HomeAssistant.Failure {
            ha?.signedOut = e.signedOut
            ha?.offline = !e.signedOut
        } catch {
            ha?.offline = true
        }
    }

    /// Same as Strøm+'s price when within 1 øre.
    static func same(_ diff: Double?) -> Bool { diff.map { abs($0) <= PriceCheck.tolerance } ?? false }
}
