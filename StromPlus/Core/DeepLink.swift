import Foundation

/// Links into the app: stromplus://now, plan, usage, insights, settings, smarthome.
/// stromplus://ha-auth belongs to the Home Assistant sign-in and is left alone here.
@MainActor
final class DeepLink: ObservableObject {
    static let shared = DeepLink()
    @Published var smartHome = false

    /// The tab a link opens, or nil when the link isn't one of ours.
    static func tab(for url: URL) -> Int? {
        guard url.scheme?.lowercased() == "stromplus" else { return nil }
        switch (url.host ?? "").lowercased() {
        case "now": return 0
        case "plan", "car": return 1
        case "usage": return 2
        case "insights": return 3
        case "settings", "smarthome": return 4
        default: return nil
        }
    }
}
