import Foundation

/// Usage and cost grouped into bars for one screen of the Usage tab.
enum Resolution: String, CaseIterable, Identifiable {
    case quarter, hour, day, month, year
    var id: String { rawValue }

    var label: String {
        switch self {
        case .quarter: "15 min"
        case .hour: "Hour"
        case .day: "Day"
        case .month: "Month"
        case .year: "Year"
        }
    }

    /// The calendar span one screen shows.
    var page: Calendar.Component? {
        switch self {
        case .quarter, .hour: .day
        case .day: .month
        case .month: .year
        case .year: nil
        }
    }

    var step: Calendar.Component {
        switch self {
        case .quarter: .minute
        case .hour: .hour
        case .day: .day
        case .month: .month
        case .year: .year
        }
    }
}

struct Bucket: Identifiable, Hashable {
    var start: Date
    var end: Date
    var kWh: Double
    var cost: Double
    /// Average price over all slots in the bucket (as if usage were flat).
    var marketPrice: Double?
    var hasUsage: Bool
    var id: Date { start }
    var paidPrice: Double? { kWh > 0.0001 ? cost / kWh : nil }
}

struct PageSummary {
    var kWh = 0.0
    var cost = 0.0
    var marketPrice: Double?
    var paidPrice: Double? { kWh > 0.0001 ? cost / kWh : nil }
    /// Positive means you paid less per kWh than the plain average.
    var timingGain: Double? {
        guard let paid = paidPrice, let market = marketPrice, market > 0 else { return nil }
        return (market - paid) / market
    }
}

@MainActor
enum Analysis {
    /// Bars for one page starting at `pageStart`.
    static func buckets(_ store: DataStore, _ res: Resolution, pageStart: Date) -> [Bucket] {
        let cal = Time.calendar
        let (from, to) = pageRange(store, res, pageStart)
        var out: [Bucket] = []
        var t = from
        let stepValue = res == .quarter ? 15 : 1
        while t < to {
            let next = min(cal.date(byAdding: res.step, value: stepValue, to: t) ?? to, to)
            out.append(bucket(store, t, next))
            t = next
        }
        return out
    }

    static func pageRange(_ store: DataStore, _ res: Resolution, _ pageStart: Date) -> (Date, Date) {
        let cal = Time.calendar
        if let page = res.page {
            return (pageStart, cal.date(byAdding: page, value: 1, to: pageStart) ?? pageStart)
        }
        let first = store.firstUsageSlot.map(Time.date) ?? .now
        let from = cal.dateInterval(of: .year, for: first)?.start ?? first
        let to = cal.dateInterval(of: .year, for: .now)?.end ?? .now
        return (from, to)
    }

    static func bucket(_ store: DataStore, _ from: Date, _ to: Date) -> Bucket {
        var kWh = 0.0, cost = 0.0, priceSum = 0.0, priceCount = 0, any = false
        for s in Time.slots(from, to) {
            let p = store.price(s)
            if let p { priceSum += p; priceCount += 1 }
            if let u = store.usage[s] {
                any = true
                kWh += u
                if let p { cost += u * p }
            }
        }
        return Bucket(start: from, end: to, kWh: kWh, cost: cost,
                      marketPrice: priceCount > 0 ? priceSum / Double(priceCount) : nil, hasUsage: any)
    }

    static func summary(_ buckets: [Bucket], store: DataStore) -> PageSummary {
        guard let first = buckets.first, let last = buckets.last else { return PageSummary() }
        var s = PageSummary()
        var priceSum = 0.0, n = 0
        for slot in Time.slots(first.start, last.end) where store.usage[slot] != nil {
            if let p = store.price(slot) { priceSum += p; n += 1 }
        }
        s.kWh = buckets.reduce(0) { $0 + $1.kWh }
        s.cost = buckets.reduce(0) { $0 + $1.cost }
        s.marketPrice = n > 0 ? priceSum / Double(n) : nil
        return s
    }
}

// MARK: - Insights

struct LoadEvent: Identifiable, Hashable {
    var start: Slot
    var end: Slot
    var kWh: Double
    var cost: Double
    var bestStart: Slot
    var bestCost: Double
    var id: Slot { start }
    var saving: Double { max(0, cost - bestCost) }
    var peakKW: Double
    var length: Int { end - start }
    var paidPrice: Double { kWh > 0 ? cost / kWh : 0 }
    var bestPrice: Double { kWh > 0 ? bestCost / kWh : 0 }

    /// A rough guess at what it was, from size and power.
    var guess: String {
        if peakKW >= 6 && kWh >= 5 { return "EV charging" }
        if peakKW >= 3 && length <= 8 { return "Oven, hob or dryer" }
        if kWh >= 1 && length >= 6 { return "Washing or dishwasher" }
        return "Big appliance"
    }

    var symbol: String {
        switch guess {
        case "EV charging": "car.fill"
        case "Oven, hob or dryer": "flame.fill"
        case "Washing or dishwasher": "washer.fill"
        default: "bolt.fill"
        }
    }
}

struct HourStat: Identifiable, Hashable {
    var hour: Int
    var kWh: Double       // average per day
    var price: Double?    // average full price
    var id: Int { hour }
}

struct DayScore: Identifiable, Hashable {
    var day: Date
    var gain: Double      // (market - paid) / market
    var kWh: Double
    var id: Date { day }
}

struct Insights {
    var from: Date
    var to: Date
    var days: Int
    var summary = PageSummary()
    var hours: [HourStat] = []
    var events: [LoadEvent] = []
    /// kWh above the always-on level.
    var flexibleKWh = 0.0
    var baseloadKW = 0.0
    var peakShareKWh = 0.0
    var peakShareCost = 0.0
    var dayScores: [DayScore] = []

    var eventSavings: Double { events.reduce(0) { $0 + $1.saving } }
    var savingsPerMonth: Double { days > 0 ? eventSavings / Double(days) * 30.4 : 0 }
    var baseloadPerYear: Double { baseloadKW * 24 * 365 }

    /// 0–100. 50 means you pay the plain average price; 100 means 20 % below it.
    var score: Int? {
        guard let g = summary.timingGain else { return nil }
        return Int(max(0, min(100, (50 + g * 250).rounded())))
    }

    var grade: String {
        guard let s = score else { return "No data yet" }
        switch s {
        case 80...: return "Excellent timing"
        case 60..<80: return "Good timing"
        case 40..<60: return "Average timing"
        default: return "Room to improve"
        }
    }

    /// Days in a row (ending with the latest day) where you beat the day's average price.
    var streak: Int {
        var n = 0
        for d in dayScores.reversed() { if d.gain >= 0 { n += 1 } else { break } }
        return n
    }

    /// The hour most big loads start in.
    var commonEventHour: Int? {
        let counts = Dictionary(grouping: events, by: { Time.hourOfDay($0.start) }).mapValues(\.count)
        return counts.max { $0.value < $1.value }?.key
    }

    var cheapestHours: [Int] {
        hours.filter { $0.price != nil }.sorted { $0.price! < $1.price! }.prefix(4).map(\.hour).sorted()
    }

    var dearestHours: [Int] {
        hours.filter { $0.price != nil }.sorted { $0.price! > $1.price! }.prefix(4).map(\.hour).sorted()
    }
}

extension Analysis {
    /// How you used power over the `days` days ending with the newest usage data.
    static func insights(_ store: DataStore, days: Int) -> Insights {
        let end = store.latestUsageDay.map { Time.addDays(1, to: $0) } ?? Time.startOfDay(.now)
        let start = Time.addDays(-days, to: end)
        var ins = Insights(from: start, to: end, days: 0)

        // Daily pass: baseline, peak hours, day score, big loads.
        var hourKWh = [Double](repeating: 0, count: 24)
        var hourPrice = [Double](repeating: 0, count: 24)
        var hourPriceN = [Int](repeating: 0, count: 24)
        var baseloads: [Double] = []
        var peakKWh = 0.0, peakCost = 0.0
        var total = PageSummary()
        var priceSum = 0.0, priceN = 0
        var day = start
        var dayCount = 0
        while day < end {
            let next = Time.addDays(1, to: day)
            let slots = Array(Time.slots(day, next))
            let use = slots.map { store.usage[$0] }
            let price = slots.map { store.price($0) }
            defer { day = next }
            guard use.compactMap({ $0 }).count >= slots.count - 8 else { continue }
            dayCount += 1

            var dKWh = 0.0, dCost = 0.0, dPriceSum = 0.0, dN = 0
            for i in slots.indices {
                guard let u = use[i] else { continue }
                let h = Time.hourOfDay(slots[i])
                hourKWh[h] += u
                dKWh += u
                if let p = price[i] {
                    dCost += u * p
                    dPriceSum += p; dN += 1
                    hourPrice[h] += p; hourPriceN[h] += 1
                }
            }
            total.kWh += dKWh
            total.cost += dCost
            priceSum += dPriceSum; priceN += dN
            if dN > 0, dKWh > 0 {
                let market = dPriceSum / Double(dN)
                ins.dayScores.append(DayScore(day: day, gain: (market - dCost / dKWh) / market, kWh: dKWh))
            }

            // The day's 16 dearest quarters (4 hours).
            let dearest = Set(slots.indices.filter { price[$0] != nil }.sorted { price[$0]! > price[$1]! }.prefix(16))
            for i in dearest { if let u = use[i], let p = price[i] { peakKWh += u; peakCost += u * p } }

            // Always-on level: the 20th percentile quarter.
            let sortedUse = use.compactMap { $0 }.sorted()
            let base = sortedUse[sortedUse.count / 5]
            baseloads.append(base * 4)
            for u in use.compactMap({ $0 }) { ins.flexibleKWh += max(0, u - base) }

            ins.events += events(store, slots: slots, use: use, base: base)
        }

        ins.days = dayCount
        ins.summary = total
        ins.summary.marketPrice = priceN > 0 ? priceSum / Double(priceN) : nil
        ins.hours = (0..<24).map { h in
            HourStat(hour: h, kWh: dayCount > 0 ? hourKWh[h] / Double(dayCount) : 0,
                     price: hourPriceN[h] > 0 ? hourPrice[h] / Double(hourPriceN[h]) : nil)
        }
        if !baseloads.isEmpty { ins.baseloadKW = baseloads.sorted()[baseloads.count / 2] }
        if total.kWh > 0 { ins.peakShareKWh = peakKWh / total.kWh }
        if total.cost > 0 { ins.peakShareCost = peakCost / total.cost }
        ins.events.sort { $0.saving > $1.saving }
        return ins
    }

    /// Runs of quarters well above the always-on level (≥ 1.2 kW extra), and what they would
    /// have cost if started at the cheapest time within 12 hours either side.
    private static func events(_ store: DataStore, slots: [Slot], use: [Double?], base: Double) -> [LoadEvent] {
        let extra = use.map { ($0 ?? 0) - base }
        let threshold = 0.3   // kWh per quarter = 1.2 kW
        var out: [LoadEvent] = []
        var i = 0
        while i < slots.count {
            guard extra[i] >= threshold else { i += 1; continue }
            var j = i
            // Allow one quiet quarter inside a run (a pause in a programme).
            while j + 1 < slots.count && (extra[j + 1] >= threshold || (j + 2 < slots.count && extra[j + 2] >= threshold && extra[j + 1] > 0.1)) {
                j += 1
            }
            let run = Array(i...j)
            let profile = run.map { max(0, extra[$0]) }
            let kWh = profile.reduce(0, +)
            defer { i = j + 1 }
            guard kWh >= 0.75 else { continue }
            let first = slots[i]
            let prices = run.map { store.price(slots[$0]) }
            guard prices.allSatisfy({ $0 != nil }) else { continue }
            let cost = zip(profile, prices).reduce(0) { $0 + $1.0 * $1.1! }

            // Try every start from 12 h before to 12 h after.
            var bestStart = first, bestCost = cost
            for shift in -48...48 where shift != 0 {
                var c = 0.0
                var ok = true
                for (k, kwh) in profile.enumerated() {
                    guard let p = store.price(first + shift + k) else { ok = false; break }
                    c += kwh * p
                }
                if ok && c < bestCost - 0.005 { bestCost = c; bestStart = first + shift }
            }
            out.append(LoadEvent(start: first, end: slots[j] + 1, kWh: kWh, cost: cost,
                                 bestStart: bestStart, bestCost: bestCost,
                                 peakKW: (profile.max() ?? 0) * 4))
        }
        return out
    }
}
