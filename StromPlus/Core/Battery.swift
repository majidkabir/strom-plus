import Foundation

/// "What if I had a home battery?" Replays your own past days, hour by hour, with a battery that
/// charges from the grid in the cheapest hours and covers your own use in the dearest ones.
///
/// The rules, kept on purpose so the answer is never too rosy:
/// - One day at a time, starting and ending empty: the next day's prices are known by early afternoon,
///   so a day's plan is something you could really have made.
/// - Only your own use is covered: nothing is sold back to the grid.
/// - Every kWh charged costs the full price of that hour (spot, grid tariff, tax, VAT), and the losses too.
/// - The best plan for each day, given the battery's size, power and losses (a minimum-cost flow, not a rule of thumb).
struct BatterySpec: Hashable, Sendable {
    /// Usable capacity.
    var kWh: Double
    /// Highest charging and discharging power.
    var kW: Double
    /// Round trip: kWh you get back for each kWh put in.
    var roundTrip: Double

    /// Losses split evenly between charging and discharging.
    var stepEfficiency: Double { roundTrip.squareRoot() }
}

/// One past day, hour by hour.
struct BatteryDayInput: Sendable {
    var day: Date
    /// kWh used in each hour of the day (23 or 25 hours when the clocks change).
    var use: [Double]
    /// Full price of a kWh in each hour, use-weighted over its quarters.
    var price: [Double]
    /// Where each hour's price sits within the day.
    var level: [Level]
}

/// A day with the battery.
struct BatteryDay: Sendable, Identifiable {
    var day: Date
    var use: [Double]
    var price: [Double]
    var level: [Level]
    /// kWh taken from the grid into the battery, per hour.
    var charge: [Double]
    /// kWh the battery gave to the home, per hour.
    var discharge: [Double]
    /// kWh in the battery at the end of each hour.
    var stored: [Double]
    var costBefore: Double
    var costAfter: Double
    var saving: Double { costBefore - costAfter }
    var id: Date { day }
}

/// A month's totals for one battery.
struct BatteryMonth: Sendable, Identifiable, Hashable {
    var month: Date
    var days: Int
    var costBefore: Double
    var costAfter: Double
    /// kWh the battery gave to the home.
    var fromBattery: Double
    var saving: Double { costBefore - costAfter }
    var id: Date { month }
}

/// Everything the battery page shows, for every size on the size curve.
struct BatteryStudy: Sendable {
    var sizes: [Double]
    var kW: Double
    var roundTrip: Double
    var months: [Double: [BatteryMonth]]
    var days: Int
    /// Index of the day each size saved the most on.
    var bestDay: [Double: Int] = [:]

    func months(_ size: Double) -> [BatteryMonth] { months[size] ?? [] }
    func has(_ size: Double) -> Bool { months[size] != nil }
    /// Adds the sizes of another study (same days and battery) to this one.
    func merged(_ other: BatteryStudy) -> BatteryStudy {
        var s = self
        s.months.merge(other.months) { a, _ in a }
        s.bestDay.merge(other.bestDay) { a, _ in a }
        return s
    }


    /// Average saving per 30.4-day month for a size.
    func perMonth(_ size: Double) -> Double {
        let m = months(size)
        let d = m.reduce(0) { $0 + $1.days }
        guard d > 0 else { return 0 }
        return m.reduce(0) { $0 + $1.saving } / Double(d) * 30.4
    }

    func costBefore(_ size: Double) -> Double { months(size).reduce(0) { $0 + $1.costBefore } }
    func costAfter(_ size: Double) -> Double { months(size).reduce(0) { $0 + $1.costAfter } }
    func fromBattery(_ size: Double) -> Double { months(size).reduce(0) { $0 + $1.fromBattery } }

    /// Full cycles a day: energy delivered over the capacity.
    func cyclesPerDay(_ size: Double) -> Double {
        guard days > 0, size > 0 else { return 0 }
        return fromBattery(size) / size / Double(days)
    }
}

enum Battery {
    static let sizes: [Double] = stride(from: 2.5, through: 25, by: 2.5).map { $0 }

    // MARK: Data from the store

    /// Whole days with both usage and prices, from `from` to the newest usage, oldest first.
    @MainActor
    static func inputs(_ store: DataStore, from: Date) -> [BatteryDayInput] {
        guard let last = store.latestUsageDay else { return [] }
        var out: [BatteryDayInput] = []
        var day = Time.startOfDay(from)
        while day <= last {
            let next = Time.addDays(1, to: day)
            if let d = input(store, day, next) { out.append(d) }
            day = next
        }
        return out
    }

    @MainActor
    private static func input(_ store: DataStore, _ day: Date, _ next: Date) -> BatteryDayInput? {
        let slots = Array(Time.slots(day, next))
        guard slots.count >= 92, let scale = store.day(slots[0])?.scale else { return nil }
        var use: [Double] = [], price: [Double] = [], level: [Level] = []
        var i = 0
        while i < slots.count {
            let hour = slots[i..<min(i + 4, slots.count)]
            var u = 0.0, cost = 0.0, plain = 0.0
            for s in hour {
                guard let k = store.usage[s], let p = store.price(s) else { return nil }
                u += k; cost += k * p; plain += p
            }
            let p = u > 0.0001 ? cost / u : plain / Double(hour.count)
            use.append(u); price.append(p); level.append(scale.level(p))
            i += 4
        }
        return BatteryDayInput(day: day, use: use, price: price, level: level)
    }

    // MARK: The study

    /// Runs every size over the days, the sizes side by side on all cores. Pure, for a background task.
    static func study(_ days: [BatteryDayInput], kW: Double, roundTrip: Double, sizes: [Double] = Battery.sizes) -> BatteryStudy {
        var results = [(months: [BatteryMonth], best: Int?)](repeating: ([], nil), count: sizes.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: sizes.count) { i in
            let r = run(days, BatterySpec(kWh: sizes[i], kW: kW, roundTrip: roundTrip))
            lock.lock(); results[i] = r; lock.unlock()
        }
        var months: [Double: [BatteryMonth]] = [:], best: [Double: Int] = [:]
        for (i, size) in sizes.enumerated() {
            months[size] = results[i].months
            best[size] = results[i].best
        }
        return BatteryStudy(sizes: sizes, kW: kW, roundTrip: roundTrip, months: months, days: days.count, bestDay: best)
    }

    private static func run(_ days: [BatteryDayInput], _ spec: BatterySpec) -> (months: [BatteryMonth], best: Int?) {
        var byMonth: [Date: BatteryMonth] = [:]
        var top = 0.0, best: Int?
        for (i, d) in days.enumerated() {
            let r = simulate(d, spec)
            if r.saving > top { top = r.saving; best = i }
            let m = Time.calendar.dateInterval(of: .month, for: d.day)?.start ?? d.day
            var month = byMonth[m] ?? BatteryMonth(month: m, days: 0, costBefore: 0, costAfter: 0, fromBattery: 0)
            month.days += 1
            month.costBefore += r.costBefore
            month.costAfter += r.costAfter
            month.fromBattery += r.discharge.reduce(0, +)
            byMonth[m] = month
        }
        return (byMonth.values.sorted { $0.month < $1.month }, best)
    }

    // MARK: One day

    /// The cheapest way to run the battery through one day: a minimum-cost flow on the day's hours.
    /// Energy enters at an hour (bought at that hour's price, with the charging loss), waits in the
    /// battery (at most its size) and leaves at a later hour to cover use there (with the discharging loss).
    static func simulate(_ d: BatteryDayInput, _ spec: BatterySpec) -> BatteryDay {
        let n = d.use.count
        let eta = spec.stepEfficiency
        var g = CostFlow(nodes: n + 2)
        let source = n, sink = n + 1
        var chargeEdge = [Int](), dischargeEdge = [Int](), keepEdge = [Int]()
        for h in 0..<n {
            // Flow is counted as kWh inside the battery.
            chargeEdge.append(g.add(source, h, cap: spec.kW * eta, cost: d.price[h] / eta))
            dischargeEdge.append(g.add(h, sink, cap: min(spec.kW, d.use[h]) / eta, cost: -d.price[h] * eta))
            if h + 1 < n { keepEdge.append(g.add(h, h + 1, cap: spec.kWh, cost: 0)) }
        }
        g.run(source, sink)

        var charge = [Double](repeating: 0, count: n)
        var discharge = [Double](repeating: 0, count: n)
        var stored = [Double](repeating: 0, count: n)
        var before = 0.0, after = 0.0
        for h in 0..<n {
            charge[h] = g.flow(chargeEdge[h]) / eta
            discharge[h] = g.flow(dischargeEdge[h]) * eta
            stored[h] = h + 1 < n ? g.flow(keepEdge[h]) : 0
            before += d.use[h] * d.price[h]
            after += (d.use[h] - discharge[h] + charge[h]) * d.price[h]
        }
        // A plan that doesn't save isn't one anybody would run.
        if after > before {
            charge = Array(repeating: 0, count: n); discharge = charge; stored = charge; after = before
        }
        return BatteryDay(day: d.day, use: d.use, price: d.price, level: d.level, charge: charge,
                          discharge: discharge, stored: stored, costBefore: before, costAfter: after)
    }
}

// MARK: - With solar panels

/// An hour of a day with panels: what's still needed from the grid after the panels, and the surplus.
struct EnergyHour: Sendable {
    /// kWh of use the panels didn't cover.
    var load: Double
    /// Full price of a kWh this hour.
    var price: Double
    /// Surplus that would have been sold, and what a kWh of it earns.
    var paidSurplus: Double
    var sale: Double
    /// Surplus that earns nothing (sale price at or below zero).
    var freeSurplus: Double
}

/// What a battery does on a day with panels.
struct BatteryPlan: Sendable {
    /// kWh into the battery from the grid and from the panels, per hour.
    var fromGrid: [Double]
    var fromSun: [Double]
    /// kWh the battery gave to the home, per hour.
    var toHome: [Double]
    /// kWh in the battery at the end of each hour.
    var stored: [Double]
    /// kr the battery adds on this day: use it covers, minus grid charging and sales given up.
    var gain: Double

    static func none(_ n: Int) -> BatteryPlan {
        let z = [Double](repeating: 0, count: n)
        return BatteryPlan(fromGrid: z, fromSun: z, toHome: z, stored: z, gain: 0)
    }
}

extension Battery {
    /// The best use of a battery next to panels on one day (starting and ending empty): it can store surplus
    /// sun (giving up its sale) or charge from the grid, and covers use the panels didn't.
    /// A minimum-cost flow, checked against an LP solver.
    static func plan(_ hours: [EnergyHour], _ spec: BatterySpec) -> BatteryPlan {
        let n = hours.count
        guard n > 0, spec.kWh > 0 else { return .none(n) }
        let eta = spec.stepEfficiency
        var g = CostFlow(nodes: 2 * n + 2)
        let source = 2 * n, sink = 2 * n + 1
        var grid = [Int](), paid = [Int](), free = [Int](), out = [Int](), keep = [Int]()
        for (h, x) in hours.enumerated() {
            let into = n + h
            grid.append(g.add(source, into, cap: spec.kW * eta, cost: x.price / eta))
            paid.append(g.add(source, into, cap: x.paidSurplus * eta, cost: max(0, x.sale) / eta))
            free.append(g.add(source, into, cap: x.freeSurplus * eta, cost: 0))
            _ = g.add(into, h, cap: spec.kW * eta, cost: 0)
            out.append(g.add(h, sink, cap: min(spec.kW, x.load) / eta, cost: -x.price * eta))
            if h + 1 < n { keep.append(g.add(h, h + 1, cap: spec.kWh, cost: 0)) }
        }
        g.run(source, sink)
        var p = BatteryPlan.none(n)
        for h in 0..<n {
            p.fromGrid[h] = g.flow(grid[h]) / eta
            p.fromSun[h] = (g.flow(paid[h]) + g.flow(free[h])) / eta
            p.toHome[h] = g.flow(out[h]) * eta
            p.stored[h] = h + 1 < n ? g.flow(keep[h]) : 0
            let x = hours[h]
            p.gain += p.toHome[h] * x.price - p.fromGrid[h] * x.price - g.flow(paid[h]) / eta * max(0, x.sale)
        }
        if p.gain < 0 { return .none(n) }
        return p
    }
}

/// A small minimum-cost flow (successive shortest paths with a queue-based Bellman-Ford), for a day's
/// 23-25 hours. It only sends flow while a path still lowers the cost.
struct CostFlow {
    private var to: [Int] = [], cap: [Double] = [], cost: [Double] = [], start: [Double] = []
    private var edges: [[Int]]

    init(nodes: Int) { edges = Array(repeating: [], count: nodes) }

    /// Adds an edge and its reverse; returns the edge's index.
    mutating func add(_ a: Int, _ b: Int, cap c: Double, cost w: Double) -> Int {
        let i = to.count
        to.append(b); cap.append(max(0, c)); cost.append(w); start.append(max(0, c)); edges[a].append(i)
        to.append(a); cap.append(0); cost.append(-w); start.append(0); edges[b].append(i + 1)
        return i
    }

    func flow(_ e: Int) -> Double { max(0, start[e] - cap[e]) }

    mutating func run(_ s: Int, _ t: Int) {
        let n = edges.count
        let eps = 1e-9
        for _ in 0..<500 {
            var dist = [Double](repeating: .infinity, count: n)
            var via = [Int](repeating: -1, count: n)
            var queued = [Bool](repeating: false, count: n)
            var queue = [s]
            var head = 0
            dist[s] = 0; queued[s] = true
            while head < queue.count {
                let u = queue[head]; head += 1; queued[u] = false
                for e in edges[u] where cap[e] > eps {
                    let v = to[e], nd = dist[u] + cost[e]
                    if nd < dist[v] - eps {
                        dist[v] = nd; via[v] = e
                        if !queued[v] { queued[v] = true; queue.append(v) }
                    }
                }
                if head > 4096 { queue.removeFirst(head); head = 0 }
            }
            guard dist[t] < -eps else { return }
            var push = Double.infinity
            var v = t
            while v != s { let e = via[v]; push = min(push, cap[e]); v = to[e ^ 1] }
            guard push > eps, push.isFinite else { return }
            v = t
            while v != s { let e = via[v]; cap[e] -= push; cap[e ^ 1] += push; v = to[e ^ 1] }
        }
    }
}
