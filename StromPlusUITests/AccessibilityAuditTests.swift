import XCTest

/// Runs Apple's accessibility audit on every main screen, in light and dark, and writes what it
/// finds to /tmp/uitest-audit.txt. It never fails: the report decides what the App Store's
/// accessibility labels may claim.
final class AccessibilityAuditTests: XCTestCase {
    private static var report: [String] = []

    func testAuditAllScreens() throws {
        let screens = ["now", "plan", "car", "usage", "insights", "battery", "solar", "settings", "smarthome"]
        let types: [(String, XCUIAccessibilityAuditType)] = [
            ("contrast", .contrast), ("dynamicType", .dynamicType), ("elementDetection", .elementDetection),
            ("hitRegion", .hitRegion), ("description", .sufficientElementDescription),
            ("textClipped", .textClipped), ("trait", .trait),
        ]
        for look in [XCUIDevice.Appearance.light, .dark] {
            XCUIDevice.shared.appearance = look
            let lookName = look == .dark ? "dark" : "light"
            for screen in screens {
                let app = XCUIApplication()
                app.launchArguments = ["-demo", "YES", "-screen", screen]
                app.launch()
                sleep(4)
                for (name, type) in types {
                    if look == .dark && name != "contrast" { continue }
                    var count = 0
                    do {
                        try app.performAccessibilityAudit(for: type) { issue in
                            count += 1
                            let el = issue.element.map { "\($0.elementType.rawValue) '\($0.label.prefix(40))' id=\($0.identifier)" } ?? "-"
                            Self.report.append("ISSUE \(lookName) \(screen) \(name): \(issue.compactDescription) | \(el)")
                            return true
                        }
                    } catch {
                        Self.report.append("ERROR \(lookName) \(screen) \(name): \(error)")
                    }
                    Self.report.append("COUNT \(lookName) \(screen) \(name) \(count)")
                }
                try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/uitest-audit-\(lookName)-\(screen).png"))
                app.terminate()
            }
        }
        XCUIDevice.shared.appearance = .light
        try? Self.report.joined(separator: "\n").write(toFile: "/tmp/uitest-audit.txt", atomically: true, encoding: .utf8)
    }
}
