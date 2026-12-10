import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// evcc on your home network (https://evcc.io). No account: evcc's API is open on the local network for
/// reading its state and setting charging plans. Strøm+ only reads, and sets a plan when you tap Send.
struct Evcc {
    let base: String

    init(_ address: String) { base = Evcc.normalise(address) }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// The car can't report its battery and isn't at a charger, so evcc has nowhere to plan its kWh.
    struct NoCharger: LocalizedError {
        var errorDescription: String? {
            String(localized: "evcc can't read this car's battery, so it plans in kWh at a charger. Plug the car in, or choose the charger instead.")
        }
    }

    /// `hasSoc` is false for cars evcc can't read the battery of (its "offline" vehicles).
    struct Vehicle: Hashable { var name: String; var title: String; var capacityKWh: Double?; var hasSoc = true }

    struct Loadpoint: Hashable {
        /// evcc counts loadpoints from 1 in its API.
        var id: Int
        var title: String
        var mode: String?
        var connected: Bool
        var charging: Bool
        var chargePowerW: Double
        var vehicleName: String?
        var vehicleSoc: Double?
        var planTime: Date?
        var planSoc: Double?
    }

    struct State: Hashable {
        var version: String?
        var title: String?
        var loadpoints: [Loadpoint]
        var vehicles: [Vehicle]

        func loadpoint(for vehicle: String?) -> Loadpoint? {
            loadpoints.first { vehicle != nil && $0.vehicleName == vehicle } ?? (loadpoints.count == 1 ? loadpoints[0] : nil)
        }

        /// evcc plans a car by battery % only when it knows the car's battery size and level; otherwise it plans by
        /// kWh at the charger and ignores a % plan (core/loadpoint.go socBasedPlanning).
        func plansBySoc(_ vehicle: String) -> Bool {
            guard let v = vehicles.first(where: { $0.name == vehicle }) else { return true }
            let soc = loadpoints.first { $0.vehicleName == vehicle }?.vehicleSoc ?? 0
            return (v.capacityKWh ?? 0) > 0 && (v.hasSoc || soc > 0)
        }
    }

    /// Where a plan goes: a car evcc knows, or just a charger.
    enum Target: Hashable {
        case car(String)
        case charger(Int)

        init?(_ key: String?) {
            guard let key, !key.isEmpty else { return nil }
            if key.hasPrefix("loadpoint:") {
                guard let n = Int(key.dropFirst("loadpoint:".count)) else { return nil }
                self = .charger(n)
            } else {
                self = .car(key)
            }
        }

        var key: String {
            switch self {
            case .car(let name): name
            case .charger(let n): "loadpoint:\(n)"
            }
        }
    }

    func state() async throws -> State {
        let o = try await object("api/state")
        let vehicles = (o["vehicles"] as? [String: Any] ?? [:]).map { name, v in
            let vo = v as? [String: Any]
            let features = (vo?["features"] as? [String] ?? []).map { $0.lowercased() }
            return Vehicle(name: name, title: vo?["title"] as? String ?? name, capacityKWh: num(vo?["capacity"]), hasSoc: !features.contains("offline"))
        }.sorted { $0.title < $1.title }
        let loadpoints = (o["loadpoints"] as? [[String: Any]] ?? []).enumerated().map { i, l in
            Loadpoint(id: i + 1, title: l["title"] as? String ?? "", mode: l["mode"] as? String,
                      connected: l["connected"] as? Bool ?? false, charging: l["charging"] as? Bool ?? false,
                      chargePowerW: num(l["chargePower"]) ?? 0,
                      vehicleName: (l["vehicleName"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                      vehicleSoc: num(l["vehicleSoc"]),
                      planTime: (l["effectivePlanTime"] as? String).flatMap(Evcc.date).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil },
                      planSoc: num(l["effectivePlanSoc"]).flatMap { $0 > 0 ? $0 : nil })
        }
        return State(version: o["version"] as? String, title: o["siteTitle"] as? String, loadpoints: loadpoints, vehicles: vehicles)
    }

    /// Charge `vehicle` to `soc` % by `time`. evcc picks the cheapest quarters itself, with the tariff it has.
    func planSoc(vehicle: String, soc: Int, time: Date) async throws {
        _ = try await call("api/vehicles/\(segment(vehicle))/plan/soc/\(soc)/\(Evcc.rfc3339(time))", method: "POST")
    }

    /// For a charger without a known car: put `kWh` in by `time`.
    func planEnergy(loadpoint: Int, kWh: Double, time: Date) async throws {
        let energy = String(format: "%.1f", kWh)
        _ = try await call("api/loadpoints/\(loadpoint)/plan/energy/\(energy)/\(Evcc.rfc3339(time))", method: "POST")
    }

    func clearPlan(_ target: Target) async throws {
        switch target {
        case .car(let name): _ = try await call("api/vehicles/\(segment(name))/plan/soc", method: "DELETE")
        case .charger(let n): _ = try await call("api/loadpoints/\(n)/plan/energy", method: "DELETE")
        }
    }

    /// The stretches evcc plans to charge in at a loadpoint, if it has a plan.
    func plan(loadpoint: Int) async throws -> EvccPlan? {
        let slots = (try await object("api/loadpoints/\(loadpoint)/plan")["plan"] as? [[String: Any]] ?? []).compactMap(rate)
        return slots.isEmpty ? nil : EvccPlan(slots: slots)
    }

    /// The grid price evcc works with, per stretch.
    func gridTariff() async throws -> [Rate] {
        (try await object("api/tariff/grid")["rates"] as? [[String: Any]] ?? []).compactMap(rate)
    }

    func sessions() async throws -> [EvccSession] {
        let list = try await unwrap(try await call("api/sessions")) as? [[String: Any]] ?? []
        return list.compactMap { s in
            guard let start = (s["created"] as? String).flatMap(Evcc.date),
                  let end = (s["finished"] as? String).flatMap(Evcc.date), end > start,
                  let kWh = num(s["chargedEnergy"]) else { return nil }
            return EvccSession(start: start, end: end, kWh: kWh,
                               vehicle: (s["vehicle"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                               // chargeDuration is in nanoseconds (a Go duration).
                               chargeMinutes: num(s["chargeDuration"]).map { Int(($0 / 60e9).rounded()) },
                               price: num(s["price"]))
        }
    }

    // MARK: plumbing

    private func call(_ path: String, method: String = "GET") async throws -> Data {
        guard let url = URL(string: "\(base)/\(path)") else { throw Failure(message: "Bad address") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw Failure(message: text ?? "evcc answered \(code)")
        }
        return data
    }

    /// Older evcc wraps every answer in {"result": ...}.
    private func unwrap(_ data: Data) async throws -> Any {
        let json = try JSONSerialization.jsonObject(with: data)
        if let o = json as? [String: Any], o.count == 1, let inner = o["result"] { return inner }
        return json
    }

    private func object(_ path: String) async throws -> [String: Any] {
        guard let o = try await unwrap(try await call(path)) as? [String: Any] else { throw Failure(message: "evcc sent something unexpected") }
        return o
    }

    private func rate(_ o: [String: Any]) -> Rate? {
        guard let s = (o["start"] as? String).flatMap(Evcc.date), let e = (o["end"] as? String).flatMap(Evcc.date) else { return nil }
        return Rate(start: s, end: e, value: num(o["value"]) ?? num(o["price"]) ?? 0)
    }

    private func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
    private func segment(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s }

    /// "evcc.local" → "http://evcc.local:7070"; a full address is kept.
    static func normalise(_ address: String) -> String {
        var a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while a.hasSuffix("/") { a.removeLast() }
        if !a.hasPrefix("http://") && !a.hasPrefix("https://") { a = "http://" + a }
        let afterScheme = a.components(separatedBy: "://")[1]
        let host = afterScheme.split(separator: "/").first.map(String.init) ?? afterScheme
        if !host.contains(":") && a.hasPrefix("http://") { a = a.replacingOccurrences(of: "://" + host, with: "://" + host + ":7070") }
        return a
    }

    static func rfc3339(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// RFC 3339 with or without fractions (Go writes up to nine digits, which Foundation can't read: dropped).
    static func date(_ s: String) -> Date? {
        let plain = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: plain)
    }
}
