import Foundation

// Prints the same as the Android app's Golden check for a fixed price setup, so CI can compare the two apps'
// evcc formula, Energi Data Service template and Home Assistant automation text byte for byte.
// Built with: swiftc -parse-as-library Shared/Pricing.swift StromPlus/Core/SmartHome.swift tools/smarthome-check/Check.swift

/// The real ChargeSession lives in Cars.swift, which needs the whole app; this one has the same fields.
struct ChargeSession: Hashable {
    var start: Slot
    var end: Slot
    var kWh: Double
    var cost: Double
    var bestStart: Slot
    var bestCost: Double
    var vehicle: String? = nil
    var exact = false
}

func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

func fixture() -> PriceSetup {
    let change = date("2027-04-01T00:00:00Z")
    let grid = (0..<96).map { q -> Double in let h = q / 4; return (17...20).contains(h) ? 0.5203 : ((6...16).contains(h) || (21...23).contains(h)) ? 0.2081 : 0.1388 }
    let grid2 = (0..<96).map { q -> Double in (17...20).contains(q / 4) ? 0.4012 : 0.1201 }
    var s = PriceSetup()
    s.area = .dk2
    s.supplierOrePerKWh = 4.95
    s.tariffs = [
        Tariff(name: "Nettarif C time", owner: "5790000705689", validFrom: date("2026-10-01T00:00:00Z"), validTo: change, quarters: grid),
        Tariff(name: "Nettarif C time", owner: "5790000705689", validFrom: change, validTo: nil, quarters: grid2),
        Tariff(name: "Systemtarif", owner: "5790000432752", validFrom: date("2026-01-01T00:00:00Z"), validTo: nil, quarters: Array(repeating: 0.0763, count: 96)),
    ]
    return s
}

@main
struct Check {
    static func main() {
        let now = date("2026-12-09T17:15:00Z")
        let s = fixture()
        print(EvccPrices.formula(s, now: now))
        print("----")
        print(EvccPrices.yaml(s, now: now))
        print("----")
        print(EdsSetup.template(s))
        print("----")
        var q = s
        q.tariffs.append(Tariff(name: "Quarterly", owner: "x", validFrom: date("2026-01-01T00:00:00Z"), validTo: nil, quarters: (0..<96).map { 0.01 * Double($0 % 4) }))
        print(EvccPrices.formula(q, now: now))
        print("----")
        var one = s
        one.tariffs = [s.tariffs[0], s.tariffs[2]]
        print(EvccPrices.goodUntil(one, now: now).map { ISO8601DateFormatter().string(from: $0) } ?? "null")
        print("----")
        let c = HaAutomation.config(name: "Dishwasher", entity: "button.start", start: date("2026-03-29T00:45:00Z"), zone: TimeZone(identifier: "Europe/Copenhagen")!)
        print(HaAutomation.yaml(c))
        print(HaAutomation.id("3F2A9C1E-1234-4ABC-9DEF-0123456789AB"))
    }
}
