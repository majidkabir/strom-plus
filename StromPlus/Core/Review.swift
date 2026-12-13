import Foundation

/// When to ask for an App Store rating: only after the app has been opened on
/// a few different days (so it has been useful), never in the first week,
/// at most once per version and once every 120 days. iOS itself also shows
/// the prompt at most 3 times a year.
enum Review {
    static let minDays = 4
    static let minAgeDays = 7.0
    static let gapDays = 120.0

    struct State: Codable, Equatable {
        var firstOpen: Date
        var days: Set<String> = []
        var lastAsk: Date?
        var lastVersion: String?
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "Europe/Copenhagen")!, from: date)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    /// Records an opening and says whether to ask now.
    static func opened(_ state: inout State, now: Date, version: String, hasData: Bool) -> Bool {
        state.days.insert(dayKey(now))
        if state.days.count > 60 { state.days = Set(state.days.sorted().suffix(60)) }
        guard hasData,
              state.days.count >= minDays,
              now.timeIntervalSince(state.firstOpen) >= minAgeDays * 86400,
              state.lastVersion != version else { return false }
        if let last = state.lastAsk, now.timeIntervalSince(last) < gapDays * 86400 { return false }
        state.lastAsk = now
        state.lastVersion = version
        return true
    }

    private static let key = "reviewState"

    static func load(now: Date) -> State {
        if let d = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode(State.self, from: d) { return s }
        return State(firstOpen: now)
    }

    static func store(_ s: State) {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key) }
    }
}
