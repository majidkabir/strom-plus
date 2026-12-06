import Foundation

/// Day-ahead prices from Energinet's open Energi Data Service (no key, no account).
/// `DayAheadPrices` has 15-minute prices from 1 October 2025; `Elspotprices` has hourly prices before that.
enum EnergiData {
    static let base = URL(string: "https://api.energidataservice.dk/dataset/")!
    /// First slot covered by DayAheadPrices: 2025-10-01 00:00 Danish time.
    static let quarterStart = Date(timeIntervalSince1970: 1_759_269_600)

    enum Failure: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(let code): String(localized: "Energi Data Service answered \(code).")
            }
        }
    }

    /// Spot prices in DKK per MWh, keyed by slot, for slots from `from` to `to`.
    static func spot(area: PriceArea, from: Date, to: Date, session: URLSession = .shared) async throws -> [Slot: Double] {
        var out: [Slot: Double] = [:]
        if from < quarterStart {
            let part = try await fetch(dataset: "Elspotprices", time: "HourUTC", value: "SpotPriceDKK",
                                       area: area, from: from, to: min(to, quarterStart), session: session)
            out.merge(part) { _, new in new }
        }
        if to > quarterStart {
            let part = try await fetch(dataset: "DayAheadPrices", time: "TimeUTC", value: "DayAheadPriceDKK",
                                       area: area, from: max(from, quarterStart), to: to, session: session)
            out.merge(part) { _, new in new }
        }
        let range = Time.slots(from, to)
        return out.filter { range.contains($0.key) }
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = Time.zone
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let utcFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    private static func fetch(dataset: String, time: String, value: String, area: PriceArea,
                              from: Date, to: Date, session: URLSession) async throws -> [Slot: Double] {
        // The service filters by Danish date; ask a day wider on both sides and trim afterwards.
        var parts = URLComponents(url: base.appendingPathComponent(dataset), resolvingAgainstBaseURL: false)!
        parts.queryItems = [
            URLQueryItem(name: "start", value: dayFormat.string(from: Time.addDays(-1, to: from))),
            URLQueryItem(name: "end", value: dayFormat.string(from: Time.addDays(2, to: to))),
            URLQueryItem(name: "filter", value: "{\"PriceArea\":[\"\(area.rawValue)\"]}"),
            URLQueryItem(name: "columns", value: "\(time),\(value)"),
            URLQueryItem(name: "sort", value: "\(time) asc"),
            URLQueryItem(name: "limit", value: "0"),
        ]
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = 60
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw Failure.http(http.statusCode) }

        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let records = root?["records"] as? [[String: Any]] ?? []
        var points: [(Date, Double)] = []
        for r in records {
            guard let t = (r[time] as? String).flatMap({ utcFormat.date(from: String($0.prefix(19))) }),
                  let v = number(r[value]) else { continue }
            points.append((t, v))
        }
        points.sort { $0.0 < $1.0 }

        // Each price lasts until the next one (15 minutes or an hour).
        var out: [Slot: Double] = [:]
        for (i, p) in points.enumerated() {
            var length = i + 1 < points.count ? points[i + 1].0.timeIntervalSince(p.0) : 0
            if length <= 0 || length > 3600 {
                length = dataset == "Elspotprices" ? 3600 : Time.slotSeconds
            }
            let first = Time.slot(p.0)
            for s in first..<(first + max(1, Int(length / Time.slotSeconds))) { out[s] = p.1 }
        }
        return out
    }

    static func number(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s.replacingOccurrences(of: ",", with: ".")) }
        return nil
    }
}
