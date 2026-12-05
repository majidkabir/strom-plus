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
    /// Parts of `cost`: spot, grid with tariffs and tax, supplier add-on (all with VAT).
    var spotCost = 0.0
    var gridCost = 0.0
    var supplierCost = 0.0
    /// Average price over all slots in the bucket (as if usage were flat).
    var marketPrice: Double?
    var hasUsage: Bool
    /// Days in the bucket with usage data, to flag partial months and years.
    var daysWithUsage = 0
    var id: Date { start }
    var paidPrice: Double? { kWh > 0.0001 ? cost / kWh : nil }
}

struct PageSummary {
    var kWh = 0.0
    var cost = 0.0
    var spotCost = 0.0
    var gridCost = 0.0
    var supplierCost = 0.0
    var days = 0
    var marketPrice: Double?
    var paidPrice: Double? { kWh > 0.0001 ? cost / kWh : nil }
    /// Positive means you paid less per kWh than the plain average.
    var timingGain: Double? {
        guard let paid = paidPrice, let market = marketPrice, market > 0 else { return nil }
        return (market - paid) / market
    }
}

/// The current month so far and where the bill is heading.
struct MonthStatus {
    var month: Date
    var kWh: Double
    var cost: Double
    var days: Int
    var daysInMonth: Int
    var fixedPerMonth: Double
    /// The previous month's average cost per day, for comparison.
    var previousPerDay: Double?
    var forecast: Double { days > 0 ? cost / Double(days) * Double(daysInMonth) + fixedPerMonth : fixedPerMonth }
    var change: Double? {
        guard let p = previousPerDay, p > 0.1, days >= 7 else { return nil }
        return (cost / Double(days) - p) / p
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
        var b = Bucket(start: from, end: to, kWh: 0, cost: 0, hasUsage: false)
        var priceSum = 0.0, priceCount = 0, usageSlots = 0
        for s in Time.slots(from, to) {
            let parts = store.parts(s)
            if let parts { priceSum += parts.total; priceCount += 1 }
            if let u = store.usage[s] {
                b.hasUsage = true
                usageSlots += 1
                b.kWh += u
                if let parts {
                    b.spotCost += u * parts.spot
                    b.gridCost += u * parts.grid
                    b.supplierCost += u * parts.supplier
                }
            }
        }
        b.cost = b.spotCost + b.gridCost + b.supplierCost
        b.marketPrice = priceCount > 0 ? priceSum / Double(priceCount) : nil
        b.daysWithUsage = Int((Double(usageSlots) / 96).rounded())
        return b
    }

    static func summary(_ buckets: [Bucket], store: DataStore) -> PageSummary {
        guard let first = buckets.first, let last = buckets.last else { return PageSummary() }
        var s = PageSummary()
        var priceSum = 0.0, n = 0
        for slot in Time.slots(first.start, last.end) where store.usage[slot] != nil {
            if let p = store.price(slot) { priceSum += p; n += 1 }
        }
        for b in buckets {
            s.kWh += b.kWh
            s.cost += b.cost
            s.spotCost += b.spotCost
            s.gridCost += b.gridCost
            s.supplierCost += b.supplierCost
        }
        s.days = Int((Double(n) / 96).rounded())
        s.marketPrice = n > 0 ? priceSum / Double(n) : nil
        return s
    }

    /// The month of the newest usage data, with a forecast for the whole bill.
    static func month(_ store: DataStore) -> MonthStatus? {
        guard let latest = store.latestUsageDay else { return nil }
        let cal = Time.calendar
        guard let month = cal.dateInterval(of: .month, for: latest) else { return nil }
        let end = Time.addDays(1, to: latest)
        let now = bucket(store, month.start, end)
        guard now.hasUsage else { return nil }
        let days = cal.dateComponents([.day], from: month.start, to: end).day ?? 1
        var previous: Double?
        if let prevStart = cal.date(byAdding: .month, value: -1, to: month.start) {
            let p = bucket(store, prevStart, month.start)
            if p.daysWithUsage >= 20 { previous = p.cost / Double(p.daysWithUsage) }
        }
        return MonthStatus(month: month.start, kWh: now.kWh, cost: now.cost, days: days,
                           daysInMonth: cal.range(of: .day, in: .month, for: month.start)?.count ?? 30,
                           fixedPerMonth: store.setup.monthlyFixed, previousPerDay: previous)
    }
}

// MARK: - Insights

struct LoadEvent: Identifiable, Hashable {
    enum Kind { case car, cooking, appliance }

    var start: Slot
    var end: Slot
    var kWh: Double
    var cost: Double
    var bestStart: Slot
    var bestCost: Double
    var peakKW: Double
    var id: Slot { start }
    var length: Int { end - start }
    var paidPrice: Double { kWh > 0 ? cost / kWh : 0 }

    /// A guess from size, power and time of day. Cooking happens when you eat, so it is never counted as movable.
    var kind: Kind {
        if peakKW >= 6 && kWh >= 5 { return .car }
        let hour = Time.hourOfDay(start)
        if (16...18).contains(hour) && length <= 8 { return .cooking }
        return .appliance
    }

    var movable: Bool { kind != .cooking }
    var saving: Double { movable ? max(0, cost - bestCost) : 0 }

    var title: String {
        switch kind {
        case .car: "Car charging"
        case .cooking: "Cooking"
        case .appliance: "Washer, dryer or dishwasher"
        }
    }

    var symbol: String {
        switch kind {
        case .car: "car.fill"
        case .cooking: "frying.pan.fill"
        case .appliance: "washer.fill"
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

/// One concrete thing to do, with what it is worth.
struct SavingAction: Identifiable {
    var id: String
    var symbol: String
    var title: String
    var detail: String
    var perMonth: Double
    /// Only worth it if something is found; not part of the total.
    var maybe = false
}

struct Insights {
    var from: Date
    var to: Date
    var days: Int
    var summary = PageSummary()
    var hours: [HourStat] = []
    var events: [LoadEvent] = []
    var baseloadKW = 0.0
    var peakShareKWh = 0.0
    var peakShareCost = 0.0
    var dayScores: [DayScore] = []
    /// Timing gain over the same number of days just before, for the trend.
    var previousGain: Double?

    static func score(_ gain: Double?) -> Int? {
        gain.map { Int(max(0, min(100, (50 + $0 * 250).rounded()))) }
    }

    /// 0–100. 50 means you pay the plain average price; every 4 % below it adds 10 points.
    var score: Int? { Self.score(summary.timingGain) }
    var previousScore: Int? { Self.score(previousGain) }

    /// The score if the movable loads had run at their best time.
    var potentialScore: Int? {
        guard let market = summary.marketPrice, market > 0, summary.kWh > 0 else { return nil }
        let paid = (summary.cost - movableSavings) / summary.kWh
        return Self.score((market - paid) / market)
    }

    var movableSavings: Double { events.reduce(0) { $0 + $1.saving } }
    private func perMonth(_ total: Double) -> Double { days > 0 ? total / Double(days) * 30.4 : 0 }

    var grade: String {
        guard let s = score else { return "No data yet" }
        switch s {
        case 75...: return "Great timing"
        case 55..<75: return "Good timing"
        case 45..<55: return "Average timing"
        default: return "Room to save"
        }
    }

    /// Days in a row (ending with the latest day) where you beat the day's average price.
    var streak: Int {
        var n = 0
        for d in dayScores.reversed() { if d.gain >= 0 { n += 1 } else { break } }
        return n
    }

    var cheapestHours: [Int] {
        hours.filter { $0.price != nil }.sorted { $0.price! < $1.price! }.prefix(4).map(\.hour).sorted()
    }

    var dearestHours: [Int] {
        hours.filter { $0.price != nil }.sorted { $0.price! > $1.price! }.prefix(4).map(\.hour).sorted()
    }

    private func mostCommonHour(_ slots: [Slot]) -> Int? {
        let counts = Dictionary(grouping: slots, by: Time.hourOfDay).mapValues(\.count)
        return counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }

    /// What to change, biggest first, in kr per month.
    var actions: [SavingAction] {
        var out: [SavingAction] = []
        let car = events.filter { $0.kind == .car }
        let carSaving = perMonth(car.reduce(0) { $0 + $1.saving })
        if carSaving >= 5 {
            let late = car.filter { $0.saving >= 5 }
            let fromHour = mostCommonHour(late.map(\.start))
            let toHour = mostCommonHour(late.map(\.bestStart))
            let to = toHour.map { String(format: "%02d:00", $0) } ?? "night"
            let habit = fromHour.map { String(format: "Your costly charges start around %02d:00. ", $0) } ?? ""
            out.append(SavingAction(id: "car", symbol: "car.fill", title: "Charge the car from \(to)",
                                    detail: habit + "Set a scheduled start in the car app, or use Plan with \"ready by\".",
                                    perMonth: carSaving))
        }
        let machines = events.filter { $0.kind == .appliance }
        let machineSaving = perMonth(machines.reduce(0) { $0 + $1.saving })
        if machineSaving >= 3 {
            let cheap = cheapestHours.isEmpty ? "night" : Format.hourRanges(cheapestHours)
            out.append(SavingAction(id: "machines", symbol: "washer.fill", title: "Use the delay timer on machines",
                                    detail: "Washer, dryer and dishwasher: start them around \(cheap) instead of right away.",
                                    perMonth: machineSaving))
        }
        if baseloadKW >= 0.15, let price = summary.marketPrice {
            out.sort { $0.perMonth > $1.perMonth }
            out.append(SavingAction(id: "base", symbol: "powerplug.fill", title: "Check what is always on",
                                    detail: "\(Format.kW(baseloadKW)) runs day and night. Every 100 W you find (old freezer, standby, a heater) is worth this much.",
                                    perMonth: 0.1 * 24 * 30.4 * price, maybe: true))
            return out
        }
        return out.sorted { $0.perMonth > $1.perMonth }
    }

    var actionTotal: Double { actions.filter { !$0.maybe }.reduce(0) { $0 + $1.perMonth } }
}

extension Analysis {
    /// Paid price compared with the average price over a span.
    static func timingGain(_ store: DataStore, _ from: Date, _ to: Date) -> Double? {
        var kWh = 0.0, cost = 0.0, sum = 0.0, n = 0
        for s in Time.slots(from, to) {
            guard let u = store.usage[s], let p = store.price(s) else { continue }
            kWh += u; cost += u * p; sum += p; n += 1
        }
        guard n > 96, kWh > 0 else { return nil }
        let market = sum / Double(n)
        return (market - cost / kWh) / market
    }

    /// How you used power over the `days` days ending with the newest usage data.
    static func insights(_ store: DataStore, days: Int) -> Insights {
        let end = store.latestUsageDay.map { Time.addDays(1, to: $0) } ?? Time.startOfDay(.now)
        let start = Time.addDays(-days, to: end)
        var ins = Insights(from: start, to: end, days: 0)
        ins.previousGain = timingGain(store, Time.addDays(-days, to: start), start)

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

            ins.events += events(store, slots: slots, use: use, base: base)
        }

        ins.days = dayCount
        ins.summary = total
        ins.summary.days = dayCount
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
