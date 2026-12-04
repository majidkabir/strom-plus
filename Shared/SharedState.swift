import Foundation

/// Settings and recent prices kept in the App Group, so the widget can price a kWh exactly like the app.
enum SharedState {
    static let group = "group.com.majidkabir.stromplus"
    static let widgetKind = "StromPlusWidget"
    private static let setupKey = "price.setup"
    private static let pricesKey = "price.recent"

    static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

    static func loadSetup() -> PriceSetup {
        guard let data = defaults.data(forKey: setupKey),
              let setup = try? JSONDecoder().decode(PriceSetup.self, from: data) else { return PriceSetup() }
        return setup
    }

    static func save(_ setup: PriceSetup) {
        if let data = try? JSONEncoder().encode(setup) { defaults.set(data, forKey: setupKey) }
    }

    /// Spot prices (DKK/MWh) for yesterday, today and tomorrow, so the widget works offline.
    struct RecentPrices: Codable {
        var area: PriceArea
        var first: Slot
        var values: [Double?]

        func dictionary() -> [Slot: Double] {
            var out: [Slot: Double] = [:]
            for (i, v) in values.enumerated() { if let v { out[first + i] = v } }
            return out
        }
    }

    static func loadRecent() -> RecentPrices? {
        guard let data = defaults.data(forKey: pricesKey) else { return nil }
        return try? JSONDecoder().decode(RecentPrices.self, from: data)
    }

    static func saveRecent(area: PriceArea, spot: [Slot: Double], around now: Date = .now) {
        let from = Time.slot(Time.addDays(-1, to: Time.startOfDay(now)))
        let to = Time.slot(Time.addDays(2, to: Time.startOfDay(now)))
        let recent = RecentPrices(area: area, first: from, values: (from..<to).map { spot[$0] })
        if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: pricesKey) }
    }
}
