import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: DataStore
    @State private var connecting = false
    @State private var confirmDisconnect = false
    /// Screenshots of the Home Assistant & evcc page open on it.
    @State private var smartHome = Demo.isOn && Demo.screen == "smarthome"
    /// The amount being changed, and its text while typing.
    @State private var editing: Amount?
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            Form {
                meterSection
                priceSection
                tariffSection
                Section {
                    SmartHomeRow()
                } header: { Group {
                    Text("Smart home")
                }.foregroundStyle(Color.muted) } footer: { Group {
                    Text("Only if you already run them at home. Strøm+ plans and checks, they switch things on.")
                }.foregroundStyle(Color.muted) }
                dataSection
                aboutSection
            }
            .scrollDismissesKeyboard(.immediately)
            .alert(editing == .monthly ? Text("Supplier subscription") : Text("Supplier add-on"),
                   isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
                TextField("0", text: $draft)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("amountField")
                Button("Save") { saveAmount() }
                    .accessibilityIdentifier("amountSave")
                Button("Cancel", role: .cancel) {}
            } message: {
                editing == .monthly ? Text("kr/month, with VAT") : Text("øre/kWh, with VAT")
            }
            .navigationTitle("Settings")
            .navigationDestination(isPresented: $smartHome) { SmartHomeView() }
            .onReceive(DeepLink.shared.$smartHome) { open in
                guard open else { return }
                smartHome = true
                DeepLink.shared.smartHome = false
            }
            .sheet(isPresented: $connecting) { OnboardingView() }
            .confirmationDialog("Disconnect Eloverblik?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect and delete usage", role: .destructive) { store.disconnect() }
            } message: {
                Text("The token and your usage data are removed from this phone. Prices stay.")
            }
        }
    }

    private var meterSection: some View {
        Section {
            if store.isDemo {
                Label("You're looking at sample data", systemImage: "sparkles")
                Button { connecting = true } label: { Label("Connect my own meter", systemImage: "link") }
                Button("Leave sample data") { store.stopDemo() }
            } else if let m = store.meter {
                LabeledContent("Address", value: [m.address, [m.postcode, m.city].compactMap { $0 }.joined(separator: " ")]
                    .filter { !$0.isEmpty }.joined(separator: ", "))
                if let s = m.supplier { LabeledContent("Supplier", value: s) }
                if let g = m.gridOperator { LabeledContent("Grid company", value: g) }
                LabeledContent("Meter", value: m.id).font(.footnote.monospacedDigit())
                Button("Replace token") { connecting = true }
                Button("Disconnect", role: .destructive) { confirmDisconnect = true }
            } else {
                Button { connecting = true } label: {
                    Label("Connect Eloverblik", systemImage: "link")
                }
                Button { store.startDemo() } label: {
                    Label("Explore with sample data", systemImage: "sparkles")
                }
            }
        } header: { Group {
            Text("Your meter")
        }.foregroundStyle(Color.muted) } footer: { Group {
            Text("Usage comes from DataHub through Eloverblik. The token is kept in the Keychain on this phone and only sent to Eloverblik.")
        }.foregroundStyle(Color.muted) }
    }

    private enum Amount: Hashable { case addOn, monthly }
    private static let amountFormat = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "da_DK"))

    /// An amount you change in a small box with Save, which closes the keyboard (the number keyboard has no
    /// return key, and SwiftUI's Done above it doesn't always show).
    private func amountRow(_ label: LocalizedStringKey, value: Double, unit: LocalizedStringKey, field: Amount) -> some View {
        Button {
            draft = value.formatted(Self.amountFormat)
            editing = field
        } label: {
            LabeledContent(label) {
                HStack(spacing: 4) {
                    Text(value.formatted(Self.amountFormat)).foregroundStyle(.tint).monospacedDigit()
                    Text(unit).foregroundStyle(Color.muted)
                }
            }
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier(field == .addOn ? "addOnRow" : "monthlyRow")
    }

    private func saveAmount() {
        let text = draft.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let v = Double(text.isEmpty ? "0" : text), v >= 0, v.isFinite else { return }
        switch editing {
        case .addOn: store.setup.supplierOrePerKWh = v
        case .monthly: store.setup.supplierMonthly = v
        case nil: break
        }
    }

    private var priceSection: some View {
        Section {
            Picker("Price area", selection: $store.setup.area) {
                ForEach(PriceArea.allCases) { Text($0.label).tag($0) }
            }
            amountRow("Supplier add-on", value: store.setup.supplierOrePerKWh, unit: "øre/kWh", field: .addOn)
            amountRow("Supplier subscription", value: store.setup.supplierMonthly, unit: "kr/month", field: .monthly)
        } header: { Group {
            Text("Your electricity deal")
        }.foregroundStyle(Color.muted) } footer: { Group {
            Text("Both with VAT, as on your supplier's price page or bill (for Strømlinet: \"tillæg\" and \"abonnement\"). Strøm+ adds them to the spot price, your grid tariffs, Energinet's tariffs, elafgift and VAT.")
        }.foregroundStyle(Color.muted) }
    }

    @ViewBuilder private var tariffSection: some View {
        let now = Date()
        let current = store.setup.tariffs.filter { $0.covers(now) }
        Section {
            if current.isEmpty {
                Text(store.hasToken ? "Tariffs are fetched on the next sync." : "Connect Eloverblik to use your own grid tariffs.")
                    .foregroundStyle(Color.muted)
            }
            ForEach(current, id: \.self) { t in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(t.name)
                        Spacer()
                        Text(range(t)).monospacedDigit().foregroundStyle(Color.muted)
                    }
                    if !t.owner.isEmpty, !t.owner.allSatisfy(\.isNumber) {
                        Text(t.owner).font(.caption).foregroundStyle(Color.muted)
                    }
                }
            }
            if store.setup.gridMonthlyExVAT > 0 {
                LabeledContent("Subscriptions", value: String(localized: "\(Format.kr(store.setup.gridMonthlyExVAT * PriceSetup.vat))/month"))
            }
        } header: { Group {
            Text("Tariffs and tax")
        }.foregroundStyle(Color.muted) } footer: { Group {
            Text("From your grid company and Energinet through Eloverblik, shown with VAT. Past periods use the oldest tariffs Eloverblik returns.")
        }.foregroundStyle(Color.muted) }
    }

    private func range(_ t: Tariff) -> String {
        let lo = (t.quarters.min() ?? 0) * PriceSetup.vat, hi = (t.quarters.max() ?? 0) * PriceSetup.vat
        let f: (Double) -> String = { $0.formatted(.number.precision(.fractionLength(2)).locale(Locale(identifier: "da_DK"))) }
        return abs(hi - lo) < 0.005 ? f(lo) + " kr" : f(lo) + "–" + f(hi) + " kr"
    }

    private var dataSection: some View {
        Section {
            if let last = store.lastSync {
                LabeledContent("Last updated", value: last.formatted(.relative(presentation: .named)))
            }
            if let first = store.firstUsageSlot, let day = store.latestUsageDay {
                LabeledContent("Usage from", value: String(localized: "\(Format.shortDay(Time.date(first))) to \(Format.shortDay(day))"))
            }
            if let last = store.lastPriceSlot {
                LabeledContent("Prices until", value: Format.shortDay(Time.date(last)) + " " + Format.time(last + 1))
            }
            Button {
                Task { await store.sync(force: true) }
            } label: {
                HStack {
                    Text("Update now")
                    Spacer()
                    if store.state.isWorking { ProgressView() }
                }
            }
            .disabled(store.state.isWorking)
        } header: { Group {
            Text("Data")
        }.foregroundStyle(Color.muted) }
    }

    private var aboutSection: some View {
        Section {
            Link(destination: URL(string: "https://github.com/majidkabir/strom-plus")!) {
                Label("Source code on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            Link(destination: URL(string: "https://eloverblik.dk")!) {
                Label("eloverblik.dk", systemImage: "safari")
            }
            Link(destination: URL(string: "https://majidkabir.github.io/strom/privacy.html")!) {
                Label("Privacy policy", systemImage: "hand.raised")
            }
            LabeledContent("Version", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
        } header: { Group {
            Text("About")
        }.foregroundStyle(Color.muted) } footer: { Group {
            Text("Unofficial and open source, with no account, ads or tracking. Prices: Energi Data Service (Energinet, CC BY 4.0). Usage and tariffs: DataHub through Eloverblik. Solar: weather from Open-Meteo for your area. Your data stays on your phone.")
        }.foregroundStyle(Color.muted) }
    }
}

/// Paste an Eloverblik token, pick your meter.
struct OnboardingView: View {
    @EnvironmentObject private var store: DataStore
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var meters: [Eloverblik.MeteringPoint] = []
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    /// Set when Eloverblik was opened from here: coming back, the copied token is picked up by itself.
    @State private var opened = false
    @State private var tried: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if meters.count > 1 { meterPicker } else {
                        steps
                        Text("Or paste it here").font(.headline)
                        tokenField
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(store.meter == nil ? "Skip" : "Close") { dismiss() }
                }
            }
            .interactiveDismissDisabled(busy)
            .onChange(of: phase) { _, now in
                // Back from Eloverblik with the token copied: take it and connect, no pasting needed.
                guard now == .active, opened, !busy, UIPasteboard.general.hasStrings,
                      let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                      Eloverblik.looksLikeToken(text), text != tried else { return }
                tried = text
                token = text
                Task { await connect() }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "bolt.house.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("See your own usage").font(.largeTitle.weight(.bold))
            Text("Strøm+ reads your meter from DataHub through Eloverblik, Energinet's official site. You need a token from there; it takes a minute.")
                .foregroundStyle(Color.muted)
            if !store.isDemo {
                Button {
                    store.startDemo()
                    Haptics.success()
                    dismiss()
                } label: {
                    Label("No token yet? Explore with sample data", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 14) {
            step(1, "Log in to Eloverblik", "Choose **Privat** and log in with MitID.")
            Button {
                opened = true
                openURL(URL(string: "https://eloverblik.dk")!)
            } label: {
                Label("Open Eloverblik", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            step(2, "Create a token", "Open the menu (☰) and choose **API-adgang** (API access). Tap **Opret token** (Create token), name it Strøm+, tick the box and confirm.")
            step(3, "Copy it and come back", "Tap **Kopier til udklipsholder** (Copy to clipboard) and come back to Strøm+. It finds the token and connects by itself.")
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }

    private func step(_ n: Int, _ title: LocalizedStringKey, _ text: LocalizedStringKey, link: URL? = nil) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.accentColor.deep, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                if let link {
                    Link(destination: link) {
                        HStack(spacing: 4) { Text(title).font(.headline); Image(systemName: "arrow.up.right").font(.caption.weight(.bold)) }
                    }
                } else {
                    Text(title).font(.headline)
                }
                Text(text).font(.subheadline).foregroundStyle(Color.muted)
            }
        }
    }

    private var tokenField: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $token)
                    .font(.footnote.monospaced())
                    .frame(height: 110)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if token.isEmpty {
                    Text("Token").font(.footnote).foregroundStyle(Color.muted).padding(16).allowsHitTesting(false)
                }
            }
            HStack {
                Button {
                    if let text = UIPasteboard.general.string { token = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                Spacer()
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        if busy { ProgressView().tint(.white) }
                        Text(busy ? "Connecting…" : "Connect")
                    }
                    .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .disabled(token.count < 20 || busy)
            }
            .controlSize(.large)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.orange.ink)
            }
            Text("Without a token you still get live prices and the planner.")
                .font(.footnote)
                .foregroundStyle(Color.muted)
        }
    }

    private var meterPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which meter?").font(.headline)
            ForEach(meters) { m in
                Button {
                    store.choose(m)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.address.isEmpty ? m.id : m.address).font(.headline)
                        Text([m.postcode, m.city, m.isConsumption ? String(localized: "Consumption") : String(localized: "Production")].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(Color.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func connect() async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let points = try await store.connect(token: token)
            let consumption = points.filter(\.isConsumption)
            let list = consumption.isEmpty ? points : consumption
            if list.count == 1 {
                store.choose(list[0])
                Haptics.success()
                dismiss()
            } else {
                meters = list
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}
