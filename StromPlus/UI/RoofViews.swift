import SwiftUI

/// One side of the roof in "Your plan": which way it faces, how good it is, and how many panels go on it.
struct PlanRow: View {
    let side: Roof.Side
    let color: Color
    let assessment: RoofCheck.Assessment?
    @Binding var count: Int

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let big = typeSize.isAccessibilitySize
        let layout = big ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 16, height: 16)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    detail.font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !big { Spacer(minLength: 6) }
            VStack(alignment: big ? .leading : .trailing, spacing: 2) {
                Stepper(value: $count, in: 0...max(0, side.panels)) { Text(title) }
                    .labelsHidden()
                    .accessibilityLabel(Text("Panels \(title.lowercased())"))
                    .accessibilityValue(Text("\(Format.number(Double(count))) of \(Format.number(Double(side.panels))) that fit"))
                Text("\(Format.number(Double(count))) of \(Format.number(Double(side.panels))) that fit")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(count > 0 ? Color.primary : Color.muted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
    }

    private var title: String {
        side.isFlat
            ? String(localized: "Flat roof")
            : String(localized: "Facing \(Compass.name(side.fromSouth)), \(Format.number(side.tilt))°")
    }

    @ViewBuilder private var detail: some View {
        if let a = assessment {
            let kWh = a.kWhPerPanel.map { String(localized: "\(Format.number($0)) kWh a panel a year") }
            switch a.rating {
            case .good: Text("Good").foregroundStyle(Theme.saving.ink).fontWeight(.semibold) + Text(kWh.map { " · " + $0 } ?? "").foregroundStyle(Color.muted)
            case .ok: Text("Fair").foregroundStyle(Theme.sun.ink).fontWeight(.semibold) + Text(kWh.map { " · " + $0 } ?? "").foregroundStyle(Color.muted)
            case .poor: Text("Not worth it").foregroundStyle(Color.muted).fontWeight(.semibold) + Text(kWh.map { " · " + $0 } ?? "").foregroundStyle(Color.muted)
            }
        } else {
            Text("Room for \(Format.number(Double(side.panels))) panels").foregroundStyle(Color.muted)
        }
    }
}

/// One side of the roof: which way it faces, its tilt, room for panels, and what a panel there makes.
struct SideRow: View {
    let side: Roof.Side
    let color: Color
    let assessment: RoofCheck.Assessment?
    /// Your own panels on this side.
    var yours = 0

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
            if yours > 0 {
                Text("\(Format.number(Double(yours))) of your panels · \(Format.number(side.area_m2)) m²")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.spot.ink)
            } else {
                Text("Room for \(Format.number(Double(side.panels))) panels · \(Format.number(side.area_m2)) m²")
                    .font(.footnote).foregroundStyle(Color.muted)
            }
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
                for (k, side) in roof.usable.enumerated() where used[k] >= 0 {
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
