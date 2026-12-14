import SwiftUI

/// What your own panels sent to the grid in the last year, from the meter.
struct SoldYear: Equatable {
    var kWh = 0.0
    var kr = 0.0
    /// The newest day with power sent to the grid.
    var lastDay: Date?

    @MainActor static func from(_ store: DataStore, feeOre: Double) -> SoldYear {
        var out = SoldYear()
        guard let newest = store.sold.keys.max() else { return out }
        let from = Time.slot(Time.addDays(-365, to: Time.startOfDay(Time.date(newest))))
        var last: Slot?
        for (s, k) in store.sold where s >= from && k > 0 {
            out.kWh += k
            if let p = store.spot[s] { out.kr += k * (p - feeOre / 100) }
            if k >= 0.01, s > (last ?? .min) { last = s }
        }
        out.lastDay = last.map { Time.startOfDay(Time.date($0)) }
        return out
    }
}

/// "Your solar panels": for a home that already has them. What BBR has registered, what the meter shows they send to
/// the grid, and where on the roof they are (which keeps the roof card's suggestions off those sides).
struct OwnSolarCard: View {
    let roof: Roof?
    @Binding var own: OwnPanels
    let sold: SoldYear

    @State private var placing = false

    var body: some View {
        Card {
            CardTitle(title: "Your solar panels", subtitle: registered.map { LocalizedStringKey($0) }, info: Explain.ownSolar)
            if sold.kWh >= 1 {
                HStack(spacing: 10) {
                    stat(Format.kWh(sold.kWh), "sent to the grid in a year")
                    stat(Format.krRound(sold.kr), "earned for it at the spot price")
                }
                if let d = sold.lastDay {
                    Label {
                        Text("Last sent power to the grid: \(Format.day(d))")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.saving)
                    }
                    .font(.footnote)
                }
            } else {
                Text("Your meter data shows no power sent to the grid. Some homes with panels are settled in a way DataHub doesn't show here.")
                    .font(.footnote).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !placed.isEmpty {
                Text("On the roof: \(placed).").font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if roof != nil {
                Button {
                    placing = true
                } label: {
                    Text(own.total > 0 ? LocalizedStringKey("Change where they are") : LocalizedStringKey("Show where they are")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            Text("Below: what more panels or a battery would add next to yours, from the power you still buy.")
                .font(.footnote).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $placing) {
            if let roof { OwnPanelsSheet(roof: roof, own: $own) }
        }
    }

    /// "BBR: 5 kW, set up 2012"
    private var registered: String? {
        guard let r = roof?.solar else { return nil }
        let kw = r.kw.map { Format.number($0, digits: $0 < 10 && $0 != $0.rounded() ? 1 : 0) }
        let year = r.year.map(String.init)
        switch (kw, year) {
        case let (k?, y?): return String(localized: "BBR: \(k) kW, set up \(y)")
        case let (k?, nil): return String(localized: "BBR: \(k) kW")
        case let (nil, y?): return String(localized: "BBR: set up \(y)")
        default: return String(localized: "Registered in BBR")
        }
    }

    /// "12 facing south and 36 facing west"
    private var placed: String {
        guard let roof else { return "" }
        let parts = roof.roofSides.compactMap { side -> String? in
            let n = own.on(side)
            guard n > 0 else { return nil }
            let way = side.isFlat ? String(localized: "the flat roof") : Compass.name(side.fromSouth)
            return String(localized: "\(Format.number(Double(n))) facing \(way)")
        }
        return ListFormatter.localizedString(byJoining: parts)
    }

    private func stat(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.bold).monospacedDigit()).foregroundStyle(Theme.saving.ink)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// How many panels are on each side of the roof, as you know it.
struct OwnPanelsSheet: View {
    let roof: Roof
    @Binding var own: OwnPanels
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(roof.roofSides, id: \.key) { side in
                        Stepper(value: count(side), in: 0...200) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title(side)).font(.subheadline.weight(.semibold))
                                Text("\(Format.number(Double(own.on(side)))) panels · \(Format.number(side.area_m2)) m²")
                                    .font(.footnote).foregroundStyle(Color.muted).monospacedDigit()
                            }
                        }
                        .disabled(own.none)
                    }
                } header: {
                    Text("How many panels are on each side?")
                } footer: {
                    Text("New panels are then only suggested on the sides without yours.")
                }
                Section {
                    Toggle("There are no panels on this house", isOn: $own.none)
                } footer: {
                    if roof.solar != nil {
                        Text("BBR has a solar plant registered here. Turn this on if it's gone or was never built.")
                    }
                }
            }
            .navigationTitle("Your panels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func count(_ side: Roof.Side) -> Binding<Int> {
        Binding {
            own.on(side)
        } set: { v in
            if v > 0 { own.perSide[side.key] = v } else { own.perSide[side.key] = nil }
        }
    }

    private func title(_ side: Roof.Side) -> String {
        side.isFlat
            ? String(localized: "Flat roof")
            : String(localized: "Facing \(Compass.name(side.fromSouth)), \(Format.number(side.tilt))°")
    }
}
