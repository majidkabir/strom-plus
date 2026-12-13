import StoreKit
import SwiftUI

@main
struct StromPlusApp: App {
    @StateObject private var store = DataStore.shared
    @StateObject private var garage = Garage.shared

    var body: some Scene {
        WindowGroup {
            if Demo.screenshots && Demo.screen == "widgets" {
                WidgetGallery().environmentObject(store)
            } else {
                RootView()
                    .environmentObject(store)
                    .environmentObject(garage)
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: DataStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.requestReview) private var requestReview
    @State private var tab: Int
    @State private var onboarding = false
    @AppStorage("onboarded") private var onboarded = false

    init() {
        let start: Int
        switch Demo.screen {
        case "plan", "car", "cars": start = 1
        case let s where s.hasPrefix("usage"): start = 2
        case "insights", "battery", "solar": start = 3
        case "settings", "onboarding", "smarthome": start = 4
        default: start = 0
        }
        _tab = State(initialValue: Demo.isOn ? start : 0)
    }

    var body: some View {
        TabView(selection: $tab) {
            NowView(tab: $tab)
                .tabItem { Label("Now", systemImage: "bolt.fill") }
                .tag(0)
            PlanView()
                .tabItem { Label("Plan", systemImage: "calendar.badge.clock") }
                .tag(1)
            UsageView()
                .tabItem { Label("Usage", systemImage: "chart.bar.fill") }
                .tag(2)
            InsightsView()
                .tabItem { Label("Insights", systemImage: "lightbulb.fill") }
                .tag(3)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(4)
        }
        .sheet(isPresented: $onboarding) { OnboardingView() }
        .onOpenURL { url in
            guard let t = DeepLink.tab(for: url) else { return }
            onboarding = false
            tab = t
            if url.host?.lowercased() == "smarthome" { DeepLink.shared.smartHome = true }
        }
        .task {
            if Demo.isOn {
                onboarding = Demo.screen == "onboarding"
                LinkStore.shared.startSample(store: store, now: Demo.now(.now))
                return
            }
            if !store.hasToken && !onboarded {
                onboarded = true
                onboarding = true
            }
            await store.sync()
            await askForReviewIfDue()
        }
        .onChange(of: phase) { _, new in
            guard new == .active, !Demo.isOn else { return }
            Task {
                await store.sync()
                await askForReviewIfDue()
            }
        }
    }
}

extension RootView {
    /// Asks for a rating on a calm moment: on the Now tab, a few seconds after
    /// opening, once prices are on screen and nothing else is shown.
    @MainActor
    func askForReviewIfDue() async {
        guard !Demo.isOn, !onboarding else { return }
        var state = Review.load(now: .now)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let due = Review.opened(&state, now: .now, version: version, hasData: !store.spot.isEmpty)
        Review.store(state)
        guard due else { return }
        try? await Task.sleep(for: .seconds(3))
        guard tab == 0, phase == .active, !onboarding else {
            state.lastAsk = nil
            state.lastVersion = nil
            Review.store(state)
            return
        }
        requestReview()
    }
}
