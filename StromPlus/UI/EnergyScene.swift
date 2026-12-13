import SwiftUI
import Charts

// A day as a small living picture: the sun crosses the sky, the panels light up, power runs between
// the house, the battery and the grid. The same numbers as the charts under it.

/// What flows where in one hour, in kWh (so also the average kW).
struct EnergyFlows {
    var solar = 0.0
    var use = 0.0
    var sunToHome = 0.0
    var sunToBattery = 0.0
    var sunToGrid = 0.0
    var gridToHome = 0.0
    var gridToBattery = 0.0
    var batteryToHome = 0.0
    /// kWh in the battery at the end of the hour.
    var stored = 0.0
    /// 0...1: how overcast.
    var cloud = 0.0
}

struct EnergyDay {
    var day: Date
    var hours: [EnergyFlows]
    var hasPanels: Bool
    /// The battery's size in kWh; nil without one.
    var battery: Double?
    var latitude = 56.0
    var longitude = 10.5

    var peakUse: Double { max(0.2, hours.map(\.use).max() ?? 0.2) }
    var peakSolar: Double { max(0.2, hours.map(\.solar).max() ?? 0.2) }

    /// The flows at a moment (hours since midnight), eased between the hours around it.
    func at(_ t: Double) -> EnergyFlows {
        guard !hours.isEmpty else { return EnergyFlows() }
        let x = t - 0.5
        let lo = Int(floor(x))
        let f = x - Double(lo)
        let a = hours[min(max(lo, 0), hours.count - 1)]
        let b = hours[min(max(lo + 1, 0), hours.count - 1)]
        func mix(_ p: Double, _ q: Double) -> Double { p + (q - p) * f }
        var out = EnergyFlows()
        out.solar = mix(a.solar, b.solar)
        out.use = mix(a.use, b.use)
        out.sunToHome = mix(a.sunToHome, b.sunToHome)
        out.sunToBattery = mix(a.sunToBattery, b.sunToBattery)
        out.sunToGrid = mix(a.sunToGrid, b.sunToGrid)
        out.gridToHome = mix(a.gridToHome, b.gridToHome)
        out.gridToBattery = mix(a.gridToBattery, b.gridToBattery)
        out.batteryToHome = mix(a.batteryToHome, b.batteryToHome)
        out.cloud = mix(a.cloud, b.cloud)
        return out
    }

    /// How full the battery is at a moment, 0...1.
    func charge(_ t: Double) -> Double? {
        guard let battery, battery > 0, !hours.isEmpty else { return nil }
        let i = min(max(Int(floor(t)), 0), hours.count - 1)
        let f = min(max(t - Double(i), 0), 1)
        let before = i > 0 ? hours[i - 1].stored : 0
        let now = before + (hours[i].stored - before) * f
        return min(1, max(0, now / battery))
    }

    /// The hour to open on: the middle of the sunniest hour, or of the hour the battery gives most.
    var bestHour: Double {
        var best = 12
        var top = 0.0
        for (i, h) in hours.enumerated() {
            let v = hasPanels ? h.solar : h.batteryToHome
            if v > top { top = v; best = i }
        }
        return Double(best) + 0.5
    }
}

private struct RGB {
    var r: Double
    var g: Double
    var b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    func mix(_ o: RGB, _ t: Double) -> RGB {
        let k = min(1, max(0, t))
        return RGB(r + (o.r - r) * k, g + (o.g - g) * k, b + (o.b - b) * k)
    }

    var color: Color { Color(red: r / 255, green: g / 255, blue: b / 255) }
}

struct EnergyScene: View {
    let day: EnergyDay
    /// Hours since the day's midnight.
    @Binding var hour: Double
    /// The battery's colour, to match the charts on the same page.
    var batteryTint = Color(red: 0.10, green: 0.76, blue: 0.79)
    @State private var playing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let width: CGFloat = 340
    private static let height: CGFloat = 216
    /// Where the ground starts.
    private static let ground: CGFloat = 172

    private static let sunFlow = Theme.sun
    private static let gridFlow = Color(red: 0.43, green: 0.66, blue: 1.0)

    private var still: Bool { reduceMotion || (Demo.screenshots && !Demo.video) }
    private var last: Double { max(1, Double(day.hours.count)) - 0.01 }

    private var clock: String {
        Format.time(day.day.addingTimeInterval(min(hour, last) * 3600))
    }

    var body: some View {
        VStack(spacing: 8) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { context in
                Canvas { ctx, size in
                    let phase = still ? 0.4 : context.date.timeIntervalSinceReferenceDate
                    draw(&ctx, size, phase: phase)
                }
            }
            .aspectRatio(Self.width / Self.height, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(Text("The home at \(clock)"))
            .accessibilityValue(Text(summary))

            HStack(spacing: 12) {
                Button {
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 34, height: 34)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playing ? Text("Pause") : Text("Play the day"))
                Slider(value: $hour, in: 0...last)
                    .tint(Theme.sun)
                    .accessibilityLabel(Text("Time of day"))
                    .accessibilityValue(Text(verbatim: clock))
                Text(verbatim: clock)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 46, alignment: .trailing)
            }
        }
        .task {
            // A preview recording plays the day by itself once the page has settled.
            guard Demo.video, !playing else { return }
            try? await Task.sleep(for: .seconds(1.5))
            playing = true
        }
        .task(id: playing) {
            guard playing else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                if Task.isCancelled { break }
                // The whole day in about 14 seconds.
                let next = hour + 24.0 / (14 * 30)
                hour = next >= last ? 0 : next
            }
        }
    }

    /// The picture in words.
    private var summary: String {
        let f = day.at(hour)
        var parts: [String] = []
        if day.hasPanels { parts.append(String(localized: "The panels make \(Format.kW(f.solar))")) }
        parts.append(String(localized: "the home uses \(Format.kW(f.use))"))
        if let c = day.charge(hour) { parts.append(String(localized: "the battery is \(Format.percent(c)) full")) }
        let bought = f.gridToHome + f.gridToBattery
        if bought > 0.05 { parts.append(String(localized: "\(Format.kW(bought)) comes from the grid")) }
        if f.sunToGrid > 0.05 { parts.append(String(localized: "\(Format.kW(f.sunToGrid)) is sold")) }
        return ListFormatter.localizedString(byJoining: parts)
    }

    // MARK: - Drawing

    private func draw(_ c: inout GraphicsContext, _ size: CGSize, phase: Double) {
        let s = size.width / Self.width
        c.scaleBy(x: s, y: s)
        let t = min(max(hour, 0), last)
        let f = day.at(t)
        let moment = day.day.addingTimeInterval(t * 3600)
        let sun = SunPosition.at(moment, lat: day.latitude, lon: day.longitude)
        let elevation = Double.pi / 2 - sun.zenith
        let light = min(1, max(0, (elevation * 180 / Double.pi + 6) / 14))
        let cloud = min(1, max(0, f.cloud))

        sky(&c, light: light, cloud: cloud)
        if light < 0.5 { stars(&c, strength: 1 - light * 2) }
        if elevation > -0.03 { sunDisc(&c, elevation: elevation, azimuth: sun.azimuth, cloud: cloud) }
        if light < 0.35 { moon(&c, light: light) }
        if cloud > 0.25 && light > 0.15 { clouds(&c, strength: (cloud - 0.25) / 0.75, light: light) }
        land(&c, light: light)
        house(&c, f, light: light)
        if let level = day.charge(t) { battery(&c, level: level) }
        pylon(&c, light: light)
        flows(&c, f, phase: phase)
        labels(&c, f, t: t)
    }

    private func sky(_ c: inout GraphicsContext, light: Double, cloud: Double) {
        let dull = cloud * 0.7 * light
        let top = RGB(13, 18, 48).mix(RGB(90, 169, 230), light).mix(RGB(142, 158, 176), dull)
        var bottom = RGB(28, 42, 82).mix(RGB(201, 230, 250), light).mix(RGB(206, 213, 221), dull)
        let dusk = 1 - abs(2 * light - 1)
        bottom = bottom.mix(RGB(244, 163, 92), dusk * 0.75 * (1 - cloud * 0.6))
        let rect = CGRect(x: 0, y: 0, width: Self.width, height: Self.ground + 2)
        c.fill(Path(rect), with: .linearGradient(Gradient(colors: [top.color, bottom.color]),
                                                 startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: Self.ground)))
    }

    private func stars(_ c: inout GraphicsContext, strength: Double) {
        let spots: [(CGFloat, CGFloat, CGFloat)] = [
            (24, 44, 1.0), (52, 22, 0.8), (88, 38, 1.1), (112, 16, 0.7), (150, 30, 1.0), (186, 14, 0.8), (204, 48, 0.9),
            (232, 24, 1.1), (300, 30, 0.8), (322, 58, 1.0), (40, 78, 0.7), (190, 82, 0.8), (246, 70, 0.7), (316, 96, 0.8),
        ]
        for p in spots {
            let r = CGRect(x: p.0 - p.2, y: p.1 - p.2, width: p.2 * 2, height: p.2 * 2)
            c.fill(Path(ellipseIn: r), with: .color(Color.white.opacity(0.85 * strength)))
        }
    }

    private func sunDisc(_ c: inout GraphicsContext, elevation: Double, azimuth: Double, cloud: Double) {
        let x = CGFloat(min(326, max(14, 170 + azimuth / 2.3 * 150)))
        // A raised arc (square root), so even a low winter sun passes above the roof and the battery.
        let y = Self.ground - 6 - CGFloat(sqrt(sin(max(0, elevation)))) * 136
        let p = CGPoint(x: x, y: max(26, y))
        let bright = 1 - cloud * 0.55
        let warm = RGB(255, 170, 60).mix(RGB(255, 214, 70), min(1, elevation * 4))
        let halo = CGRect(x: p.x - 34, y: p.y - 34, width: 68, height: 68)
        c.fill(Path(ellipseIn: halo), with: .radialGradient(
            Gradient(colors: [warm.color.opacity(0.55 * bright), warm.color.opacity(0)]), center: p, startRadius: 6, endRadius: 34))
        let disc = CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22)
        c.fill(Path(ellipseIn: disc), with: .color(warm.color.opacity(0.55 + 0.45 * bright)))
    }

    private func moon(_ c: inout GraphicsContext, light: Double) {
        let fade = 1 - light / 0.35
        let p = CGPoint(x: 252, y: 38)
        c.fill(Path(ellipseIn: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)),
               with: .color(Color(red: 0.93, green: 0.94, blue: 0.98).opacity(fade)))
        // The sky again, a little to the side, leaves a crescent.
        c.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 12, width: 17, height: 17)),
               with: .color(RGB(16, 22, 54).color.opacity(fade)))
    }

    private func clouds(_ c: inout GraphicsContext, strength: Double, light: Double) {
        let tone = RGB(120, 128, 142).mix(RGB(250, 251, 253), light)
        let groups: [(CGFloat, CGFloat, CGFloat)] = [(70, 40, 1.0), (196, 30, 1.25), (286, 58, 0.9)]
        for g in groups {
            let puffs: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(-16, 3, 34, 15), (0, -5, 34, 20), (17, 3, 32, 15)]
            for p in puffs {
                let w = p.2 * g.2, h = p.3 * g.2
                let r = CGRect(x: g.0 + p.0 * g.2 - w / 2, y: g.1 + p.1 * g.2 - h / 2, width: w, height: h)
                c.fill(Path(ellipseIn: r), with: .color(tone.color.opacity(0.35 + 0.6 * min(1, strength))))
            }
        }
    }

    private func land(_ c: inout GraphicsContext, light: Double) {
        let g = Self.ground
        let grass = RGB(22, 44, 34).mix(RGB(78, 158, 104), light)
        let soil = RGB(16, 30, 26).mix(RGB(46, 104, 74), light)
        var hill = Path()
        hill.move(to: CGPoint(x: 0, y: g + 1))
        hill.addQuadCurve(to: CGPoint(x: Self.width, y: g + 1), control: CGPoint(x: 150, y: g - 9))
        hill.addLine(to: CGPoint(x: Self.width, y: Self.height))
        hill.addLine(to: CGPoint(x: 0, y: Self.height))
        hill.closeSubpath()
        c.fill(hill, with: .linearGradient(Gradient(colors: [grass.color, soil.color]),
                                           startPoint: CGPoint(x: 0, y: g - 6), endPoint: CGPoint(x: 0, y: Self.height)))
    }

    private func house(_ c: inout GraphicsContext, _ f: EnergyFlows, light: Double) {
        let g = Self.ground
        let wall = RGB(74, 82, 112).mix(RGB(247, 242, 233), light)
        var body = Path()
        body.move(to: CGPoint(x: 76, y: g))
        body.addLine(to: CGPoint(x: 76, y: 118))
        body.addLine(to: CGPoint(x: 120, y: 81))
        body.addLine(to: CGPoint(x: 164, y: 118))
        body.addLine(to: CGPoint(x: 164, y: g))
        body.closeSubpath()
        c.fill(body, with: .color(wall.color))

        var roof = Path()
        roof.move(to: CGPoint(x: 66, y: 121))
        roof.addLine(to: CGPoint(x: 120, y: 75))
        roof.addLine(to: CGPoint(x: 174, y: 121))
        roof.addLine(to: CGPoint(x: 166, y: 121))
        roof.addLine(to: CGPoint(x: 120, y: 83))
        roof.addLine(to: CGPoint(x: 74, y: 121))
        roof.closeSubpath()
        c.fill(roof, with: .color(RGB(44, 51, 66).mix(RGB(66, 76, 92), light).color))

        if day.hasPanels {
            // Three panels lying on the right side of the roof, brighter the more they make.
            let made = min(1, f.solar / day.peakSolar)
            let glass = RGB(28, 42, 84).mix(RGB(70, 140, 255), made)
            let ux: CGFloat = 0.761, uy: CGFloat = 0.649
            let nx: CGFloat = 0.649, ny: CGFloat = -0.761
            for k in 0..<3 {
                let a = 7 + CGFloat(k) * 21
                let b = a + 18
                var p = Path()
                p.move(to: CGPoint(x: 120 + ux * a + nx * 1.5, y: 75 + uy * a + ny * 1.5))
                p.addLine(to: CGPoint(x: 120 + ux * b + nx * 1.5, y: 75 + uy * b + ny * 1.5))
                p.addLine(to: CGPoint(x: 120 + ux * b + nx * 7.5, y: 75 + uy * b + ny * 7.5))
                p.addLine(to: CGPoint(x: 120 + ux * a + nx * 7.5, y: 75 + uy * a + ny * 7.5))
                p.closeSubpath()
                c.fill(p, with: .color(glass.color))
                c.stroke(p, with: .color(Color.white.opacity(0.35 + 0.4 * made)), lineWidth: 0.8)
            }
        }

        // Windows glow with what the home uses.
        let busy = min(1, f.use / day.peakUse)
        let pane = RGB(52, 60, 86).mix(RGB(150, 176, 198), light).mix(RGB(255, 214, 107), 0.1 + 0.9 * pow(busy, 0.6))
        for x in [CGFloat(88), 136] {
            let r = CGRect(x: x, y: 126, width: 16, height: 16)
            if light < 0.6 {
                let glow = r.insetBy(dx: -5, dy: -5)
                c.fill(Path(roundedRect: glow, cornerRadius: 6), with: .color(Color(red: 1, green: 0.84, blue: 0.42).opacity(0.22 * busy * (1 - light))))
            }
            c.fill(Path(roundedRect: r, cornerRadius: 2.5), with: .color(pane.color))
        }
    }

    private func battery(_ c: inout GraphicsContext, level: Double) {
        let body = CGRect(x: 198, y: 134, width: 26, height: 38)
        c.fill(Path(roundedRect: CGRect(x: 206, y: 130, width: 10, height: 6), cornerRadius: 2), with: .color(Color(red: 0.90, green: 0.92, blue: 0.96)))
        c.fill(Path(roundedRect: body, cornerRadius: 5), with: .color(Color(red: 0.10, green: 0.13, blue: 0.20)))
        let inner = body.insetBy(dx: 3.5, dy: 3.5)
        let h = inner.height * CGFloat(level)
        if h > 0.5 {
            let fill = CGRect(x: inner.minX, y: inner.maxY - h, width: inner.width, height: h)
            c.fill(Path(roundedRect: fill, cornerRadius: 2.5), with: .color(batteryTint))
        }
        c.stroke(Path(roundedRect: body, cornerRadius: 5), with: .color(Color(red: 0.90, green: 0.92, blue: 0.96)), lineWidth: 1.8)
    }

    private func pylon(_ c: inout GraphicsContext, light: Double) {
        let g = Self.ground
        let steel = RGB(150, 160, 186).mix(RGB(96, 108, 132), light).color
        var p = Path()
        p.move(to: CGPoint(x: 283, y: g))
        p.addLine(to: CGPoint(x: 292, y: 98))
        p.addLine(to: CGPoint(x: 301, y: g))
        p.move(to: CGPoint(x: 277, y: 110))
        p.addLine(to: CGPoint(x: 307, y: 110))
        p.move(to: CGPoint(x: 280, y: 124))
        p.addLine(to: CGPoint(x: 304, y: 124))
        p.move(to: CGPoint(x: 286, y: 150))
        p.addLine(to: CGPoint(x: 297, y: 136))
        p.move(to: CGPoint(x: 298, y: 150))
        p.addLine(to: CGPoint(x: 287, y: 136))
        c.stroke(p, with: .color(steel), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        var wires = Path()
        wires.move(to: CGPoint(x: 307, y: 110))
        wires.addQuadCurve(to: CGPoint(x: Self.width, y: 104), control: CGPoint(x: 324, y: 113))
        wires.move(to: CGPoint(x: 304, y: 124))
        wires.addQuadCurve(to: CGPoint(x: Self.width, y: 119), control: CGPoint(x: 322, y: 127))
        c.stroke(wires, with: .color(steel.opacity(0.8)), lineWidth: 1)
    }

    // MARK: Power on the move

    private func flows(_ c: inout GraphicsContext, _ f: EnergyFlows, phase: Double) {
        let g = Self.ground
        let homeBattery = [CGPoint(x: 128, y: g), CGPoint(x: 128, y: g + 14), CGPoint(x: 206, y: g + 14), CGPoint(x: 206, y: g)]
        let batteryGrid = [CGPoint(x: 216, y: g), CGPoint(x: 216, y: g + 14), CGPoint(x: 288, y: g + 14), CGPoint(x: 288, y: g)]
        let homeGrid = [CGPoint(x: 112, y: g), CGPoint(x: 112, y: g + 30), CGPoint(x: 296, y: g + 30), CGPoint(x: 296, y: g)]
        let hasBattery = day.battery != nil
        lane(&c, homeGrid)
        if hasBattery {
            lane(&c, homeBattery)
            lane(&c, batteryGrid)
            dots(&c, homeBattery, kW: f.sunToBattery, reverse: false, color: Self.sunFlow, phase: phase)
            dots(&c, homeBattery, kW: f.batteryToHome, reverse: true, color: batteryTint, phase: phase)
            dots(&c, batteryGrid, kW: f.gridToBattery, reverse: true, color: Self.gridFlow, phase: phase)
        }
        dots(&c, homeGrid, kW: f.sunToGrid, reverse: false, color: Self.sunFlow, phase: phase)
        dots(&c, homeGrid, kW: f.gridToHome, reverse: true, color: Self.gridFlow, phase: phase + 0.37)
    }

    private func line(_ pts: [CGPoint]) -> Path {
        var p = Path()
        for (i, q) in pts.enumerated() {
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        return p
    }

    private func lane(_ c: inout GraphicsContext, _ pts: [CGPoint]) {
        c.stroke(line(pts), with: .color(Color.white.opacity(0.16)), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
    }

    /// Dots running along a lane: closer together the more power is moving.
    private func dots(_ c: inout GraphicsContext, _ pts: [CGPoint], kW: Double, reverse: Bool, color: Color, phase: Double) {
        guard kW > 0.05, pts.count > 1 else { return }
        var lengths: [CGFloat] = []
        var total: CGFloat = 0
        for i in 1..<pts.count {
            let d = hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
            lengths.append(d)
            total += d
        }
        let gap = CGFloat(max(9, 26 - kW * 3.2))
        let speed = 24 + min(20, kW * 4)
        let offset = CGFloat((phase * speed).truncatingRemainder(dividingBy: Double(gap)))
        var d = offset
        while d < total {
            var along = reverse ? total - d : d
            var at = pts[0]
            for i in 0..<lengths.count {
                if along <= lengths[i] || i == lengths.count - 1 {
                    let k = lengths[i] > 0 ? min(1, max(0, along / lengths[i])) : 0
                    at = CGPoint(x: pts[i].x + (pts[i + 1].x - pts[i].x) * k, y: pts[i].y + (pts[i + 1].y - pts[i].y) * k)
                    break
                }
                along -= lengths[i]
            }
            c.fill(Path(ellipseIn: CGRect(x: at.x - 4.5, y: at.y - 4.5, width: 9, height: 9)), with: .color(color.opacity(0.28)))
            c.fill(Path(ellipseIn: CGRect(x: at.x - 2.6, y: at.y - 2.6, width: 5.2, height: 5.2)), with: .color(color))
            d += gap
        }
    }

    // MARK: Numbers

    private func chip(_ c: inout GraphicsContext, _ text: String, at p: CGPoint, tint: Color = .white) {
        let label = c.resolve(Text(verbatim: text).font(.system(size: 10.5, weight: .semibold).monospacedDigit()).foregroundStyle(tint))
        let size = label.measure(in: CGSize(width: 200, height: 40))
        let box = CGRect(x: p.x - size.width / 2 - 6, y: p.y - size.height / 2 - 2.5, width: size.width + 12, height: size.height + 5)
        c.fill(Path(roundedRect: box, cornerRadius: box.height / 2), with: .color(Color.black.opacity(0.55)))
        c.draw(label, at: p, anchor: .center)
    }

    private func labels(_ c: inout GraphicsContext, _ f: EnergyFlows, t: Double) {
        let time = c.resolve(Text(verbatim: clock).font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(Color.white))
        var shade = c
        shade.addFilter(.shadow(color: Color.black.opacity(0.45), radius: 3, x: 0, y: 1))
        shade.draw(time, at: CGPoint(x: 12, y: 17), anchor: .leading)

        if day.hasPanels, f.solar > 0.05 {
            chip(&c, "☀︎ " + Format.kW(f.solar), at: CGPoint(x: 156, y: 66), tint: Color(red: 1, green: 0.86, blue: 0.42))
        }
        chip(&c, Format.kW(f.use), at: CGPoint(x: 120, y: 158))
        if let level = day.charge(t) {
            chip(&c, Format.percent(level), at: CGPoint(x: 211, y: 121), tint: Color(red: 0.55, green: 0.92, blue: 0.94))
        }
        let bought = f.gridToHome + f.gridToBattery
        if f.sunToGrid > 0.05 && f.sunToGrid >= bought {
            chip(&c, "↑ " + Format.kW(f.sunToGrid), at: CGPoint(x: 292, y: 86), tint: Color(red: 1, green: 0.86, blue: 0.42))
        } else if bought > 0.05 {
            chip(&c, "↓ " + Format.kW(bought), at: CGPoint(x: 292, y: 86), tint: Color(red: 0.72, green: 0.84, blue: 1))
        }
    }
}

/// A day's picture with the charts that belong to it. It keeps the moment being shown to itself, so sliding
/// through the day redraws only this, not the whole page.
struct DayStage<Content: View>: View {
    let day: EnergyDay
    var batteryTint = Color(red: 0.10, green: 0.76, blue: 0.79)
    /// The charts, given the moment the picture shows.
    @ViewBuilder var content: (Date) -> Content
    /// Hours since midnight; nil = the day's most telling hour.
    @State private var hour: Double? = Demo.hour

    var body: some View {
        let shown = hour ?? day.bestHour
        VStack(alignment: .leading, spacing: 12) {
            EnergyScene(day: day, hour: Binding(get: { hour ?? day.bestHour }, set: { hour = $0 }), batteryTint: batteryTint)
            EnergySceneLegend(panels: day.hasPanels, battery: day.battery != nil, batteryTint: batteryTint)
            content(day.day.addingTimeInterval(shown * 3600))
        }
    }
}

/// What the colours of the moving dots mean.
struct EnergySceneLegend: View {
    var panels: Bool
    var battery: Bool
    var batteryTint = Color(red: 0.10, green: 0.76, blue: 0.79)

    var body: some View {
        HStack(spacing: 12) {
            Text("Power from")
            if panels { dot(Theme.sun, "Sun") }
            if battery { dot(batteryTint, "Battery") }
            dot(Color(red: 0.43, green: 0.66, blue: 1.0), "Grid")
        }
        .font(.caption)
        .foregroundStyle(Color.muted)
    }

    private func dot(_ color: Color, _ name: LocalizedStringKey) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name)
        }
    }
}

extension View {
    /// A thin line on a day chart at the moment the picture above it shows.
    func timeMarker(_ moment: Date) -> some View {
        chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame, let x = proxy.position(forX: moment) {
                    let frame = geo[anchor]
                    Rectangle()
                        .fill(Color.primary.opacity(0.45))
                        .frame(width: 1.5, height: frame.height)
                        .position(x: frame.minX + x, y: frame.midY)
                }
            }
            .allowsHitTesting(false)
        }
    }
}
