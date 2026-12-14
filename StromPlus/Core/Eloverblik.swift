import Foundation

/// Your own meter data from DataHub through Eloverblik's customer API.
/// You create the refresh token yourself on eloverblik.dk (menu → API-adgang → Opret token); it lasts a year.
actor Eloverblik {
    static let base = URL(string: "https://api.eloverblik.dk/customerapi/api/")!

    /// Eloverblik's tokens are JWTs: three base64url parts, the first starting "eyJ".
    nonisolated static func looksLikeToken(_ text: String) -> Bool {
        text.hasPrefix("eyJ") && (100...8000).contains(text.count) && text.filter { $0 == "." }.count == 2
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    enum Failure: LocalizedError {
        case badToken, busy, http(Int, String), service(String), noMeter

        var errorDescription: String? {
            switch self {
            case .badToken: String(localized: "Eloverblik did not accept the token. Create a new one on eloverblik.dk under API-adgang (API access) and paste it in Settings.")
            case .busy: String(localized: "Eloverblik is busy right now. Try again in a few minutes.")
            case .http(let code, let text): String(localized: "Eloverblik answered \(code)") + (text.isEmpty ? "" : ": " + text)
            case .service(let text): "Eloverblik: \(text)"
            case .noMeter: String(localized: "No electricity meter was found for this token.")
            }
        }
    }

    struct MeteringPoint: Codable, Hashable, Identifiable {
        var id: String
        var type: String
        var address: String
        var postcode: String?
        var city: String?
        var supplier: String?
        var gridOperator: String?

        var isConsumption: Bool { type == "E17" || type.isEmpty }
    }

    struct Charges {
        var tariffs: [Tariff]
        /// kr per month without VAT.
        var subscriptionsMonthly: Double
    }

    private let refreshToken: String
    private var access: (token: String, at: Date)?
    private let session: URLSession

    init(refreshToken: String) {
        self.refreshToken = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config)
    }

    // MARK: - Calls

    func meteringPoints() async throws -> [MeteringPoint] {
        let json = try await call("meteringpoints/meteringpoints?includeAll=false", body: nil)
        let rows = json["result"] as? [[String: Any]] ?? []
        let points = rows.compactMap { r -> MeteringPoint? in
            guard let id = r["meteringPointId"] as? String else { return nil }
            let street = [r["streetName"] as? String, r["buildingNumber"] as? String].compactMap { $0 }.joined(separator: " ")
            return MeteringPoint(id: id,
                                 type: r["typeOfMP"] as? String ?? "",
                                 address: street,
                                 postcode: r["postcode"] as? String,
                                 city: r["cityName"] as? String,
                                 supplier: r["balanceSupplierName"] as? String,
                                 gridOperator: r["gridOperatorName"] as? String)
        }
        if points.isEmpty { throw Failure.noMeter }
        return points
    }

    /// kWh per slot: what you bought (consumption) and what went to the grid (production series on the same meter).
    struct Series {
        var bought: [Slot: Double] = [:]
        var sold: [Slot: Double] = [:]
    }

    /// kWh you bought per slot. Hourly readings are spread evenly over their four quarters.
    func usage(meter: String, from: Date, to: Date) async throws -> [Slot: Double] {
        try await series(meter: meter, from: from, to: to).bought
    }

    /// Both directions. On a consumption meter, a production series (A01) is power from your own panels sent to the
    /// grid; on a "supply to grid" point every series is.
    func series(meter: String, from: Date, to: Date, allSold: Bool = false) async throws -> Series {
        let path = "meterdata/gettimeseries/\(Self.day.string(from: from))/\(Self.day.string(from: to))/Actual"
        let json = try await call(path, body: Self.body(meter))
        var out = Series()
        for result in json["result"] as? [[String: Any]] ?? [] {
            try Self.check(result)
            guard let doc = result["MyEnergyData_MarketDocument"] as? [String: Any] else { continue }
            for series in doc["TimeSeries"] as? [[String: Any]] ?? [] {
                let sold = allSold || (series["businessType"] as? String) == "A01"
                for period in series["Period"] as? [[String: Any]] ?? [] {
                    let step: Int
                    switch period["resolution"] as? String {
                    case "PT15M": step = 1
                    case "PT1H": step = 4
                    default: continue
                    }
                    guard let interval = period["timeInterval"] as? [String: Any],
                          let start = (interval["start"] as? String).flatMap(Self.parseDate) else { continue }
                    let first = Time.slot(start)
                    for point in period["Point"] as? [[String: Any]] ?? [] {
                        guard let pos = EnergiData.number(point["position"]).map({ Int($0) }),
                              let qty = EnergiData.number(point["out_Quantity.quantity"]) else { continue }
                        // A02 means "not available".
                        if (point["out_Quantity.quality"] as? String) == "A02" { continue }
                        let slot = first + (pos - 1) * step
                        for s in slot..<(slot + step) {
                            if sold { out.sold[s, default: 0] += qty / Double(step) } else { out.bought[s] = qty / Double(step) }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Types of metering point that count power sent to the grid: D06 "leveret til net", D04 surplus production (group 6).
    static let toGrid: Set<String> = ["D06", "D04"]

    /// The point under your meter that counts power your panels send to the grid, if DataHub has one.
    func gridPoint(of meter: String) async throws -> String? {
        let json = try await call("meteringpoints/meteringpoints?includeAll=true", body: nil)
        for r in json["result"] as? [[String: Any]] ?? [] {
            if (r["meteringPointId"] as? String) == meter,
               let kid = (r["childMeteringPoints"] as? [[String: Any]] ?? []).first(where: { Self.toGrid.contains($0["typeOfMP"] as? String ?? "") }),
               let id = kid["meteringPointId"] as? String { return id }
            if (r["parentMeteringPointId"] as? String) == meter, Self.toGrid.contains(r["typeOfMP"] as? String ?? ""),
               let id = r["meteringPointId"] as? String { return id }
        }
        return nil
    }

    func charges(meter: String) async throws -> Charges {
        let json = try await call("meteringpoints/meteringpoint/getcharges", body: Self.body(meter))
        var tariffs: [Tariff] = []
        var monthly = 0.0
        for result in json["result"] as? [[String: Any]] ?? [] {
            try Self.check(result)
            guard let charges = result["result"] as? [String: Any] else { continue }
            for t in charges["tariffs"] as? [[String: Any]] ?? [] {
                let prices = (t["prices"] as? [[String: Any]] ?? [])
                    .compactMap { p -> (Int, Double)? in
                        guard let pos = EnergiData.number(p["position"]), let v = EnergiData.number(p["price"]) else { return nil }
                        return (Int(pos), v)
                    }
                    .sorted { $0.0 < $1.0 }
                    .map(\.1)
                guard !prices.isEmpty else { continue }
                let quarters: [Double]
                switch prices.count {
                case 96: quarters = prices
                case 24: quarters = (0..<96).map { prices[$0 / 4] }
                case 92...100: quarters = (0..<96).map { prices[min($0, prices.count - 1)] }
                case 23...25: quarters = (0..<96).map { prices[min($0 / 4, prices.count - 1)] }
                default: quarters = Array(repeating: prices[0], count: 96)
                }
                tariffs.append(Tariff(name: t["name"] as? String ?? "Tariff",
                                      owner: t["owner"] as? String ?? "",
                                      validFrom: (t["validFromDate"] as? String).flatMap(Self.parseDate) ?? .distantPast,
                                      validTo: (t["validToDate"] as? String).flatMap(Self.parseDate),
                                      quarters: quarters))
            }
            let now = Date()
            for s in charges["subscriptions"] as? [[String: Any]] ?? [] {
                let to = (s["validToDate"] as? String).flatMap(Self.parseDate)
                if let to, to < now { continue }
                let price = EnergiData.number(s["price"]) ?? 0
                let quantity = EnergiData.number(s["quantity"]) ?? 1
                // Subscriptions are monthly (P1M) or daily; normalise to a month.
                let perMonth = (s["periodType"] as? String) == "P1D" ? 30.4 : 1
                monthly += price * max(quantity, 1) * perMonth
            }
        }
        return Charges(tariffs: tariffs, subscriptionsMonthly: monthly)
    }

    // MARK: - Plumbing

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Time.zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func parseDate(_ text: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: text) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: text) { return d }
        // Some fields have no zone; DataHub means Danish time then.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Time.zone
        for (pattern, length) in [("yyyy-MM-dd'T'HH:mm:ss", 19), ("yyyy-MM-dd", 10)] {
            f.dateFormat = pattern
            if let d = f.date(from: String(text.prefix(length))) { return d }
        }
        return nil
    }

    private static func body(_ meter: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["meteringPoints": ["meteringPoint": [meter]]])
    }

    private static func check(_ result: [String: Any]) throws {
        if let ok = result["success"] as? Bool, !ok {
            let text = result["errorText"] as? String ?? "unknown error"
            // "NoValidCompanyRelationFound" and similar just mean an empty answer.
            if text.lowercased().contains("nodata") || text.lowercased().contains("no data") { return }
            throw Failure.service(text)
        }
    }

    private func accessToken() async throws -> String {
        if let access, Date().timeIntervalSince(access.at) < 12 * 3600 { return access.token }
        var request = URLRequest(url: Self.base.appendingPathComponent("token"))
        request.setValue("Bearer " + refreshToken, forHTTPHeaderField: "Authorization")
        let data = try await send(request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["result"] as? String else { throw Failure.badToken }
        access = (token, Date())
        return token
    }

    private func call(_ path: String, body: Data?) async throws -> [String: Any] {
        let token = try await accessToken()
        var request = URLRequest(url: URL(string: path, relativeTo: Self.base)!)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data = try await send(request)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Eloverblik is often busy (429/503); wait and retry a few times before giving up.
    private func send(_ request: URLRequest) async throws -> Data {
        let waits: [UInt64] = [3, 10, 30]
        var attempt = 0
        while true {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200: return data
            case 401, 403: throw Failure.badToken
            case 429, 500, 502, 503, 504:
                guard attempt < waits.count else { throw code == 429 || code == 503 ? Failure.busy : Failure.http(code, "") }
                try await Task.sleep(nanoseconds: waits[attempt] * 1_000_000_000)
                attempt += 1
            default:
                throw Failure.http(code, String(data: data.prefix(200), encoding: .utf8) ?? "")
            }
        }
    }
}
