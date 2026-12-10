import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The real ChargeSession lives in Cars.swift, which needs the whole app; this one has the same fields.
struct ChargeSession: Hashable {
    var start: Slot
    var end: Slot
    var kWh: Double
    var cost: Double
    var bestStart: Slot
    var bestCost: Double
    var vehicle: String? = nil
    var exact = false
}

#if os(Linux)
/// Apple's localized strings aren't on Linux; the English text is enough here.
extension String {
    init(localized text: String) { self = text }
}
#endif

/// The iOS app's own evcc and Home Assistant clients against a real evcc and Home Assistant (Smart home check
/// workflow, on Linux). Prints REPORT lines; exits 1 when something the app relies on doesn't hold.
@main
struct Live {
    static var failures = 0
    static let env = ProcessInfo.processInfo.environment

    static func report(_ s: String) { print("REPORT [iOS] \(s)") }
    static func check(_ ok: Bool, _ what: String) {
        if !ok { failures += 1; print("REPORT [iOS] FAILED: \(what)") }
    }

    static func main() async {
        if let url = env["EVCC_URL"] {
            do { try await evcc(url) } catch { check(false, "evcc: \(error)") }
        }
        if let url = env["EVCC_OFFLINE_URL"] {
            do { try await offlineCar(url) } catch { check(false, "evcc with a car it can't read: \(error)") }
        }
        if let url = env["HA_URL"] {
            do { try await homeAssistant(url) } catch { check(false, "Home Assistant: \(error)") }
        }
        await errors()
        report(failures == 0 ? "all iOS checks passed" : "\(failures) iOS checks failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func evcc(_ url: String) async throws {
        let typed = url.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: ":7070", with: "")
        let e = Evcc(typed)
        check(e.base == url, "address \(typed) → \(e.base)")
        let s = try await e.state()
        report("evcc \(s.version ?? "?"): loadpoints \(s.loadpoints.map { "\($0.id):\($0.title)" }), vehicles \(s.vehicles.map(\.name))")
        check(!s.loadpoints.isEmpty, "evcc loadpoints")
        // A car that is at a charger, as when it's plugged in.
        let vehicle = s.vehicles.first { v in s.loadpoints.contains { $0.vehicleName == v.name } }?.name ?? s.vehicles.first?.name
        let ready = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 900).rounded(.down) * 900 + 10 * 3600)
        if let v = vehicle {
            try await e.planSoc(vehicle: v, soc: 80, time: ready)
            let after = try await e.state()
            let lp = after.loadpoint(for: v) ?? after.loadpoints[0]
            report("plan \(v) 80 % by \(ready): evcc shows \(lp.planSoc.map { "\($0)" } ?? "-") % by \(lp.planTime.map { "\($0)" } ?? "-")")
            check(lp.planTime == ready, "evcc plan time = ours")
            let plan = try await e.plan(loadpoint: lp.id)
            report("read back: \(plan?.slots.count ?? 0) stretches")
            try await e.clearPlan(.car(v))
        }
        let lp = s.loadpoints[0].id
        try await e.planEnergy(loadpoint: lp, kWh: 12.5, time: ready)
        try await e.clearPlan(.charger(lp))
        let rates = try await e.gridTariff()
        report("grid tariff \(rates.count) stretches; sessions \((try? await e.sessions().count).map(String.init) ?? "failed")")
    }

    /// A car evcc can't read the battery of: evcc plans it by kWh at its charger, so that's what the app sends.
    static func offlineCar(_ url: String) async throws {
        let e = Evcc(url)
        let s = try await e.state()
        guard let v = s.vehicles.first else { check(false, "no vehicle"); return }
        let bySoc = s.plansBySoc(v.name)
        check(!bySoc, "\(v.name) planned by kWh")
        let lp = s.loadpoint(for: v.name)!
        let ready = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 900).rounded(.down) * 900 + 10 * 3600)
        try await e.planEnergy(loadpoint: lp.id, kWh: 30, time: ready)
        let after = try await e.state().loadpoint(for: v.name)
        report("car evcc can't read (\(v.name)): by soc \(bySoc); 30 kWh by \(ready) → evcc plan \(after?.planTime.map { "\($0)" } ?? "-")")
        check(after?.planTime == ready, "evcc plans the kWh")
        try await e.clearPlan(.charger(lp.id))
    }

    static func homeAssistant(_ url: String) async throws {
        let user = env["HA_USER"] ?? "test", pass = env["HA_PASS"] ?? "test-pass-123"
        let code = try await loginCode(url, user: user, pass: pass)
        var tokens = try await HomeAssistant.Auth.exchange(url.replacingOccurrences(of: "http://", with: ""), code: code)
        tokens.expires = Date().addingTimeInterval(-5)
        var saved = 0
        let ha = HomeAssistant(url, tokens: tokens) { _ in saved += 1 }
        let c = try await ha.config()
        check(saved == 1, "token refreshed once (\(saved))")
        check(c.zone.identifier == "Europe/Copenhagen", "zone \(c.zone.identifier)")
        report("signed in as \(user): '\(c.name ?? "-")' HA \(c.version ?? "?"), zone \(c.zone.identifier), refresh ok")
        let all = try await ha.states()
        let counters = all.filter { $0.deviceClass == "energy" && MeterReadings.kWh(1, unit: $0.unit) != nil }
        let starters = HomeAssistant.starters(all)
        report("counters \(counters.map(\.id)), starters \(starters.map(\.id)), price sensors \(all.filter(\.isPriceSensor).map(\.id))")
        check(counters.contains { $0.id == "sensor.house_energy" }, "house counter found")
        let now = Date()
        let readings = try await ha.readings("sensor.house_energy", from: Time.startOfDay(now).addingTimeInterval(-3600), to: now)
        let today = MeterReadings.today(readings, now: now) { _ in 2.0 }
        report("readings \(readings.count), today \(String(format: "%.3f", today.kWh)) kWh")
        check(readings.count >= 5 && abs(today.kWh - 1.0) < 1e-6, "today = 1 kWh")
        let power = try await ha.state("sensor.house_power")
        check(power?.number == 1500, "power 1500 W")
        let missing = try await ha.state("sensor.does_not_exist")
        check(missing == nil, "unknown entity = nil")

        let id = HaAutomation.id("ios-dish")
        let cfg = HaAutomation.config(name: "Dishwasher", entity: "input_boolean.dishwasher", start: now, zone: c.zone)
        do {
            try await ha.saveAutomation(id: id, cfg)
        } catch {
            report("save automation as \(user) → '\(error.localizedDescription.prefix(140))'")
            check(env["HA_ADMIN"] == "0", "automation refused for an admin")
            check(error is HomeAssistant.NeedsAdmin, "non-admin told plainly")
            return
        }
        check(env["HA_ADMIN"] != "0", "automation accepted for a non-admin")
        var auto: HomeAssistant.Entity?
        for _ in 0..<60 where auto == nil {
            auto = try await ha.states().first { $0.domain == "automation" && $0.automationID == id }
            if auto == nil { try await Task.sleep(nanoseconds: 500_000_000) }
        }
        check(auto != nil, "automation entity with our id")
        if let a = auto {
            try await post(url, "api/services/automation/trigger", ["entity_id": a.id], token: try await token(url))
            try await Task.sleep(nanoseconds: 2_000_000_000)
            let after = try await ha.states().first { $0.automationID == id }
            let dish = try await ha.state("input_boolean.dishwasher")
            report("automation \(a.id) ran: last triggered \(after?.lastTriggered.map { "\($0)" } ?? "-"), dishwasher \(dish?.state ?? "-")")
            check(after?.lastTriggered != nil, "last triggered read")
            check(dish?.state == "on", "dishwasher on")
        }
        try await ha.deleteAutomation(id: id)
        try await ha.deleteAutomation(id: id) // twice: no error
    }

    /// Wrong addresses: errors, not hangs.
    static func errors() async {
        let start = Date()
        do { _ = try await Evcc("127.0.0.1:1").state(); check(false, "evcc on a closed port answered") }
        catch { report("closed port → '\(error.localizedDescription.prefix(80))' in \(String(format: "%.1f", Date().timeIntervalSince(start))) s") }
        if let url = env["HA_URL"] {
            let ha = HomeAssistant(url, tokens: .init(access: "not-a-token", expires: nil, refresh: nil))
            do { _ = try await ha.config(); check(false, "bad token accepted") }
            catch let f as HomeAssistant.Failure { check(f.signedOut, "bad token = signed out (\(f.code))"); report("bad token → \(f.code), signed out \(f.signedOut)") }
            catch { check(false, "bad token: \(error)") }
        }
    }

    // MARK: Home Assistant's own sign-in page, as a browser would fill it

    static func loginCode(_ url: String, user: String, pass: String) async throws -> String {
        let flow = try await post(url, "auth/login_flow", ["client_id": HomeAssistant.Auth.clientID, "handler": ["homeassistant", NSNull()] as [Any], "redirect_uri": HomeAssistant.Auth.redirect])
        guard let flowID = flow["flow_id"] as? String else { throw HomeAssistant.Failure(message: "login flow: \(flow)") }
        let done = try await post(url, "auth/login_flow/\(flowID)", ["username": user, "password": pass, "client_id": HomeAssistant.Auth.clientID])
        guard let code = done["result"] as? String else { throw HomeAssistant.Failure(message: "login: \(done)") }
        return code
    }

    static func token(_ url: String) async throws -> String {
        try await HomeAssistant.Auth.exchange(url, code: try await loginCode(url, user: env["HA_USER"] ?? "test", pass: env["HA_PASS"] ?? "test-pass-123")).access
    }

    @discardableResult
    static func post(_ url: String, _ path: String, _ body: [String: Any?], token: String? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "\(url)/\(path)")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let t = token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        r.httpBody = try JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() })
        let (data, _) = try await URLSession.shared.data(for: r)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
