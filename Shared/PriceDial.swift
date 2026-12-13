import SwiftUI

// The price clock: the next 24 hours laid out like the sun's day, noon at the top and midnight at the bottom.
// Shared by the app (Now) and the widgets.

/// One ray of the price clock: a stretch of time and what a kWh costs in it.
struct DialBar: Identifiable, Hashable {
    var start: Date
    /// Where it sits on the dial: hours since local midnight at its middle (0..<24).
    var position: Double
    /// Its length in hours: 1, or 0.25 for a quarter.
    var span: Double
    /// nil while the price isn't published yet.
    var price: Double?
    var level: Level
    var id: Date { start }
}

/// Sunrise and sunset, for the clock's daylight ring.
enum Daylight {
    /// As hours of the Danish clock, from the standard sunrise equation (NOAA's short form). Denmark's middle by default.
    static func hours(on date: Date, latitude: Double = 56.0, longitude: Double = 10.5) -> (rise: Double, set: Double) {
        let rad = Double.pi / 180
        let n = Double(Time.calendar.ordinality(of: .day, in: .year, for: date) ?? 1)
        let y = 2 * Double.pi / 365 * (n - 0.5)
        let eotA = 0.000075 + 0.001868 * cos(y) - 0.032077 * sin(y)
        let eotB = 0.014615 * cos(2 * y) + 0.040849 * sin(2 * y)
        let eot = 229.18 * (eotA - eotB)
        let declA = 0.006918 - 0.399912 * cos(y) + 0.070257 * sin(y)
        let declB = 0.006758 * cos(2 * y) - 0.000907 * sin(2 * y)
        let declC = 0.002697 * cos(3 * y) - 0.00148 * sin(3 * y)
        let decl = declA - declB - declC
        let top = cos(90.833 * rad) - sin(latitude * rad) * sin(decl)
        let cosH = top / (cos(latitude * rad) * cos(decl))
        let half = acos(max(-1, min(1, cosH))) / rad / 15
        let offset = Double(Time.zone.secondsFromGMT(for: date)) / 3600
        let noon = 12 + offset - longitude / 15 - eot / 60
        return (noon - half, noon + half)
    }
}

/// Where things sit on the dial, for a given size.
struct DialGeometry {
    var size: CGSize
    var center: CGPoint
    /// The longest ray's tip.
    var outer: CGFloat
    /// Where the rays start.
    var inner: CGFloat
    /// The thin daylight ring inside the rays.
    var track: CGFloat

    init(size: CGSize, compact: Bool) {
        self.size = size
        let side = min(size.width, size.height)
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        outer = side / 2 - (compact ? 3 : 26)
        inner = outer * (compact ? 0.66 : 0.60)
        track = inner - (compact ? 4 : 10)
    }

    /// Noon at the top, midnight at the bottom, clockwise: the sun's way across the sky.
    func point(_ radius: CGFloat, _ hour: Double) -> CGPoint {
        let a = (hour - 12) / 24 * 2 * Double.pi
        return CGPoint(x: center.x + radius * CGFloat(sin(a)), y: center.y - radius * CGFloat(cos(a)))
    }

    /// The hour of day under a point, 0..<24.
    func hour(at p: CGPoint) -> Double {
        let a = atan2(Double(p.x - center.x), Double(center.y - p.y))
        let h = a / (2 * Double.pi) * 24 + 12
        return h < 0 ? h + 24 : (h >= 24 ? h - 24 : h)
    }

    /// Part of a circle, from one hour to a later one (which may pass 24).
    func arc(radius: CGFloat, from: Double, to: Double) -> Path {
        var p = Path()
        let steps = max(2, Int(abs(to - from) * 6))
        for i in 0...steps {
            let h = from + (to - from) * Double(i) / Double(steps)
            if i == 0 { p.move(to: point(radius, h)) } else { p.addLine(to: point(radius, h)) }
        }
        return p
    }
}

struct DialRay {
    var hour: Double
    /// 0...1 of the band between the ring and the edge.
    var length: Double
    /// 0...1: when it grows out, so the rays sweep round from now.
    var order: Double
}

/// Rays of one colour as round-capped lines. `progress` grows them out of the ring, one after the other.
struct DialRays: Shape {
    var g: DialGeometry
    var rays: [DialRay]
    var width: CGFloat
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let from = g.inner + width / 2
        for r in rays {
            let own = max(0, min(1, progress * 1.7 - r.order * 0.7))
            let reach = g.inner + (g.outer - g.inner) * CGFloat(r.length * own)
            let to = max(from + 0.01, reach - width / 2)
            p.move(to: g.point(from, r.hour))
            p.addLine(to: g.point(to, r.hour))
        }
        return p
    }
}

/// The price clock's face: rays for the next 24 hours, the daylight ring, the cheapest stretch and the hand.
/// The middle is left free for the price.
struct PriceDialFace: View {
    let bars: [DialBar]
    let now: Date
    /// The cheapest stretch to point out.
    var highlight: (start: Date, end: Date)? = nil
    /// Small sizes (widgets): no labels, no sun and moon.
    var compact = false
    /// Lock screen: one colour, the length alone tells the price.
    var monochrome = false
    /// A clock of an average day rather than of the coming one: no hand, no daylight.
    var plain = false
    var selected: DialBar? = nil
    /// 0...1: how far the rays have grown out.
    var progress: Double = 1
    @Environment(\.colorScheme) private var scheme

    static let sunColor = Color(red: 0.98, green: 0.72, blue: 0.10)
    static let nightColor = Color(red: 0.36, green: 0.42, blue: 0.88)

    /// Hours since local midnight.
    static func hour(_ date: Date) -> Double {
        let local = date.timeIntervalSince1970 + Double(Time.zone.secondsFromGMT(for: date))
        let day = local.truncatingRemainder(dividingBy: 86_400)
        return (day < 0 ? day + 86_400 : day) / 3600
    }

    /// A ray is as long as its price is high, measured from zero: twice the price, twice the ray.
    /// On a day when prices hardly move, the ring is even.
    static func length(_ price: Double, _ high: Double) -> Double {
        high > 0 ? max(0.06, min(1, price / high)) : 0.5
    }

    var body: some View {
        GeometryReader { geo in
            let g = DialGeometry(size: geo.size, compact: compact)
            ZStack {
                if let highlight, !monochrome { wedge(g, highlight) }
                track(g)
                rays(g)
                if !compact { labels(g) }
                // At widget size there is no room for a hand: the ray of this hour is ringed instead.
                if !plain && (!compact || monochrome) { hand(g) }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    // MARK: Pieces

    private func wedge(_ g: DialGeometry, _ h: (start: Date, end: Date)) -> some View {
        let a = Self.hour(h.start)
        var b = Self.hour(h.end)
        if b <= a { b += 24 }
        let far = g.outer + (compact ? 2 : 6)
        let near = g.inner - (compact ? 2 : 4)
        return Path { p in
            let steps = 8
            for i in 0...steps {
                let t = a + (b - a) * Double(i) / Double(steps)
                if i == 0 { p.move(to: g.point(far, t)) } else { p.addLine(to: g.point(far, t)) }
            }
            for i in 0...steps {
                let t = b - (b - a) * Double(i) / Double(steps)
                p.addLine(to: g.point(near, t))
            }
            p.closeSubpath()
        }
        .fill(Level.cheap.color.opacity(scheme == .dark ? 0.30 : 0.18))
    }

    @ViewBuilder private func track(_ g: DialGeometry) -> some View {
        let sun = Daylight.hours(on: now)
        let width: CGFloat = compact ? 1.5 : 3
        if monochrome {
            g.arc(radius: g.track, from: 0, to: 24).stroke(Color.primary.opacity(0.4), lineWidth: 1)
        } else if plain {
            g.arc(radius: g.track, from: 0, to: 24).stroke(Color.secondary.opacity(0.3), lineWidth: width)
        } else {
            g.arc(radius: g.track, from: sun.set, to: sun.rise + 24)
                .stroke(Self.nightColor.opacity(scheme == .dark ? 0.85 : 0.55), style: StrokeStyle(lineWidth: width, lineCap: .round))
            g.arc(radius: g.track, from: sun.rise, to: sun.set)
                .stroke(Self.sunColor, style: StrokeStyle(lineWidth: width, lineCap: .round))
            if !compact {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Self.sunColor)
                    .position(g.point(g.track - 14, 12))
                Image(systemName: "moon.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Self.nightColor)
                    .position(g.point(g.track - 14, 0))
            }
        }
    }

    /// The bar the present moment falls in.
    private var currentBar: DialBar? {
        let h = Self.hour(now)
        return bars.first(where: { $0.price != nil && Self.gap($0.position, h) <= $0.span / 2 + 0.01 })
    }

    private func rayList(_ level: Level, _ high: Double) -> [DialRay] {
        var out: [DialRay] = []
        let n = Double(max(1, bars.count))
        for (i, b) in bars.enumerated() {
            guard let p = b.price, b.level == level else { continue }
            out.append(DialRay(hour: b.position, length: Self.length(p, high), order: Double(i) / n))
        }
        return out
    }

    @ViewBuilder private func rays(_ g: DialGeometry) -> some View {
        let high = bars.compactMap(\.price).max() ?? 1
        let span = bars.first?.span ?? 1
        let slot = 2 * CGFloat.pi * g.inner / CGFloat(24 / max(0.01, span))
        let width = slot * (span < 1 ? 0.56 : 0.46)
        let round = StrokeStyle(lineWidth: width, lineCap: .round)
        let unknown = bars.filter { $0.price == nil }.map { DialRay(hour: $0.position, length: 0.1, order: 0) }
        DialRays(g: g, rays: unknown, width: width, progress: 1)
            .stroke(Color.secondary.opacity(0.3), style: round)
        ForEach([Level.cheap, .normal, .expensive], id: \.self) { level in
            DialRays(g: g, rays: rayList(level, high), width: width, progress: progress)
                .stroke(monochrome ? Color.primary : level.color, style: round)
                .opacity(selected == nil ? 1 : 0.4)
        }
        let current: DialBar? = compact && !monochrome && !plain ? currentBar : nil
        if let s = selected ?? current, let p = s.price {
            let one = [DialRay(hour: s.position, length: Self.length(p, high), order: 0)]
            DialRays(g: g, rays: one, width: width, progress: 1)
                .stroke(Color.primary, style: StrokeStyle(lineWidth: width + (compact ? 2.5 : 3), lineCap: .round))
            DialRays(g: g, rays: one, width: width, progress: 1)
                .stroke(s.level.color, style: round)
        }
    }

    private func label(_ hour: Int) -> String {
        if hour == 0 { return Format.tick(Time.addDays(1, to: Time.startOfDay(now)), days: true) }
        return hour < 10 ? "0\(hour)" : "\(hour)"
    }

    /// Hours between two places on the dial, the short way round.
    static func gap(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 24)
        return d > 12 ? 24 - d : d
    }

    /// Whether an hour on the dial is close to the marked one.
    private static func near(_ marked: Double?, _ hour: Double) -> Bool {
        guard let marked else { return false }
        return gap(marked, hour) < 1.8
    }

    @ViewBuilder private func labels(_ g: DialGeometry) -> some View {
        let marked: Double? = highlight.map { Self.hour($0.start) + $0.end.timeIntervalSince($0.start) / 7200 }
        ForEach([12, 18, 0, 6], id: \.self) { h in
            if !Self.near(monochrome ? nil : marked, Double(h)) {
                Text(verbatim: label(h))
                    .font(.system(size: 11, weight: h == 0 ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(Color.muted)
                    .position(g.point(g.outer + 14, Double(h)))
            }
        }
        if let highlight, let marked, !monochrome {
            let raw = g.point(g.outer + 16, marked)
            Text(verbatim: Format.time(highlight.start))
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Level.cheap.color.deep, in: Capsule())
                .fixedSize()
                .position(x: min(max(raw.x, 26), g.size.width - 26), y: min(max(raw.y, 12), g.size.height - 12))
        }
    }

    private func hand(_ g: DialGeometry) -> some View {
        let h = selected?.position ?? Self.hour(now)
        // At widget size the hand stays out of the middle, where the price is.
        let a = g.point(compact ? g.inner - 1 : g.track, h)
        let b = g.point(g.outer + (compact ? 2 : 3), h)
        let knob: CGFloat = 6
        return ZStack {
            Path { p in
                p.move(to: a)
                p.addLine(to: b)
            }
            .stroke(Color.primary, style: StrokeStyle(lineWidth: compact ? 1.5 : 2, lineCap: .round))
            if !compact {
                Circle().fill(Color.primary).frame(width: knob * 2, height: knob * 2).position(a)
                Circle().fill(Color(.secondarySystemGroupedBackground)).frame(width: knob * 0.9, height: knob * 0.9).position(a)
            }
        }
    }
}

/// The clock at widget size, with the price in its middle.
struct DialTile: View {
    let bars: [DialBar]
    let now: Date
    let price: String
    let level: Level
    var highlight: (start: Date, end: Date)? = nil
    var monochrome = false

    var body: some View {
        PriceDialFace(bars: bars, now: now, highlight: highlight, compact: true, monochrome: monochrome)
            .overlay {
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    VStack(spacing: -1) {
                        Text(verbatim: price)
                            .font(.system(size: side * (monochrome ? 0.24 : 0.215), weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(monochrome ? Color.primary : level.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        if !monochrome {
                            Text("kr/kWh")
                                .font(.system(size: max(8, side * 0.085), weight: .semibold))
                                .foregroundStyle(Color.muted)
                        }
                    }
                    .frame(width: side * 0.5)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            }
    }
}

/// The small widget: the clock, and the advice in a line under it.
struct DialSmall: View {
    let bars: [DialBar]
    let now: Date
    let price: String
    let level: Level
    var highlight: (start: Date, end: Date)? = nil
    var advice: String? = nil
    /// Green when the advice is good news.
    var good = true

    var body: some View {
        VStack(spacing: 3) {
            DialTile(bars: bars, now: now, price: price, level: level, highlight: highlight)
            if let advice {
                Text(verbatim: advice)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(good ? Level.cheap.ink : Color.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

/// The medium widget: the clock, and next to it the advice and the day's low and high.
struct DialWide: View {
    let bars: [DialBar]
    let now: Date
    let price: String
    let level: Level
    var highlight: (start: Date, end: Date)? = nil
    var advice: String? = nil
    var detail: String? = nil
    var good = true

    private var known: [DialBar] { bars.filter { $0.price != nil } }

    var body: some View {
        HStack(spacing: 14) {
            DialTile(bars: bars, now: now, price: price, level: level, highlight: highlight)
            VStack(alignment: .leading, spacing: 2) {
                Label(level.label, systemImage: level.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(level.color)
                if let advice {
                    Text(verbatim: advice)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(good ? Level.cheap.color : Color.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                if let detail {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(Color.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 2)
                if let low = known.min(by: { ($0.price ?? 0) < ($1.price ?? 0) }) {
                    extreme("arrow.down", low, Level.cheap.color)
                }
                if let high = known.max(by: { ($0.price ?? 0) < ($1.price ?? 0) }) {
                    extreme("arrow.up", high, Level.expensive.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func extreme(_ symbol: String, _ bar: DialBar, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.caption2.weight(.heavy))
                .foregroundStyle(color)
            Text(verbatim: Format.number(bar.price ?? 0, digits: 2) + " kr")
                .font(.caption.weight(.semibold).monospacedDigit())
            Text(verbatim: Format.time(bar.start))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.muted)
        }
        .lineLimit(1)
    }
}
