import SwiftUI

/// The roof at the home's pin for the solar page: measured once (cached), each side rated by the year of sun, and
/// the roof's own suggestion. The page reads it in several places (the answer, your plan, the details).
@MainActor
final class RoofModel: ObservableObject {
    @Published private(set) var roof: Roof?
    @Published private(set) var problem: RoofCheck.Failure?
    @Published private(set) var loading = false
    @Published private(set) var rated: [RoofCheck.Assessment] = []
    @Published private(set) var suggestion: RoofCheck.Suggestion?
    /// The inputs the ratings were made for (a rating is only redone when one changes).
    private var ratedFor: RateKey?

    struct RateKey: Equatable { var roof: Roof; var sunHours: Int; var losses: Double; var use: Double; var own: OwnPanels }

    func load(lat: Double?, lon: Double?, force: Bool = false) async {
        guard let lat, let lon else { return }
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

    func rate(sun: SunData?, losses: Double, yearlyUse: Double?, own: OwnPanels) async {
        guard let roof else { rated = []; suggestion = nil; return }
        let key = RateKey(roof: roof, sunHours: sun?.count ?? 0, losses: losses, use: yearlyUse ?? 0, own: own)
        guard key != ratedFor else { return }
        let r = await Task.detached(priority: .userInitiated) { RoofCheck.assess(roof, sun: sun, losses: losses) }.value
        guard !Task.isCancelled else { return }
        rated = r
        suggestion = RoofCheck.suggest(roof, r, yearlyUse: yearlyUse, own: own)
        ratedFor = key
    }

    func assessment(_ side: Roof.Side) -> RoofCheck.Assessment? {
        guard let roof, let k = roof.usable.firstIndex(of: side) else { return nil }
        return rated.first { $0.side == k }
    }
}
