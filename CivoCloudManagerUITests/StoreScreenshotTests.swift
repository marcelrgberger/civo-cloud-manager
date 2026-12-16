import AppKit
import XCTest

/// Captures the ten store screenshots of one UI language from the demo-data app (see docs/store-screenshots.md).
///
/// Environment (set through `TEST_RUNNER_` variables by scripts/capture_store_screenshots.sh):
/// - `CCM_CAPTURE_LANG`: the UI language folder, for example `de`
/// - `CCM_CAPTURE_OUT`: the directory that receives `<lang>/NN-<screen>.png`, written by the script (see capture())
/// - `CCM_STRINGS_PATH`: the app's Localizable.xcstrings, to check that the UI really is in that language
@MainActor
final class StoreScreenshotTests: XCTestCase {
    private static let windowSize = CGSize(width: 1440, height: 900)
    private static let pixelSize = CGSize(width: 2880, height: 1800)
    private static let locales = [
        "en": "en_US", "de": "de_DE", "fr": "fr_FR", "es": "es_ES", "it": "it_IT", "ja": "ja_JP", "ko": "ko_KR",
        "nl": "nl_NL", "pl": "pl_PL", "pt": "pt_PT", "ru": "ru_RU", "tr": "tr_TR", "zh-Hans": "zh_CN",
        "ar": "ar_SA", "hi": "hi_IN", "id": "id_ID",
    ]
    private static let timeout: TimeInterval = 20

    private var app: XCUIApplication!
    private var outputDirectory: URL!
    private var language = "en"

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        language = environment["CCM_CAPTURE_LANG"] ?? "en"
        let locale = try XCTUnwrap(Self.locales[language], "unsupported language \(language)")
        let output = try XCTUnwrap(environment["CCM_CAPTURE_OUT"], "CCM_CAPTURE_OUT is not set")
        outputDirectory = URL(fileURLWithPath: output).appendingPathComponent(language, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        app = XCUIApplication()
        app.launchArguments = [
            "-CCMDemoData", "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
            "-ApplePersistenceIgnoreState", "YES", "-NSAutomaticWindowAnimationsEnabled", "NO",
        ]
        app.launch()
        XCTAssertTrue(window.waitForExistence(timeout: Self.timeout), "the main window did not open")
    }

    override func tearDown() async throws {
        app.terminate()
    }

    // MARK: - Screens

    func test01Dashboard() throws {
        try assertInterfaceLanguage()
        wait(for: AccessibilityID.dashboardResources)
        wait(for: AccessibilityID.dashboardQuota)
        try capture("01-dashboard")
    }

    func test02FirewallChange() throws {
        openFirstInstance(named: "web-01")
        wait(for: AccessibilityID.instanceChangeFirewall).click()
        wait(for: AccessibilityID.firewallOption("internal-only")).click()
        try capture("02-firewall-change")
    }

    func test03FirewallRules() throws {
        open(section: "firewalls")
        clickRow(wait(for: AccessibilityID.firewallRow("web-frontend")))
        wait(for: AccessibilityID.ruleRow(3)).rightClick()
        wait(for: AccessibilityID.ruleEdit).click()
        let port = wait(for: AccessibilityID.ruleStartPort)
        port.click()
        port.typeKey("a", modifierFlags: .command)
        port.typeText("9443")
        wait(for: AccessibilityID.ruleChanges)
        try capture("03-firewall-rules")
    }

    func test04Resize() throws {
        openFirstInstance(named: "web-01")
        element(AccessibilityID.instanceResize).click()
        wait(for: AccessibilityID.size("g3.large")).click()
        wait(for: AccessibilityID.resizeCostEstimate)
        try capture("04-resize")
    }

    func test05KubernetesUpgrade() throws {
        open(section: "clusters")
        clickRow(wait(for: AccessibilityID.clusterRow("demo-cluster")))
        wait(for: AccessibilityID.clusterUpgrade).click()
        wait(for: AccessibilityID.upgradeVersionPicker).click()
        XCTAssertTrue(app.menuItems.element(boundBy: 2).waitForExistence(timeout: Self.timeout), "the version list did not load")
        try capture("05-k8s-upgrade")
    }

    func test06ReservedIPs() throws {
        open(section: "reservedIPs")
        clickRow(wait(for: AccessibilityID.reservedIPRow("ip-spare-a")))
        wait(for: AccessibilityID.reservedIPAssign).click()
        wait(for: AccessibilityID.reservedIPInstancePicker)
        try capture("06-reserved-ips")
    }

    func test07TagFilter() throws {
        open(section: "instances")
        wait(for: AccessibilityID.instanceRow("api-01"))
        let filter = element(AccessibilityID.instancesTagFilter)
        filter.click()
        filter.typeText("web")
        wait(for: AccessibilityID.instanceRow("web-03"))
        XCTAssertTrue(waitForAbsence(of: AccessibilityID.instanceRow("api-01")), "the tag filter did not narrow the list")
        try capture("07-tag-filter")
    }

    func test08Billing() throws {
        open(section: "costs")
        wait(for: AccessibilityID.costsTotal)
        wait(for: AccessibilityID.costsBreakdown)
        try capture("08-billing")
    }

    func test09APIHealth() throws {
        open(section: "apiHealth")
        wait(for: AccessibilityID.apiHealthResults)
        XCTAssertTrue(waitForAbsence(of: AccessibilityID.apiHealthProgress), "the API checks did not finish")
        try capture("09-api-health")
    }

    func test10PodLogs() throws {
        open(section: "clusters")
        clickRow(wait(for: AccessibilityID.clusterRow("demo-cluster")))
        let pod = element(AccessibilityID.podRow("checkout-order-processing-api-6c47b998c5-demo1"))
        XCTAssertTrue(pod.waitForExistence(timeout: Self.timeout), "the Service Pods did not appear")
        for _ in 0..<20 where !pod.isHittable {
            window.scroll(byDeltaX: 0, deltaY: -200)
        }
        clickRow(pod)
        wait(for: AccessibilityID.podLogText)
        try capture("10-pod-logs")
    }

    // MARK: - Navigation

    private var window: XCUIElement { app.windows.firstMatch }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    @discardableResult
    private func wait(for identifier: String) -> XCUIElement {
        let match = element(identifier)
        XCTAssertTrue(match.waitForExistence(timeout: Self.timeout), "\(identifier) did not appear")
        return match
    }

    private func waitForAbsence(of identifier: String) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(identifier))
        return XCTWaiter().wait(for: [gone], timeout: Self.timeout) == .completed
    }

    /// Plain-style row buttons only take clicks on drawn content, so the click goes to the row's leading name.
    private func clickRow(_ row: XCUIElement) {
        let point = row.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5))
        point.click()
    }

    private func open(section: String) {
        wait(for: AccessibilityID.sidebar(section)).click()
    }

    private func openFirstInstance(named name: String) {
        open(section: "instances")
        clickRow(wait(for: AccessibilityID.instanceRow(name)))
    }

    // MARK: - Capture

    /// The sidebar must show the language under test, not the English fallback: three titles are compared with the
    /// catalogue. A title the catalogue leaves untranslated is expected in English.
    private func assertInterfaceLanguage() throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["CCM_STRINGS_PATH"], "CCM_STRINGS_PATH is not set")
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any]
        let strings = try XCTUnwrap(catalogue?["strings"] as? [String: [String: Any]])
        for key in ["Dashboard", "Instances", "Cost Estimate"] {
            let localizations = strings[key]?["localizations"] as? [String: [String: [String: String]]]
            let expected = localizations?[language]?["stringUnit"]?["value"] ?? key
            XCTAssertTrue(app.staticTexts[expected].firstMatch.waitForExistence(timeout: Self.timeout), "sidebar title \(expected) for \(key)")
        }
    }

    /// Waits for animations to settle, checks that demo mode served every request and showed no error,
    /// then saves the window as an exact 2880 x 1800 px PNG.
    private func capture(_ name: String) throws {
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(window.frame.size, Self.windowSize, "window size in points")
        XCTAssertEqual(element(AccessibilityID.demoStatus).label, "unrouted=0 blocked=0", "demo traffic before \(name)")
        XCTAssertFalse(element(AccessibilityID.errorBanner).exists, "an error banner is visible in \(name)")

        // The runner may not record the screen; scripts/capture_store_screenshots.sh answers the request file
        // with a screencapture of the app window and puts <name>.png next to it.
        let png = outputDirectory.appendingPathComponent("\(name).png")
        try? FileManager.default.removeItem(at: png)
        try Data().write(to: outputDirectory.appendingPathComponent("\(name).request"))
        let deadline = Date().addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: png.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: png)), "\(name) was not captured")
        XCTAssertEqual(CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh), Self.pixelSize, "pixel size of \(name)")
    }
}
