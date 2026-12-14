import SwiftUI

/// "Your roof": the roof at the home's pin, measured from the national laser scan, drawn on the aerial photo with
/// the panels that fit on every side, each side rated by a year of sun, and a suggestion to fill in below.
struct RoofCard: View {
    @Binding var setup: SolarSetup
    /// A year of sun at the home, when the page has it.
    var sun: SunData?
    /// kWh you used in the last 12 months, when known.
    var yearlyUse: Double?

    @State private var roof: Roof?
    @State private var problem: RoofCheck.Failure?
    @State private var loading = false
    @State private var rated: [RoofCheck.Assessment] = []
    @State private var suggestion: RoofCheck.Suggestion?

    var body: some View {
        Card {
            CardTitle(title: "Your roof", subtitle: "Measured from Denmark's laser scan of every roof.", info: Explain.roof)
            content
        }
        .task(id: "\(setup.latitude ?? 0)-\(setup.longitude ?? 0)") { await load() }
        .task(id: RateKey(roof: roof, sunHours: sun?.count ?? 0, losses: setup.losses, use: yearlyUse ?? 0)) { await rate() }
    }

    private struct RateKey: Equatable { var roof: Roof?; var sunHours: Int; var losses: Double; var use: Double }

    @ViewBuilder private var content: some View {
        if let roof {
            RoofPicture(roof: roof, colors: colors(roof), used: used(roof))
            if roof.usable.isEmpty {
                Text("No side of this roof has room for a panel.")
                    .font(.subheadline).foregroundStyle(Color.muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(roof.usable.enumerated()), id: \.offset) { k, side in
                        if k > 0 { Divider().padding(.leading, 30) }
                        SideRow(side: side, color: colors(roof)[k], assessment: rated.first { $0.side == k })
                    }
                }
                roomLine(roof)
                if let suggestion { suggestionBox(suggestion) }
            }
            Text("Trees, chimneys and skylights aren't checked here: an installer measures before giving a price.")
                .font(.footnote).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(Demo.isOn ? "Example roof (demo)." : "Outline, heights and photo: Klimadatastyrelsen (GeoDanmark).")
                .font(.caption2).foregroundStyle(Color.muted)
        } else if let problem {
            EmptyNote(symbol: problem == .noBuilding ? "house" : "wifi.exclamationmark", title: "Roof not measured",
                      text: LocalizedStringKey(problem.localizedDescription))
            if problem != .noBuilding && problem != .tooBig {
                Button("Try again") { Task { await load(force: true) } }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "house.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(Theme.sun)
                    .symbolEffect(.pulse)
                Text("Measuring your roof…").font(.subheadline).foregroundStyle(Color.muted)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 20)
            .accessibilityElement(children: .combine)
        }
    }

    /// Suggested sides get the colour of the panel group they become; the rest are grey.
    private func colors(_ roof: Roof) -> [Color] {
        var out = Array(repeating: Color.gray.opacity(0.75), count: roof.usable.count)
        var group = 0
        for k in suggestion?.sides ?? [] {
            out[k] = PanelGroup.color(group)
            group += RoofCheck.directions(roof.usable[k]).count
        }
        return out
    }

    /// How many of each side's panels the suggestion uses (all of them when it isn't in it, drawn grey).
    private func used(_ roof: Roof) -> [Int] {
        var out = roof.usable.map(\.panels)
        if let s = suggestion { for (k, n) in zip(s.sides, s.counts) { out[k] = n } }
        return out
    }

    private func roomLine(_ roof: Roof) -> some View {
        let worth = rated.filter { $0.rating != .poor }.map { roof.usable[$0.side].panels }.reduce(0, +)
        let all = roof.usable.map(\.panels).reduce(0, +)
        return Group {
            if rated.isEmpty {
                Text("Room for \(Format.number(Double(all))) panels in all.")
            } else {
                Text("Room for \(Format.number(Double(worth))) panels on the sides worth using (\(Format.kW(Double(worth) * roof.panel.watt / 1000)) peak).")
            }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func suggestionBox(_ s: RoofCheck.Suggestion) -> some View {
        let inUse = matches(s)
        return VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Suggested: \(Format.number(Double(s.panels))) panels on \(sideNames(s)).")
                    .font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "sparkles").foregroundStyle(Theme.saving)
            }
            Group {
                if let kWh = s.kWh, let use = yearlyUse, use > 0 {
                    if s.everyGoodSide && kWh < use {
                        Text("About \(Format.kWh(kWh)) a year, less than the \(Format.kWh(use)) you use, so every side worth using is in.")
                    } else {
                        Text("About \(Format.kWh(kWh)) a year, close to the \(Format.kWh(use)) you use. Surplus is only sold at the spot price, so more panels pay back slower.")
                    }
                } else if let kWh = s.kWh {
                    Text("About \(Format.kWh(kWh)) a year.")
                } else {
                    Text("Every side worth using. Connect Eloverblik to fit the size to your own use.")
                }
            }
            .font(.footnote).foregroundStyle(Color.muted)
            .fixedSize(horizontal: false, vertical: true)
            if inUse {
                Label("In use in “Your panels” below", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.saving)
            } else {
                Button {
                    withAnimation(.snappy) { setup.groups = s.groups }
                    Haptics.success()
                } label: {
                    Text("Use these panels").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.saving)
            }
        }
        .padding(12)
        .background(Theme.saving.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func sideNames(_ s: RoofCheck.Suggestion) -> String {
        guard let roof else { return "" }
        let names = s.sides.map { k -> String in
            let side = roof.usable[k]
            return side.isFlat ? String(localized: "the flat roof") : String(localized: "the \(Compass.name(side.fromSouth)) side")
        }
        return ListFormatter.localizedString(byJoining: names)
    }

    private func matches(_ s: RoofCheck.Suggestion) -> Bool {
        setup.groups.count == s.groups.count && zip(setup.groups, s.groups).allSatisfy { a, b in
            a.panels == b.panels && a.azimuth == b.azimuth && a.tilt == b.tilt
        }
    }

    // MARK: Work

    private func load(force: Bool = false) async {
        guard let lat = setup.latitude, let lon = setup.longitude else { return }
        if !force, let roof, roof.isFor(lat, lon) { return }
        problem = nil; loading = true
        defer { loading = false }
        do {
            let r = try await RoofCheck.fetch(lat: lat, lon: lon)
            withAnimation(.snappy) { roof = r }
        } catch let f as RoofCheck.Failure {
            roof = nil; problem = f
        } catch {}
    }

    private func rate() async {
        guard let roof else { rated = []; suggestion = nil; return }
        let (sun, losses, use) = (sun, setup.losses, yearlyUse)
        let r = await Task.detached(priority: .userInitiated) { RoofCheck.assess(roof, sun: sun, losses: losses) }.value
        guard !Task.isCancelled else { return }
        rated = r
        suggestion = RoofCheck.suggest(roof, r, yearlyUse: use)
    }
}

/// One side of the roof: which way it faces, its tilt, room for panels, and what a panel there makes.
private struct SideRow: View {
    let side: Roof.Side
    let color: Color
    let assessment: RoofCheck.Assessment?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 16, height: 16)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            if typeSize.isAccessibilitySize {
                // Very large text: the figures go under the name instead of beside it.
                VStack(alignment: .leading, spacing: 4) { names; figures(.leading) }
            } else {
                names
                Spacer(minLength: 8)
                figures(.trailing)
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var names: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold))
            Text("Room for \(Format.number(Double(side.panels))) panels · \(Format.number(side.area_m2)) m²")
                .font(.footnote).foregroundStyle(Color.muted)
        }
    }

    @ViewBuilder private func figures(_ align: HorizontalAlignment) -> some View {
        if let a = assessment {
            VStack(alignment: align, spacing: 2) {
                if let k = a.kWhPerPanel {
                    Text("\(Format.number(k)) kWh").font(.subheadline.weight(.semibold).monospacedDigit())
                    Text("per panel a year").font(.caption).foregroundStyle(Color.muted)
                }
                rating(a.rating)
            }
        }
    }

    private var title: String {
        side.isFlat
            ? String(localized: "Flat roof")
            : String(localized: "Facing \(Compass.name(side.fromSouth)), \(Format.number(side.tilt))°")
    }

    @ViewBuilder private func rating(_ r: RoofCheck.Rating) -> some View {
        switch r {
        case .good: Text("Good").font(.caption.weight(.semibold)).foregroundStyle(Theme.saving.ink)
        case .ok: Text("Fair").font(.caption.weight(.semibold)).foregroundStyle(Theme.sun.ink)
        case .poor: Text("Not worth it").font(.caption.weight(.semibold)).foregroundStyle(Color.muted)
        }
    }
}

/// The aerial photo with the building's outline and every panel that fits, coloured by side.
struct RoofPicture: View {
    let roof: Roof
    let colors: [Color]
    /// Panels drawn in the side's colour; the rest of the side's panels are grey.
    let used: [Int]

    var body: some View {
        ZStack {
            if let url = roof.photoURL {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(Color(.tertiarySystemFill))
                    }
                }
            } else {
                // Demo: a garden seen from above.
                LinearGradient(colors: [Color(red: 0.42, green: 0.55, blue: 0.32), Color(red: 0.35, green: 0.48, blue: 0.27)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            Canvas { ctx, size in
                func pt(_ p: [Double]) -> CGPoint { CGPoint(x: p[0] * size.width, y: p[1] * size.height) }
                var outline = Path()
                for part in roof.building.parts {
                    guard let first = part.first else { continue }
                    outline.move(to: pt(first))
                    for p in part.dropFirst() { outline.addLine(to: pt(p)) }
                    outline.closeSubpath()
                }
                if roof.photoURL == nil { ctx.fill(outline, with: .color(Color(white: 0.55))) }
                for (k, side) in roof.usable.enumerated() {
                    for (n, q) in side.quads.enumerated() where q.count == 4 {
                        var p = Path()
                        p.move(to: pt(q[0])); for c in q.dropFirst() { p.addLine(to: pt(c)) }; p.closeSubpath()
                        ctx.fill(p, with: .color((n < used[k] ? colors[k] : Color.gray).opacity(0.85)))
                        ctx.stroke(p, with: .color(.black.opacity(0.45)), lineWidth: 0.6)
                    }
                }
                ctx.stroke(outline, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
        }
        .aspectRatio(roof.aspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(Text("Aerial photo of the roof with room for \(Format.number(Double(roof.usable.map(\.panels).reduce(0, +)))) panels drawn on it"))
    }
}
