import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Home Assistant on your home network. You sign in on Home Assistant's own page; Strøm+ gets a token for your
/// user and keeps it in the Keychain. It reads your meter sensors and, when you tap Auto-start, writes one
/// automation per appliance.
final class HomeAssistant {
    let base: String
    private var tokens: Tokens
    private let saved: (Tokens) -> Void

    /// A sign-in. `refresh` is nil for a long-lived token pasted by hand.
    struct Tokens: Codable, Hashable {
        var access: String
        var expires: Date?
        var refresh: String?
    }

    struct Failure: LocalizedError {
        var message: String
        var code = 0
        var signedOut: Bool { code == 401 || code == 403 }
        var errorDescription: String? { message }
    }

    struct Entity: Hashable, Identifiable {
        var id: String
        var state: String
        var name: String
        var unit: String?
        var deviceClass: String?
        var automationID: String?
        var lastTriggered: Date?
        var isPriceSensor = false
        var domain: String { String(id.prefix { $0 != "." }) }
        var number: Double? { Double(state) }
    }

    init(_ address: String, tokens: Tokens, saved: @escaping (Tokens) -> Void = { _ in }) {
        base = HomeAssistant.normalise(address)
        self.tokens = tokens
        self.saved = saved
    }

    func config() async throws -> (zone: TimeZone, name: String?, version: String?) {
        let o = try await json("api/config") as? [String: Any] ?? [:]
        return (TimeZone(identifier: o["time_zone"] as? String ?? "") ?? Time.zone, o["location_name"] as? String, o["version"] as? String)
    }

    func states() async throws -> [Entity] {
        (try await json("api/states") as? [[String: Any]] ?? []).compactMap(Self.entity)
    }

    func state(_ id: String) async throws -> Entity? {
        let (data, code) = try await call("api/states/\(id)", allow404: true)
        if code == 404 { return nil }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap(Self.entity)
    }

    /// A counter's readings between two moments, oldest first, in its own unit.
    func readings(_ id: String, from: Date, to: Date) async throws -> [Reading] {
        let iso = ISO8601DateFormatter()
        let q = "filter_entity_id=\(enc(id))&end_time=\(enc(iso.string(from: to)))&minimal_response&no_attributes"
        let rows = (try await json("api/history/period/\(iso.string(from: from))?\(q)") as? [[[String: Any]]])?.first ?? []
        return rows.compactMap { o in
            guard let v = (o["state"] as? String).flatMap(Double.init),
                  let at = ((o["last_changed"] ?? o["last_updated"]) as? String).flatMap(Evcc.date) else { return nil }
            return Reading(at: at, kWh: v)
        }
    }

    /// Only an administrator may write automations; the sign-in itself is fine.
    struct NeedsAdmin: LocalizedError {
        var errorDescription: String? {
            String(localized: "Only a Home Assistant administrator can add automations. Sign in as an administrator, or ask one to sign in.")
        }
    }

    /// Writes (or rewrites) Strøm+'s automation for one appliance. Needs an administrator sign-in.
    func saveAutomation(id: String, _ c: HaAutomation.Config) async throws {
        do {
            try await postAutomation(id, Self.automation(id, c, current: true))
        } catch let f as Failure where f.code == 400 && f.message.contains("extra keys") {
            // Home Assistant before 2024.10 only knows the older words (trigger/platform, action/service).
            try await postAutomation(id, Self.automation(id, c, current: false))
        }
    }

    private static func automation(_ id: String, _ c: HaAutomation.Config, current: Bool) -> [String: Any] {
        [
            "id": id, "alias": c.alias, "description": c.description, "mode": "single",
            (current ? "triggers" : "trigger"): [[(current ? "trigger" : "platform"): "time", "at": c.at]],
            (current ? "conditions" : "condition"): [["condition": "template", "value_template": "{{ now().date() | string == '\(c.date)' }}"]],
            (current ? "actions" : "action"): [[(current ? "action" : "service"): c.action, "target": ["entity_id": c.entity]] as [String: Any]],
        ]
    }

    private func postAutomation(_ id: String, _ body: [String: Any]) async throws {
        do {
            _ = try await call("api/config/automation/config/\(id)", method: "POST", body: try JSONSerialization.data(withJSONObject: body))
        } catch let f as Failure where f.code == 401 || f.code == 403 {
            // The sign-in works (it just read the states), so 401 here means the user isn't an administrator.
            throw NeedsAdmin()
        }
    }

    /// Removes Strøm+'s automation. Already gone is fine (Home Assistant says 400 "not found" for that).
    func deleteAutomation(id: String) async throws {
        do {
            _ = try await call("api/config/automation/config/\(id)", method: "DELETE", allow404: true)
        } catch let f as Failure where f.code == 400 && f.message.lowercased().contains("not found") {
            return
        }
    }

    /// Entities an appliance can be started with: switches, scripts, buttons and the like, by name.
    static func starters(_ all: [Entity]) -> [Entity] {
        all.filter { ["switch", "script", "button", "input_boolean", "input_button"].contains($0.domain) }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    // MARK: sign-in

    /// Home Assistant's sign-in for apps (IndieAuth). The app is identified by its web page.
    enum Auth {
        static let clientID = "https://majidkabir.github.io/strom/"
        static let redirect = "stromplus://ha-auth"

        static func authorizeURL(_ base: String, state: String) -> URL? {
            var c = URLComponents(string: HomeAssistant.normalise(base) + "/auth/authorize")
            c?.queryItems = [.init(name: "response_type", value: "code"), .init(name: "client_id", value: clientID),
                             .init(name: "redirect_uri", value: redirect), .init(name: "state", value: state)]
            return c?.url
        }

        static func exchange(_ base: String, code: String) async throws -> Tokens {
            try await token(base, ["grant_type": "authorization_code", "code": code, "client_id": clientID], keep: nil)
        }

        static func refresh(_ base: String, refresh: String) async throws -> Tokens {
            try await token(base, ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID], keep: refresh)
        }

        private static func token(_ base: String, _ form: [String: String], keep: String?) async throws -> Tokens {
            guard let url = URL(string: HomeAssistant.normalise(base) + "/auth/token") else { throw Failure(message: "Bad address") }
            var r = URLRequest(url: url, timeoutInterval: 20)
            r.httpMethod = "POST"
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.httpBody = form.map { "\($0.key)=\(enc($0.value))" }.joined(separator: "&").data(using: .utf8)
            let (data, response) = try await URLSession.shared.data(for: r)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = o["access_token"] as? String else {
                throw Failure(message: "Sign-in failed (\(code))", code: code == 400 ? 401 : code)
            }
            let seconds = (o["expires_in"] as? NSNumber)?.doubleValue ?? 1800
            return Tokens(access: access, expires: Date().addingTimeInterval(seconds), refresh: o["refresh_token"] as? String ?? keep)
        }
    }

    private func fresh() async throws -> String {
        guard let refresh = tokens.refresh else { return tokens.access }
        if let e = tokens.expires, Date() < e.addingTimeInterval(-60) { return tokens.access }
        tokens = try await Auth.refresh(base, refresh: refresh)
        saved(tokens)
        return tokens.access
    }

    // MARK: plumbing

    private func call(_ path: String, method: String = "GET", body: Data? = nil, allow404: Bool = false) async throws -> (Data, Int) {
        guard let url = URL(string: "\(base)/\(path)") else { throw Failure(message: "Bad address") }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = method
        r.setValue("Bearer \(try await fresh())", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(code) || (allow404 && code == 404) { return (data, code) }
        throw Failure(message: "Home Assistant answered \(code) \(String(decoding: data.prefix(200), as: UTF8.self))", code: code)
    }

    private func json(_ path: String) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await call(path).0)
    }

    private static func entity(_ o: [String: Any]) -> Entity? {
        guard let id = o["entity_id"] as? String else { return nil }
        let a = o["attributes"] as? [String: Any] ?? [:]
        return Entity(id: id, state: o["state"] as? String ?? "", name: a["friendly_name"] as? String ?? id,
                      unit: a["unit_of_measurement"] as? String, deviceClass: a["device_class"] as? String,
                      automationID: a["id"] as? String,
                      lastTriggered: (a["last_triggered"] as? String).flatMap(Evcc.date),
                      isPriceSensor: a["tomorrow_valid"] != nil && a["today"] != nil)
    }

    /// "homeassistant.local" → "http://homeassistant.local:8123"; a full address is kept.
    static func normalise(_ address: String) -> String {
        var a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while a.hasSuffix("/") { a.removeLast() }
        if !a.hasPrefix("http://") && !a.hasPrefix("https://") { a = "http://" + a }
        let afterScheme = a.components(separatedBy: "://")[1]
        let host = afterScheme.split(separator: "/").first.map(String.init) ?? afterScheme
        if !host.contains(":") && a.hasPrefix("http://") { a = a.replacingOccurrences(of: "://" + host, with: "://" + host + ":8123") }
        return a
    }
}

private func enc(_ s: String) -> String {
    s.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
}
