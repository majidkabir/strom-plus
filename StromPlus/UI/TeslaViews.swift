import SwiftUI

/// Connecting a Tesla, step by step, all from this phone. The user's own Tesla developer app pays for
/// the calls (its monthly free allowance covers one car); the public half of the car key goes on a website
/// the user controls, because Tesla reads it from there.
struct TeslaConnectView: View {
    let carID: UUID
    @EnvironmentObject private var garage: Garage
    @ObservedObject private var link = TeslaLink.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    /// Kept while the user goes to developer.tesla.com and back (not a secret).
    @AppStorage("tesla.clientDraft") private var clientID = ""
    @State private var secret = ""
    @State private var busy = false
    @State private var error: String?
    @State private var vehicles: [TeslaLink.Vehicle] = []
    @State private var paired: Bool?

    private var car: Car? { garage.cars.first { $0.id == carID } }

    private var step: Int {
        if link.domain.isEmpty { return 1 }
        if !link.hasKey || (!link.registered && !link.keyOnline) { return 2 }
        if !link.registered { return 3 }
        if !link.signedIn { return 4 }
        if car?.vin == nil { return 5 }
        return paired == true ? 7 : 6
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Strøm+ can read the battery and send the cheapest charging time straight to the car. Everything runs on this phone with your own Tesla developer app: about 15 minutes, once.")
                        .font(.subheadline)
                        .foregroundStyle(Color.muted)
                }
                stepRow(1, "Your website for the key") {
                    TextField("yourname.github.io", text: $link.domain)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .font(.footnote.monospaced())
                    Text("Tesla reads the car key's public half from a website you control. A free GitHub Pages site works.")
                        .font(.footnote).foregroundStyle(Color.muted)
                }
                stepRow(2, "Make the car key") {
                    if let pem = link.publicKey, link.hasKey {
                        Text("Put this public key on the website at:").font(.footnote)
                        Text("\(link.origin)/.well-known/appspecific/com.tesla.3p.public-key.pem")
                            .font(.caption.monospaced()).textSelection(.enabled)
                        Text(pem).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        HStack {
                            Button { UIPasteboard.general.string = pem; Haptics.success() } label: { Label("Copy", systemImage: "doc.on.doc") }
                            Spacer()
                            ShareLink(item: pem) { Label("Share", systemImage: "square.and.arrow.up") }
                        }
                        .buttonStyle(.borderless)
                        action("Check the website") { try await link.checkKeyOnline() }
                    } else {
                        action("Make key") { try await link.makeKey() }
                    }
                }
                stepRow(3, "Make your Tesla developer app") { appSteps }
                stepRow(4, "Sign in with Tesla") {
                    if step == 4 {
                        Text("Allow every permission Tesla asks for: vehicle information, location and charging.")
                            .font(.footnote).foregroundStyle(Color.muted)
                        action("Sign in with Tesla") { try await link.signIn(); try await loadVehicles() }
                    }
                }
                stepRow(5, "Choose the car") {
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
                                    Text(v.vin).font(.caption.monospaced()).foregroundStyle(Color.muted)
                                }
                                Spacer()
                                if car?.vin == v.vin { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                    }
                    if vehicles.isEmpty { action("Find my cars") { try await loadVehicles() } }
                }
                stepRow(6, "Add the key to the car") {
                    if let url = link.pairingURL {
                        Text("Sit in the car with your phone (it is the car's key). Tap below, open it in the Tesla app and approve. The car shows \"\(link.domain)\".")
                            .font(.footnote).foregroundStyle(Color.muted)
                        Button { openURL(url) } label: { Label("Add key in the Tesla app", systemImage: "key.fill") }
                        action("Check the key") { await checkKey() }
                        if paired == false {
                            Text("The car doesn't have the key yet.").font(.footnote).foregroundStyle(Color.orange.ink)
                        }
                    }
                }
                if step == 7 {
                    Section {
                        Label("Connected. Strøm+ reads the battery and can send charging times to the car.", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(Theme.saving.ink)
                        Button("Done") { dismiss() }.font(.headline)
                    }
                }
                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(Color.red.ink) }
                }
                if link.hasKey {
                    Section {
                        Button("Disconnect Tesla", role: .destructive) {
                            link.disconnect()
                            for var c in garage.cars where c.vin != nil { c.vin = nil; garage.update(c) }
                            vehicles = []; paired = nil; clientID = ""
                        }
                    } footer: { Group {
                        Text("Removes the key, the app details and the sign-in from this phone. Also remove the key in the car: Controls → Locks.")
                    }.foregroundStyle(Color.muted) }
                }
            }
            .navigationTitle("Connect Tesla")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .disabled(busy)
            .overlay { if busy { ProgressView().controlSize(.large) } }
            .task {
                // Older builds forgot the website check when the screen closed: redo it quietly.
                if link.hasKey, !link.registered, !link.keyOnline, !link.domain.isEmpty { try? await link.checkKeyOnline() }
                if link.isConnected { try? await loadVehicles(); if car?.vin != nil { await checkKey() } }
            }
        }
    }

    @ViewBuilder private var appSteps: some View {
        if step == 3 {
            VStack(alignment: .leading, spacing: 8) {
                Text("On developer.tesla.com, sign in with your Tesla account, choose **Request app access** and fill in:")
                field("Application name", "Strøm+ \(car?.name ?? "car")")
                field("Allowed origin URL", link.origin)
                field("Allowed redirect URI", link.redirectURI)
                Text("OAuth grant type: **Authorization Code and Machine-to-Machine**. Scopes: **Vehicle Information**, **Vehicle Location**, **Vehicle Charging Management**.")
                Text("Tesla may ask for billing details. One car's use (reading the battery, a charging time a day) normally stays within Tesla's monthly free allowance, and the dashboard lets you cap spending.")
                    .foregroundStyle(Color.muted)
            }
            .font(.footnote)
            Button { openURL(URL(string: "https://developer.tesla.com/dashboard")!) } label: {
                Label("Open developer.tesla.com", systemImage: "safari")
            }
            TextField("Client ID", text: $clientID)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.footnote.monospaced())
            SecureField("Client secret", text: $secret)
                .font(.footnote.monospaced())
            action("Check with Tesla") {
                try await link.setApp(clientID: clientID, secret: secret)
                secret = ""
            }
            .disabled(clientID.count < 8 || secret.count < 8)
        }
    }

    private func field(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.caption).foregroundStyle(Color.muted)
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
                    .foregroundStyle(step > n ? Theme.saving : (step == n ? Color.accentColor : Color.muted))
                    .font(.title3)
                Text(title).font(.headline).foregroundStyle(step >= n ? Color.primary : Color.muted)
            }
            if step == n || (n == 1 && !link.registered) { content() }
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
