import XCTest

/// Runs Apple's accessibility audit on every main screen, in light, dark and at accessibility text size 3,
/// and writes what it finds to /tmp/uitest-audit-<screen>.txt. It never fails on findings: the report decides
/// what the App Store's accessibility labels may claim. One test per screen keeps each run short.
final class AccessibilityAuditTests: XCTestCase {
    func testNow() { audit("now") }
    func testPlan() { audit("plan") }
    func testCar() { audit("car") }
    func testUsage() { audit("usage") }
    func testInsights() { audit("insights") }
    func testBattery() { audit("battery") }
    func testSolar() { audit("solar") }
    func testSettings() { audit("settings") }
    func testSmartHome() { audit("smarthome") }

    private func audit(_ screen: String) {
        var report: [String] = []
        let all: [(String, XCUIAccessibilityAuditType)] = [
            ("contrast", .contrast), ("dynamicType", .dynamicType), ("elementDetection", .elementDetection),
            ("hitRegion", .hitRegion), ("description", .sufficientElementDescription),
            ("textClipped", .textClipped), ("trait", .trait),
        ]
        let passes: [(String, XCUIDevice.Appearance, [String], [(String, XCUIAccessibilityAuditType)])] = [
            ("light", .light, [], all),
            ("dark", .dark, [], all.filter { $0.0 == "contrast" }),
            ("ax3", .light, ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"],
             all.filter { $0.0 == "textClipped" || $0.0 == "contrast" }),
        ]
        for (look, appearance, extra, types) in passes {
            XCUIDevice.shared.appearance = appearance
            let app = XCUIApplication()
            app.launchArguments = ["-demo", "YES", "-screen", screen] + extra
            app.launch()
            sleep(4)
            for (name, type) in types {
                var count = 0
                do {
                    try app.performAccessibilityAudit(for: type) { issue in
                        count += 1
                        let el = issue.element.map { "\($0.elementType.rawValue) '\($0.label.prefix(40))'" } ?? "-"
                        report.append("ISSUE \(look) \(screen) \(name): \(issue.compactDescription) | \(el)")
                        return true
                    }
                } catch {
                    report.append("ERROR \(look) \(screen) \(name): \(error)")
                }
                report.append("COUNT \(look) \(screen) \(name) \(count)")
            }
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/uitest-audit-\(look)-\(screen).png"))
            app.terminate()
        }
        XCUIDevice.shared.appearance = .light
        try? report.joined(separator: "\n").write(toFile: "/tmp/uitest-audit-\(screen).txt", atomically: true, encoding: .utf8)
    }
}
