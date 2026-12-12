import Foundation

/// Which periods to ask Eloverblik for. Besides the new days (and the last few, which DataHub can still correct),
/// any whole days missing between the first and the latest reading are asked for again: a request that failed
/// once (Eloverblik busy or briefly broken) must not leave a hole in the history for good. Same as Android.
enum UsageGaps {
    static let chunkDays = 30

    /// `holes` = also ask again for missing days inside the history (the app does that at most once a day).
    static func ranges(_ usage: some Collection<Slot>, historyStart: Date, today: Date, holes: Bool = true) -> [(Date, Date)] {
        if usage.isEmpty { return split(historyStart, today) }
        let days = Set(usage.map { Time.startOfDay(Time.date($0)) })
        guard let first = days.min(), let last = days.max() else { return split(historyStart, today) }
        // The newest days first (again from a few days back), so a hole that fails can't hold them up.
        var out = split(max(historyStart, Time.addDays(-4, to: last)), today)
        // Days before the first reading (a first request that failed, or before you moved in).
        if holes, first > historyStart { out += split(historyStart, first) }
        var day = max(first, historyStart)
        var holeStart: Date?
        while holes, day < last {
            if !days.contains(day) {
                if holeStart == nil { holeStart = day }
            } else if let h = holeStart {
                out += split(h, day)
                holeStart = nil
            }
            day = Time.addDays(1, to: day)
        }
        return out
    }

    /// At most `chunkDays` per request.
    static func split(_ from: Date, _ to: Date) -> [(Date, Date)] {
        var out: [(Date, Date)] = []
        var a = from
        while a < to {
            let b = min(Time.addDays(chunkDays, to: a), to)
            out.append((a, b))
            a = b
        }
        return out
    }
}
