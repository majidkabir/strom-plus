import Foundation
import AuthenticationServices
import UIKit

/// Talks to Strøm+'s small Tesla server (server/tesla), which holds this phone's car key and
/// signs charge commands. The user's own Tesla developer app pays for the calls, so the
/// connection takes a few steps the first time; after that the app reads the battery and
/// sends charging times by itself.
@MainActor
final class TeslaLink: ObservableObject {
    static let shared = TeslaLink()
    static let base = URL(string: "https://tesla.sootcase.org")!

    struct Status: Codable, Equatable {
        var id: String
        var domain: String
        var origin: String
        var redirect_uri: String
        var pairing_url: String
        var has_app: Bool
        var registered: Bool
        var signed_in: Bool
        var token: String?
    }

    struct Vehicle: Codable, Identifiable, Hashable {
        var vin: String
        var name: String
        var state: String
        var id: String { vin }
    }

    struct ChargeState: Codable {
        var asleep: Bool
        var battery_level: Int
        var charge_limit: Int
        var charging_state: String
        var charger_power_kw: Double
        var minutes_to_full: Int
        var updated: Int
    }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    @Published private(set) var status: Status?

    private var token: String? { Keychain.read("tesla.token") }
    var isSetUp: Bool { token != nil }
    var isConnected: Bool { status?.signed_in == true }

    private init() {
        if let data = UserDefaults.standard.data(forKey: "tesla.status") {
            status = try? JSONDecoder().decode(Status.self, from: data)
        }
    }

    private func keep(_ s: Status) {
        var s = s
        if let t = s.token { Keychain.write(t, for: "tesla.token") }
        s.token = nil
        status = s
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "tesla.status")
    }

    // MARK: Calls

    private func call<T: Decodable>(_ method: String, _ path: String, body: Encodable? = nil, auth: Bool = true,
                                    timeout: TimeInterval = 30) async throws -> T {
        var req = URLRequest(url: Self.base.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = timeout
        if auth {
            guard let token else { throw Failure(message: String(localized: "Connect the car first.")) }
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            req.httpBody = try enc.encode(body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            if code == 401, msg == "unknown token" { forget() }
            throw Failure(message: msg ?? String(localized: "The Tesla connection answered \(code)."))
        }
        if T.self == Empty.self { return Empty() as! T }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct Empty: Decodable {}

    /// Step 1: a key pair and a web address of its own for this phone.
    func create() async throws {
        let s: Status = try await call("POST", "v1/accounts", auth: false)
        keep(s)
    }

    func refresh() async throws {
        let s: Status = try await call("GET", "v1/account")
        keep(s)
    }

    /// Step 3: the developer app's client ID and secret. Tesla checks them right away.
    func setApp(clientID: String, secret: String) async throws {
        let s: Status = try await call("PUT", "v1/account/app",
                                       body: ["client_id": clientID, "client_secret": secret], timeout: 60)
        keep(s)
    }

    /// Step 4: sign in with Tesla in a browser sheet; the server finishes the sign-in.
    func signIn() async throws {
        let r: [String: String] = try await call("POST", "v1/account/login")
        guard let s = r["url"], let url = URL(string: s) else { throw Failure(message: "No sign-in address") }
        let back = try await WebSignIn.run(url: url, scheme: "stromplus")
        if back.path == "/error" {
            let msg = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "message" }?.value
            throw Failure(message: msg ?? String(localized: "Tesla sign-in failed."))
        }
        try await refresh()
    }

    func vehicles() async throws -> [Vehicle] { try await call("GET", "v1/vehicles") }

    /// Battery and limit, without waking the car.
    func charge(vin: String) async throws -> ChargeState { try await call("GET", "v1/vehicles/\(vin)/charge") }

    func keyPaired(vin: String) async throws -> Bool {
        let r: [String: Bool] = try await call("GET", "v1/vehicles/\(vin)/key")
        return r["paired"] ?? false
    }

    private struct PlanBody: Encodable {
        var start: Date
        var end: Date
        var limit: Int
    }

    /// Wakes the car, sets the charge limit and a one-time charging schedule.
    func send(vin: String, start: Date, end: Date, limit: Int) async throws {
        let _: [String: Bool] = try await call("PUT", "v1/vehicles/\(vin)/plan",
                                               body: PlanBody(start: start, end: end, limit: limit), timeout: 160)
    }

    func cancel(vin: String) async throws {
        let _: [String: Bool] = try await call("DELETE", "v1/vehicles/\(vin)/plan", timeout: 160)
    }

    /// Removes the key, the app details and the sign-in from the server and this phone.
    func disconnect() async {
        if token != nil { _ = try? await call("DELETE", "v1/account") as Empty }
        forget()
    }

    private func forget() {
        Keychain.write(nil, for: "tesla.token")
        UserDefaults.standard.removeObject(forKey: "tesla.status")
        status = nil
    }
}

/// A browser sheet for signing in, returning the URL the sign-in ends on.
@MainActor
enum WebSignIn {
    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    private static let anchor = Anchor()

    static func run(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { url, error in
                if let url { cont.resume(returning: url) } else {
                    cont.resume(throwing: error ?? TeslaLink.Failure(message: String(localized: "Sign-in was cancelled.")))
                }
            }
            session.presentationContextProvider = anchor
            session.prefersEphemeralWebBrowserSession = false
            session.start()
        }
    }
}
