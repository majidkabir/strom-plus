import SwiftUI

/// Connecting a Tesla, step by step. Each person uses their own Tesla developer app, so Tesla bills
/// their own account (its monthly free allowance covers one car) and no one else's.
struct TeslaConnectView: View {
    let carID: UUID
    @EnvironmentObject private var garage: Garage
    @ObservedObject private var link = TeslaLink.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var clientID = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var error: String?
    @State private var vehicles: [TeslaLink.Vehicle] = []
    @State private var paired: Bool?

    private var car: Car? { garage.cars.first { $0.id == carID } }

    private var step: Int {
        guard let s = link.status else { return 1 }
        if !s.registered { return 2 }
        if !s.signed_in { return 4 }
        if car?.vin == nil { return 5 }
        return paired == true ? 7 : 6
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Strøm+ can read the battery and send the cheapest charging time straight to the car. Tesla charges for its API, so you use your own free Tesla developer account: about 10 minutes, once.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                stepRow(1, "Create a key for your car") {
                    if link.status == nil {
                        action("Create key") { try await link.create() }
                    } else if let s = link.status {
                        Text(s.domain).font(.footnote.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                stepRow(2, "Make your Tesla developer app") { appSteps }
                stepRow(3, "Paste the app's ID and secret") {
                    if step <= 3 || link.status?.registered == false {
                        TextField("Client ID", text: $clientID)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(.footnote.monospaced())
                        SecureField("Client secret", text: $secret)
                            .font(.footnote.monospaced())
                        action("Check with Tesla") {
                            try await link.setApp(clientID: clientID, secret: secret)
                            secret = ""
                        }
                        .disabled(link.status == nil || clientID.count < 8 || secret.count < 8)
                    }
                }
                stepRow(4, "Sign in with Tesla") {
                    if step == 4 {
                        Text("Allow every permission Tesla asks for: vehicle information, location and charging.")
                            .font(.footnote).foregroundStyle(.secondary)
                        action("Sign in with Tesla") { try await link.signIn(); try await loadVehicles() }
                    }
                }
                stepRow(5, "Choose the car") {
                    if step >= 5 {
                        ForEach(vehicles) { v in
                            Button {
                                guard var c = car else { return }
                                c.vin = v.vin
                                garage.update(c)
                                paired = nil
                                Task { await checkKey() }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(v.name.isEmpty ? v.vin : v.name)
                                        Text(v.vin).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if car?.vin == v.vin { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                            }
                        }
                        if vehicles.isEmpty { action("Find my cars") { try await loadVehicles() } }
                    }
                }
                stepRow(6, "Add the key to the car") {
                    if step >= 6, let s = link.status, let url = URL(string: s.pairing_url) {
                        Text("Sit in the car with your phone (it is the car's key). Tap below, open it in the Tesla app and approve. The car shows \"\(s.domain)\".")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button { openURL(url) } label: { Label("Add key in the Tesla app", systemImage: "key.fill") }
                        action("Check the key") { await checkKey() }
                        if paired == false {
                            Text("The car doesn't have the key yet.").font(.footnote).foregroundStyle(.orange)
                        }
                    }
                }
                if step == 7 {
                    Section {
                        Label("Connected. Strøm+ reads the battery and can send charging times to the car.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(Theme.saving)
                        Button("Done") { dismiss() }.font(.headline)
                    }
                }
                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                if link.status != nil {
                    Section {
                        Button("Disconnect Tesla", role: .destructive) {
                            Task {
                                await link.disconnect()
                                for var c in garage.cars where c.vin != nil { c.vin = nil; garage.update(c) }
                                vehicles = []; paired = nil
                            }
                        }
                    } footer: {
                        Text("Removes the key, the app details and the sign-in from Strøm+'s server. Also remove the key in the car: Controls → Locks.")
                    }
                }
            }
            .navigationTitle("Connect Tesla")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .disabled(busy)
            .overlay { if busy { ProgressView().controlSize(.large) } }
            .task {
                guard link.status != nil else { return }
                try? await link.refresh()
                if link.isConnected { try? await loadVehicles(); if car?.vin != nil { await checkKey() } }
            }
        }
    }

    @ViewBuilder private var appSteps: some View {
        if let s = link.status, step == 2 || step == 3 {
            VStack(alignment: .leading, spacing: 8) {
                Text("On developer.tesla.com, sign in with your Tesla account, choose **Request app access** and fill in:")
                field("Application name", "Strøm+ \(car?.name ?? "car")")
                field("Allowed origin URL", s.origin)
                field("Allowed redirect URI", s.redirect_uri)
                Text("OAuth grant type: **Authorization Code and Machine-to-Machine**. Scopes: **Vehicle Information**, **Vehicle Location**, **Vehicle Charging Management**.")
                Text("Tesla may ask for billing details. One car's use (reading the battery, a charging time a day) normally stays within Tesla's monthly free allowance, and the dashboard lets you cap spending.")
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            Button { openURL(URL(string: "https://developer.tesla.com/dashboard")!) } label: {
                Label("Open developer.tesla.com", systemImage: "safari")
            }
        }
    }

    private func field(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.footnote.monospaced()).textSelection(.enabled)
            }
            Spacer()
            Button { UIPasteboard.general.string = value; Haptics.success() } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Copy")
        }
    }

    @ViewBuilder private func stepRow<Content: View>(_ n: Int, _ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: step > n ? "checkmark.circle.fill" : "\(n).circle")
                    .foregroundStyle(step > n ? Theme.saving : (step == n ? Color.accentColor : .secondary))
                    .font(.title3)
                Text(title).font(.headline).foregroundStyle(step >= n ? .primary : .secondary)
            }
            if step >= n { content() }
        }
    }

    private func action(_ title: LocalizedStringKey, _ work: @escaping () async throws -> Void) -> some View {
        Button {
            Task {
                busy = true; error = nil
                do { try await work(); Haptics.success() } catch { self.error = error.localizedDescription }
                busy = false
            }
        } label: { Text(title).font(.headline) }
    }

    private func loadVehicles() async throws {
        vehicles = try await link.vehicles()
        if vehicles.count == 1, var c = car, c.vin == nil {
            c.vin = vehicles[0].vin
            garage.update(c)
        }
    }

    private func checkKey() async {
        guard let vin = car?.vin else { return }
        do { paired = try await link.keyPaired(vin: vin) } catch { self.error = error.localizedDescription }
    }
}

/// The battery and charging part of a car that is connected to Tesla.
@MainActor
enum CarSync {
    /// Reads the battery without waking the car. Returns a message when it couldn't.
    static func readBattery(_ car: Car, garage: Garage) async -> String? {
        guard let vin = car.vin else { return nil }
        do {
            let s = try await TeslaLink.shared.charge(vin: vin)
            if s.asleep { return String(localized: "The car is asleep, so this is the last known level. Strøm+ doesn't wake it just to read.") }
            guard var c = garage.cars.first(where: { $0.id == car.id }) else { return nil }
            c.batteryPercent = Double(s.battery_level)
            c.batteryUpdated = s.updated > 0 ? Date(timeIntervalSince1970: TimeInterval(s.updated)) : .now
            garage.update(c)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
