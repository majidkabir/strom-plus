import Foundation
import AuthenticationServices
import UIKit
import StromTesla

/// Connects Strøm+ to a Tesla straight from this phone, through the user's own Tesla developer app.
/// The car key is made here and its private part stays in the Keychain; commands are signed on the
/// phone with Tesla's vehicle-command library (mobile/tesla). The only thing online is the public key,
/// on a website the user controls (e.g. a free GitHub Pages site), because Tesla reads it from there.
@MainActor
final class TeslaLink: ObservableObject {
    static let shared = TeslaLink()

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

    private struct Tokens: Codable {
        var access: String
        var refresh: String
        var expires_at: Int
    }

    private let defaults = UserDefaults.standard

    /// The website that serves the public key, e.g. "name.github.io".
    @Published var domain: String {
        didSet {
            defaults.set(domain, forKey: "tesla.domain")
            if domain != oldValue { keyOnline = false }
        }
    }
    /// The website showed this phone's public key (kept, so leaving the setup doesn't undo the step).
    @Published private(set) var keyOnline: Bool { didSet { defaults.set(keyOnline, forKey: "tesla.keyOnline") } }
    @Published private(set) var clientID: String
    @Published private(set) var registered: Bool
    @Published private(set) var signedIn: Bool
    @Published private(set) var publicKey: String?

    var hasKey: Bool { Keychain.read("tesla.private") != nil }
    var isConnected: Bool { signedIn }
    var origin: String { "https://" + domain }
    var redirectURI: String { "https://" + domain + "/strom/callback.html" }
    var pairingURL: URL? { URL(string: "https://www.tesla.com/_ak/" + domain) }

    private init() {
        domain = defaults.string(forKey: "tesla.domain") ?? ""
        keyOnline = defaults.bool(forKey: "tesla.keyOnline")
        clientID = defaults.string(forKey: "tesla.client") ?? ""
        registered = defaults.bool(forKey: "tesla.registered")
        signedIn = Keychain.read("tesla.refresh") != nil
        publicKey = defaults.string(forKey: "tesla.public")
    }

    // MARK: Library calls (blocking Go code, run off the main thread)

    private func run<T: Decodable>(_ type: T.Type, _ work: @escaping @Sendable () -> String) async throws -> T {
        let json = await Task.detached(priority: .userInitiated) { work() }.value
        guard let data = json.data(using: .utf8) else { throw Failure(message: "No answer") }
        let a = try JSONDecoder().decode(Answer<T>.self, from: data)
        guard a.ok, let d = a.data else { throw Failure(message: a.error ?? String(localized: "Tesla sign-in failed.")) }
        return d
    }

    // MARK: Setup steps

    /// Step 1: a new car key. Its public part goes on the website.
    func makeKey() async throws {
        struct Pair: Decodable { var `private`: String; var `public`: String }
        let pair = try await run(Pair.self) { StromteslaNewKey() }
        Keychain.write(pair.private, for: "tesla.private")
        publicKey = pair.public
        defaults.set(pair.public, forKey: "tesla.public")
        registered = false
        defaults.set(false, forKey: "tesla.registered")
        keyOnline = false
    }

    /// Checks the website shows this phone's public key.
    func checkKeyOnline() async throws {
        guard let priv = Keychain.read("tesla.private") else { throw Failure(message: String(localized: "Connect the car first.")) }
        let d = domain
        _ = try await run(Bool.self) { StromteslaKeyOnline(d, priv) }
        keyOnline = true
    }

    /// Step 3: the developer app's client ID and secret; registers the website with Tesla.
    func setApp(clientID id: String, secret: String) async throws {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        try await checkKeyOnline()
        let d = domain
        _ = try await run(Bool.self) { StromteslaRegisterPartner(id, secret, d) }
        Keychain.write(secret, for: "tesla.secret")
        clientID = id
        defaults.set(id, forKey: "tesla.client")
        registered = true
        defaults.set(true, forKey: "tesla.registered")
    }

    /// Step 4: sign in with Tesla in a browser sheet. The website's callback page hands the code back.
    func signIn() async throws {
        guard let secret = Keychain.read("tesla.secret") else { throw Failure(message: String(localized: "Connect the car first.")) }
        let state = UUID().uuidString
        guard let url = URL(string: StromteslaSignInURL(clientID, redirectURI, state)) else { return }
        let back = try await WebSignIn.run(url: url, scheme: "stromplus")
        let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let e = items.first(where: { $0.name == "error" })?.value {
            throw Failure(message: "Tesla: " + e)
        }
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else {
            throw Failure(message: String(localized: "Tesla sign-in failed."))
        }
        let (id, redirect) = (clientID, redirectURI)
        let t = try await run(Tokens.self) { StromteslaExchangeCode(id, secret, code, redirect) }
        keep(t)
    }

    private func keep(_ t: Tokens) {
        Keychain.write(t.access, for: "tesla.access")
        if !t.refresh.isEmpty { Keychain.write(t.refresh, for: "tesla.refresh") }
        defaults.set(t.expires_at, forKey: "tesla.expires")
        signedIn = true
    }

    /// A valid access token, refreshed when it is about to run out.
    private func token() async throws -> String {
        let expires = defaults.integer(forKey: "tesla.expires")
        if let access = Keychain.read("tesla.access"), Double(expires) - Date().timeIntervalSince1970 > 300 {
            return access
        }
        guard let refresh = Keychain.read("tesla.refresh") else {
            signedIn = false
            throw Failure(message: String(localized: "Connect the car first."))
        }
        let id = clientID
        do {
            let t = try await run(Tokens.self) { StromteslaRefreshTokens(id, refresh) }
            keep(t)
            return t.access
        } catch let f as Failure where f.message.contains(" 400") || f.message.contains(" 401") {
            Keychain.write(nil, for: "tesla.refresh")
            signedIn = false
            throw Failure(message: String(localized: "Sign in with Tesla again."))
        }
    }

    // MARK: Cars

    func vehicles() async throws -> [Vehicle] {
        let t = try await token()
        return try await run([Vehicle].self) { StromteslaVehicles(t) }
    }

    /// Battery and limit, without waking the car.
    func charge(vin: String) async throws -> ChargeState {
        let t = try await token()
        return try await run(ChargeState.self) { StromteslaCharge(t, vin) }
    }

    func keyPaired(vin: String) async throws -> Bool {
        let t = try await token()
        return try await run(Bool.self) { StromteslaKeyPaired(t, vin) }
    }

    /// Wakes the car, sets the charge limit and a one-time charging schedule.
    func send(vin: String, start: Date, end: Date, limit: Int) async throws {
        let t = try await token()
        guard let priv = Keychain.read("tesla.private") else { throw Failure(message: String(localized: "Connect the car first.")) }
        let (s, e) = (Int64(start.timeIntervalSince1970), Int64(end.timeIntervalSince1970))
        _ = try await run(Bool.self) { StromteslaSendPlan(t, vin, priv, s, e, limit) }
    }

    func cancel(vin: String) async throws {
        let t = try await token()
        guard let priv = Keychain.read("tesla.private") else { return }
        _ = try await run(Bool.self) { StromteslaCancelPlan(t, vin, priv) }
    }

    /// Forgets the key, the app details and the sign-in on this phone.
    func disconnect() {
        for k in ["tesla.private", "tesla.secret", "tesla.refresh", "tesla.access"] { Keychain.write(nil, for: k) }
        for k in ["tesla.client", "tesla.registered", "tesla.expires", "tesla.public", "tesla.keyOnline", "tesla.clientDraft"] { defaults.removeObject(forKey: k) }
        clientID = ""; registered = false; signedIn = false; publicKey = nil; keyOnline = false
    }
}

/// What every StromTesla function returns.
private struct Answer<D: Decodable>: Decodable {
    var ok: Bool
    var error: String?
    var data: D?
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
