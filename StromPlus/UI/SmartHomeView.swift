import SwiftUI
import UIKit

/// A one-line status with a coloured mark: green when all is well, amber when something needs doing.
struct StatusLine: View {
    let ok: Bool
    let text: String
    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Theme.saving : .orange)
        }
    }
}

/// Settings row: the Home Assistant & evcc page, with what is connected.
struct SmartHomeRow: View {
    @ObservedObject private var links = LinkStore.shared
    var body: some View {
        NavigationLink {
            SmartHomeView()
        } label: {
            LabeledContent {
                let connected = [links.ha != nil ? "Home Assistant" : nil, links.evcc != nil ? "evcc" : nil].compactMap { $0 }
                Text(connected.isEmpty ? String(localized: "Not connected") : connected.joined(separator: " · "))
            } label: {
                Label("Home Assistant & evcc", systemImage: "house")
            }
        }
    }
}

/// Home Assistant and evcc: connect, see what Strøm+ does with them, and set up your prices in them.
struct SmartHomeView: View {
    @EnvironmentObject private var store: DataStore
    @ObservedObject private var links = LinkStore.shared
    @State private var evccSheet = false
    @State private var edsSheet = false

    var body: some View {
        Form {
            Section {
            } footer: { Group {
                Text("Strøm+ talks to them only on your own Wi-Fi. Nothing is sent anywhere else.")
            }.foregroundStyle(Color.muted) }
            evccSection
            haSection
        }
        .navigationTitle("Home Assistant & evcc")
        .navigationBarTitleDisplayMode(.inline)
        .task { await links.refresh(store: store) }
        .onAppear {
            // Pictures of the setup sheets: -sheet prices | eds
            if Demo.screenshots { evccSheet = UserDefaults.standard.string(forKey: "sheet") == "prices"; edsSheet = UserDefaults.standard.string(forKey: "sheet") == "eds" }
        }
        .refreshable { await links.refresh(store: store) }
        .sheet(isPresented: $evccSheet) { EvccPricesSheet(setup: store.setup) }
        .sheet(isPresented: $edsSheet) { EdsSheet(setup: store.setup, grid: store.meter?.gridOperator) }
    }

    // MARK: evcc

    @ViewBuilder private var evccSection: some View {
        Section {
            if let e = links.evcc {
                if e.offline { StatusLine(ok: false, text: String(localized: "Can't reach \(e.address) right now.")) }
                ForEach(e.state?.loadpoints ?? [], id: \.id) { lp in
                    let car = e.state?.vehicles.first { $0.name == lp.vehicleName }?.title ?? lp.vehicleName
                    let soc = lp.vehicleSoc.flatMap { $0 > 0 ? "\(Int($0)) %" : nil }
                    LabeledContent(lp.title.isEmpty ? String(localized: "Charger") : lp.title,
                                   value: [car, soc].compactMap { $0 }.joined(separator: " · ").nilIfEmpty ?? String(localized: "No car"))
                }
                if let p = e.prices {
                    if p.same {
                        StatusLine(ok: true, text: String(localized: "evcc uses your exact price."))
                    } else {
                        StatusLine(ok: false, text: p.meanDiff > 0
                                   ? String(localized: "evcc's price is \(Format.perKWh(abs(p.meanDiff))) higher than yours.")
                                   : String(localized: "evcc's price is \(Format.perKWh(abs(p.meanDiff))) lower than yours."))
                    }
                } else {
                    StatusLine(ok: false, text: String(localized: "evcc has no grid price for the coming hours."))
                }
                Button(e.prices?.same == true ? "Show the settings" : "Set up your price in evcc") { evccSheet = true }
                Button("Disconnect", role: .destructive) { links.disconnectEvcc() }
            } else {
                Text("Charges your car at the cheapest time. Strøm+ sends it your plan and your exact price, and reads back each charge.")
                    .foregroundStyle(Color.muted)
                ConnectRows(kind: .evcc)
            }
        } header: { Group {
            Text(links.evcc?.state.map { [$0.title, $0.version.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · ") }.flatMap { $0.isEmpty ? nil : "evcc · \($0)" } ?? "evcc")
        }.foregroundStyle(Color.muted) } footer: { Group {
            if links.evcc != nil { Text("Link a car to evcc in the car's settings on the Plan page.") }
        }.foregroundStyle(Color.muted) }
    }

    // MARK: Home Assistant

    @ViewBuilder private var haSection: some View {
        Section {
            if let h = links.ha {
                if h.signedOut {
                    StatusLine(ok: false, text: String(localized: "Home Assistant has signed Strøm+ out."))
                    Button("Sign in again") { Task { try? await links.signIn(h.address) } }
                } else if h.offline {
                    StatusLine(ok: false, text: String(localized: "Can't reach \(h.address) right now."))
                }
                Picker("Meter reader", selection: Binding(get: { h.meter }, set: { links.setMeter($0) })) {
                    Text("None").tag(String?.none)
                    ForEach(h.counters) { Text($0.name).tag(String?.some($0.id)) }
                }
                Picker("Power now", selection: Binding(get: { h.power }, set: { links.setPower($0) })) {
                    Text("None").tag(String?.none)
                    ForEach(h.powers) { Text($0.name).tag(String?.some($0.id)) }
                }
                if let name = h.edsName {
                    let same = LinkStore.same(h.edsDiff)
                    StatusLine(ok: same, text: {
                        guard let d = h.edsDiff else { return String(localized: "\(name) is in your Home Assistant.") }
                        if same { return String(localized: "\(name) shows the same price as Strøm+.") }
                        return d > 0 ? String(localized: "\(name) shows \(Format.perKWh(abs(d))) more than Strøm+.")
                            : String(localized: "\(name) shows \(Format.perKWh(abs(d))) less than Strøm+.")
                    }())
                    Button("Show the settings") { edsSheet = true }
                }
                Button("Disconnect", role: .destructive) { links.disconnectHa() }
            } else {
                Text("Starts appliances at the cheapest time, and shows today's use from your meter reader.")
                    .foregroundStyle(Color.muted)
                ConnectRows(kind: .homeAssistant)
            }
        } header: { Group {
            Text(links.ha?.name.map { "Home Assistant · \($0)" } ?? "Home Assistant")
        }.foregroundStyle(Color.muted) } footer: { Group {
            if let h = links.ha {
                Text("The meter reader's kWh counter gives today's use on the Now page, before Eloverblik has it.") + Text(" ") +
                    Text("To start appliances by themselves, pick what starts each one in its settings on the Plan page (\(h.starters.count) to choose from).")
            }
        }.foregroundStyle(Color.muted) }
    }
}

/// Find on the Wi-Fi, or type the address (and for Home Assistant: sign in, or paste a token).
private struct ConnectRows: View {
    let kind: Discovery.Kind
    @ObservedObject private var links = LinkStore.shared
    @State private var searching = false
    @State private var found: [Discovery.Found]?
    @State private var typing = false
    @State private var address = ""
    @State private var token = ""
    @State private var useToken = false
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        if let found {
            if found.isEmpty { Text("Not found on this Wi-Fi. Type the address instead.").foregroundStyle(Color.muted) }
            ForEach(found) { f in
                Button {
                    go(f.address)
                } label: {
                    LabeledContent {
                        Text("Connect")
                    } label: {
                        Text(f.name).foregroundStyle(.primary)
                        Text(f.address)
                    }
                }
            }
        }
        if typing || found?.isEmpty == true {
            TextField(kind == .evcc ? "evcc.local" : "homeassistant.local", text: $address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            if kind == .homeAssistant && useToken {
                SecureField("Long-lived access token", text: $token)
            }
            Button {
                go(address)
            } label: {
                HStack {
                    Text(kind == .homeAssistant && !useToken ? "Sign in" : "Connect")
                    Spacer()
                    if busy { ProgressView() }
                }
            }
            .disabled(address.isEmpty || busy || (useToken && token.isEmpty))
            if kind == .homeAssistant {
                Button(useToken ? "Sign in instead" : "Use a token instead") { useToken.toggle() }.font(.footnote)
            }
        }
        if !typing && found?.isEmpty != true {
            Button {
                searching = true
                Task {
                    found = await Discovery.find(kind)
                    searching = false
                }
            } label: {
                HStack {
                    Label(kind == .evcc ? "Find evcc on my Wi-Fi" : "Find Home Assistant on my Wi-Fi", systemImage: "magnifyingglass")
                    Spacer()
                    if searching { ProgressView() }
                }
            }
            .disabled(searching)
            Button("Type the address") { typing = true }
        }
        if failed {
            Text("Couldn't connect. Check the address, and that the phone is on the same Wi-Fi.").font(.footnote).foregroundStyle(Color.red.ink)
        }
    }

    private func go(_ a: String) {
        busy = true
        failed = false
        Task {
            do {
                switch kind {
                case .evcc: try await links.connectEvcc(a)
                case .homeAssistant: if useToken { try await links.connectToken(a, token: token) } else { try await links.signIn(a) }
                }
            } catch {
                failed = true
            }
            busy = false
        }
    }
}

/// Numbered steps (these really are done in order) and copy buttons.
private struct Steps: View {
    let steps: [LocalizedStringKey]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(i + 1)").font(.subheadline.weight(.bold)).foregroundStyle(Color.accentColor)
                        .frame(width: 24, height: 24).background(Color.accentColor.opacity(0.14), in: Circle())
                    Text(s).font(.subheadline)
                }
            }
        }
    }
}

private struct CopyButton: View {
    let title: LocalizedStringKey
    let text: String
    var prominent = true
    @State private var copied = false
    var body: some View {
        let button = Button {
            UIPasteboard.general.string = text
            copied = true
            Haptics.success()
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc").frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        if prominent { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }
}

private struct EvccPricesSheet: View {
    let setup: PriceSetup
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !EvccPrices.ready(setup) {
                        Text("Connect Eloverblik first. The price needs your own tariffs.").foregroundStyle(Color.muted)
                    } else {
                        Text("evcc then plans with the same price as Strøm+: spot price, your grid company's tariffs, elafgift, VAT and your supplier's add-on, for every quarter.")
                            .foregroundStyle(Color.muted)
                        Steps(steps: [
                            "In evcc, open **Configuration › Tariffs & forecasts** and add a grid import tariff.",
                            "Choose the provider **Energinet** and region **\(setup.area.rawValue)**.",
                            "Tap **Show advanced settings**, paste the formula into **Formula** and save.",
                            "Make sure evcc's currency is **DKK**.",
                        ])
                        CopyButton(title: "Copy the formula", text: EvccPrices.formula(setup))
                        CopyButton(title: "Copy for evcc.yaml", text: EvccPrices.yaml(setup), prominent: false)
                        if let until = EvccPrices.goodUntil(setup) {
                            Text("Good until \(Format.day(until)), when your tariffs change. Strøm+ tells you here.").font(.footnote).foregroundStyle(Color.muted)
                        }
                        Text("Strøm+ checks evcc's price against its own each time you open the app.").font(.footnote).foregroundStyle(Color.muted)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Your price in evcc")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct EdsSheet: View {
    let setup: PriceSetup
    let grid: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let template = EdsSetup.template(setup)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("The add-on adds the spot price, tariffs and VAT itself. What it can't know is your supplier's add-on.")
                        .foregroundStyle(Color.muted)
                    Steps(steps: [
                        "In Home Assistant, open **Settings › Devices & services › Energi Data Service › Configure**.",
                        grid.map { g -> LocalizedStringKey in "Turn on tariffs and choose your grid company: **\(g)**." },
                        "Turn on VAT.",
                        "Put **\(template)** in the template for additional costs.",
                    ].compactMap { $0 })
                    CopyButton(title: "Copy the template", text: template)
                }
                .padding(20)
            }
            .navigationTitle("Energi Data Service add-on")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
