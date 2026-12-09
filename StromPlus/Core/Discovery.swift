import Foundation
import Network

/// Finds Home Assistant and evcc on the Wi-Fi. Both announce themselves (Bonjour): Home Assistant as
/// _home-assistant._tcp, evcc as an _http._tcp service named "evcc-…". Nothing leaves the local network.
enum Discovery {
    enum Kind { case homeAssistant, evcc }

    struct Found: Hashable, Identifiable {
        var name: String
        var address: String
        var id: String { address }
    }

    /// Looks for a few seconds and returns what answered.
    static func find(_ kind: Kind, seconds: Double = 4) async -> [Found] {
        let type = kind == .homeAssistant ? "_home-assistant._tcp" : "_http._tcp"
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
        let results = Results()
        browser.browseResultsChangedHandler = { all, _ in results.set(all) }
        browser.start(queue: .global())
        try? await Task.sleep(for: .seconds(seconds))
        browser.cancel()
        var out: [Found] = []
        for r in results.get() {
            guard case let .service(name, _, _, _) = r.endpoint else { continue }
            if kind == .evcc && !name.lowercased().hasPrefix("evcc") { continue }
            var txt: [String: String] = [:]
            if case let .bonjour(record) = r.metadata { txt = record.dictionary }
            // Both send their own address in the announcement; it is what their owners set up.
            if let own = txt["internal_url"] ?? txt["base_url"], own.hasPrefix("http") {
                out.append(Found(name: txt["location_name"] ?? name, address: own.trimmingCharacters(in: CharacterSet(charactersIn: "/"))))
            } else if let address = await resolve(r.endpoint) {
                out.append(Found(name: txt["location_name"] ?? name, address: address))
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.address).inserted }
    }

    /// The host and port behind a Bonjour name, by opening a connection to it.
    private static func resolve(_ endpoint: NWEndpoint) async -> String? {
        await withCheckedContinuation { cont in
            let c = NWConnection(to: endpoint, using: .tcp)
            let done = Once()
            c.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case let .hostPort(host, port)? = c.currentPath?.remoteEndpoint {
                        var h = "\(host)"
                        if let percent = h.firstIndex(of: "%") { h = String(h[..<percent]) }
                        if h.contains(":") { h = "[\(h)]" }
                        done.run { cont.resume(returning: "http://\(h):\(port)") }
                    } else {
                        done.run { cont.resume(returning: nil) }
                    }
                    c.cancel()
                case .failed, .cancelled:
                    done.run { cont.resume(returning: nil) }
                default: break
                }
            }
            c.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                done.run { cont.resume(returning: nil) }
                c.cancel()
            }
        }
    }

    private final class Results: @unchecked Sendable {
        private var value: Set<NWBrowser.Result> = []
        private let lock = NSLock()
        func set(_ v: Set<NWBrowser.Result>) { lock.lock(); value = v; lock.unlock() }
        func get() -> Set<NWBrowser.Result> { lock.lock(); defer { lock.unlock() }; return value }
    }

    private final class Once: @unchecked Sendable {
        private var done = false
        private let lock = NSLock()
        func run(_ f: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            f()
        }
    }
}
