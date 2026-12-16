import Foundation

/// The roof of your home, measured: Strøm+'s own server (api.stromplus.dk) finds the building at the home's pin on
/// GeoDanmark's map and fits the national laser heights (Danmarks Højdemodel, 0.4 m) to it, giving each side of the
/// roof, which way it faces, its tilt, and how many of today's panels fit in a tidy block with 40 cm kept free along
/// its edges and around skylights. It also says whether BBR has a solar plant registered on the house.
struct Roof: Codable, Equatable, Sendable {
    struct Building: Codable, Equatable, Sendable {
        /// Corners as fractions of the photo (0…1 from the top left): the main part, and every part of the house.
        var outline: [[Double]]
        var outlines: [[[Double]]]?
        var area_m2: Double
        var parts: [[[Double]]] { outlines ?? [outline] }
    }
    struct Photo: Codable, Equatable, Sendable {
        /// EPSG:25832 metres: minx, miny, maxx, maxy.
        var bbox: [Double]
        /// Path on api.stromplus.dk (empty in demo mode).
        var path: String
        var width_m: Double
    }
    struct Panel: Codable, Equatable, Sendable {
        var width_m: Double
        var height_m: Double
        var watt: Double
        /// Kept free along every edge of a side (metres).
        var edge_m: Double?
    }
    /// Solar plants BBR (the national building register) has on the house: what the owner or installer reported.
    struct Registered: Codable, Equatable, Sendable {
        var plants: Int
        var kw: Double?
        var area_m2: Double?
        var year: Int?
    }
    struct Side: Codable, Equatable, Sendable {
        /// Compass point the side faces ("S", "WSW"), or "flat".
        var facing: String
        /// Degrees from north, clockwise; nil when flat.
        var azimuth: Double?
        var tilt: Double
        var area_m2: Double
        var panels: Int
        /// Each panel's four corners as fractions of the photo.
        var quads: [[[Double]]]

        var isFlat: Bool { azimuth == nil }
        /// Names this side across fetches of the same roof (for "your panels are here").
        var key: String { "\(facing)-\(Int((azimuth ?? -1).rounded()))-\(Int((tilt).rounded()))-\(Int((area_m2 / 5).rounded()))" }
        /// Strøm+'s own convention: degrees from south, west positive.
        var fromSouth: Double {
            guard let a = azimuth else { return 0 }
            var v = a - 180
            if v > 180 { v -= 360 }
            if v <= -180 { v += 360 }
            return v
        }
    }

    var building: Building
    var photo: Photo
    var panel: Panel
    var sides: [Side]
    var solar: Registered?
    /// The server's way of measuring; an older one on the phone is fetched again.
    var version = 1
    /// Where it was asked for (to know when the pin moved).
    var latitude: Double = 0
    var longitude: Double = 0

    private enum CodingKeys: String, CodingKey { case version, building, photo, panel, sides, solar, latitude, longitude }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        building = try c.decode(Building.self, forKey: .building)
        photo = try c.decode(Photo.self, forKey: .photo)
        panel = try c.decode(Panel.self, forKey: .panel)
        sides = try c.decode([Side].self, forKey: .sides)
        solar = try c.decodeIfPresent(Registered.self, forKey: .solar)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude) ?? 0
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude) ?? 0
    }

    /// Sides with room for at least one panel, biggest first.
    var usable: [Side] { sides.filter { $0.panels > 0 } }
    /// Sides big enough to hold panels of any kind (where yours can be), biggest first.
    var roofSides: [Side] { sides.filter { $0.area_m2 >= 4 }.sorted { $0.area_m2 > $1.area_m2 } }
    /// Panels' edge gap, in cm.
    var edgeCm: Int { Int(((panel.edge_m ?? 0.4) * 100).rounded()) }
    var photoURL: URL? { photo.path.isEmpty ? nil : URL(string: RoofCheck.base + photo.path) }
    var aspect: Double {
        let b = photo.bbox
        return b.count == 4 && b[3] > b[1] ? (b[2] - b[0]) / (b[3] - b[1]) : 1
    }
    func isFor(_ lat: Double, _ lon: Double) -> Bool { abs(latitude - lat) < 1e-5 && abs(longitude - lon) < 1e-5 }

    /// Demo mode: a made-up house (a gable roof facing north and south, and a garage roof facing west), measured
    /// by the same code as real roofs.
    static let demo: Roof = {
        var r = try! JSONDecoder().decode(Roof.self, from: Data(#"""
{"version":1,"building":{"outline":[[0.0833,0.65],[0.3333,0.65],[0.3333,0.7222],[0.8333,0.7222],[0.8333,0.2778],[0.3333,0.2778],[0.3333,0.3333],[0.0833,0.3333]],"area_m2":132},"photo":{"bbox":[699992,6169995,700016,6170013],"path":"","width_m":24},"panel":{"width_m":1.134,"height_m":1.722,"watt":430},"sides":[{"facing":"N","azimuth":0,"tilt":38,"area_m2":68.8,"panels":24,"quads":[[[0.3521,0.471],[0.4229,0.471],[0.4229,0.4228],[0.3521,0.4228]],[[0.4229,0.471],[0.4937,0.471],[0.4937,0.4228],[0.4229,0.4228]],[[0.4937,0.471],[0.5646,0.471],[0.5646,0.4228],[0.4937,0.4228]],[[0.5646,0.471],[0.6354,0.471],[0.6354,0.4228],[0.5646,0.4228]],[[0.6354,0.471],[0.7062,0.471],[0.7062,0.4228],[0.6354,0.4228]],[[0.7062,0.471],[0.7771,0.471],[0.7771,0.4228],[0.7062,0.4228]],[[0.3521,0.4228],[0.4229,0.4228],[0.4229,0.3746],[0.3521,0.3746]],[[0.4229,0.4228],[0.4937,0.4228],[0.4937,0.3746],[0.4229,0.3746]],[[0.4937,0.4228],[0.5646,0.4228],[0.5646,0.3746],[0.4937,0.3746]],[[0.5646,0.4228],[0.6354,0.4228],[0.6354,0.3746],[0.5646,0.3746]],[[0.6354,0.4228],[0.7062,0.4228],[0.7062,0.3746],[0.6354,0.3746]],[[0.7062,0.4228],[0.7771,0.4228],[0.7771,0.3746],[0.7062,0.3746]],[[0.3521,0.3746],[0.4229,0.3746],[0.4229,0.3265],[0.3521,0.3265]],[[0.4229,0.3746],[0.4937,0.3746],[0.4937,0.3265],[0.4229,0.3265]],[[0.4937,0.3746],[0.5646,0.3746],[0.5646,0.3265],[0.4937,0.3265]],[[0.5646,0.3746],[0.6354,0.3746],[0.6354,0.3265],[0.5646,0.3265]],[[0.6354,0.3746],[0.7062,0.3746],[0.7062,0.3265],[0.6354,0.3265]],[[0.7062,0.3746],[0.7771,0.3746],[0.7771,0.3265],[0.7062,0.3265]],[[0.3521,0.3265],[0.4229,0.3265],[0.4229,0.2783],[0.3521,0.2783]],[[0.4229,0.3265],[0.4937,0.3265],[0.4937,0.2783],[0.4229,0.2783]],[[0.4937,0.3265],[0.5646,0.3265],[0.5646,0.2783],[0.4937,0.2783]],[[0.5646,0.3265],[0.6354,0.3265],[0.6354,0.2783],[0.5646,0.2783]],[[0.6354,0.3265],[0.7062,0.3265],[0.7062,0.2783],[0.6354,0.2783]],[[0.7062,0.3265],[0.7771,0.3265],[0.7771,0.2783],[0.7062,0.2783]]]},{"facing":"S","azimuth":180,"tilt":38,"area_m2":68.8,"panels":24,"quads":[[[0.8146,0.529],[0.7438,0.529],[0.7438,0.5772],[0.8146,0.5772]],[[0.7437,0.529],[0.6729,0.529],[0.6729,0.5772],[0.7437,0.5772]],[[0.6729,0.529],[0.6021,0.529],[0.6021,0.5772],[0.6729,0.5772]],[[0.6021,0.529],[0.5313,0.529],[0.5313,0.5772],[0.6021,0.5772]],[[0.5313,0.529],[0.4604,0.529],[0.4604,0.5772],[0.5313,0.5772]],[[0.4604,0.529],[0.3896,0.529],[0.3896,0.5772],[0.4604,0.5772]],[[0.8146,0.5772],[0.7438,0.5772],[0.7438,0.6254],[0.8146,0.6254]],[[0.7437,0.5772],[0.6729,0.5772],[0.6729,0.6254],[0.7437,0.6254]],[[0.6729,0.5772],[0.6021,0.5772],[0.6021,0.6254],[0.6729,0.6254]],[[0.6021,0.5772],[0.5313,0.5772],[0.5313,0.6254],[0.6021,0.6254]],[[0.5313,0.5772],[0.4604,0.5772],[0.4604,0.6254],[0.5313,0.6254]],[[0.4604,0.5772],[0.3896,0.5772],[0.3896,0.6254],[0.4604,0.6254]],[[0.8146,0.6254],[0.7438,0.6254],[0.7438,0.6735],[0.8146,0.6735]],[[0.7437,0.6254],[0.6729,0.6254],[0.6729,0.6735],[0.7437,0.6735]],[[0.6729,0.6254],[0.6021,0.6254],[0.6021,0.6735],[0.6729,0.6735]],[[0.6021,0.6254],[0.5313,0.6254],[0.5313,0.6735],[0.6021,0.6735]],[[0.5313,0.6254],[0.4604,0.6254],[0.4604,0.6735],[0.5313,0.6735]],[[0.4604,0.6254],[0.3896,0.6254],[0.3896,0.6735],[0.4604,0.6735]],[[0.8146,0.6735],[0.7438,0.6735],[0.7438,0.7217],[0.8146,0.7217]],[[0.7437,0.6735],[0.6729,0.6735],[0.6729,0.7217],[0.7437,0.7217]],[[0.6729,0.6735],[0.6021,0.6735],[0.6021,0.7217],[0.6729,0.7217]],[[0.6021,0.6735],[0.5313,0.6735],[0.5313,0.7217],[0.6021,0.7217]],[[0.5313,0.6735],[0.4604,0.6735],[0.4604,0.7217],[0.5313,0.7217]],[[0.4604,0.6735],[0.3896,0.6735],[0.3896,0.7217],[0.4604,0.7217]]]},{"facing":"W","azimuth":270,"tilt":18,"area_m2":37.7,"panels":12,"quads":[[[0.2991,0.5917],[0.2991,0.5306],[0.2318,0.5306],[0.2318,0.5917]],[[0.2991,0.5306],[0.2991,0.4694],[0.2318,0.4694],[0.2318,0.5306]],[[0.2991,0.4694],[0.2991,0.4083],[0.2318,0.4083],[0.2318,0.4694]],[[0.2991,0.4083],[0.2991,0.3472],[0.2318,0.3472],[0.2318,0.4083]],[[0.2318,0.5917],[0.2318,0.5306],[0.1644,0.5306],[0.1644,0.5917]],[[0.2318,0.5306],[0.2318,0.4694],[0.1644,0.4694],[0.1644,0.5306]],[[0.2318,0.4694],[0.2318,0.4083],[0.1644,0.4083],[0.1644,0.4694]],[[0.2318,0.4083],[0.2318,0.3472],[0.1644,0.3472],[0.1644,0.4083]],[[0.1644,0.5917],[0.1644,0.5306],[0.097,0.5306],[0.097,0.5917]],[[0.1644,0.5306],[0.1644,0.4694],[0.097,0.4694],[0.097,0.5306]],[[0.1644,0.4694],[0.1644,0.4083],[0.097,0.4083],[0.097,0.4694]],[[0.1644,0.4083],[0.1644,0.3472],[0.097,0.3472],[0.097,0.4083]]]}]}
"""#.utf8))
        r.latitude = 55.64; r.longitude = 12.47
        if Demo.ownPanels { r.solar = Registered(plants: 1, kw: 5, area_m2: nil, year: 2012) }
        return r
    }()
}

/// Panels already on the roof, as you tell the app (how many on each side). New panels are only suggested on the
/// sides without any: mixing new panels into an old row rarely pays, and the old ones need their place.
struct OwnPanels: Codable, Equatable, Sendable {
    /// Side key → panels there.
    var perSide: [String: Int] = [:]
    /// You said there are none (a BBR registration can be old or wrong).
    var none = false

    var total: Int { perSide.values.reduce(0, +) }
    func on(_ side: Roof.Side) -> Int { perSide[side.key] ?? 0 }

    /// Demo of a home with panels: 12 on the demo roof's west side.
    static var demo: OwnPanels { OwnPanels(perSide: [Roof.demo.sides[2].key: 12]) }

    static func load() -> OwnPanels {
        guard !Demo.isOn, let data = UserDefaults.standard.data(forKey: "solar.own"),
              let o = try? JSONDecoder().decode(OwnPanels.self, from: data) else { return OwnPanels() }
        return o
    }
    func save() {
        guard !Demo.isOn else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "solar.own")
    }
}

enum RoofCheck {
    static let base = "https://api.stromplus.dk"
    /// The server's current way of measuring (40 cm edges, blocks, skylights, BBR's solar plants).
    static let current = 4

    enum Failure: LocalizedError, Equatable {
        case noBuilding, tooBig, busy, network
        var errorDescription: String? {
            switch self {
            case .noBuilding: String(localized: "There's no building at the pin. Move the pin onto your house on the map below.")
            case .tooBig: String(localized: "This building is too big to measure here.")
            case .busy: String(localized: "Too many roofs measured at once. Try again in a minute.")
            case .network: String(localized: "Couldn't reach the roof service. Check the connection and try again.")
            }
        }
    }

    /// The roof at a place; kept on the phone, so it is only asked for again when the pin moves.
    static func fetch(lat: Double, lon: Double) async throws -> Roof {
        if Demo.isOn { return Roof.demo }
        if let cached = Cache.load(Roof.self, "roof"), cached.isFor(lat, lon), cached.version >= current { return cached }
        var c = URLComponents(string: base + "/v1/roof")!
        c.queryItems = [.init(name: "lat", value: String(format: "%.6f", lat)), .init(name: "lon", value: String(format: "%.6f", lon))]
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 45
        let data: Data, status: Int
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            data = d; status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.network
        }
        switch status {
        case 200: break
        case 404: throw Failure.noBuilding
        case 422: throw Failure.tooBig
        case 429: throw Failure.busy
        default: throw Failure.network
        }
        guard var roof = try? JSONDecoder().decode(Roof.self, from: data) else { throw Failure.network }
        roof.latitude = lat; roof.longitude = lon
        Cache.save(roof, "roof")
        return roof
    }

    // MARK: Worth it?

    enum Rating: Sendable { case good, ok, poor }

    struct Assessment: Sendable, Identifiable {
        var side: Int
        /// kWh one panel delivers to the house in a year (nil without a year of sun for the place).
        var kWhPerPanel: Double?
        /// Compared with the best way to face at this place (south, 35°).
        var share: Double
        var rating: Rating
        var id: Int { side }
    }

    /// On a flat roof panels stand on low frames in east-west pairs, 10° each way: nearly full cover, and the way
    /// most Danish flat roofs are done.
    static let flatTilt = 10.0

    /// The directions one side's panels get: one for a sloped side, east and west halves for a flat one.
    static func directions(_ s: Roof.Side) -> [(azimuth: Double, tilt: Double, share: Double)] {
        s.isFlat ? [(-90, flatTilt, 0.5), (90, flatTilt, 0.5)] : [(s.fromSouth, s.tilt, 1)]
    }

    /// Rates every usable side by a year of sun on it. Without real sun data (no meter yet), the shares come from
    /// clear-sky sun and no kWh are given.
    static func assess(_ roof: Roof, sun: SunData?, losses: Double) -> [Assessment] {
        let sides = roof.usable
        guard !sides.isEmpty else { return [] }
        let real = sun
        let s = real ?? Solar.demoSun(lat: roof.latitude == 0 ? 56 : roof.latitude, lon: roof.longitude == 0 ? 10.5 : roof.longitude,
                                      from: Date().addingTimeInterval(-365 * 86400), to: Date())
        let geo = SunGeometry(s)
        // One 1 kWp group per direction, and the best way to face last.
        var setup = SolarSetup()
        setup.losses = losses
        var dirIndex: [[(Int, Double)]] = []
        setup.groups = []
        for side in sides {
            var mine: [(Int, Double)] = []
            for d in directions(side) {
                var g = PanelGroup(); g.panels = 1; g.wattPeak = 1000; g.azimuth = d.azimuth; g.tilt = d.tilt
                mine.append((setup.groups.count, d.share)); setup.groups.append(g)
            }
            dirIndex.append(mine)
        }
        var best = PanelGroup(); best.panels = 1; best.wattPeak = 1000; best.azimuth = 0; best.tilt = 35
        setup.groups.append(best)
        var sums = [Double](repeating: 0, count: setup.groups.count)
        var hours = 0
        for i in 0..<s.count where s.ghi[i] > SunData.missing + 1 && s.dhi[i] > SunData.missing + 1 && s.dni[i] > SunData.missing + 1 {
            hours += 1
            for (k, e) in Solar.groupEnergy(s, geo, i, setup).enumerated() { sums[k] += e }
        }
        guard hours > 24 * 30 else { return [] }
        let perYear = 8760 / Double(hours)
        let bestKWh = sums.last! * perYear
        return sides.indices.map { k in
            let perKWp = dirIndex[k].reduce(0) { $0 + sums[$1.0] * $1.1 } * perYear
            let share = bestKWh > 0 ? perKWp / bestKWh : 0
            let rating: Rating = share >= 0.8 ? .good : share >= 0.65 ? .ok : .poor
            return Assessment(side: k, kWhPerPanel: real == nil ? nil : perKWp * roof.panel.watt / 1000, share: share, rating: rating)
        }
    }

    // MARK: Suggestion

    struct Suggestion: Sendable, Equatable {
        /// Indexes into roof.usable, in the order the groups use them.
        var sides: [Int]
        /// Panels used on each of those sides.
        var counts: [Int]
        var groups: [PanelGroup]
        var panels: Int { groups.reduce(0) { $0 + $1.panels } }
        var kWp: Double { groups.reduce(0) { $0 + $1.kWp } }
        /// kWh a year, when the sun is known.
        var kWh: Double?
        /// Every side worth using is in it.
        var everyGoodSide: Bool
        static func == (a: Suggestion, b: Suggestion) -> Bool { a.sides == b.sides && a.panels == b.panels }
    }

    /// Panel groups for so many panels on each side (by side key): one group per way a side faces (two on a flat
    /// roof), in the order of `roof.usable`. Counts above a side's room are cut to it.
    static func groups(_ roof: Roof, plan: [String: Int], watt: Double? = nil) -> [PanelGroup] {
        var out: [PanelGroup] = []
        for side in roof.usable {
            let n = min(side.panels, max(0, plan[side.key] ?? 0))
            guard n > 0 else { continue }
            let dirs = directions(side)
            var left = n
            for (k, d) in dirs.enumerated() {
                var g = PanelGroup()
                g.panels = k == dirs.count - 1 ? left : Int((Double(n) * d.share).rounded(.down))
                left -= g.panels
                g.wattPeak = watt ?? roof.panel.watt; g.azimuth = d.azimuth; g.tilt = d.tilt.rounded()
                if g.panels > 0 { out.append(g) }
            }
        }
        return out
    }

    /// The suggestion as panels per side key.
    static func plan(_ roof: Roof, _ s: Suggestion) -> [String: Int] {
        Dictionary(zip(s.sides, s.counts).map { (roof.usable[$0].key, $1) }, uniquingKeysWith: max)
    }

    /// The fewest panels a suggestion asks for.
    static let minPanels = 6

    /// The sides worth panels, best first, until the panels make about your own use in a year: the last side gets only
    /// the panels needed (at least `minPanels` in all). Since 2024 surplus is only sold at the spot price minus a fee,
    /// so panels beyond your own use pay back slowest. At most four groups (the page's limit).
    static func suggest(_ roof: Roof, _ rated: [Assessment], yearlyUse: Double?, own: OwnPanels = OwnPanels()) -> Suggestion? {
        let sides = roof.usable
        let worth = rated.filter { $0.rating != .poor && own.on(sides[$0.side]) == 0 }.sorted { $0.share > $1.share }
        guard !worth.isEmpty else { return nil }
        var picked: [Int] = [], counts: [Int] = [], groups: [PanelGroup] = []
        var kWh = 0.0, known = true, trimmed = false
        for a in worth {
            let side = sides[a.side]
            let dirs = directions(side)
            if groups.count + dirs.count > 4 { break }
            var n = side.panels
            if let use = yearlyUse, use > 0, let per = a.kWhPerPanel, per > 0, known {
                if !picked.isEmpty && kWh >= use { break }
                let need = Int(((use - kWh) / per).rounded(.up))
                let have = groups.reduce(0) { $0 + $1.panels }
                n = min(side.panels, max(need, minPanels - have, 1))
                if n < side.panels { trimmed = true }
            }
            picked.append(a.side); counts.append(n)
            var left = n
            for (k, d) in dirs.enumerated() {
                var g = PanelGroup()
                g.panels = k == dirs.count - 1 ? left : Int((Double(n) * d.share).rounded(.down))
                left -= g.panels
                g.wattPeak = roof.panel.watt; g.azimuth = d.azimuth; g.tilt = d.tilt.rounded()
                if g.panels > 0 { groups.append(g) }
            }
            if let per = a.kWhPerPanel { kWh += per * Double(n) } else { known = false }
            if trimmed { break }
        }
        guard !groups.isEmpty else { return nil }
        return Suggestion(sides: picked, counts: counts, groups: groups, kWh: known ? kWh : nil, everyGoodSide: picked.count == worth.count && !trimmed)
    }
}
