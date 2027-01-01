//
//  GunnAire_OpsUITests.swift
//  GunnAire OpsUITests
//
//  Created by Eric Gunn on 2/23/26.
//

import XCTest

final class GunnAire_OpsUITests: XCTestCase {

    private let screenshotCustomerID = "A1000000-0000-4000-8000-000000000001"
    private let screenshotServiceCallID = "A1000000-0000-4000-8000-000000000002"
    private let screenshotInvoiceID = "A1000000-0000-4000-8000-000000000003"
    // The confirmed original that BillingPublicationReviewView.loadFixture inserts
    // beside the retained milestone draft above.
    private let milestoneOriginalInvoiceID = "10000000-0000-4000-8000-000000000006"
    private let screenshotEquipmentID = "A1000000-0000-4000-8000-000000000010"
    private let maintenanceServiceCallID = "A1000000-0000-4000-8000-000000000012"
    private let serviceRequestID = "A1000000-0000-4000-8000-000000000019"
    private let projectDepositMilestoneID = "A1000000-0000-4000-8000-000000000023"
    private let catalogItemID = "A1000000-0000-4000-8000-000000000007"
    private let unassignedScheduleServiceCallID = "A1000000-0000-4000-8000-000000000029"
    private let servicePackageItemID = "A1000000-0000-4000-8000-000000000032"
    private let warrantyClaimID = "A1000000-0000-4000-8000-000000000037"
    private let fieldExpenseClaimID = "A1000000-0000-4000-8000-000000000041"
    private let operationalAlertID = "A1000000-0000-4000-8000-000000000042"
    private let businessTaskID = "A1000000-0000-4000-8000-000000000043"
    private let timeOffRequestID = "A1000000-0000-4000-8000-000000000045"
    private let archivedCatalogItemID = "A1000000-0000-4000-8000-000000000049"
    private let adminWorkspaceDestinations: [(sidebar: String, route: String, title: String)] = [
        ("Command Center", "commandCenter", "Command Center"),
        ("Clock In/Out", "timeClock", "Time Clock"),
        ("Schedule & Jobs", "scheduleAndJobs", "Schedule"),
        ("Customers", "customers", "Customers"),
        ("Onsite Documentation", "onsiteDocumentation", "Onsite Documentation"),
        ("Mail", "mail", "Inbox"),
        ("Estimates", "estimates", "Estimates"),
        ("Invoices", "invoices", "Invoices"),
        ("Payments", "payments", "Payments"),
        ("Reports", "reports", "Business Reports"),
        ("Receipts & Bills", "receiptsBills", "Receipts & Bills"),
        ("Sync & Integrations", "syncIntegrations", "Sync & Integrations"),
        ("QuickBooks Management", "quickBooksManagement", "QuickBooks Management")
    ]

    private func dispatchCapacityIdentifier(for date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "DispatchCapacityDate-%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    private func startOfDispatchWeek(containing date: Date) -> Date {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: day)
        let offsetFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -offsetFromMonday, to: day) ?? day
    }

    /// The default is generous because CI's runner lays SwiftUI toolbar and
    /// keyboard-accessory controls out well after they appear: the evidence
    /// from the failing run shows `DoneEditingCatalogItem` still reporting
    /// `{{inf, inf}, {0, 0}}` three seconds in. A wait returns as soon as the
    /// control is usable, so only a genuinely missing control costs the time.
    private func waitForHittable(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let hittable = XCTNSPredicateExpectation(
            // Keyboard accessory windows can briefly report an infinite,
            // zero-sized frame while appearing. Querying isHittable then makes
            // XCTest fail immediately instead of honoring this bounded wait.
            predicate: NSPredicate { _, _ in
                guard element.exists else { return false }
                let frame = element.frame
                guard frame.origin.x.isFinite, frame.origin.y.isFinite,
                      frame.width.isFinite, frame.height.isFinite,
                      frame.width > 0, frame.height > 0 else { return false }
                // Right after a rotation (and at the largest accessibility text
                // sizes) a control can hold a finite frame that is still outside
                // the window. Asking isHittable then throws "Activation point
                // invalid" and ends the test instead of waiting. Keep polling
                // until the centre is inside the window; a control that never
                // returns still fails this bounded wait.
                let app = XCUIApplication()
                guard app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
                // While the keyboard animates in, a control that will sit above
                // it can still overlap its frame; XCTest then finds no hit point.
                let keyboard = app.keyboards.firstMatch
                if keyboard.exists, keyboard.frame.intersects(frame) { return false }
                // A failed XCTest query must remain a real failure. Expected-
                // failure masking can terminate a test with continueAfterFailure
                // disabled while reporting a pass before later assertions run.
                return element.isHittable
            },
            object: element
        )
        return XCTWaiter.wait(for: [hittable], timeout: timeout) == .completed
    }

    /// SwiftUI applies a text field's keystrokes to its binding
    /// asynchronously, so a single read taken straight after synthesized
    /// typing can sample the sequence mid-flight. CI evidence from PR #27:
    /// `testEstimateBundleComposerSavesEditsWithKeyboardActive` read "1" from
    /// `BundleQuantity` 0.3 s after one `typeText` carrying three deletes and
    /// "2" - exactly the value after two of those four keystrokes - while the
    /// same call on the same shard read the finished "2" when it happened to
    /// have 1.26 s. These waits return the moment the field settles, so a
    /// field that types correctly costs nothing, and the value is read again
    /// afterwards so a field that reaches the expected text and then changes
    /// still fails the caller's own unchanged assertion.
    private func settledValue(of field: XCUIElement, equals expected: String,
                              timeout: TimeInterval = 10) -> String {
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in (field.value as? String) == expected },
            object: field
        )
        _ = XCTWaiter.wait(for: [settled], timeout: timeout)
        return field.value as? String ?? ""
    }

    /// The same wait for the cleared state. An empty SwiftUI field exposes its
    /// placeholder as the value, so both readings count as cleared here
    /// exactly as they do at the call sites.
    private func settledClearedValue(of field: XCUIElement,
                                     timeout: TimeInterval = 10) -> String {
        let placeholder = field.placeholderValue
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let current = field.value as? String ?? ""
                return current.isEmpty || current == placeholder
            },
            object: field
        )
        _ = XCTWaiter.wait(for: [settled], timeout: timeout)
        return field.value as? String ?? ""
    }

    @MainActor
    private func openRoleAwareFind(in app: XCUIApplication) {
        let globalFind = app.buttons["GlobalFindButton"]
        if waitForHittable(globalFind, timeout: 1) {
            globalFind.tap()
            return
        }

        let commandCenterFind = app.buttons["CommandCenterToolbarFindButton"]
        let findIsHittable = waitForHittable(commandCenterFind)
        if !findIsHittable {
            retainNavigationFailure(app, name: "Find is not reachable")
        }
        XCTAssertTrue(
            findIsHittable,
            "Find must remain reachable from the visible compact or regular navigation surface."
        )
        commandCenterFind.tap()
    }

    /// Replace an inventory quantity with ordinary text entry, making the
    /// input setup explicit. Hardware shortcuts are exercised separately.
    @MainActor
    private func replaceInventoryQuantityText(
        _ app: XCUIApplication,
        _ field: XCUIElement,
        in form: XCUIElement,
        with replacement: String,
        alreadyFocused: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard field.exists, field.isEnabled else {
            retainNavigationFailure(app, name: "Inventory quantity input is unavailable")
            XCTFail("Inventory quantity must exist and accept input.", file: file, line: line)
            return
        }
        if !alreadyFocused {
            // Sequential replacements retain the insertion point proved by
            // exact text entry, including when validation changes row layout.
            if !waitForHittable(field, timeout: 1) {
                for _ in 0..<4 where !field.isHittable { form.swipeUp() }
            }
            guard waitForHittable(field) else {
                retainNavigationFailure(app, name: "Inventory quantity could not be revealed")
                XCTFail("Inventory quantity must remain reachable after validation.", file: file, line: line)
                return
            }
            field.tap()
        }
        let priorValue = field.value as? String ?? ""
        if !priorValue.isEmpty, priorValue != field.placeholderValue {
            // Ordinary replacement uses ordinary deletion. The dedicated
            // hardware-keyboard journey below still exercises Command-A and
            // per-key entry, Cancel, and saving the exact fractional value.
            if !alreadyFocused {
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            }
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: priorValue.count))
            let cleared = settledClearedValue(of: field)
            guard cleared.isEmpty || cleared == field.placeholderValue else {
                retainNavigationFailure(app, name: "Inventory quantity was not completely cleared")
                XCTFail("Ordinary deletion must clear the prior quantity before replacement.", file: file, line: line)
                return
            }
        }
        field.typeText(replacement)
        let typed = settledValue(of: field, equals: replacement)
        if typed != replacement {
            retainNavigationFailure(app, name: "Quantity replacement mismatch for \(field.identifier)")
        }
        XCTAssertEqual(typed, replacement,
                       "Quantity replacement must produce the requested value exactly.",
                       file: file, line: line)
    }

    @MainActor
    private func retainNavigationFailure(_ app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = name + " accessibility hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    @MainActor
    private func revealSidebar(in app: XCUIApplication) -> XCUIElement {
        let regularSidebar = app.collectionViews["Sidebar"]
        if regularSidebar.waitForExistence(timeout: 1) {
            return regularSidebar
        }

        let compactRoot = app.navigationBars["GunnAire Ops"]
        if !compactRoot.exists {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(
                waitForHittable(sidebarButton),
                "The compact workspace must provide a route back to GunnAire Ops navigation."
            )
            sidebarButton.tap()
        }
        XCTAssertTrue(
            compactRoot.waitForExistence(timeout: 3),
            "GunnAire Ops navigation did not appear."
        )

        // NavigationSplitView exposes the regular-width sidebar with the
        // "Sidebar" label. Its compact iPhone root is the same SwiftUI List,
        // but UIKit intentionally leaves that collection view unlabeled.
        let compactSidebar = app.collectionViews.firstMatch
        XCTAssertTrue(
            compactSidebar.waitForExistence(timeout: 3),
            "The compact GunnAire Ops navigation list did not appear."
        )
        return compactSidebar
    }

    @MainActor
    private func revealSidebarDestination(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let destination = app.staticTexts[title]
        let sidebar = revealSidebar(in: app)
        for _ in 0..<18 where !destination.exists || !destination.isHittable {
            sidebar.swipeUp()
        }
        if !destination.exists || !destination.isHittable {
            for _ in 0..<18 where !destination.exists || !destination.isHittable {
                sidebar.swipeDown()
            }
        }
        XCTAssertTrue(destination.waitForExistence(timeout: 3), "Missing navigation destination: \(title)")
        XCTAssertTrue(destination.isHittable, "Navigation destination is not tappable: \(title)")
        return destination
    }

    @MainActor
    private func assertAllAdminWorkspacesRemainReachable(in app: XCUIApplication) {
        let sidebar = app.collectionViews["Sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))

        // A prior launch may restore the native List's scroll position. Start
        // at the top so this top-to-bottom journey never confuses a matching
        // detail-pane heading with its sidebar destination.
        for _ in 0..<12 {
            sidebar.swipeDown()
        }

        for destination in adminWorkspaceDestinations {
            let sidebarItem = sidebar.staticTexts[destination.sidebar]
            for _ in 0..<24 where !(sidebarItem.exists && sidebarItem.isHittable) {
                sidebar.swipeUp()
            }
            XCTAssertTrue(
                waitForHittable(sidebarItem),
                "Missing reachable sidebar item: \(destination.sidebar)"
            )
            sidebarItem.tap()
            XCTAssertTrue(
                app.navigationBars[destination.title].waitForExistence(timeout: 10),
                "Failed to open \(destination.title) from the iPad sidebar"
            )
        }
    }

    private func replaceText(in field: XCUIElement, with replacement: String) {
        field.tap()
        // Empty SwiftUI fields expose their placeholder as the value. There
        // is nothing to select there, so keep ordinary text entry in one
        // keyboard mode instead of synthesizing an unnecessary hardware key.
        let priorValue = field.value as? String ?? ""
        if !priorValue.isEmpty && priorValue != field.placeholderValue {
            field.typeKey("a", modifierFlags: .command)
        }
        field.typeText(replacement)

        // A short settle, not an assertion gate: this decides whether the
        // fallback is needed at all, and it also keeps the delete count below
        // honest, since a mid-flight read would size it against a partial
        // value. The retry stays as responsive as it was when the entry has
        // genuinely failed.
        let currentValue = settledValue(of: field, equals: replacement, timeout: 3)
        guard currentValue != replacement else { return }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        field.typeText(
            String(
                repeating: XCUIKeyboardKey.delete.rawValue,
                count: max(currentValue.count, 1)
            )
        )
        field.typeText(replacement)
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testUnauthenticatedLaunchShowsTheSecureSignInGate() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-hasAuthenticatedUser", "NO",
            "-disableCloudKitForTesting"
        ]
        app.launch()

        XCTAssertTrue(app.staticTexts["GunnAire Ops"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Sign in with your approved GunnAire business account."].exists)
        XCTAssertTrue(app.buttons["Sign In With Google"].exists)
        let appleSignIn = app.buttons["Sign In With Apple"]
        XCTAssertTrue(appleSignIn.exists)
        XCTAssertTrue(appleSignIn.isEnabled)
        XCTAssertFalse(app.staticTexts["Sign in with Apple requires the secure GunnAire backend configuration."].exists)
    }

    @MainActor
    func testCloudKitStartupBranchWithoutSignInShowsSecureGate() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-hasAuthenticatedUser", "NO",
            "-uiTestCloudKitEntitlementProbe"
        ]
        app.launch()

        XCTAssertTrue(app.staticTexts["GunnAire Ops"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Sign in with your approved GunnAire business account."].exists)
        XCTAssertTrue(app.buttons["Sign In With Google"].exists)
    }

    @MainActor
    func testAuthenticatedAdminLaunchShowsTheIPadOperationsWorkspace() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["GunnAire Ops"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Operations"].exists)
        XCTAssertTrue(app.staticTexts["Command Center"].exists)
        XCTAssertTrue(app.staticTexts["Schedule & Jobs"].exists)
        XCTAssertTrue(app.staticTexts["Customers"].exists)
        XCTAssertTrue(app.staticTexts["Back Office"].exists)
        XCTAssertTrue(app.staticTexts["Payments"].exists)
        XCTAssertTrue(app.staticTexts["Administrator"].exists)
        XCTAssertTrue(app.staticTexts["QuickBooks Management"].exists)
        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        XCTAssertTrue(accountIdentity.exists)
        XCTAssertEqual(accountIdentity.label, "Administrator")
        XCTAssertFalse(accountIdentity.label.contains("@"))

        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        app.staticTexts["Payments"].tap()
        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testMailSendFailureKeepsTheEditableDraftAndInboxSimple() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedMailInbox", "-uiTestMailRejectSend",
            "-GunnAirePendingAppRoute", "mail"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.buttons["MailComposeButton"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 10))
        let to = app.textFields["MailComposeTo"]
        let subject = app.textFields["MailComposeSubject"]
        let body = app.textFields["MailComposeBody"]
        to.tap(); to.typeText("vendor@example.invalid")
        subject.tap(); subject.typeText("Replacement equipment")
        body.tap(); body.typeText("Please confirm availability.")
        app.buttons["MailSendButton"].tap()
        let status = app.staticTexts["MailComposeStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Compose"].exists)
        XCTAssertEqual(to.value as? String, "vendor@example.invalid")
        XCTAssertEqual(subject.value as? String, "Replacement equipment")
        XCTAssertEqual(body.value as? String, "Please confirm availability.")
        XCTAssertTrue(body.isEnabled)
        XCTAssertTrue(app.buttons["MailSendButton"].isEnabled)
        XCTAssertFalse(app.staticTexts["Headers"].exists)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Mail - retained draft after failed send"
        evidence.lifetime = .keepAlways
        add(evidence)
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Save Draft"].waitForExistence(timeout: 3))
        app.buttons["Save Draft"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testMailUnconfirmedSendRetainsDraftWithoutOfferingDuplicateSend() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedMailInbox", "-uiTestMailUnconfirmedSend",
            "-GunnAirePendingAppRoute", "mail"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.buttons["MailComposeButton"].tap()
        let to = app.textFields["MailComposeTo"]
        let body = app.textFields["MailComposeBody"]
        to.tap(); to.typeText("vendor@example.invalid")
        body.tap(); body.typeText("Please confirm equipment availability.")
        app.buttons["MailSendButton"].tap()
        let status = app.staticTexts["MailComposeStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 4))
        XCTAssertTrue(status.label.contains("Check Sent in Gmail"))
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        XCTAssertFalse(body.isEnabled)
        XCTAssertEqual(body.value as? String, "Please confirm equipment availability.")
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Mail - uncertain send recovery"
        evidence.lifetime = .keepAlways
        add(evidence)
        app.navigationBars["Compose"].buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testMailAttachmentPreviewAndForwardRetainTheOriginalFile() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedMailInbox", "-uiTestMailAttachments",
            "-GunnAirePendingAppRoute", "mail"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.descendants(matching: .any)["MailMessage-ui-mail-1"].tap()
        let attachment = app.buttons["MailAttachment-0.0"]
        XCTAssertTrue(attachment.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'We will see you Tuesday morning'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Fixture equipment list."].exists)
        attachment.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Equipment"].waitForExistence(timeout: 5))
        let previewContent = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "Fixture equipment list.", "Fixture equipment list."
        )).firstMatch
        XCTAssertTrue(previewContent.waitForExistence(timeout: 8))
        let previewEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        previewEvidence.name = "Mail - native attachment preview"
        previewEvidence.lifetime = .keepAlways
        add(previewEvidence)
        done.tap()
        XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 10))
        app.buttons["MailMoreActionsButton"].tap()
        XCTAssertTrue(app.buttons["Forward"].waitForExistence(timeout: 5))
        app.buttons["Forward"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["MailComposeSubject"].value as? String, "Fwd: Service appointment confirmed")
        XCTAssertTrue(app.staticTexts["Equipment.txt"].exists)
        XCTAssertTrue((app.textFields["MailComposeBody"].value as? String)?.contains("We will see you Tuesday morning") == true)
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Mail - forward with original attachment"
        evidence.lifetime = .keepAlways
        add(evidence)
        XCTAssertTrue(app.buttons["MailAttachFilesButton"].exists)
        app.buttons["Remove Equipment.txt"].tap()
        // The original message still has its attachment behind this sheet.
        // Wait for the composer's removal action to disappear, not all matching
        // filename text in the application accessibility tree.
        XCTAssertTrue(app.buttons["Remove Equipment.txt"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(app.textFields["MailComposeSubject"].value as? String, "Fwd: Service appointment confirmed")
        let removalEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        removalEvidence.name = "Mail - removed only the draft attachment"
        removalEvidence.lifetime = .keepAlways
        add(removalEvidence)
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Delete Draft"].waitForExistence(timeout: 3))
        app.buttons["Delete Draft"].tap()
        XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testMailPDFPreviewReloadAndForwardKeepOriginalAttachment() throws {
        try verifyNonTextMailAttachment(argument: "-uiTestMailPDFAttachment", name: "EquipmentReport.pdf",
                                        content: "Original equipment report")
    }

    @MainActor
    func testMailImagePreviewReloadAndForwardKeepOriginalAttachment() throws {
        try verifyNonTextMailAttachment(argument: "-uiTestMailImageAttachment", name: "EquipmentPhoto.png")
    }

    @MainActor
    private func verifyNonTextMailAttachment(argument: String, name: String, content: String? = nil) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedMailInbox", "-uiTestMailAttachments", argument,
            "-GunnAirePendingAppRoute", "mail"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.descendants(matching: .any)["MailMessage-ui-mail-1"].tap()
        let file = app.buttons["MailAttachment-0.0"]
        XCTAssertTrue(file.waitForExistence(timeout: 4))
        for pass in 0..<2 {
            file.tap()
            let done = app.buttons["Done"].firstMatch
            let reload = app.buttons["Reload Preview"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            XCTAssertTrue(reload.waitForExistence(timeout: 5))
            XCTAssertFalse(app.descendants(matching: .any)["AttachmentTextReader"].exists)
            if let content {
                XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
                    format: "label CONTAINS %@ OR value CONTAINS %@", content, content
                )).firstMatch.waitForExistence(timeout: 8))
            }
            reload.tap()
            if let content {
                XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
                    format: "label CONTAINS %@ OR value CONTAINS %@", content, content
                )).firstMatch.waitForExistence(timeout: 8))
            }
            let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            evidence.name = "Mail - original \(name) preview \(pass)"
            evidence.lifetime = .keepAlways
            add(evidence)
            done.tap()
            XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 10))
        }
        app.buttons["MailMoreActionsButton"].tap()
        XCTAssertTrue(app.buttons["Forward"].waitForExistence(timeout: 5))
        app.buttons["Forward"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove \(name)"].exists)
        XCTAssertEqual(app.textFields["MailComposeSubject"].value as? String, "Fwd: Service appointment confirmed")
        app.buttons["Remove \(name)"].tap()
        XCTAssertTrue(app.buttons["Remove \(name)"].waitForNonExistence(timeout: 3))
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Delete Draft"].waitForExistence(timeout: 3))
        app.buttons["Delete Draft"].tap()
        XCTAssertTrue(file.waitForExistence(timeout: 3))
        XCTAssertTrue(file.label.contains(name))
    }

    @MainActor
    func testMailWorkspaceUsesASimpleInboxInterface() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures",
            "-uiTestSeedMailInbox",
            "-GunnAirePendingAppRoute", "mail"
        ]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()

        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any)["MailInboxList"].exists)
        XCTAssertTrue(app.buttons["MailRefreshButton"].exists)
        XCTAssertTrue(app.buttons["MailComposeButton"].exists)
        XCTAssertFalse(app.staticTexts["Headers"].exists)
        XCTAssertFalse(app.staticTexts["Snippet"].exists)
        XCTAssertFalse(app.staticTexts["Message Body"].exists)
        XCTAssertFalse(app.staticTexts["Status"].exists)

        let inboxEvidence = XCTAttachment(screenshot: app.screenshot())
        inboxEvidence.name = "Simple Mail Inbox"
        inboxEvidence.lifetime = .keepAlways
        add(inboxEvidence)

        app.buttons["MailComposeButton"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 10))
        let composeTo = app.textFields["MailComposeTo"]
        let composeBody = app.textFields["MailComposeBody"]
        XCTAssertTrue(composeTo.exists)
        XCTAssertTrue(app.textFields["MailComposeSubject"].exists)
        XCTAssertTrue(composeBody.exists)
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        composeTo.tap()
        composeTo.typeText("customer@example.com")
        composeBody.tap()
        composeBody.typeText("Your appointment is confirmed.")
        XCTAssertTrue(app.buttons["MailSendButton"].isEnabled)
        let composeEvidence = XCTAttachment(screenshot: app.screenshot())
        composeEvidence.name = "Simple Mail Compose"
        composeEvidence.lifetime = .keepAlways
        add(composeEvidence)
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Delete Draft"].waitForExistence(timeout: 3))
        app.buttons["Delete Draft"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))

        let message = app.descendants(matching: .any)["MailMessage-ui-mail-1"]
        XCTAssertTrue(message.waitForExistence(timeout: 3))
        message.tap()

        XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Service appointment confirmed"].exists)
        XCTAssertTrue(app.staticTexts["Jordan Customer <jordan@example.com>"].exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'We will see you Tuesday morning'")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["MailReplyButton"].exists)
        XCTAssertTrue(app.buttons["MailMoreActionsButton"].exists)
        XCTAssertFalse(app.staticTexts["MIME-Version"].exists)
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] '<div>'")
        ).firstMatch.exists)

        let messageEvidence = XCTAttachment(screenshot: app.screenshot())
        messageEvidence.name = "Simple Mail Message"
        messageEvidence.lifetime = .keepAlways
        add(messageEvidence)

        app.buttons["MailReplyButton"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["MailComposeTo"].value as? String, "jordan@example.com")
        XCTAssertEqual(app.textFields["MailComposeSubject"].value as? String, "Service appointment confirmed")
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Delete Draft"].waitForExistence(timeout: 3))
        app.buttons["Delete Draft"].tap()
        XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 10))

        app.buttons["MailMoreActionsButton"].tap()
        XCTAssertTrue(app.buttons["Reply All"].exists)
        XCTAssertTrue(app.buttons["Forward"].exists)
        app.buttons["Move to Trash"].tap()
        XCTAssertTrue(app.staticTexts["Move this message to Trash?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["You can recover it later from Mailboxes → Trash."].exists)
        let trashEvidence = XCTAttachment(screenshot: app.screenshot())
        trashEvidence.name = "Simple Mail Trash Confirmation"
        trashEvidence.lifetime = .keepAlways
        add(trashEvidence)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Mail"].exists)
    }

    @MainActor
    func testMailDraftWithAttachmentsSurvivesRelaunchAndExplicitDeletion() throws {
        let app = mailDraftRecoveryApp(extra: ["-uiTestMailAttachments"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.descendants(matching: .any)["MailMessage-ui-mail-1"].tap()
        XCTAssertTrue(app.buttons["MailMoreActionsButton"].waitForExistence(timeout: 4))
        app.buttons["MailMoreActionsButton"].tap(); app.buttons["Forward"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 5))
        let to = app.textFields["MailComposeTo"]
        to.tap(); to.typeText("vendor@example.invalid")
        XCTAssertTrue(app.buttons["Remove Equipment.txt"].exists)
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Save Draft"].waitForExistence(timeout: 3))
        // iPad's native confirmation popover omits the cancel-role row.
        // Its observed dismissal region implements Keep Editing.
        let dismissal = try XCTUnwrap(app.otherElements.matching(identifier: "PopoverDismissRegion").allElementsBoundByIndex.last)
        dismissal.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Save Draft"].waitForNonExistence(timeout: 3))
        XCTAssertEqual(to.value as? String, "vendor@example.invalid")
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Save Draft"].waitForExistence(timeout: 5))
        app.buttons["Save Draft"].tap()
        XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 10))
        app.terminate(); app.launch()
        openMailDeviceDrafts(app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'MailSavedDraft-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["MailComposeTo"].value as? String, "vendor@example.invalid")
        XCTAssertEqual(app.textFields["MailComposeSubject"].value as? String, "Fwd: Service appointment confirmed")
        XCTAssertTrue((app.textFields["MailComposeBody"].value as? String)?.contains("Tuesday morning") == true)
        XCTAssertTrue(app.buttons["Remove Equipment.txt"].exists)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Mail - original draft and attachment recovered after relaunch"
        evidence.lifetime = .keepAlways; add(evidence)
        app.navigationBars["Compose"].buttons["Cancel"].tap(); app.buttons["Delete Draft"].tap()
        XCTAssertTrue(app.navigationBars["Drafts"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["No Saved Drafts"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testMailUncertainSendStaysReadOnlyAfterRelaunch() throws {
        let app = mailDraftRecoveryApp(extra: ["-uiTestMailUnconfirmedSend"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.buttons["MailComposeButton"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 10))
        let to = app.textFields["MailComposeTo"]
        XCTAssertTrue(to.waitForExistence(timeout: 3))
        to.tap(); to.typeText("vendor@example.invalid")
        let subject = app.textFields["MailComposeSubject"]; subject.tap(); subject.typeText("Equipment availability")
        let body = app.textFields["MailComposeBody"]; body.tap(); body.typeText("Please confirm the replacement equipment.")
        app.buttons["MailSendButton"].tap()
        XCTAssertTrue(app.staticTexts["MailComposeStatus"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        app.terminate(); app.launch()
        openMailDeviceDrafts(app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'MailSavedDraft-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        XCTAssertTrue(app.staticTexts["MailComposeStatus"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        XCTAssertFalse(app.textFields["MailComposeBody"].isEnabled)
        XCTAssertEqual(app.textFields["MailComposeBody"].value as? String, "Please confirm the replacement equipment.")
        XCTAssertTrue(app.staticTexts["MailComposeStatus"].label.contains("Check Sent in Gmail"))
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Mail - uncertain original send remains locked after relaunch"
        evidence.lifetime = .keepAlways; add(evidence)
        app.buttons["MailReviewSentButton"].tap()
        XCTAssertTrue(app.navigationBars["Sent"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testMailAutosavedDraftSurvivesTerminationWithoutClosingComposer() throws {
        let app = mailDraftRecoveryApp()
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.buttons["MailComposeButton"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 10))
        let to = app.textFields["MailComposeTo"]
        XCTAssertTrue(to.waitForExistence(timeout: 3))
        to.tap(); to.typeText("incomplete@")
        let body = app.textFields["MailComposeBody"]; body.tap(); body.typeText("Repair details to finish later.")
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Draft saved on this device.'"), object: app.staticTexts["MailDraftSaveStatus"])
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
        app.terminate(); app.launch()
        openMailDeviceDrafts(app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'MailSavedDraft-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["MailComposeTo"].value as? String, "incomplete@")
        XCTAssertEqual(app.textFields["MailComposeBody"].value as? String, "Repair details to finish later.")
        XCTAssertTrue(app.textFields["MailComposeBody"].isEnabled)
    }

    @MainActor
    func testSharedMailInboxReadsOriginalMessageAndReturnsNaturally() throws {
        let app = mailDraftRecoveryApp(extra: ["-uiTestServerMail"])
        app.launch()
        let row = app.descendants(matching: .any)["MailMessage-server-fixture-message"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Headers"].exists)
        XCTAssertFalse(app.staticTexts["Snippet"].exists)
        row.tap()
        XCTAssertTrue(app.staticTexts["Your service visit is confirmed."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["MailReplyButton"].isEnabled)
        app.buttons["MailReplyButton"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.textFields["MailComposeTo"].value as? String, "jordan@example.invalid")
        XCTAssertEqual(app.textFields["MailComposeSubject"].value as? String, "Service appointment confirmed")
        app.navigationBars["Compose"].buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Delete Draft"].waitForExistence(timeout: 5))
        app.buttons["Delete Draft"].tap()
        XCTAssertTrue(app.navigationBars["Mail"].waitForExistence(timeout: 4))
        app.navigationBars["Mail"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 4))
        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["MailOutboxButton"].waitForExistence(timeout: 5))
        app.buttons["MailOutboxButton"].tap()
        XCTAssertTrue(app.navigationBars["Outbox"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Outbox Empty"].waitForExistence(timeout: 4))
        app.navigationBars["Outbox"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 4))
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Shared Mail - simple inbox after original message and outbox handoffs"
        evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    func testSharedMailLostSendRecoversOriginalAfterRelaunchWithoutAnotherCopy() throws {
        let app = mailDraftRecoveryApp(extra: ["-uiTestServerMail", "-uiTestServerMailLostReply"])
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["MailMessage-server-fixture-message"].waitForExistence(timeout: 8))
        app.buttons["MailComposeButton"].tap()
        XCTAssertTrue(app.navigationBars["Compose"].waitForExistence(timeout: 10))
        let to = app.textFields["MailComposeTo"]
        XCTAssertTrue(to.waitForExistence(timeout: 3))
        to.tap(); to.typeText("vendor@example.invalid")
        let subject = app.textFields["MailComposeSubject"]; subject.tap(); subject.typeText("Equipment request")
        let body = app.textFields["MailComposeBody"]; body.tap(); body.typeText("Please confirm equipment availability.")
        XCTAssertEqual(settledValue(of: subject, equals: "Equipment request"), "Equipment request")
        app.buttons["MailSendButton"].tap()
        XCTAssertTrue(app.buttons["MailCheckSendingStatus"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        app.terminate(); app.launch()
        openMailDeviceDrafts(app)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'MailSavedDraft-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        XCTAssertTrue(app.buttons["MailCheckSendingStatus"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        app.buttons["MailCheckSendingStatus"].tap()
        XCTAssertTrue(app.navigationBars["Sent"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Equipment request"].waitForExistence(timeout: 5))
        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["MailOutboxButton"].waitForExistence(timeout: 5))
        app.buttons["MailOutboxButton"].tap()
        XCTAssertTrue(app.navigationBars["Outbox"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts.matching(identifier: "Equipment request").count, 1)
        app.staticTexts["Equipment request"].tap()
        XCTAssertTrue(app.navigationBars["Outbox Message"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Please confirm equipment availability."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Saved in Sent"].exists)
        XCTAssertFalse(app.buttons["Send"].exists)
        XCTAssertFalse(app.buttons["Cancel Unsent Request"].exists)
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Shared Mail - original accepted message recovered after relaunch"
        evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    private func mailDraftRecoveryApp(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedMailInbox", "-GunnAirePendingAppRoute", "mail"] + extra
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launchEnvironment["GUNNAIRE_MAIL_DRAFT_FIXTURE"] = UUID().uuidString
        return app
    }

    @MainActor
    private func openMailDeviceDrafts(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["MailDraftsButton"].waitForExistence(timeout: 3))
        app.buttons["MailDraftsButton"].tap()
        XCTAssertTrue(app.navigationBars["Drafts"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testMailOlderMessagesSentAndArchiveHaveNaturalMailboxHandoffs() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedMailInbox", "-uiTestMailMailbox",
            "-GunnAirePendingAppRoute", "mail"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 6))
        let original = app.descendants(matching: .any)["MailMessage-ui-mail-1"]
        let older = app.descendants(matching: .any)["MailMessage-ui-mail-older"]
        XCTAssertTrue(original.waitForExistence(timeout: 3))
        XCTAssertFalse(older.exists)
        app.buttons["MailLoadOlderButton"].tap()
        XCTAssertTrue(older.waitForExistence(timeout: 3))
        XCTAssertTrue(original.exists)
        XCTAssertFalse(app.buttons["MailLoadOlderButton"].exists)
        let pages = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        pages.name = "Mail - older messages remain reachable"
        pages.lifetime = .keepAlways
        add(pages)

        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["Sent"].waitForExistence(timeout: 3))
        let folders = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        folders.name = "Mail - compact mailbox selection"
        folders.lifetime = .keepAlways
        add(folders)
        app.buttons["Sent"].tap()
        XCTAssertTrue(app.navigationBars["Sent"].waitForExistence(timeout: 10))
        let sent = app.descendants(matching: .any)["MailMessage-ui-mail-sent"]
        XCTAssertTrue(sent.waitForExistence(timeout: 3))
        XCTAssertTrue(sent.label.contains("Taylor Customer"))
        XCTAssertFalse(sent.label.contains("GunnAire Service"))
        XCTAssertFalse(original.exists)
        let sentEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        sentEvidence.name = "Mail - Sent shows the recipient"
        sentEvidence.lifetime = .keepAlways
        add(sentEvidence)

        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["Inbox"].waitForExistence(timeout: 5))
        app.buttons["Inbox"].tap()
        XCTAssertTrue(app.buttons["MailLoadOlderButton"].waitForExistence(timeout: 3))
        app.buttons["MailLoadOlderButton"].tap()
        XCTAssertTrue(older.waitForExistence(timeout: 3))
        older.tap()
        XCTAssertTrue(app.buttons["MailMoreActionsButton"].waitForExistence(timeout: 5))
        app.buttons["MailMoreActionsButton"].tap()
        XCTAssertTrue(app.buttons["Mark as Unread"].waitForExistence(timeout: 5))
        app.buttons["Mark as Unread"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))
        XCTAssertEqual(older.value as? String, "Unread")
        older.tap()
        XCTAssertTrue(app.buttons["MailMoreActionsButton"].waitForExistence(timeout: 5))
        app.buttons["MailMoreActionsButton"].tap()
        XCTAssertTrue(app.buttons["Archive"].waitForExistence(timeout: 5))
        app.buttons["Archive"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))
        XCTAssertTrue(older.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Message archived. Find it in All Mail."].exists)
        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["All Mail"].waitForExistence(timeout: 5))
        app.buttons["All Mail"].tap()
        XCTAssertTrue(app.navigationBars["All Mail"].waitForExistence(timeout: 10))
        app.buttons["MailLoadOlderButton"].tap()
        XCTAssertTrue(older.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Headers"].exists)
        XCTAssertFalse(app.staticTexts["MIME-Version"].exists)
    }

    @MainActor
    func testMailTrashRestoresTheOriginalMessageInsideTheApp() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedMailInbox", "-GunnAirePendingAppRoute", "mail"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        let original = app.descendants(matching: .any)["MailMessage-ui-mail-1"]
        XCTAssertTrue(original.waitForExistence(timeout: 6))
        original.tap()
        XCTAssertTrue(app.buttons["MailMoreActionsButton"].waitForExistence(timeout: 5))
        app.buttons["MailMoreActionsButton"].tap()
        XCTAssertTrue(app.buttons["Move to Trash"].waitForExistence(timeout: 5))
        app.buttons["Move to Trash"].tap()
        XCTAssertTrue(app.alerts["Move this message to Trash?"].waitForExistence(timeout: 3))
        app.alerts.buttons["Move to Trash"].tap()
        XCTAssertTrue(app.staticTexts["Inbox Empty"].waitForExistence(timeout: 3))
        XCTAssertTrue(original.waitForNonExistence(timeout: 3))
        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["Trash"].waitForExistence(timeout: 5))
        app.buttons["Trash"].tap()
        XCTAssertTrue(app.navigationBars["Trash"].waitForExistence(timeout: 10))
        XCTAssertTrue(original.waitForExistence(timeout: 3))
        original.tap()
        XCTAssertTrue(app.buttons["MailMoreActionsButton"].waitForExistence(timeout: 5))
        app.buttons["MailMoreActionsButton"].tap()
        XCTAssertFalse(app.buttons["Move to Trash"].exists)
        XCTAssertFalse(app.buttons["Delete Permanently"].exists)
        app.buttons["Restore"].tap()
        XCTAssertTrue(app.staticTexts["Trash Empty"].waitForExistence(timeout: 3))
        app.buttons["MailFoldersButton"].tap()
        XCTAssertTrue(app.buttons["All Mail"].waitForExistence(timeout: 5))
        app.buttons["All Mail"].tap()
        XCTAssertTrue(original.waitForExistence(timeout: 3))
        let restored = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        restored.name = "Mail - restored original message in All Mail"
        restored.lifetime = .keepAlways
        add(restored)
        original.tap()
        XCTAssertTrue(app.staticTexts["Service appointment confirmed"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'We will see you Tuesday morning'")).firstMatch.exists)
    }

    @MainActor
    func testInvoiceWorkspaceOpensWithoutTerminating() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures",
            "-GunnAirePendingAppRoute", "invoices"
        ]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()

        XCTAssertTrue(
            app.navigationBars["Invoices"].waitForExistence(timeout: 8),
            "The Invoices workspace must open without exhausting the SwiftUI view-construction stack."
        )
        let lanePicker = app.segmentedControls["InvoiceWorkspaceLanePicker"]
        XCTAssertTrue(lanePicker.waitForExistence(timeout: 3))
        XCTAssertTrue(lanePicker.buttons["Overview"].isSelected)
        XCTAssertTrue(app.staticTexts["Collections Queue"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Invoice Details"].exists)

        lanePicker.buttons["New Invoice"].tap()
        XCTAssertTrue(app.staticTexts["Invoice Details"].waitForExistence(timeout: 3))
        let workType = app.segmentedControls["BillingInvoiceWorkType"]
        XCTAssertTrue(workType.waitForExistence(timeout: 3))
        XCTAssertTrue(workType.buttons["Service"].isSelected)
        XCTAssertTrue(workType.buttons["Repair"].exists)
        XCTAssertTrue(workType.buttons["Replacement"].exists)
        XCTAssertFalse(app.staticTexts["Collections Queue"].exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testInvoiceSidebarTransitionRemainsStable() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures",
            "-GunnAirePendingAppRoute", "commandCenter"
        ]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()

        XCTAssertTrue(
            app.navigationBars["Command Center"].waitForExistence(timeout: 8),
            "The authenticated fixture must begin in Command Center."
        )

        revealSidebarDestination("Invoices", in: app).tap()
        XCTAssertTrue(
            app.otherElements["InvoiceWorkspaceTransitionGuard"].waitForExistence(timeout: 1) ||
                app.navigationBars["Invoices"].waitForExistence(timeout: 1),
            "The lightweight invoice transition host must take ownership before the billing workspace is constructed."
        )
        XCTAssertTrue(
            app.navigationBars["Invoices"].waitForExistence(timeout: 8),
            "Tapping Invoices from the normal sidebar must not exhaust the SwiftUI view-construction stack."
        )
        XCTAssertTrue(app.segmentedControls["InvoiceWorkspaceLanePicker"].waitForExistence(timeout: 3))

        revealSidebarDestination("Payments", in: app).tap()
        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 5))

        revealSidebarDestination("Invoices", in: app).tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))

        for _ in 0..<3 {
            revealSidebarDestination("Payments", in: app).tap()
            XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 5))
            revealSidebarDestination("Invoices", in: app).tap()
            XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.segmentedControls["InvoiceWorkspaceLanePicker"].waitForExistence(timeout: 3))
        }

        let survivesDeferredUpdates = expectation(description: "Invoices remains foregrounded after deferred view updates")
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            if app.state == .runningForeground,
               app.navigationBars["Invoices"].exists {
                survivesDeferredUpdates.fulfill()
            }
        }
        wait(for: [survivesDeferredUpdates], timeout: 20)
    }

    @MainActor
    func testExistingInvoiceCanReturnToBuilderAndAddALineItem() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-appStoreScreenshotFixtures",
            "-uiTestSeedCollectibleJob",
            "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingAppRoute", "invoices"
        ]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()

        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))
        // SwiftUI exposes the disclosure's combined customer label as the
        // button; the identifier on its child HStack is not a button ID.
        let invoiceDisclosure = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blue Ridge Dental")).firstMatch
        for _ in 0..<8 where !invoiceDisclosure.exists || !invoiceDisclosure.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(invoiceDisclosure.waitForExistence(timeout: 3))
        XCTAssertTrue(invoiceDisclosure.isHittable)
        invoiceDisclosure.tap()

        let editInvoice = app.buttons["EditInvoice-\(screenshotInvoiceID)"]
        for _ in 0..<4 where !editInvoice.exists || !editInvoice.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(editInvoice.waitForExistence(timeout: 3))
        XCTAssertTrue(editInvoice.isHittable)
        editInvoice.tap()

        let lanePicker = app.segmentedControls["InvoiceWorkspaceLanePicker"]
        XCTAssertTrue(lanePicker.buttons["New Invoice"].isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["ExistingInvoiceEditContext"].waitForExistence(timeout: 3))
        let existingInvoicePrimaryAction = app.buttons["Update Invoice"]
        for _ in 0..<8 where !existingInvoicePrimaryAction.exists || !existingInvoicePrimaryAction.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(existingInvoicePrimaryAction.waitForExistence(timeout: 3))
        XCTAssertTrue(existingInvoicePrimaryAction.isHittable)
        XCTAssertTrue(existingInvoicePrimaryAction.isEnabled)

        let createNewItem = app.buttons["Create New Item"]
        for _ in 0..<6 where !createNewItem.exists || !createNewItem.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(createNewItem.waitForExistence(timeout: 3))
        createNewItem.tap()

        XCTAssertTrue(app.navigationBars["Create Item"].waitForExistence(timeout: 10))
        replaceText(in: app.textFields["Item name"], with: "Invoice Workspace Added Part")
        replaceText(in: app.textFields["Sales price (optional)"], with: "25")
        let saveItem = app.navigationBars["Create Item"].buttons["Save"]
        XCTAssertTrue(saveItem.waitForExistence(timeout: 3))
        XCTAssertTrue(saveItem.isEnabled)
        XCTAssertFalse(saveItem.frame.isEmpty)
        saveItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if app.navigationBars["Create Item"].exists {
            saveItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }

        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Invoice Workspace Added Part"].waitForExistence(timeout: 3))
        let updateInvoice = app.buttons["Update Invoice"]
        for _ in 0..<8 where !updateInvoice.exists || !updateInvoice.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(updateInvoice.waitForExistence(timeout: 3))
        XCTAssertTrue(updateInvoice.isEnabled)
        updateInvoice.tap()

        XCTAssertTrue(lanePicker.buttons["Overview"].waitForExistence(timeout: 5))
        XCTAssertTrue(lanePicker.buttons["Overview"].isSelected)
        XCTAssertTrue(app.staticTexts["$214.00"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Opt-in physical-device diagnostic that deliberately retains the installed
    /// production store and authentication state. Normal UI runs skip it so
    /// seeded fixtures remain deterministic.
    @MainActor
    func testRetainedStoreInvoiceSidebarNavigationRemainsStable() throws {
        guard ProcessInfo.processInfo.environment["GUNNAIRE_RUN_RETAINED_STORE_TEST"] == "1" else {
            throw XCTSkip("Requires an explicitly backed-up physical-device store.")
        }

        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO"
        ]
        app.launch()

        XCTAssertFalse(
            app.staticTexts["Sign in with your approved GunnAire business account."].waitForExistence(timeout: 2),
            "The retained-store diagnostic requires the device's existing authenticated session."
        )

        revealSidebarDestination("Invoices", in: app).tap()
        XCTAssertTrue(
            app.navigationBars["Invoices"].waitForExistence(timeout: 8),
            "Opening Invoices from the sidebar terminated or failed against the retained device store."
        )

        let lanePicker = app.segmentedControls["InvoiceWorkspaceLanePicker"]
        XCTAssertTrue(lanePicker.waitForExistence(timeout: 3))
        for _ in 0..<2 {
            lanePicker.buttons["New Invoice"].tap()
            XCTAssertTrue(
                app.staticTexts["Invoice Details"].waitForExistence(timeout: 5),
                "The isolated invoice builder must open against the retained device store."
            )
            lanePicker.buttons["Overview"].tap()
            XCTAssertTrue(
                app.staticTexts["Workspace Snapshot"].waitForExistence(timeout: 5),
                "The lightweight invoice overview must be restored after leaving the builder."
            )
        }

        for _ in 0..<3 {
            revealSidebarDestination("Payments", in: app).tap()
            XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 5))
            revealSidebarDestination("Invoices", in: app).tap()
            XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.segmentedControls["InvoiceWorkspaceLanePicker"].waitForExistence(timeout: 3))
        }

        let remainedForeground = expectation(
            description: "Invoices remains foregrounded after retained-store deferred updates"
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            if app.state == .runningForeground,
               app.navigationBars["Invoices"].exists {
                remainedForeground.fulfill()
            }
        }
        wait(for: [remainedForeground], timeout: 35)
    }

    @MainActor
    func testReducedMotionSkipsTheSplashAndKeepsCoreNavigationAvailable() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "YES",
            "-maximumSplashDurationSeconds", "6",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestReduceMotion"
        ]
        app.launch()

        let regularNavigation = app.navigationBars["GunnAire Ops"]
        let compactNavigation = app.navigationBars["Command Center"]
        XCTAssertTrue(
            regularNavigation.waitForExistence(timeout: 1) ||
                compactNavigation.waitForExistence(timeout: 3)
        )
        XCTAssertFalse(app.staticTexts["Tap to skip"].exists)

        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        revealSidebarDestination("Payments", in: app).tap()
        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testGlobalFindReturnsToCommandCenterFromAnyIPadWorkspace() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["GunnAire Ops"].waitForExistence(timeout: 6))
        app.staticTexts["Payments"].tap()
        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 10))

        let globalFind = app.buttons["GlobalFindButton"]
        XCTAssertTrue(globalFind.waitForExistence(timeout: 3))
        globalFind.tap()

        XCTAssertTrue(app.navigationBars["Find"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.searchFields.firstMatch.placeholderValue, "Customer, Job, Invoice, Estimate, Address")
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("UI Test Collectible Customer")
        XCTAssertTrue(app.buttons["CommandFindCustomer-\(screenshotCustomerID)"].exists)

#if !targetEnvironment(macCatalyst)
        // Touch platforms can scroll the sheet from the application root. On
        // Mac Catalyst that synthetic gesture has no application hit point;
        // the Mac acceptance path instead proves the global entry, role-aware
        // prompt, authorized customer result, dismissal, and return below.
        let jobResult = app.buttons["CommandFindJob-\(screenshotServiceCallID)"]
        for _ in 0..<3 where !jobResult.exists {
            app.swipeUp()
        }
        XCTAssertTrue(jobResult.waitForExistence(timeout: 3))
        let invoiceResult = app.buttons["CommandFindInvoice-\(screenshotInvoiceID)"]
        for _ in 0..<3 where !invoiceResult.exists {
            app.swipeUp()
        }
        XCTAssertTrue(invoiceResult.waitForExistence(timeout: 3))
#endif

        app.buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testFieldFindExposesOnlyAssignedJobAndCollectibleInvoiceContext() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        openRoleAwareFind(in: app)

        XCTAssertTrue(app.navigationBars["Find"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.searchFields.firstMatch.placeholderValue, "Job, Invoice, Address")
        XCTAssertFalse(app.buttons["CommandFindCustomer-\(screenshotCustomerID)"].exists)
        XCTAssertTrue(app.buttons["CommandFindJob-\(screenshotServiceCallID)"].exists)
        XCTAssertTrue(app.buttons["CommandFindInvoice-\(screenshotInvoiceID)"].exists)
        XCTAssertFalse(app.buttons["CommandFindOpenReports"].exists)
        XCTAssertFalse(app.buttons["CommandFindOpenSync"].exists)
    }

    @MainActor
    func testCompactFieldCommandCenterKeepsItsFocusedFindEntry() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 6))
        let commandFind = app.buttons["CommandCenterToolbarFindButton"]
        XCTAssertTrue(commandFind.waitForExistence(timeout: 3))
        commandFind.tap()

        XCTAssertTrue(app.navigationBars["Find"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.searchFields.firstMatch.placeholderValue, "Job, Invoice, Address")
        XCTAssertTrue(app.buttons["CommandFindJob-\(screenshotServiceCallID)"].exists)
        XCTAssertTrue(app.buttons["CommandFindInvoice-\(screenshotInvoiceID)"].exists)
        XCTAssertFalse(app.buttons["CommandFindCustomer-\(screenshotCustomerID)"].exists)
    }

    @MainActor
    func testAccountingFindShowsFinancialResultsWithoutDispatchOrAdminActions() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAccounting",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        openRoleAwareFind(in: app)

        XCTAssertTrue(app.navigationBars["Find"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.searchFields.firstMatch.placeholderValue, "Customer, Invoice, Address")
        XCTAssertTrue(app.buttons["CommandFindCustomer-\(screenshotCustomerID)"].exists)
        XCTAssertFalse(app.buttons["CommandFindJob-\(screenshotServiceCallID)"].exists)
        XCTAssertTrue(app.buttons["CommandFindInvoice-\(screenshotInvoiceID)"].exists)
        XCTAssertTrue(app.buttons["CommandFindOpenInvoices"].exists)
        XCTAssertTrue(app.buttons["CommandFindOpenReports"].exists)
        XCTAssertFalse(app.buttons["CommandFindOpenSchedule"].exists)
        XCTAssertFalse(app.buttons["CommandFindOpenSync"].exists)
    }

    @MainActor
    func testStandardCommandCenterNeverOffersTechnicianAssignmentMutation() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedStandard",
            "-uiTestSeedScheduleAuthorization"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 6))
        let unassignedRow = app.descendants(matching: .any)["CommandCenterDispatchJob-\(unassignedScheduleServiceCallID)"]
        for _ in 0..<12 where !unassignedRow.exists {
            app.swipeUp()
        }
        XCTAssertTrue(unassignedRow.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["CommandCenterAssign-\(unassignedScheduleServiceCallID)"].exists)
    }

    @MainActor
    func testCloudKitContinuityWarningIsCompactAndExplainsOfflineRecovery() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCloudKitUnavailable"
        ]
        app.launch()

        let notice = app.buttons["CloudKitContinuityNotice"]
        if !notice.waitForExistence(timeout: 3) {
            _ = revealSidebar(in: app)
        }

        XCTAssertTrue(notice.waitForExistence(timeout: 3))
        XCTAssertEqual(notice.label, "Cloud sync unavailable")
        XCTAssertFalse(app.staticTexts["Cloud sync not verified"].exists)
        notice.tap()

        XCTAssertTrue(app.alerts["Cloud sync unavailable"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'approved business iCloud account'")
        ).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'retained locally while offline'")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["Check Again"].exists)
        XCTAssertTrue(app.buttons["OK"].exists)
    }

    @MainActor
    func testCloudKitExportFailureKeepsSavedWorkVisibleWithoutAddingADashboard() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCloudKitExportFailure"
        ]
        app.launch()

        let notice = app.buttons["CloudKitContinuityNotice"]
        if !notice.waitForExistence(timeout: 3) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }

        XCTAssertTrue(notice.waitForExistence(timeout: 3))
        XCTAssertEqual(notice.label, "Changes waiting for CloudKit")
        XCTAssertFalse(app.staticTexts["Cloud updates need attention"].exists)
        notice.tap()

        let alert = app.alerts["Changes waiting for CloudKit"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'could not upload the latest work'")
        ).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'remains saved on this device'")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["Check Again"].exists)
        XCTAssertTrue(app.buttons["OK"].exists)
    }

    @MainActor
    func testNonAdminEmptyCloudReplicaBlocksShadowCompanyDataEntry() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedEmptyCompanyWorkspace"
        ]
        app.launch()

        let gateTitle = app.staticTexts["Company workspace not loaded"]
        XCTAssertTrue(gateTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'approved business iCloud account'")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["Check Again"].exists)
        XCTAssertTrue(app.buttons["Review Status"].exists)
        XCTAssertFalse(app.navigationBars["Invoices"].exists)
    }

    @MainActor
    func testStaffICloudAccountChangeRequiresRelaunchInsteadOfRetrying() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
                               "-uiTestWorkspaceProofMismatch", "-uiTestStaffCloudKitSetup", "-uiTestStaffAsParticipant",
                               "-uiTestStaffAccountChanged"]
        app.launchEnvironment["GUNNAIRE_STAFF_SETUP_FIXTURE"] = UUID().uuidString
        app.launch()

        let open = app.buttons["OpenStaffCloudKitSetup"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        XCTAssertTrue(app.navigationBars["Staff iCloud"].waitForExistence(timeout: 5))
        let restart = app.staticTexts["StaffCloudKitRestartRequired"]
        XCTAssertTrue(restart.waitForExistence(timeout: 8))
        XCTAssertTrue(restart.label.contains("Close and reopen"))
        XCTAssertTrue(restart.label.contains("saved work is retained"))
        XCTAssertFalse(app.buttons["Check Again"].exists)
        XCTAssertFalse(app.buttons["StaffCloudKitRequestAccess"].exists)
        XCTAssertFalse(app.buttons["StaffCloudKitRecoverOriginal"].exists)
        XCTAssertFalse(app.buttons["StaffCloudKitAcceptInvitation"].exists)
        XCTAssertTrue(app.navigationBars["Staff iCloud"].buttons["Close"].exists)
    }

    @MainActor
    func testStaffCloudKitRequestRecoversAfterRelaunchWithoutOpeningAnotherWorkspace() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
                               "-uiTestWorkspaceProofMismatch", "-uiTestStaffCloudKitSetup", "-uiTestStaffAsParticipant", "-uiTestStaffLostReply"]
        app.launchEnvironment["GUNNAIRE_STAFF_SETUP_FIXTURE"] = UUID().uuidString
        app.launch()
        func openSetup() {
            let open = app.buttons["OpenStaffCloudKitSetup"]
            XCTAssertTrue(open.waitForExistence(timeout: 8)); open.tap()
            XCTAssertTrue(app.navigationBars["Staff iCloud"].waitForExistence(timeout: 5))
        }
        openSetup()
        let request = app.buttons["StaffCloudKitRequestAccess"]
        XCTAssertTrue(request.waitForExistence(timeout: 5)); XCTAssertFalse(request.isEnabled)
        app.switches["StaffCloudKitAccountConfirmation"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(request.isEnabled); request.tap()
        XCTAssertTrue(app.buttons["StaffCloudKitRecoverOriginal"].waitForExistence(timeout: 5))
        XCTAssertFalse(request.exists)
        app.terminate(); app.launch(); openSetup()
        let recover = app.buttons["StaffCloudKitRecoverOriginal"]
        XCTAssertTrue(recover.waitForExistence(timeout: 5)); recover.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'StaffCloudKitRequest-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5)); XCTAssertTrue(waitForHittable(row)); row.tap()
        XCTAssertTrue(app.staticTexts["Status, Awaiting administrator"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["StaffCloudKitApproveOrInvite"].exists)
        XCTAssertFalse(app.buttons["StaffCloudKitAcceptInvitation"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "@gunnaire.com")).firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Staff original iCloud request recovered"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.navigationBars["Staff request"].buttons.firstMatch.tap()
        app.navigationBars["Staff iCloud"].buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Workspace does not match"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Invoices"].exists)

        // A separate synthetic accepted-invitation journey exercises automatic
        // receipt, a failed read, recovery and return without opening a partial store.
        app.terminate()
        app.launchArguments.removeAll { $0 == "-uiTestStaffLostReply" }
        app.launchArguments += ["-uiTestStaffReceipt", "-uiTestStaffReceiptReadFailure"]
        app.launchEnvironment["GUNNAIRE_STAFF_SETUP_FIXTURE"] = UUID().uuidString
        app.launch(); openSetup()
        let invited = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'StaffCloudKitRequest-'")).firstMatch
        XCTAssertTrue(invited.waitForExistence(timeout: 5)); invited.tap()
        let link = app.textFields["StaffCloudKitInvitationLink"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        replaceText(in: link, with: "https://www.icloud.com/share/ui-fixture-original")
        app.switches["StaffCloudKitReviewConfirmation"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let accept = app.buttons["StaffCloudKitAcceptInvitation"]
        XCTAssertTrue(accept.isEnabled); accept.tap()
        XCTAssertTrue(app.staticTexts["Staff synchronization could not be confirmed. Recover the original operation when connected."].waitForExistence(timeout: 8))
        let again = app.buttons["StaffReplicaReceiveAgain"]
        XCTAssertTrue(waitForHittable(again)); again.tap()
        XCTAssertTrue(app.staticTexts["Shared records received. Full workspace data is still required before opening."].waitForExistence(timeout: 5))
        let receiptEvidence = XCTAttachment(screenshot: app.screenshot())
        receiptEvidence.name = "Staff shared-data receipt and retained workspace gate"; receiptEvidence.lifetime = .keepAlways; add(receiptEvidence)
        app.navigationBars["Staff request"].buttons.firstMatch.tap()
        app.navigationBars["Staff iCloud"].buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Workspace does not match"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Invoices"].exists)
    }

    @MainActor
    func testStaffCloudKitAdministratorReviewReturnsToSettingsAndRetainsOriginalInvitation() throws {
        let app = XCUIApplication(), identifier = UUID().uuidString.lowercased()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures", "-uiTestStaffCloudKitSetup", "-uiTestStaffSourceSync"]
        app.launchEnvironment["GUNNAIRE_STAFF_SETUP_FIXTURE"] = identifier
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        let settings = app.buttons["Settings"]
        if !settings.waitForExistence(timeout: 3) { app.buttons["GunnAire Ops"].tap() }
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.segmentedControls.firstMatch.buttons["Users"].tap()
        let open = app.buttons["OpenStaffCloudKitSetup"]
        XCTAssertTrue(open.waitForExistence(timeout: 5)); open.tap()
        let row = app.buttons["StaffCloudKitRequest-" + identifier]
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        let review = app.switches["StaffCloudKitReviewConfirmation"], approve = app.buttons["StaffCloudKitApproveOrInvite"]
        XCTAssertTrue(approve.waitForExistence(timeout: 5)); XCTAssertFalse(approve.isEnabled)
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(approve.isEnabled); approve.tap()
        XCTAssertTrue(app.staticTexts["Status, Ready for invitation"].waitForExistence(timeout: 5))
        XCTAssertFalse(approve.isEnabled)
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(approve.isEnabled); approve.tap()
        XCTAssertTrue(app.buttons["StaffCloudKitShareOriginalInvitation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Status, Invitation available"].exists)
        XCTAssertFalse(app.buttons["StaffCloudKitAcceptInvitation"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Reviewed private staff invitation"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.navigationBars["Staff request"].buttons.firstMatch.tap()
        app.navigationBars["Staff iCloud"].buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(open.waitForExistence(timeout: 3)); open.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        XCTAssertTrue(app.buttons["StaffCloudKitShareOriginalInvitation"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["StaffCloudKitApproveOrInvite"].exists)
        app.navigationBars["Staff request"].buttons.firstMatch.tap()
        app.navigationBars["Staff iCloud"].buttons["Settings"].tap()
        let source = app.buttons["OpenStaffSourceReview"]
        XCTAssertTrue(source.waitForExistence(timeout: 5)); source.tap()
        XCTAssertTrue(app.navigationBars["Staff Data Preparation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["This device: 10 Main — service entrance"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Shared: 10 Main — front entrance"].exists)
        let reviewSource = app.buttons["Review This Device's Version"]
        XCTAssertTrue(reviewSource.waitForExistence(timeout: 5)); reviewSource.tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(reviewSource.waitForExistence(timeout: 5))
        let comparison = XCTAttachment(screenshot: app.screenshot()); comparison.name = "Saved staff change comparison"; comparison.lifetime = .keepAlways; add(comparison)
        reviewSource.tap(); app.buttons["Share This Device's Saved Version"].tap()
        XCTAssertTrue(app.staticTexts["Checking saved changes before sharing…"].waitForExistence(timeout: 5))
        app.buttons["Check Again"].tap()
        XCTAssertTrue(app.staticTexts["Core records shared through iCloud for 1 staff account. Device receipt is not yet confirmed."].waitForExistence(timeout: 5))
        XCTAssertFalse(reviewSource.exists)
        app.navigationBars["Staff Data Preparation"].buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCompanyIdentityMismatchGatesAdminBeforeOperationalNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestWorkspaceProofMismatch"
        ]
        app.launch()
        XCTAssertTrue(app.staticTexts["Workspace does not match"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Check Again"].exists)
        XCTAssertTrue(app.buttons["Sign Out"].exists)
        XCTAssertFalse(app.buttons["GlobalFindButton"].exists)
        XCTAssertFalse(app.navigationBars["Invoices"].exists)
        XCTAssertFalse(app.buttons["CompanyWorkspaceApproveButton"].exists)
        app.buttons["Check Again"].tap()
        XCTAssertTrue(app.staticTexts["Workspace does not match"].waitForExistence(timeout: 5))
        app.buttons["Sign Out"].tap()
        XCTAssertTrue(app.buttons["Sign In With Google"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testUnverifiedBusinessRoleOffersRecoveryWithoutAdministratorWorkspaces() throws {
        let app = XCUIApplication()
        let arguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin"]
        app.launchArguments = arguments + ["-uiTestUnverifiedBusinessRole"]
        app.launch()
        let showsGate = app.otherElements["BusinessRoleAccessGate"].waitForExistence(timeout: 8)
        if !showsGate { retainNavigationFailure(app, name: "Business role recovery is not visible") }
        XCTAssertTrue(showsGate)
        XCTAssertTrue(app.buttons["BusinessRoleCheckAgain"].isEnabled)
        XCTAssertFalse(app.staticTexts["QuickBooks Management"].exists)
        XCTAssertFalse(app.navigationBars["Invoices"].exists)
        app.buttons["BusinessRoleCheckAgain"].tap()
        XCTAssertTrue(app.buttons["BusinessRoleCheckAgain"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.otherElements["BusinessRoleAccessGate"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Unverified business role retains clear recovery"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
        // A new approved fixture models renewed access; this is not a claim
        // of live identity-provider or CloudKit-account verification.
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.buttons["GlobalFindButton"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.otherElements["BusinessRoleAccessGate"].exists)
        XCTAssertTrue(revealSidebarDestination("Invoices", in: app).exists)
    }

    /// The iPad workspace intentionally has a small, role-aware sidebar rather
    /// than putting every workflow in the Command Center. This smoke test
    /// verifies that the primary administrative destinations remain reachable
    /// from that single navigation surface as the app evolves.
    @MainActor
    func testAuthenticatedAdminCanNavigatePrimaryIPadWorkspaces() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin"
        ]
        app.launch()

        assertAllAdminWorkspacesRemainReachable(in: app)
    }

    /// At the largest accessibility text size the role-aware sidebar is
    /// intentionally scrollable. Every workspace must remain discoverable and
    /// tappable without shrinking text or replacing the native navigation.
    @MainActor
    func testMaximumDynamicTypeKeepsEveryAdminWorkspaceReachable() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestMaximumDynamicType"
        ]
        app.launch()

        assertAllAdminWorkspacesRemainReachable(in: app)
    }

    /// VoiceOver and Voice Control depend on a useful accessibility name for
    /// each visible action. Audit the real seeded accessibility tree for all
    /// primary Administrator workspaces and retain the inventory as evidence.
    @MainActor
    func testPrimaryWorkspacesExposeNamedVisibleActions() throws {
        for destination in adminWorkspaceDestinations {
            let app = XCUIApplication()
            app.launchArguments = [
                "-enableSplashVideo", "NO",
                "-disableCloudKitForTesting",
                "-appStoreScreenshotFixtures",
                "-GunnAirePendingAppRoute", destination.route
            ]
            app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
            app.launch()

            XCTAssertTrue(
                app.navigationBars[destination.title].waitForExistence(timeout: 8),
                "Failed to reach accessibility audit route: \(destination.title)"
            )

            let visibleActions = app.buttons.allElementsBoundByIndex.filter {
                $0.exists && $0.isHittable
            }
            XCTAssertFalse(
                visibleActions.isEmpty,
                "No visible actions were exposed in \(destination.title)"
            )

            let namedVisibleActions = visibleActions.filter {
                !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            var inventory: [String] = []
            for action in visibleActions {
                let name = action.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.isEmpty {
                    let isNestedImplementationControl = namedVisibleActions.contains { candidate in
                        candidate.frame != action.frame && candidate.frame.contains(action.frame)
                    }
                    XCTAssertTrue(
                        isNestedImplementationControl,
                        "Unnamed independent action in \(destination.title): \(action.debugDescription)"
                    )
                    continue
                }
                inventory.append("\(name) | \(action.identifier)")
            }

            let ambiguousLabelsByRoute: [String: Set<String>] = [
                "commandCenter": ["Open", "Docs", "Collect", "Find", "Schedule"],
                "onsiteDocumentation": ["Open Documents", "Open Schedule", "Collect Payment", "Documents"]
            ]
            if let ambiguousLabels = ambiguousLabelsByRoute[destination.route] {
                let remainingAmbiguousActions = namedVisibleActions.filter {
                    ambiguousLabels.contains($0.label.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                XCTAssertTrue(
                    remainingAmbiguousActions.isEmpty,
                    "Ambiguous visible actions remain in \(destination.title): \(remainingAmbiguousActions.map(\.debugDescription).joined(separator: "\n"))"
                )
            }

            let contextualActionPrefixes: [String: [String]] = [
                "commandCenter": ["CommandCenterDispatchJob-"],
                "onsiteDocumentation": [
                    "DocumentationQueueJob-",
                    "DocumentationQueueOpenDocuments-",
                    "DocumentationQueueOpenSchedule-",
                    "DocumentationQueueDocumentActions-",
                    "DocumentationQueueCreateInvoice-",
                    "DocumentationQueueCollectPayment-",
                    "InvoiceCloseoutOpenDocuments-",
                    "InvoiceCloseoutOpenSchedule-",
                    "InvoiceCloseoutCollectPayment-",
                    "InvoiceCloseoutDocumentActions-"
                ]
            ]
            if let prefixes = contextualActionPrefixes[destination.route] {
                for action in namedVisibleActions where prefixes.contains(where: { prefix in
                    action.identifier.hasPrefix(prefix)
                }) {
                    XCTAssertTrue(
                        action.label.localizedCaseInsensitiveContains(" for ") &&
                            action.label.filter { $0 == "," }.count >= 2,
                        "Job-specific action lacks customer context in \(destination.title): \(action.debugDescription)"
                    )
                }
            }

            let evidence = XCTAttachment(
                string: inventory.sorted().joined(separator: "\n")
            )
            evidence.name = "Accessible actions - \(destination.title)"
            evidence.lifetime = .keepAlways
            add(evidence)
            app.terminate()
        }
    }

    @MainActor
    func testAdminResolvesFleetInspectionExceptionFromTheCompactWorkspace() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedFleetReadiness",
            "-appStoreScreenshotFixtures"
        ]
        app.launch()

        XCTAssertTrue(
            app.navigationBars["Command Center"].waitForExistence(timeout: 6) ||
                app.navigationBars["GunnAire Ops"].waitForExistence(timeout: 10)
        )
        let review = app.buttons["ReviewFleetReadiness"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        review.tap()

        // The compact fleet sheet automatically selects the only seeded
        // vehicle, so its detail title replaces the regular Fleet list title.
        XCTAssertTrue(
            app.navigationBars["Fleet"].waitForExistence(timeout: 2) ||
                app.navigationBars["Fleet UI Truck 21"].waitForExistence(timeout: 10)
        )
        XCTAssertTrue(app.staticTexts["Fleet UI Truck 21"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Inspection Due"].exists)
        let beforeInspection = XCTAttachment(screenshot: app.screenshot())
        beforeInspection.name = "Fleet readiness without account email"
        beforeInspection.lifetime = .keepAlways
        add(beforeInspection)
        let inspect = app.buttons["RecordFleetInspection"]
        for _ in 0..<4 where !inspect.exists || !inspect.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(inspect.waitForExistence(timeout: 3))
        XCTAssertTrue(inspect.isHittable)
        inspect.tap()

        XCTAssertTrue(app.navigationBars["Inspect Fleet UI Truck 21"].waitForExistence(timeout: 10))
        for item in [
            "tires_wheels",
            "brakes_steering",
            "lights_signals",
            "fluids_leaks",
            "windshield_body",
            "safety_equipment"
        ] {
            let picker = app.buttons["FleetInspection_\(item)"]
            for _ in 0..<4 where !picker.exists || !picker.isHittable {
                app.swipeUp()
            }
            XCTAssertTrue(picker.waitForExistence(timeout: 3), "Missing inspection picker: \(item)")
            XCTAssertTrue(picker.isHittable, "Inspection picker is not tappable: \(item)")
            picker.tap()
            let pass = app.buttons["Pass"]
            XCTAssertTrue(pass.waitForExistence(timeout: 3), "Missing Pass option for: \(item)")
            pass.tap()
        }

        let record = app.buttons["SaveFleetInspection"]
        for _ in 0..<6 where !record.exists || !record.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(record.waitForExistence(timeout: 3))
        XCTAssertTrue(record.isHittable)
        record.tap()
        XCTAssertTrue(
            app.navigationBars["Fleet"].waitForExistence(timeout: 2) ||
                app.navigationBars["Fleet UI Truck 21"].waitForExistence(timeout: 10)
        )
        XCTAssertTrue(app.staticTexts["Recorded a passing inspection for Fleet UI Truck 21."].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Ready"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Inspection Due"].exists)
        let afterInspection = XCTAttachment(screenshot: app.screenshot())
        afterInspection.name = "Fleet ready without account email"
        afterInspection.lifetime = .keepAlways
        add(afterInspection)
    }

    @MainActor
    func testExpenseJobPickerKeepsPendingCustomerVisibleAndBlocksSubmission() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedCollectibleJob", "-uiTestDocumentationJobPending",
            "-GunnAirePendingAppRoute", "timeClock"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        let expenses = app.buttons["OpenFieldExpenses"]
        XCTAssertTrue(expenses.waitForExistence(timeout: 10)); expenses.tap()
        let addClaim = app.buttons["AddFieldExpense"]
        XCTAssertTrue(addClaim.waitForExistence(timeout: 10)); addClaim.tap()
        XCTAssertTrue(app.navigationBars["New Expense Claim"].waitForExistence(timeout: 10))
        let picker = app.buttons["FieldExpenseJob"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.tap()
        let pendingJob = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Customer syncing")).firstMatch
        XCTAssertTrue(pendingJob.waitForExistence(timeout: 5)); pendingJob.tap()
        XCTAssertTrue(app.descendants(matching: .any)["FieldExpenseCustomerSyncStatus"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["SubmitFieldExpense"].isEnabled)
        XCTAssertEqual(app.state, .runningForeground)
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Pending customer keeps the expense draft open without allowing submission"
        evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    func testFieldTechnicianSubmitsJobLinkedMileageFromTimeClock() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-GunnAirePendingAppRoute", "timeClock"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 8))
        let expenses = app.buttons["OpenFieldExpenses"]
        XCTAssertTrue(expenses.waitForExistence(timeout: 3))
        expenses.tap()

        XCTAssertTrue(app.navigationBars["Expenses & Mileage"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No Expense Claims"].waitForExistence(timeout: 3))
        let addClaim = app.buttons["AddFieldExpense"]
        XCTAssertTrue(addClaim.waitForExistence(timeout: 3))
        addClaim.tap()

        XCTAssertTrue(app.navigationBars["New Expense Claim"].waitForExistence(timeout: 10))
        let type = app.segmentedControls["FieldExpenseType"]
        XCTAssertTrue(type.waitForExistence(timeout: 3))
        type.buttons["Mileage"].tap()

        let job = app.buttons["FieldExpenseJob"]
        XCTAssertTrue(job.waitForExistence(timeout: 3))
        job.tap()
        let jobChoice = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] 'UI Test Collectible Customer'")
        ).firstMatch
        XCTAssertTrue(jobChoice.waitForExistence(timeout: 3))
        jobChoice.tap()

        let origin = app.textFields["FieldMileageOrigin"]
        for _ in 0..<6 where !origin.exists || !origin.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(origin.waitForExistence(timeout: 3))
        XCTAssertTrue(origin.isHittable)
        origin.tap()
        origin.typeText("GunnAire shop")
        let doneEditingExpense = app.buttons["Done Editing Expense"]
        XCTAssertTrue(doneEditingExpense.waitForExistence(timeout: 3))
        doneEditingExpense.tap()

        let destination = app.textFields["FieldMileageDestination"]
        XCTAssertTrue(waitForHittable(destination))
        destination.tap()
        destination.typeText("Johnstone Supply")
        XCTAssertTrue(doneEditingExpense.waitForExistence(timeout: 3))
        doneEditingExpense.tap()

        let miles = app.textFields["FieldMileageMiles"]
        XCTAssertTrue(waitForHittable(miles))
        miles.tap()
        miles.typeText("20")
        XCTAssertTrue(doneEditingExpense.waitForExistence(timeout: 3))
        doneEditingExpense.tap()
        let rate = app.textFields["FieldMileageRate"]
        XCTAssertTrue(waitForHittable(rate))
        rate.tap()
        rate.typeText("0.655")
        XCTAssertTrue(doneEditingExpense.waitForExistence(timeout: 3))
        doneEditingExpense.tap()
        let purpose = app.textFields["FieldExpensePurpose"]
        for _ in 0..<3 where !purpose.exists || !purpose.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(purpose.waitForExistence(timeout: 3))
        XCTAssertTrue(purpose.isHittable)
        purpose.tap()
        purpose.typeText("Supply house run")

        let submit = app.buttons["SubmitFieldExpense"]
        XCTAssertTrue(submit.waitForExistence(timeout: 3))
        submit.tap()

        XCTAssertTrue(app.navigationBars["Expenses & Mileage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Supply house run"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer"].exists)
        XCTAssertTrue(app.staticTexts["$13.10"].exists)
        XCTAssertTrue(app.staticTexts["Submitted"].exists)
    }

    @MainActor
    func testAdministratorApprovesAndReimbursesAFieldExpenseWithoutPostingAccounting() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedFieldExpenseReview",
            "-appStoreScreenshotFixtures",
            "-GunnAirePendingAppRoute", "timeClock"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 8))
        let expenses = app.buttons["OpenFieldExpenses"]
        XCTAssertTrue(expenses.waitForExistence(timeout: 3))
        expenses.tap()

        XCTAssertTrue(app.navigationBars["Expenses & Mileage"].waitForExistence(timeout: 10))
        let lane = app.segmentedControls["FieldExpenseLanePicker"]
        XCTAssertTrue(lane.waitForExistence(timeout: 3))
        lane.buttons["Review"].tap()
        XCTAssertTrue(app.staticTexts["1"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Downtown Parking Garage"].exists)

        let claim = app.buttons["FieldExpenseClaim-\(fieldExpenseClaimID)"]
        XCTAssertTrue(claim.waitForExistence(timeout: 3))
        claim.tap()

        XCTAssertTrue(app.navigationBars["Expense Claim"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["$18.50"].exists)
        let review = app.buttons["ReviewFieldExpense"]
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        review.tap()

        XCTAssertTrue(app.navigationBars["Review Claim"].waitForExistence(timeout: 10))
        let saveReview = app.buttons["SaveFieldExpenseReview"]
        XCTAssertTrue(saveReview.isEnabled)
        saveReview.tap()

        XCTAssertTrue(app.navigationBars["Expense Claim"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Approved"].waitForExistence(timeout: 3))
        let reimburse = app.buttons["ReimburseFieldExpense"]
        for _ in 0..<4 where !reimburse.exists || !reimburse.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(reimburse.waitForExistence(timeout: 3))
        XCTAssertTrue(reimburse.isHittable)
        reimburse.tap()

        XCTAssertTrue(app.navigationBars["Record Reimbursement"].waitForExistence(timeout: 10))
        let reference = app.textFields["FieldExpenseReimbursementReference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 3))
        reference.tap()
        reference.typeText("CHECK-UI-1042")
        let saveReimbursement = app.buttons["SaveFieldExpenseReimbursement"]
        XCTAssertTrue(saveReimbursement.isEnabled)
        saveReimbursement.tap()

        XCTAssertTrue(app.navigationBars["Expense Claim"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Reimbursed"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["CHECK-UI-1042"].exists)
        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        XCTAssertTrue(accountIdentity.exists)
        XCTAssertEqual(accountIdentity.label, "Administrator")
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] '@gunnaire.com'")
        ).firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Expense reimbursement evidence without account email"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func sharedTimeFixture(_ flags: [String] = []) -> (XCUIApplication, String) {
        let app = XCUIApplication(), identifier = UUID().uuidString
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSharedTime", "-GunnAirePendingAppRoute", "timeClock"] + flags
        app.launchEnvironment["GUNNAIRE_TIME_FIXTURE"] = identifier
        app.launch()
        openSharedTimeReview(in: app, identifier: identifier)
        return (app, identifier)
    }

    @MainActor
    private func openSharedTimeReview(in app: XCUIApplication, identifier: String) {
        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 10))
        let picker = app.segmentedControls["TimeClockWorkspacePicker"]
        if picker.buttons["Team Review"].exists { picker.buttons["Team Review"].tap() }
        let review = app.buttons["RetryQBOTimeSync-" + identifier]
        if !review.exists {
            let member = app.staticTexts["Shared Time Technician"].firstMatch
            for _ in 0..<10 where !member.exists || !member.isHittable { app.swipeUp() }
            XCTAssertTrue(member.waitForExistence(timeout: 3))
            if member.isHittable { member.tap() }
        }
        for _ in 0..<8 where !review.exists || !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        XCTAssertTrue(review.isHittable)
        review.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Time"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSharedTimeReviewCancelsOnlyUnsentProposalAndReturnsToApprovedHours() throws {
        let (app, identifier) = sharedTimeFixture()
        let prepare = app.buttons["SharedTimePrepare"]
        XCTAssertTrue(prepare.waitForExistence(timeout: 5)); prepare.tap()
        XCTAssertTrue(app.buttons["SharedTimePublish"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["SharedTimeApprovedDuration"].label, "Approved time, 2 hr 0 min")
        let cancelProposal = app.buttons["SharedTimeCancelProposal"]
        let reviewForm = app.collectionViews["SharedTimeReview"]
        for _ in 0..<5 where !cancelProposal.exists || !cancelProposal.isHittable { reviewForm.swipeUp() }
        XCTAssertTrue(cancelProposal.waitForExistence(timeout: 3)); XCTAssertTrue(cancelProposal.isHittable)
        cancelProposal.tap()
        let cancel = app.alerts.buttons.matching(identifier: "SharedTimeConfirmCancellation").firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 3)); cancel.tap()
        XCTAssertTrue(app.staticTexts["SharedTimeCancelled"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["SharedTimePublish"].exists)
        app.navigationBars["QuickBooks Time"].buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["RetryQBOTimeSync-" + identifier].exists)
        XCTAssertTrue(app.staticTexts["Approved"].exists)
    }

    @MainActor
    func testSharedTimeWorkerReviewConfirmsReturnedWorkerAndReturnsToOriginalTime() throws {
        let (app, _) = sharedTimeFixture(["-uiTestTimeWorkerMissing"])
        let worker = app.buttons["SharedTimeReviewWorker"]
        XCTAssertTrue(worker.waitForExistence(timeout: 5)); worker.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Worker"].waitForExistence(timeout: 10))
        let reference = app.textFields["SharedTimeWorkerReference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 3)); reference.tap(); reference.typeText("55")
        let check = app.buttons["SharedTimeWorkerCheck"]
        for _ in 0..<4 where !check.isHittable { app.swipeUp() }
        check.tap()
        XCTAssertTrue(app.staticTexts["SharedTimeWorkerCandidate"].waitForExistence(timeout: 5))
        let confirm = app.buttons["SharedTimeWorkerConfirm"]
        for _ in 0..<4 where !confirm.isHittable { app.swipeUp() }
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Ready for approved time"].waitForExistence(timeout: 5))
        app.navigationBars["QuickBooks Worker"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Time"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Employee, Alex QuickBooks"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["SharedTimePrepare"].exists)
        XCTAssertFalse(app.buttons["SharedTimePublish"].exists)
    }

    @MainActor
    func testSharedTimeLostConfirmationRecoversAfterRelaunchWithoutAnotherPublish() throws {
        let (app, identifier) = sharedTimeFixture(["-uiTestTimeLostReply"])
        let prepare = app.buttons["SharedTimePrepare"]
        XCTAssertTrue(prepare.waitForExistence(timeout: 5)); prepare.tap()
        let publish = app.buttons["SharedTimePublish"]
        XCTAssertTrue(publish.waitForExistence(timeout: 5)); publish.tap()
        let confirm = app.alerts.buttons.matching(identifier: "SharedTimeConfirmPublication").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3)); confirm.tap()
        XCTAssertTrue(app.staticTexts["Original confirmation needs recovery"].waitForExistence(timeout: 5))
        XCTAssertFalse(publish.exists)
        let review = app.collectionViews["SharedTimeReview"]
        let message = app.staticTexts["SharedTimeReviewMessage"]
        // The iPad sheet virtualizes rows below its visible review details.
        for _ in 0..<4 where !message.exists || !message.isHittable { review.swipeUp() }
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.isHittable)
        app.terminate(); app.launch()
        openSharedTimeReview(in: app, identifier: identifier)
        let recover = app.buttons["SharedTimeRecover"]
        for _ in 0..<4 where !recover.exists || !recover.isHittable { review.swipeUp() }
        XCTAssertTrue(recover.waitForExistence(timeout: 5))
        XCTAssertTrue(recover.isHittable)
        XCTAssertFalse(app.buttons["SharedTimePublish"].exists)
        recover.tap()
        for _ in 0..<4 where !app.staticTexts["QuickBooks result confirmed"].exists { review.swipeDown() }
        XCTAssertTrue(app.staticTexts["QuickBooks result confirmed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["SharedTimePublish"].exists)
        XCTAssertFalse(app.buttons["SharedTimeCancelProposal"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "@gunnaire.com")).firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Original approved time recovered without another publish"
        screenshot.lifetime = .keepAlways; add(screenshot)
        app.navigationBars["QuickBooks Time"].buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Linked to QuickBooks"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testAccountingBoundaryRequiresTeamTimeApprovalBeforeQuickBooksPublication() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedTeamTimeReview"
        ]
        app.launch()

        let timeClock = revealSidebarDestination("Clock In/Out", in: app)
        timeClock.tap()
        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Ready"].exists)
        XCTAssertTrue(app.buttons.matching(identifier: "TeamTimeActivitySummary").firstMatch.exists)

        let teamTime = app.staticTexts["Team Time"]
        for _ in 0..<6 where !teamTime.exists {
            app.swipeUp()
        }
        XCTAssertTrue(teamTime.waitForExistence(timeout: 3))

        let technician = app.staticTexts["UI Test Technician"]
        for _ in 0..<4 where !technician.exists || !technician.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(technician.waitForExistence(timeout: 3))
        XCTAssertTrue(technician.isHittable)
        technician.tap()

        let approve = app.buttons.matching(identifier: "ApproveTimeEntry-A1000000-0000-4000-8000-000000000026").firstMatch
        for _ in 0..<4 where !approve.exists || !approve.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(approve.waitForExistence(timeout: 3))
        XCTAssertTrue(approve.isHittable)
        XCTAssertTrue(app.staticTexts["Ready for review"].exists)
        XCTAssertTrue(app.staticTexts["Job Labor"].exists)
        let beforeApproval = XCTAttachment(screenshot: app.screenshot())
        beforeApproval.name = "Team Time ready for approval"
        beforeApproval.lifetime = .keepAlways
        add(beforeApproval)
        approve.tap()

        XCTAssertTrue(app.staticTexts["Approved"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons.matching(identifier: "ApproveTimeEntry-A1000000-0000-4000-8000-000000000026").firstMatch.exists)
        let afterApproval = XCTAttachment(screenshot: app.screenshot())
        afterApproval.name = "Team Time approved and locked"
        afterApproval.lifetime = .keepAlways
        add(afterApproval)
    }

    @MainActor
    func testFieldTechnicianReviewsOnlyTheirOwnPerformanceScorecard() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPendingEstimate",
            "-uiTestSeedTeamTimeReview",
            "-GunnAirePendingAppRoute", "timeClock"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 8))

        let workspace = app.segmentedControls["TimeClockWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        XCTAssertTrue(workspace.buttons["My Time"].exists)
        XCTAssertTrue(workspace.buttons["My Performance"].exists)
        XCTAssertFalse(workspace.buttons["Team Review"].exists)
        workspace.buttons["My Performance"].tap()

        let scorecard = app.otherElements["MyTechnicianScorecard"]
        for _ in 0..<12 where !scorecard.exists {
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["My Scorecard"].waitForExistence(timeout: 3))
        XCTAssertTrue(scorecard.waitForExistence(timeout: 3))
        for metric in ["Assigned Completed", "Lead Invoiced", "Estimate Close", "Recorded Hours", "Job Time Mix"] {
            let element = app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS[c] %@", metric)
            ).firstMatch
            for _ in 0..<8 where !element.exists {
                app.swipeUp()
            }
            XCTAssertTrue(element.waitForExistence(timeout: 3), "Missing personal scorecard metric: \(metric)")
        }
        XCTAssertFalse(app.staticTexts["Known Labor"].exists)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Field technician own performance scorecard"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testFieldTechnicianSignsTheCurrentWeeklyTimeSnapshot() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedTeamTimeReview",
            "-appStoreScreenshotFixtures",
            "-GunnAirePendingAppRoute", "timeClock"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 8))
        let signSnapshot = app.buttons["SignTimesheetSnapshot"]
        for _ in 0..<14 where !signSnapshot.exists || !signSnapshot.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(signSnapshot.waitForExistence(timeout: 3))
        XCTAssertTrue(signSnapshot.isEnabled)
        XCTAssertTrue(app.staticTexts["Ready for your sign-off"].exists)
        signSnapshot.tap()

        let confirm = app.buttons.matching(identifier: "ConfirmTimesheetSignOff").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()

        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Signed '")
        ).firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(signSnapshot.isEnabled)
        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        XCTAssertTrue(accountIdentity.exists)
        XCTAssertEqual(accountIdentity.label, "Field Technician")
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] '@gunnaire.com'")
        ).firstMatch.exists)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Field technician weekly time snapshot signed without account email"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testFieldTechnicianClassifiesOfflineTimeBeforeOfficeReview() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedTimeClassification",
            "-GunnAirePendingAppRoute", "timeClock"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Time Clock"].waitForExistence(timeout: 8))
        let activityPicker = app.buttons.matching(identifier: "TimeActivityPicker").firstMatch
        XCTAssertTrue(activityPicker.waitForExistence(timeout: 3))
        activityPicker.tap()
        XCTAssertTrue(app.buttons["Travel"].waitForExistence(timeout: 3))
        app.buttons["Travel"].tap()

        let clockIn = app.buttons["Clock In"]
        XCTAssertTrue(clockIn.waitForExistence(timeout: 3))
        XCTAssertTrue(clockIn.isEnabled)
        clockIn.tap()

        XCTAssertTrue(app.staticTexts["Travel"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons.matching(identifier: "ActiveTimeActivityPicker").firstMatch.exists)
        let clockOut = app.buttons["Clock Out & Submit"]
        XCTAssertTrue(clockOut.waitForExistence(timeout: 3))
        clockOut.tap()

        let readyForReview = app.staticTexts["Ready for review"]
        for _ in 0..<4 where !readyForReview.exists {
            app.swipeUp()
        }
        XCTAssertTrue(readyForReview.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Travel"].exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'submitted for office review'")
        ).firstMatch.exists)
    }

    @MainActor
    func testDispatcherLeadQualificationKeepsSourceVisibleAndEnablesScheduling() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedServiceRequest"
        ]
        app.launch()

        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Google Lead Customer"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Google Business Profile"].exists)

        let qualify = app.buttons["QualifyServiceRequest-\(serviceRequestID)"]
        XCTAssertTrue(qualify.waitForExistence(timeout: 3))
        qualify.tap()

        XCTAssertTrue(app.navigationBars["Qualify Request"].waitForExistence(timeout: 10))
        let confirm = app.buttons["ConfirmServiceRequestQualification"]
        XCTAssertTrue(confirm.exists)
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()

        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        XCTAssertTrue(
            app.descendants(matching: .any)["ServiceRequestReady-\(serviceRequestID)"].waitForExistence(timeout: 3)
        )
        let schedule = app.buttons["ScheduleServiceRequest-\(serviceRequestID)"]
        XCTAssertTrue(schedule.exists)
        XCTAssertTrue(schedule.isEnabled)
        XCTAssertTrue(app.buttons["QualifyServiceRequest-\(serviceRequestID)"].exists)
    }

    @MainActor
    func testIPadHardwareKeyboardShortcutOpensBusinessReports() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["GunnAire Ops"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 3))
        app.typeKey("7", modifierFlags: .command)
        let reports = app.navigationBars["Business Reports"]
        XCTAssertTrue(reports.waitForExistence(timeout: 5))
    }

    @MainActor
    func testAdministratorCanMapTechnicianToAnExplicitQuickBooksTimeWorker() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSharedTime", "-uiTestTimeWorkerMissing"
        ]
        app.launchEnvironment["GUNNAIRE_TIME_FIXTURE"] = UUID().uuidString
        app.launch()

        let syncIntegrations = app.staticTexts["Sync & Integrations"]
        if !syncIntegrations.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
            for _ in 0..<6 where !syncIntegrations.exists {
                app.swipeUp()
            }
        }
        XCTAssertTrue(syncIntegrations.waitForExistence(timeout: 3))
        syncIntegrations.tap()
        XCTAssertTrue(app.navigationBars["Sync & Integrations"].waitForExistence(timeout: 10))

        let form = app.collectionViews["SyncIntegrationsForm"]
        XCTAssertTrue(form.waitForExistence(timeout: 3))
        let editButton = app.buttons["EditTechnician-A1000000-0000-4000-8000-000000000006"]
        for _ in 0..<12 where !editButton.exists {
            form.swipeUp()
        }
        XCTAssertTrue(editButton.waitForExistence(timeout: 3))
        editButton.tap()

        let editor = app.navigationBars["Edit Technician"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        let workerReview = app.buttons["TechnicianQBOTimeWorkerReview"]
        XCTAssertTrue(workerReview.waitForExistence(timeout: 3)); XCTAssertTrue(workerReview.isEnabled)
        workerReview.tap()
        let workerNavigation = app.navigationBars["QuickBooks Worker"]
        XCTAssertTrue(workerNavigation.waitForExistence(timeout: 3))
        let quickBooksWorkerID = app.textFields["SharedTimeWorkerReference"]
        XCTAssertTrue(quickBooksWorkerID.waitForExistence(timeout: 3))
        quickBooksWorkerID.tap()
        quickBooksWorkerID.typeText("QBO-EMP-42")
        XCTAssertEqual(settledValue(of: quickBooksWorkerID, equals: "QBO-EMP-42"), "QBO-EMP-42")
        app.buttons["SharedTimeWorkerCheck"].tap()
        XCTAssertTrue(app.staticTexts["SharedTimeWorkerCandidate"].waitForExistence(timeout: 5))
        app.buttons["SharedTimeWorkerConfirm"].tap()
        XCTAssertTrue(app.staticTexts["Ready for approved time"].waitForExistence(timeout: 5))
        workerNavigation.buttons.firstMatch.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        editor.buttons["Save"].tap()

        XCTAssertTrue(app.navigationBars["Sync & Integrations"].waitForExistence(timeout: 10))
        XCTAssertTrue(editButton.waitForExistence(timeout: 3))
        editButton.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        workerReview.tap()
        XCTAssertTrue(workerNavigation.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Ready for approved time"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["SharedTimeWorkerReference"].value as? String, "QBO-EMP-42")
    }

    @MainActor
    func testAdministratorSeesExpiredTechnicianQualificationBeforeDispatch() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedQualificationReview"
        ]
        app.launch()

        let syncIntegrations = app.staticTexts["Sync & Integrations"]
        if !syncIntegrations.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
            for _ in 0..<6 where !syncIntegrations.exists {
                app.swipeUp()
            }
        }
        XCTAssertTrue(syncIntegrations.waitForExistence(timeout: 3))
        syncIntegrations.tap()
        XCTAssertTrue(app.navigationBars["Sync & Integrations"].waitForExistence(timeout: 10))

        let form = app.collectionViews["SyncIntegrationsForm"]
        XCTAssertTrue(form.waitForExistence(timeout: 3))
        let editTechnician = app.buttons["EditTechnician-A1000000-0000-4000-8000-000000000006"]
        for _ in 0..<12 where !editTechnician.exists {
            form.swipeUp()
        }
        XCTAssertTrue(editTechnician.waitForExistence(timeout: 3))
        editTechnician.tap()

        let editor = app.navigationBars["Edit Technician"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        let reviewStatus = app.staticTexts["QualificationReviewStatus"]
        for _ in 0..<8 where !reviewStatus.exists {
            app.swipeUp()
        }
        XCTAssertTrue(reviewStatus.waitForExistence(timeout: 3))
        XCTAssertTrue(reviewStatus.label.contains("Expired"))
        editor.buttons["Cancel"].tap()

        let schedule = app.staticTexts["Schedule & Jobs"]
        if !schedule.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
            for _ in 0..<6 where !schedule.exists {
                app.swipeDown()
            }
        }
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let editJob = app.buttons["EditSchedule-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !editJob.exists {
            app.swipeUp()
        }
        XCTAssertTrue(editJob.waitForExistence(timeout: 3))
        editJob.tap()
        XCTAssertTrue(app.navigationBars["Edit Service Call"].waitForExistence(timeout: 10))
        let dispatchQualification = app.staticTexts["EditServiceCallTechnicianQualification"]
        XCTAssertTrue(dispatchQualification.waitForExistence(timeout: 3))
        XCTAssertTrue(dispatchQualification.label.contains("review expired"))
    }

    @MainActor
    func testBusinessReportsUsesFocusedManagementWorkspaces() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedMaintenanceReporting",
            "-uiTestSeedServiceRequest"
        ]
        app.launch()

        let reports = revealSidebarDestination("Reports", in: app)
        reports.tap()
        XCTAssertTrue(app.navigationBars["Business Reports"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Financial Pulse"].exists)
        XCTAssertTrue(app.buttons["Export CSV"].exists)

        let overviewAttachment = XCTAttachment(screenshot: app.screenshot())
        overviewAttachment.name = "Business Reports Overview"
        overviewAttachment.lifetime = .keepAlways
        add(overviewAttachment)

        let workspace = app.segmentedControls["BusinessReportWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        workspace.buttons["Sales"].tap()
        XCTAssertTrue(app.staticTexts["Sales Performance"].waitForExistence(timeout: 3))
        let leadSourceCard = app.descendants(matching: .any)["LeadSourcePerformanceReportCard"]
        for _ in 0..<5 where !leadSourceCard.exists {
            app.swipeUp()
        }
        XCTAssertTrue(leadSourceCard.waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["LeadSourceReportRow-googleBusinessProfile"].exists)
        let leadSourceDisclosure = app.buttons["Review lead source performance"]
        XCTAssertTrue(leadSourceDisclosure.waitForExistence(timeout: 3))
        leadSourceDisclosure.tap()
        let googleLeadSource = app.staticTexts["Google Business Profile"]
        for _ in 0..<5 where !googleLeadSource.exists {
            app.swipeUp()
        }
        XCTAssertTrue(googleLeadSource.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Request Conversion"].exists)
        XCTAssertTrue(app.staticTexts["Estimate Close"].exists)
        let maintenanceAgreements = app.staticTexts["Maintenance Agreements"]
        for _ in 0..<5 where !maintenanceAgreements.exists {
            app.swipeUp()
        }
        XCTAssertTrue(maintenanceAgreements.waitForExistence(timeout: 3))
        workspace.buttons["Operations"].tap()
        XCTAssertTrue(app.staticTexts["Operations Quality"].waitForExistence(timeout: 3))
        let agreementDelivery = app.staticTexts["Agreement Delivery"]
        for _ in 0..<6 where !agreementDelivery.exists {
            app.swipeUp()
        }
        XCTAssertTrue(agreementDelivery.waitForExistence(timeout: 3))
        workspace.buttons["Team"].tap()
        XCTAssertTrue(app.staticTexts["Team Scorecards"].waitForExistence(timeout: 3))
        let scorecard = app.buttons["TechnicianScorecard-A1000000-0000-4000-8000-000000000006"]
        XCTAssertTrue(scorecard.waitForExistence(timeout: 3))
        scorecard.tap()
        XCTAssertTrue(app.staticTexts["Lead Invoiced"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Estimate Close"].exists)
        let jobTimeMix = app.staticTexts["Job Time Mix"]
        for _ in 0..<6 where !jobTimeMix.exists {
            app.swipeUp()
        }
        XCTAssertTrue(jobTimeMix.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Known Labor"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testBusinessReportsProgressivelyDisclosesJobProfitabilityExceptions() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let reports = revealSidebarDestination("Reports", in: app)
        reports.tap()
        XCTAssertTrue(app.navigationBars["Business Reports"].waitForExistence(timeout: 10))

        let profitabilityCard = app.descendants(matching: .any)["JobProfitabilityReportCard"]
        for _ in 0..<6 where !profitabilityCard.exists || !profitabilityCard.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(profitabilityCard.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Job Profitability"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'need review'")).firstMatch.exists)

        let disclosure = app.buttons["Review job costing"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 3))
        disclosure.tap()

        let row = app.descendants(matching: .any)["JobProfitabilityRow-\(screenshotServiceCallID)"]
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer"].exists)
        XCTAssertTrue(app.staticTexts["Cost review"].exists)
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let knownMaterials = app.staticTexts["Known materials"]
        for _ in 0..<6 where !knownMaterials.exists {
            app.swipeUp()
        }
        XCTAssertTrue(knownMaterials.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Known labor"].exists)
        XCTAssertTrue(app.staticTexts["Gross profit"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'no completed labor time'")).firstMatch.exists)
    }

    @MainActor
    private func openGoogleAccess(in app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        if !settings.waitForExistence(timeout: 3) {
            let sidebar = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebar.waitForExistence(timeout: 3)); sidebar.tap()
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 3)); settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        app.segmentedControls.firstMatch.buttons["Sync"].tap()
        let manage = app.buttons["ManageGoogleServerAccess"]
        for _ in 0..<5 {
            if manage.isHittable { break }
            app.collectionViews["SettingsForm"].swipeUp()
        }
        XCTAssertTrue(waitForHittable(manage)); manage.tap()
        XCTAssertTrue(app.navigationBars["Google Access"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testGoogleAccessRecoversOriginalApprovalAfterRelaunchAndReturnsToSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launchEnvironment["GUNNAIRE_GOOGLE_ACCESS_FIXTURE"] = UUID().uuidString
        app.launch()
        openGoogleAccess(in: app)
        XCTAssertTrue(app.buttons["GoogleSharedAccessCancel"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["GoogleSharedAccessApprove"].exists)
        app.terminate(); app.launch()
        openGoogleAccess(in: app)
        let cancel = app.buttons["GoogleSharedAccessCancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3)); cancel.tap()
        for _ in 0..<3 {
            if app.buttons["GoogleSharedAccessApprove"].isHittable { break }
            app.collectionViews["GoogleSharedAccessForm"].swipeUp()
        }
        XCTAssertTrue(app.buttons["GoogleSharedAccessApprove"].waitForExistence(timeout: 3))
        XCTAssertFalse(cancel.exists)
        app.navigationBars["Google Access"].buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["ManageGoogleServerAccess"].exists)
        app.buttons["ManageGoogleServerAccess"].tap()
        XCTAssertTrue(app.navigationBars["Google Access"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["GoogleSharedAccessRefresh"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["GoogleSharedAccessRefresh"].isEnabled)
        XCTAssertFalse(app.buttons["GoogleSharedAccessCancel"].exists)
    }

    @MainActor
    func testGoogleAccessShowsOnlyConfirmedPermissionsWithoutTechnicalDetails() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launchEnvironment["GUNNAIRE_GOOGLE_ACCESS_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["GUNNAIRE_GOOGLE_ACCESS_MODE"] = "connected"
        app.launch()
        openGoogleAccess(in: app)
        XCTAssertTrue(app.staticTexts["Approval saved"].waitForExistence(timeout: 3))
        for (feature, value) in [("mail", "Approved"), ("calendar", "Not approved"), ("drive", "Not approved")] {
            let row = app.descendants(matching: .any).matching(identifier: "GoogleSharedFeature-" + feature).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 3))
            XCTAssertEqual(row.value as? String, value)
        }
        XCTAssertFalse(app.buttons["GoogleSharedAccessCancel"].exists)
        for forbidden in ["access_token", "client_secret", "oauth2", "@gunnaire.com", "fixture@example.invalid"] {
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", forbidden)).firstMatch.exists)
        }
        waitForSystemBannerToClear(beforeCapturing: "Google access")
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Google access - confirmed permissions without technical details"
        attachment.lifetime = .keepAlways; add(attachment)
        app.navigationBars["Google Access"].buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testAdministratorSettingsKeepsServerReadinessFocusedAndDiscoverable() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin"
        ]
        app.launch()

        let settings = app.buttons["Settings"]
        if !settings.waitForExistence(timeout: 3) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))

        let settingsArea = app.segmentedControls.firstMatch
        XCTAssertTrue(settingsArea.waitForExistence(timeout: 3))
        settingsArea.buttons["Sync"].tap()

        let settingsForm = app.collectionViews["SettingsForm"]
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 3))
        func reveal(_ element: XCUIElement, maximumSwipes: Int = 4) -> Bool {
            if element.waitForExistence(timeout: 1) {
                return true
            }
            for _ in 0..<maximumSwipes {
                settingsForm.swipeUp()
                if element.waitForExistence(timeout: 1) {
                    return true
                }
            }
            return false
        }

        XCTAssertTrue(reveal(app.staticTexts["Supplier Connections"]))
        XCTAssertTrue(app.buttons["SupplierConnectionsRefreshButton"].exists)
        XCTAssertTrue(reveal(app.staticTexts["Shared Server Readiness"], maximumSwipes: 2))
        XCTAssertTrue(reveal(app.buttons["BackendReadinessRefreshButton"], maximumSwipes: 1))
        XCTAssertTrue(reveal(app.staticTexts["Customer Portal"], maximumSwipes: 2))
        XCTAssertTrue(reveal(app.staticTexts["Shared Server Activity"], maximumSwipes: 2))
    }

    @MainActor
    func testFieldStaffNotificationsStayCompactPrivateAndReachableInSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedStaffNotificationsReady"
        ]
        app.launch()

        let settings = app.buttons["Settings"]
        if !settings.waitForExistence(timeout: 3) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.segmentedControls.firstMatch.exists)

        let settingsForm = app.collectionViews["SettingsForm"]
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 3))
        let status = app.descendants(matching: .any)["StaffNotificationsStatus"]
        if !status.waitForExistence(timeout: 1) {
            settingsForm.swipeUp()
        }
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertTrue(status.label.localizedCaseInsensitiveContains("Assignment Alerts"))
        XCTAssertTrue(status.label.localizedCaseInsensitiveContains("Ready"))
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'previews omit customer, address, balance, and payment details'")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["DisableStaffNotifications"].exists)
        XCTAssertFalse(app.staticTexts["Private Customer Name"].exists)
    }

    @MainActor
    func testAdministratorCanCreateARequiredFieldFormTemplate() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestIsolatedStore", UUID().uuidString
        ]
        app.launch()

        let settings = app.buttons["Settings"]
        if !settings.waitForExistence(timeout: 3) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))

        let settingsArea = app.segmentedControls.firstMatch
        XCTAssertTrue(settingsArea.waitForExistence(timeout: 3))
        settingsArea.buttons["Workflow"].tap()

        let settingsForm = app.collectionViews["SettingsForm"]
        let manageForms = app.buttons["ManageFieldFormTemplates"]
        for _ in 0..<8 where !manageForms.exists || !manageForms.isHittable {
            settingsForm.swipeUp()
        }
        XCTAssertTrue(manageForms.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(manageForms.isHittable, app.debugDescription)
        manageForms.tap()

        let createForm = app.buttons["CreateFieldFormTemplate"]
        XCTAssertTrue(createForm.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Field Form Templates"].waitForExistence(timeout: 10))
        createForm.tap()

        XCTAssertTrue(app.navigationBars["New Field Form"].waitForExistence(timeout: 10))
        let title = app.textFields["FieldFormTemplateTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.tap()
        title.typeText("UI Commissioning Form")

        let required = app.switches["FieldFormRequiredForCloseout"]
        XCTAssertTrue(waitForHittable(required))
        XCTAssertEqual(required.value as? String, "0")
        // SwiftUI exposes the entire labeled row as a Switch. Its center is
        // blank space, not the visible trailing switch, on this iPad sheet.
        required.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(required.value as? String, "1")

        let fieldLabel = app.textFields["Field label"]
        XCTAssertTrue(fieldLabel.waitForExistence(timeout: 3))
        fieldLabel.tap()
        fieldLabel.typeText("Start-up confirmed")

        let save = app.buttons["SaveFieldFormTemplate"]
        XCTAssertTrue(save.exists)
        save.tap()

        XCTAssertTrue(app.staticTexts["UI Commissioning Form"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["1 field • All job types"].exists)
        let savedTitle = app.staticTexts["UI Commissioning Form"]
        let savedRow = app.collectionViews["FieldFormTemplateList"].cells.containing(.staticText, identifier: "UI Commissioning Form").firstMatch
        XCTAssertTrue(waitForHittable(savedTitle), "The saved form must be revealed without another scroll.")
        XCTAssertTrue(savedRow.exists)
        let requiredStatus = savedRow.staticTexts["Required for closeout"]
        XCTAssertTrue(requiredStatus.exists)
        XCTAssertTrue(app.collectionViews["FieldFormTemplateList"].frame.contains(requiredStatus.frame),
                      "The saved form's complete status must remain inside the viewport.")
        let templateEvidence = XCTAttachment(screenshot: app.screenshot())
        templateEvidence.name = "Saved reusable field form in template management"
        templateEvidence.lifetime = .keepAlways
        add(templateEvidence)
    }

    @MainActor
    func testFieldTechnicianScheduleShowsAssignedWorkWithoutDispatchMutationControls() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedScheduleAuthorization"
        ]
        app.launch()

        let schedule = app.staticTexts["Schedule & Jobs"]
        if !schedule.waitForExistence(timeout: 2) {
            _ = revealSidebar(in: app)
        }
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        XCTAssertFalse(app.buttons["AddServiceCall"].exists)
        XCTAssertFalse(app.buttons["EditScheduleList"].exists)
        XCTAssertFalse(app.buttons["DispatchWeekBoard"].exists)
        XCTAssertFalse(app.buttons["ManageTechnicianAvailability"].exists)
        XCTAssertFalse(app.buttons["SyncGoogleCalendar"].exists)

        let assignedJob = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !assignedJob.exists {
            XCTAssertFalse(app.staticTexts["Unassigned confidential dispatch job"].exists)
            app.swipeUp()
        }
        XCTAssertTrue(assignedJob.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["OpenDocumentation-\(screenshotServiceCallID)"].exists)
        XCTAssertFalse(app.buttons["EditSchedule-\(screenshotServiceCallID)"].exists)
        XCTAssertFalse(app.buttons["DeleteSchedule-\(screenshotServiceCallID)"].exists)

        for _ in 0..<10 {
            XCTAssertFalse(app.staticTexts["Unassigned confidential dispatch job"].exists)
            XCTAssertFalse(app.buttons["OpenServiceCall-\(unassignedScheduleServiceCallID)"].exists)
            XCTAssertFalse(app.buttons["Assign To Me"].exists)
            app.swipeUp()
        }
        XCTAssertFalse(app.staticTexts["Unassigned confidential dispatch job"].exists)
        XCTAssertFalse(app.buttons["OpenServiceCall-\(unassignedScheduleServiceCallID)"].exists)
    }

    @MainActor
    func testFieldTechnicianScheduleShowsOnlyAuthorizedAdjacentTravel() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedScheduleAuthorization",
            "-uiTestSeedTechnicianRoute"
        ]
        app.launch()

        let schedule = app.staticTexts["Schedule & Jobs"]
        if !schedule.waitForExistence(timeout: 2) {
            _ = revealSidebar(in: app)
        }
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        XCTAssertFalse(app.buttons["DispatchWeekBoard"].exists)
        XCTAssertFalse(app.buttons["AddServiceCall"].exists)
        XCTAssertFalse(app.staticTexts["Unassigned confidential dispatch job"].exists)
        XCTAssertFalse(app.buttons["OpenServiceCall-\(unassignedScheduleServiceCallID)"].exists)

        let routeDisclosure = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] 'Travel between appointments'")
        ).firstMatch
        for _ in 0..<8 where !routeDisclosure.exists {
            XCTAssertFalse(app.staticTexts["Unassigned confidential dispatch job"].exists)
            app.swipeUp()
        }
        XCTAssertTrue(routeDisclosure.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(routeDisclosure.label.localizedCaseInsensitiveContains("travel between appointments"), routeDisclosure.label)
        XCTAssertTrue(routeDisclosure.label.localizedCaseInsensitiveContains("2 scheduled legs"), routeDisclosure.label)
        XCTAssertFalse(routeDisclosure.label.localizedCaseInsensitiveContains("@gunnaire.com"), routeDisclosure.label)
        routeDisclosure.tap()

        let authorizedRouteTitle = app.staticTexts["Comfort Care maintenance → Follow-up airflow repair"]
        XCTAssertTrue(authorizedRouteTitle.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.staticTexts["30m appointment overlap"].exists)
        XCTAssertFalse(authorizedRouteTitle.label.localizedCaseInsensitiveContains("@gunnaire.com"))

        let routeLegID = "A1000000-0000-4000-8000-000000000012-A1000000-0000-4000-8000-000000000048"
        let estimateRoute = app.buttons["FieldTechnicianRouteEstimate-\(routeLegID)"]
        for _ in 0..<4 where !estimateRoute.exists {
            app.swipeUp()
        }
        XCTAssertTrue(estimateRoute.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons["FieldTechnicianRouteOpenMaps-\(routeLegID)"].exists)
        XCTAssertFalse(app.buttons["DispatchTechnicianRouteEstimate-\(routeLegID)"].exists)
        XCTAssertFalse(app.staticTexts["Unassigned confidential dispatch job"].exists)
        XCTAssertFalse(app.buttons["OpenServiceCall-\(unassignedScheduleServiceCallID)"].exists)

        let routeFooter = app.staticTexts.matching(
            NSPredicate(
                format: "label == %@",
                "Optional Apple Maps estimates require a connection and account for expected traffic. They are informational only and never change appointments, capacity, or promised arrival windows."
            )
        ).firstMatch
        XCTAssertTrue(routeFooter.exists)

        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Field technician authorized day with compact adjacent travel"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    @MainActor
    func testFieldJobDirectionsStayVisibleFromScheduleToJobDetails() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedScheduleAuthorization",
            "-GunnAirePendingAppRoute", "scheduleAndJobs"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["NavigateNextStop"].waitForExistence(timeout: 3))

        app.terminate()
        app.launchArguments += [
            "-GunnAirePendingScheduleServiceCallID", maintenanceServiceCallID
        ]
        app.launch()

        let workspace = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Call Details"].exists)
        workspace.buttons["Overview"].tap()
        let directions = app.buttons["Driving Directions"]
        for _ in 0..<20 where !directions.exists {
            app.swipeUp()
        }
        XCTAssertTrue(directions.waitForExistence(timeout: 3))
    }

    @MainActor
    func testEnRouteHandoffKeepsETACommunicationAndDirectionsInOneCompactFlow() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedScheduleAuthorization"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let maintenanceJob = app.buttons["OpenServiceCall-\(maintenanceServiceCallID)"]
        for _ in 0..<10 where !maintenanceJob.exists {
            app.swipeUp()
        }
        XCTAssertTrue(maintenanceJob.waitForExistence(timeout: 3))
        maintenanceJob.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))

        let enRoute = app.buttons["En Route"]
        for _ in 0..<6 where !enRoute.exists {
            app.swipeUp()
        }
        XCTAssertTrue(enRoute.waitForExistence(timeout: 3))
        enRoute.tap()

        XCTAssertTrue(app.navigationBars["Start Travel"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["EnRouteOpenDirections"].exists)
        XCTAssertTrue(app.otherElements["EnRouteArrivalEstimatePicker"].exists || app.buttons["EnRouteArrivalEstimatePicker"].exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'does not use live traffic'")
        ).firstMatch.exists)
        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        if accountIdentity.exists {
            XCTAssertEqual(accountIdentity.label, "Field Technician")
            XCTAssertFalse(accountIdentity.label.contains("@"))
        }
        XCTAssertFalse(app.staticTexts["technician-ui-test@gunnaire.com"].exists)
        let handoffScreenshot = XCTAttachment(screenshot: app.screenshot())
        handoffScreenshot.name = "En Route Handoff – iPhone Portrait"
        handoffScreenshot.lifetime = .keepAlways
        add(handoffScreenshot)

        let reviewedDraftsNote = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'staff-reviewed drafts'")
        ).firstMatch
        let handoffForm = app.collectionViews.firstMatch
        XCTAssertTrue(handoffForm.exists)
        for _ in 0..<6 where !reviewedDraftsNote.exists {
            handoffForm.swipeUp()
        }
        XCTAssertTrue(reviewedDraftsNote.waitForExistence(timeout: 3))

        let noDraft = app.buttons["No customer draft"]
        XCTAssertTrue(noDraft.waitForExistence(timeout: 3))
        noDraft.tap()
        app.buttons["ConfirmEnRouteHandoff"].tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Arrived"].waitForExistence(timeout: 3))
        let status = app.staticTexts["JobActionStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertTrue(status.label.contains("approximate 30-minute"))
    }

    @MainActor
    func testStandardScheduleIsCompanyWideReadOnly() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedStandard",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedScheduleAuthorization"
        ]
        app.launch()

        let schedule = app.staticTexts["Schedule & Jobs"]
        if !schedule.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["NavigateNextStop"].exists)

        XCTAssertFalse(app.buttons["AddServiceCall"].exists)
        XCTAssertFalse(app.buttons["EditScheduleList"].exists)
        XCTAssertFalse(app.buttons["DispatchWeekBoard"].exists)
        XCTAssertFalse(app.buttons["ManageTechnicianAvailability"].exists)
        XCTAssertFalse(app.buttons["SyncGoogleCalendar"].exists)

        let unassignedJob = app.buttons["OpenServiceCall-\(unassignedScheduleServiceCallID)"]
        for _ in 0..<8 where !unassignedJob.exists {
            app.swipeUp()
        }
        XCTAssertTrue(unassignedJob.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Unassigned confidential dispatch job"].exists)
        XCTAssertFalse(app.buttons["EditSchedule-\(unassignedScheduleServiceCallID)"].exists)
        XCTAssertFalse(app.buttons["DeleteSchedule-\(unassignedScheduleServiceCallID)"].exists)
        XCTAssertFalse(app.buttons["Assign To Me"].exists)
        XCTAssertFalse(app.buttons["Assign Technician"].exists)

        unassignedJob.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        for _ in 0..<8 {
            app.swipeUp()
        }
        XCTAssertFalse(app.buttons["En Route"].exists)
        XCTAssertFalse(app.buttons["Arrived"].exists)
        XCTAssertFalse(app.buttons["Start Work"].exists)
        XCTAssertFalse(app.buttons["Complete Job"].exists)
    }

    @MainActor
    func testAdminScheduleRetainsDispatchMutationControls() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedScheduleAuthorization"
        ]
        app.launch()

        let schedule = app.staticTexts["Schedule & Jobs"]
        if !schedule.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        XCTAssertTrue(app.buttons["AddServiceCall"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["EditScheduleList"].exists)
        XCTAssertTrue(app.buttons["DispatchWeekBoard"].exists)
        XCTAssertTrue(app.buttons["ManageTechnicianAvailability"].exists)
        XCTAssertTrue(app.buttons["SyncGoogleCalendar"].exists)

        let assignedJob = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !assignedJob.exists {
            app.swipeUp()
        }
        XCTAssertTrue(assignedJob.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["EditSchedule-\(screenshotServiceCallID)"].exists)
        XCTAssertTrue(app.buttons["DeleteSchedule-\(screenshotServiceCallID)"].exists)

        let unassignedJob = app.buttons["OpenServiceCall-\(unassignedScheduleServiceCallID)"]
        for _ in 0..<5 where !unassignedJob.exists {
            app.swipeUp()
        }
        XCTAssertTrue(unassignedJob.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Unassigned confidential dispatch job"].exists)
    }

    @MainActor
    func testSavedGoogleCalendarIDOffersVerificationWithoutClaimingDelivery() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedSyncRecovery", "-uiTestSeedOperationalAlert",
            "-GunnAirePendingAppRoute", "scheduleAndJobs"
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 8))

        let checkLink = app.buttons["CheckGoogleLink-\(screenshotServiceCallID)"]
        for _ in 0..<12 where !checkLink.exists || !checkLink.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(checkLink))
        XCTAssertTrue(app.staticTexts["Google link unconfirmed — check link"].exists)
        checkLink.tap()

        let localResult = app.descendants(matching: .any)
            .matching(identifier: "GoogleLinkCheckResult-\(screenshotServiceCallID)").firstMatch
        XCTAssertTrue(localResult.waitForExistence(timeout: 5))
        XCTAssertTrue(localResult.label.localizedCaseInsensitiveContains("disconnected"),
                      "Actual inline result: \(localResult.label)")
        let immediateResult = app.alerts["Google Calendar link"]
        XCTAssertTrue(immediateResult.waitForExistence(timeout: 5))
        XCTAssertTrue(immediateResult.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "disconnected")
        ).firstMatch.exists)
        immediateResult.buttons["OK"].tap()
        XCTAssertFalse(app.buttons["Recreate Missing Event"].exists,
            "A saved ID alone must not offer a create before an authenticated Google check.")
    }

    @MainActor
    func testJobBillingReviewUsesSavedCrewAndReturnsToTheSameJob() throws {
        let app = openJobBillingReviewFixture(recovering: false)
        XCTAssertTrue(app.staticTexts["JobBillingSavedCrew"].label.contains("UI Test Technician"))
        XCTAssertTrue(app.staticTexts["JobBillingPendingStatus"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["JobBillingApplySavedCrew"].exists)
        let pendingCapture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        pendingCapture.name = "Job billing - saved crew conflict review"
        pendingCapture.lifetime = .keepAlways
        add(pendingCapture)
        app.buttons["JobBillingApplySavedCrew"].tap()
        let confirmation = app.alerts["Apply this job's saved access?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["JobBillingPendingStatus"].exists)
        app.buttons["JobBillingApplySavedCrew"].tap()
        let apply = confirmation.buttons.matching(identifier: "JobBillingConfirmSavedCrew").firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 3))
        apply.tap()
        XCTAssertTrue(app.staticTexts["JobBillingConfirmedStatus"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["JobBillingApplySavedCrew"].exists)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Job billing - saved crew confirmed"
        capture.lifetime = .keepAlways
        add(capture)
        app.navigationBars["Field Billing"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["JobBillingAccessLink"].exists)
        let picker = app.segmentedControls["ServiceCallWorkspacePicker"]
        for _ in 0..<8 where !picker.isHittable { app.swipeDown() }
        XCTAssertTrue(picker.buttons["Overview"].isSelected)
    }

    @MainActor
    func testJobBillingReviewRecoversLostReplyWithoutAnotherApproval() throws {
        let app = openJobBillingReviewFixture(recovering: true)
        XCTAssertTrue(app.staticTexts["JobBillingSavedCrew"].label.contains("UI Test Technician"))
        XCTAssertTrue(app.staticTexts["JobBillingConfirmedStatus"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["JobBillingApplySavedCrew"].exists)
        app.buttons["JobBillingRefresh"].tap()
        XCTAssertTrue(app.staticTexts["JobBillingConfirmedStatus"].waitForExistence(timeout: 5))
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Job billing - original access recovered"
        capture.lifetime = .keepAlways
        add(capture)
        app.navigationBars["Field Billing"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openJobBillingReviewFixture(recovering: Bool) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob", "-uiTestJobBillingReview", "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingAppRoute", "scheduleAndJobs"]
        if recovering { app.launchArguments.append("-uiTestJobBillingRecovered") }
        app.launch()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 8))
        let job = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<10 where !job.isHittable { app.swipeUp() }
        XCTAssertTrue(job.waitForExistence(timeout: 3)); job.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 5))
        let picker = app.segmentedControls["ServiceCallWorkspacePicker"]
        for _ in 0..<8 where !picker.isHittable { app.swipeDown() }
        XCTAssertTrue(picker.waitForExistence(timeout: 3)); picker.buttons["Overview"].tap()
        let link = app.buttons["JobBillingAccessLink"]
        for _ in 0..<8 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 3)); link.tap()
        XCTAssertTrue(app.navigationBars["Field Billing"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    func testScheduleDeletionRetainsTheConfirmedTargetAndProtectsBilledJobs() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob", "-uiTestSeedScheduleAuthorization",
            "-uiTestIsolatedStore", UUID().uuidString, "-uiTestUpcomingDeletionTarget",
            "-GunnAirePendingAppRoute", "scheduleAndJobs"
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 8))
        let preview = app.buttons["SchedulePreview-\(unassignedScheduleServiceCallID)"]
        XCTAssertTrue(app.staticTexts["Upcoming Snapshot"].waitForExistence(timeout: 8), "Wait for schedule content, not just the navigation bar.")
        if !preview.exists { retainNavigationFailure(app, name: "Missing original schedule preview") }
        XCTAssertTrue(preview.waitForExistence(timeout: 3), "The job must also be represented in Upcoming Snapshot before deletion.")
        let unassigned = app.buttons["DeleteSchedule-\(unassignedScheduleServiceCallID)"]
        for _ in 0..<10 where !unassigned.isHittable { app.swipeUp() }
        XCTAssertTrue(unassigned.waitForExistence(timeout: 3))
        unassigned.tap()
        let confirmation = app.sheets["Delete this calendar event?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Unassigned confidential dispatch job")).firstMatch.exists)
        let dismissRegion = app.otherElements["PopoverDismissRegion"]
        XCTAssertTrue(dismissRegion.waitForExistence(timeout: 3))
        dismissRegion.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 3))
        XCTAssertTrue(unassigned.exists)
        unassigned.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Delete Event"].tap()
        XCTAssertTrue(unassigned.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground, "Deleting a schedule entry must not invalidate a retained preview and terminate the app.")
        XCTAssertTrue(preview.waitForNonExistence(timeout: 3))

        let billed = app.buttons["DeleteSchedule-\(screenshotServiceCallID)"]
        for _ in 0..<10 where !billed.isHittable { app.swipeDown() }
        XCTAssertTrue(billed.waitForExistence(timeout: 3))
        billed.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Delete Event"].tap()
        let status = app.staticTexts.matching(identifier: "ScheduleSyncStatus")
            .matching(NSPredicate(format: "label CONTAINS %@", "Cancel Job")).firstMatch
        for _ in 0..<10 where !status.isHittable { app.swipeUp() }
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertTrue(status.label.contains("Cancel Job"))
        XCTAssertTrue(app.buttons["OpenServiceCall-\(screenshotServiceCallID)"].exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Schedule - retained billed job after deletion review"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testAdminCanChooseRepairAndReplacementAsDistinctWorkTypes() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin"
        ]
        app.launch()

        let schedule = app.staticTexts["Schedule & Jobs"]
        if !schedule.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let addJob = app.buttons["AddServiceCall"]
        XCTAssertTrue(addJob.waitForExistence(timeout: 3))
        addJob.tap()
        XCTAssertTrue(app.navigationBars["New Service Call"].waitForExistence(timeout: 10))

        let typePicker = app.descendants(matching: .any)["NewServiceCallType"]
        XCTAssertTrue(typePicker.waitForExistence(timeout: 3))
        typePicker.tap()
        XCTAssertTrue(app.buttons["Repair"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Replacement"].exists)
    }

    @MainActor
    func testOfflineAppointmentSaveAcknowledgesPendingGooglePublication() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin"
        ]
        app.launch()

        let schedule = app.staticTexts["Schedule & Jobs"]
        if !schedule.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(schedule.waitForExistence(timeout: 3))
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        let addJob = app.buttons["AddServiceCall"]
        XCTAssertTrue(addJob.waitForExistence(timeout: 3))
        addJob.tap()
        XCTAssertTrue(app.navigationBars["New Service Call"].waitForExistence(timeout: 10))

        let typePicker = app.descendants(matching: .any)["NewServiceCallType"]
        XCTAssertTrue(typePicker.waitForExistence(timeout: 3))
        typePicker.tap()
        let meeting = app.buttons["Meeting"]
        XCTAssertTrue(meeting.waitForExistence(timeout: 3))
        meeting.tap()
        let title = app.textFields["Event Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.tap()
        title.typeText("Calendar acknowledgment fixture")
        app.buttons["Add"].tap()

        let saved = app.alerts["Appointment saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10), app.debugDescription)
        let local = saved.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ OR label CONTAINS %@",
            "Saved on this device", "Google Calendar has not confirmed"
        )).firstMatch
        XCTAssertTrue(local.exists, "A local save must not be presented as a confirmed Google event.")
        saved.buttons["View Schedule"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testDispatchWeekBoardOpensAsDedicatedWorkspace() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedTechnicianRoute"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let weekBoard = app.buttons["Week Board"]
        XCTAssertTrue(weekBoard.waitForExistence(timeout: 3))
        weekBoard.tap()

        XCTAssertTrue(app.navigationBars["Dispatch Week"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Drag a job to another day. Its time stays the same."].exists)
        XCTAssertTrue(app.buttons["Today"].exists)
        XCTAssertTrue(app.buttons["Done"].exists)

        let capacity = app.descendants(matching: .any)[dispatchCapacityIdentifier(for: Date())]
        XCTAssertTrue(capacity.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(capacity.label.localizedCaseInsensitiveContains("capacity"))
        XCTAssertFalse(capacity.label.localizedCaseInsensitiveContains("@gunnaire.com"))

        capacity.tap()
        XCTAssertTrue(app.navigationBars["Team Capacity"].waitForExistence(timeout: 10), app.debugDescription)
        let technicianCapacity = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'DispatchTechnicianCapacity-'")
        ).firstMatch
        XCTAssertTrue(technicianCapacity.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(technicianCapacity.label.localizedCaseInsensitiveContains("UI Test Technician"))
        XCTAssertTrue(technicianCapacity.label.localizedCaseInsensitiveContains("hours not configured"))
        XCTAssertFalse(technicianCapacity.label.localizedCaseInsensitiveContains("@gunnaire.com"))
        XCTAssertTrue(app.staticTexts["Regular hours are reduced by unavailable time. On-call remains separate, and travel time is not estimated."].exists)

        technicianCapacity.tap()
        XCTAssertTrue(app.navigationBars["Technician Day"].waitForExistence(timeout: 10), app.debugDescription)
        let technicianDay = app.descendants(matching: .any)["DispatchTechnicianDaySchedule"]
        XCTAssertTrue(technicianDay.waitForExistence(timeout: 3), app.debugDescription)
        let dayJob = app.descendants(matching: .any)["DispatchTechnicianDayJob-A1000000-0000-4000-8000-000000000002"]
        XCTAssertTrue(dayJob.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(dayJob.label.localizedCaseInsensitiveContains("Collectible HVAC service"), dayJob.label)
        XCTAssertTrue(dayJob.label.localizedCaseInsensitiveContains("outside configured hours"), dayJob.label)
        XCTAssertFalse(dayJob.label.localizedCaseInsensitiveContains("@gunnaire.com"))

        let routeDisclosure = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] 'Travel between appointments'")
        ).firstMatch
        XCTAssertTrue(routeDisclosure.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(routeDisclosure.label.localizedCaseInsensitiveContains("travel between appointments"), routeDisclosure.label)
        XCTAssertTrue(routeDisclosure.label.localizedCaseInsensitiveContains("1 scheduled leg"), routeDisclosure.label)
        routeDisclosure.tap()

        let routeLegID = "A1000000-0000-4000-8000-000000000002-A1000000-0000-4000-8000-000000000048"
        let routeTitle = app.staticTexts["Collectible HVAC service → Follow-up airflow repair"]
        for _ in 0..<3 where !routeTitle.exists {
            technicianDay.swipeUp()
        }
        XCTAssertTrue(routeTitle.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.staticTexts["1h scheduled gap"].exists)
        XCTAssertFalse(routeTitle.label.localizedCaseInsensitiveContains("@gunnaire.com"))
        XCTAssertTrue(app.buttons["DispatchTechnicianRouteEstimate-\(routeLegID)"].exists)
        XCTAssertTrue(app.buttons["DispatchTechnicianRouteOpenMaps-\(routeLegID)"].exists)
        let routeFooter = app.staticTexts.matching(
            NSPredicate(
                format: "label == %@",
                "Optional Apple Maps estimates require a connection and account for expected traffic. They are informational only and never change appointments, capacity, or promised arrival windows."
            )
        ).firstMatch
        for _ in 0..<3 where !routeFooter.exists {
            technicianDay.swipeUp()
        }
        XCTAssertTrue(routeFooter.exists)

        let dayEvidence = XCTAttachment(screenshot: app.screenshot())
        dayEvidence.name = "Technician day appointments, compact route awareness, and private-note-safe availability"
        dayEvidence.lifetime = .keepAlways
        add(dayEvidence)

        for _ in 0..<4 where !routeDisclosure.isHittable {
            technicianDay.swipeDown()
        }
        XCTAssertTrue(routeDisclosure.isHittable, app.debugDescription)
        routeDisclosure.tap()
        technicianDay.swipeDown()
        let editableDayJob = app.descendants(matching: .any)["DispatchTechnicianDayJob-A1000000-0000-4000-8000-000000000002"]
        XCTAssertTrue(editableDayJob.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(editableDayJob.isHittable, app.debugDescription)
        editableDayJob.tap()
        XCTAssertTrue(app.navigationBars["Edit Service Call"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Technician Day"].waitForExistence(timeout: 10))
        let teamCapacityBack = app.navigationBars["Technician Day"].buttons["Team Capacity"]
        XCTAssertTrue(teamCapacityBack.waitForExistence(timeout: 2), app.debugDescription)
        teamCapacityBack.tap()
        XCTAssertTrue(app.navigationBars["Team Capacity"].waitForExistence(timeout: 10))
        app.buttons["DispatchCapacityDetailDone"].tap()
        XCTAssertTrue(app.navigationBars["Dispatch Week"].waitForExistence(timeout: 10))

        let seededJob = app.descendants(matching: .any)["DispatchJobCard-A1000000-0000-4000-8000-000000000002"]
        XCTAssertTrue(seededJob.waitForExistence(timeout: 3))
        seededJob.tap()
        XCTAssertTrue(app.navigationBars["Edit Service Call"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Dispatch Week"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testDispatchWeekBoardRequiresReasonBeforeOverridingCrewConflict() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let weekBoard = app.buttons["Week Board"]
        XCTAssertTrue(weekBoard.waitForExistence(timeout: 3))
        weekBoard.tap()
        XCTAssertTrue(app.navigationBars["Dispatch Week"].waitForExistence(timeout: 10))

        let moveMenu = app.buttons["Move UI Test Collectible Customer"].firstMatch
        XCTAssertTrue(moveMenu.waitForExistence(timeout: 3))
        moveMenu.tap()

        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
        let tomorrowLabel = tomorrow.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        let tomorrowMove = app.buttons[tomorrowLabel]
        XCTAssertTrue(tomorrowMove.waitForExistence(timeout: 3))
        tomorrowMove.tap()

        XCTAssertTrue(app.navigationBars["Override Conflict"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Scheduling Conflict"].exists)
        let confirm = app.buttons["ConfirmDispatchConflictOverride"]
        XCTAssertTrue(confirm.exists)
        XCTAssertFalse(confirm.isEnabled)
        let blockedMove = XCTAttachment(screenshot: app.screenshot())
        blockedMove.name = "Dispatch conflict requires reason"
        blockedMove.lifetime = .keepAlways
        add(blockedMove)

        let reason = app.textViews["DispatchConflictOverrideReason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 3))
        reason.tap()
        reason.typeText("Emergency callback requires the assigned lead technician.")
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()

        XCTAssertTrue(app.navigationBars["Dispatch Week"].waitForExistence(timeout: 10))
        let success = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "documented conflict override")
        ).firstMatch
        XCTAssertTrue(success.waitForExistence(timeout: 3))
        let completedOverride = XCTAttachment(screenshot: app.screenshot())
        completedOverride.name = "Dispatch conflict override completed"
        completedOverride.lifetime = .keepAlways
        add(completedOverride)
    }

    @MainActor
    func testScheduleCollectionActionOpensInvoiceCloseout() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let collect = app.buttons["Collect"].firstMatch
        for _ in 0..<5 {
            if collect.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(collect.waitForExistence(timeout: 3))
        collect.tap()

        XCTAssertTrue(app.navigationBars["Finalize Invoice"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer"].exists)
        XCTAssertTrue(app.staticTexts["Balance due: $189.00"].exists)
    }

    @MainActor
    func testScheduleCloseoutHandoffKeepsBillingOneTapAway() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<5 {
            if documentation.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.exists)
        XCTAssertTrue(stagePicker.buttons["Closeout"].isSelected)
        XCTAssertFalse(app.staticTexts["Documentation Builder"].exists)
        XCTAssertFalse(app.staticTexts["Technical Service Report"].exists)

        stagePicker.buttons["Billing"].tap()
        XCTAssertTrue(stagePicker.buttons["Billing"].isSelected)
        XCTAssertTrue(app.staticTexts["Documentation Builder"].waitForExistence(timeout: 3))

        let paymentTerms = app.descendants(matching: .any)["InvoicePaymentTerms"]
        for _ in 0..<6 where !paymentTerms.exists || !paymentTerms.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(paymentTerms.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Due Date"].waitForExistence(timeout: 3))
        let dueDateExplanation = app.staticTexts[
            "The same due date drives customer documents, overdue queues, reminders, and QuickBooks."
        ]
        for _ in 0..<4 where !dueDateExplanation.exists {
            app.swipeUp()
        }
        XCTAssertTrue(
            dueDateExplanation.waitForExistence(timeout: 3)
        )
    }

    @MainActor
    func testJobPhotoCanOpenCopyPreservingMarkup() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPhotoMarkup"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Files"].tap()

        let attachmentGroup = app.buttons["Diagnostic Photo, 1"]
        for _ in 0..<12 where !attachmentGroup.exists || !attachmentGroup.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(attachmentGroup.waitForExistence(timeout: 3))
        attachmentGroup.tap()

        let annotate = app.buttons["AnnotateAttachment-A1000000-0000-4000-8000-000000000050"]
        for _ in 0..<4 where !annotate.exists || !annotate.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(annotate.waitForExistence(timeout: 3))
        XCTAssertEqual(annotate.label, "Annotate")
        annotate.tap()

        let previewNavigationBar = app.navigationBars.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "UI-Diagnostic-Photo")
        ).firstMatch
        XCTAssertTrue(previewNavigationBar.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        let markup = app.switches["QLOverlayMarkupButtonAccessibilityIdentifier"]
        XCTAssertTrue(markup.waitForExistence(timeout: 5))
        markup.tap()
        let markupCanvas = app.descendants(matching: .any)[
            "QLMarkupImageItemViewControllerMarkupImageViewAccessibilityIdentifier"
        ]
        XCTAssertTrue(markupCanvas.waitForExistence(timeout: 5))

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Copy-preserving job photo markup"
        attachment.lifetime = .keepAlways
        add(attachment)

        let strokeStart = markupCanvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.55))
        let strokeEnd = markupCanvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.55))
        strokeStart.press(forDuration: 0.2, thenDragTo: strokeEnd)
        markup.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 8))
        let updatedGroup = app.buttons["Diagnostic Photo, 2"]
        for _ in 0..<10 where !updatedGroup.exists || !updatedGroup.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(updatedGroup.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UI-Diagnostic-Photo.png"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts[
                "Annotated copy of UI-Diagnostic-Photo.png — Control-board wiring before repair"
            ].waitForExistence(timeout: 5)
        )
    }

    @MainActor
    func testJobCloseoutNextActionOpensTheRequiredWorkflowStage() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<5 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        XCTAssertEqual(documentation.label, "Closeout")

        let scheduleEvidence = XCTAttachment(screenshot: app.screenshot())
        scheduleEvidence.name = "Schedule next closeout action without blocker overload"
        scheduleEvidence.lifetime = .keepAlways
        add(scheduleEvidence)

        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        XCTAssertTrue(stagePicker.buttons["Closeout"].isSelected)

        let nextAction = app.buttons["JobCloseoutNextAction"]
        XCTAssertTrue(nextAction.waitForExistence(timeout: 3))
        XCTAssertTrue(nextAction.label.localizedCaseInsensitiveContains("complete technical report"))
        nextAction.tap()

        XCTAssertTrue(stagePicker.buttons["Work"].isSelected)
        XCTAssertTrue(app.staticTexts["Technical HVAC Report"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testJobCloseoutShowsCompactTimeAndMaterialRecoveryStatus() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedInventoryJob",
            "-uiTestSeedOpenJobTime"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Closeout"].tap()

        let timeStatus = app.staticTexts["JobTimeCloseoutStatus"]
        let materialStatus = app.staticTexts["JobMaterialCloseoutStatus"]
        for _ in 0..<10 where !timeStatus.exists || !materialStatus.exists {
            app.swipeUp()
        }
        XCTAssertTrue(timeStatus.waitForExistence(timeout: 3))
        XCTAssertTrue(timeStatus.label.localizedCaseInsensitiveContains("1 job timer still running"))
        XCTAssertTrue(materialStatus.waitForExistence(timeout: 3))
        XCTAssertTrue(materialStatus.label.localizedCaseInsensitiveContains("material record"))
        XCTAssertTrue(materialStatus.label.localizedCaseInsensitiveContains("billing"))
    }

    @MainActor
    func testFieldFormDraftSurvivesTerminationAndCompletesOnlyOnce() throws {
        let app = fieldFormDraftApp()
        app.launch(); openFieldFormDraftJob(app)
        openFixtureFieldForm(app, resume: false)
        let reading = fieldFormReading(app)
        XCTAssertTrue(waitForHittable(reading)); reading.tap(); reading.typeText("82.5 degrees — original reading")
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormDraftSaved"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch(); openFieldFormDraftJob(app); openFixtureFieldForm(app, resume: true)
        XCTAssertEqual(reading.value as? String, "82.5 degrees — original reading")
        app.buttons["SaveCompletedFieldForm"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormDraftIssue"].waitForExistence(timeout: 3))
        confirmFieldFormSafety(app)
        app.buttons["SaveCompletedFieldForm"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormCompletionSaved"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["ViewCompletedDraftForm"].exists)
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Recovered field readings complete with original answers and a natural saved-form handoff"
        evidence.lifetime = .keepAlways; add(evidence)
        app.buttons["ViewCompletedDraftForm"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "82.5 degrees — original reading")).firstMatch.waitForExistence(timeout: 3))
        app.terminate(); app.launch(); openFieldFormDraftJob(app)
        assertOneCompletedDraftForm(app)
    }

    @MainActor
    func testFieldFormLostCompletionAcknowledgementRecoversWithoutAnotherCopy() throws {
        let app = fieldFormDraftApp()
        app.launchArguments.append("-uiTestFieldFormAcknowledgementFailure")
        app.launch(); openFieldFormDraftJob(app); openFixtureFieldForm(app, resume: false)
        let reading = fieldFormReading(app)
        XCTAssertTrue(waitForHittable(reading)); reading.tap(); reading.typeText("Original interrupted reading")
        confirmFieldFormSafety(app)
        app.buttons["SaveCompletedFieldForm"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormDraftIssue"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["SaveCompletedFieldForm"].label, "Finish saving")
        XCTAssertFalse(app.buttons["DiscardFieldFormDraft"].exists)
        app.terminate(); app.launchArguments.removeAll { $0 == "-uiTestFieldFormAcknowledgementFailure" }
        app.launch(); openFieldFormDraftJob(app); openFixtureFieldForm(app, resume: true)
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormCompletionSaved"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Original interrupted reading"].exists)
        app.buttons["CloseFieldFormDraft"].tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        assertOneCompletedDraftForm(app)
    }

    @MainActor
    func testRetiredFieldFormDraftKeepsOriginalAnswersUntilExplicitDiscard() throws {
        let app = fieldFormDraftApp()
        app.launch(); openFieldFormDraftJob(app); openFixtureFieldForm(app, resume: false)
        let reading = fieldFormReading(app)
        XCTAssertTrue(waitForHittable(reading)); reading.tap(); reading.typeText("Keep this original equipment reading")
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormDraftSaved"].waitForExistence(timeout: 5))
        app.terminate(); app.launchArguments.append("-uiTestRetireDraftForm")
        app.launch(); openFieldFormDraftJob(app); openFixtureFieldForm(app, resume: true)
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormDraftIssue"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Keep this original equipment reading"].exists)
        XCTAssertFalse(app.buttons["SaveCompletedFieldForm"].isEnabled)
        app.buttons["DiscardFieldFormDraft"].tap()
        let discard = app.buttons["Discard draft"]
        XCTAssertTrue(waitForHittable(discard)); discard.tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        app.terminate(); app.launch(); openFieldFormDraftJob(app)
        XCTAssertFalse(app.buttons["ResumeFieldFormDraft-F0F00000-0000-4000-8000-000000000201"].exists)
        XCTAssertFalse(app.buttons["OpenSavedFieldForms-\(screenshotServiceCallID)"].exists)
    }

    /// A job can arrive from CloudKit before its customer does
    /// (`ServiceCall.customer` is an implicitly unwrapped relationship). The
    /// schedule must stay usable and the job must open without ending the app.
    @MainActor
    func testScheduleOpensAJobWhoseCustomerIsStillSyncing() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob", "-uiTestDocumentationJobPending"]
        app.launch()
        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground, "Schedule ended the app while a job's customer was missing")
        let job = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !job.exists || !job.isHittable {
            app.swipeUp()
            XCTAssertEqual(app.state, .runningForeground, "Scrolling Schedule ended the app while a job's customer was missing")
        }
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Schedule with a job whose customer is still syncing"
        evidence.lifetime = .keepAlways; add(evidence)
        XCTAssertTrue(waitForHittable(job)); job.tap()
        XCTAssertTrue(app.descendants(matching: .any)["ServiceCallCustomerSyncing"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground, "Opening the job ended the app while its customer was missing")
    }

    /// Reported path: Schedule → open the scheduled job → Work → the first
    /// required form, HVAC Safety Check. The editor is pushed onto Schedule's
    /// own stack inside the split view; it must open, keep an answer, and
    /// return to the same job without ending the app.
    @MainActor
    func testScheduledJobOpensHVACSafetyCheckAndReturnsToTheJob() throws {
        let app = fieldFormDraftApp()
        app.launch()
        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 3))
        let job = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !job.exists || !job.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(job)); job.tap()
        let workspace = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        workspace.buttons["Work"].tap()
        let safetyCheck = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "OpenFieldForm-", "HVAC Safety Check"
        )).firstMatch
        for _ in 0..<14 where !safetyCheck.exists || !safetyCheck.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(safetyCheck)); safetyCheck.tap()
        assertHVACSafetyCheckOpensAndKeepsAnAnswer(app)
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The same first form from the Job Documentation workspace, using the
    /// starter template a real install or service job receives.
    @MainActor
    func testJobDocumentationOpensHVACSafetyCheckAndReturnsToTheJob() throws {
        let app = fieldFormDraftApp()
        app.launch(); openFieldFormDraftJob(app)
        let safetyCheck = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "CompleteRequiredFieldForm-", "HVAC Safety Check"
        )).firstMatch
        for _ in 0..<14 where !safetyCheck.exists || !safetyCheck.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(safetyCheck)); safetyCheck.tap()
        assertHVACSafetyCheckOpensAndKeepsAnAnswer(app)
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor private func assertHVACSafetyCheckOpensAndKeepsAnAnswer(_ app: XCUIApplication) {
        let close = app.buttons["CloseFieldFormDraft"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.staticTexts["Electrical disconnect inspected"].waitForExistence(timeout: 5))
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "HVAC Safety Check editor opened from the job"
        evidence.lifetime = .keepAlways; add(evidence)
        let row = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "FieldFormAnswer-")).firstMatch
        XCTAssertTrue(waitForHittable(row))
        let control = row.switches.firstMatch
        XCTAssertTrue(waitForHittable(control)); control.tap()
        XCTAssertEqual(row.value as? String, "1")
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormDraftSaved"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForHittable(close)); close.tap()
    }

    @MainActor private func fieldFormDraftApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob", "-uiTestIsolatedStore", UUID().uuidString, "-uiTestFieldFormDrafts"]
        return app
    }

    @MainActor private func fieldFormReading(_ app: XCUIApplication) -> XCUIElement {
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Field form editor before entering the original reading"
        evidence.lifetime = .keepAlways; add(evidence)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "Field form input accessibility tree"; tree.lifetime = .keepAlways; add(tree)
        return app.descendants(matching: .any).matching(identifier: "FieldFormAnswer-F0F00000-0000-4000-8000-000000000202").firstMatch
    }

    @MainActor private func confirmFieldFormSafety(_ app: XCUIApplication) {
        let row = app.switches["FieldFormAnswer-F0F00000-0000-4000-8000-000000000203"]
        XCTAssertTrue(waitForHittable(row))
        // SwiftUI exposes the labeled row as a switch containing the actual
        // native control. The row's blank center is not the switch hit target.
        let control = row.switches.firstMatch
        XCTAssertTrue(waitForHittable(control)); control.tap()
        XCTAssertEqual(row.value as? String, "1")
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormDraftSaved"].exists)
    }

    @MainActor private func openFieldFormDraftJob(_ app: XCUIApplication) {
        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        let documentation = app.buttons["OpenDocumentation-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !documentation.exists || !documentation.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(documentation)); documentation.tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        app.segmentedControls["JobDocumentationStagePicker"].buttons["Work"].tap()
    }

    @MainActor private func openFixtureFieldForm(_ app: XCUIApplication, resume: Bool) {
        let prefix = resume ? "ResumeFieldFormDraft-" : "CompleteRequiredFieldForm-"
        let link = app.buttons[prefix + "F0F00000-0000-4000-8000-000000000201"]
        for _ in 0..<14 where !link.exists || !link.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(link)); link.tap()
        XCTAssertTrue(app.buttons["CloseFieldFormDraft"].waitForExistence(timeout: 5))
    }

    @MainActor private func assertOneCompletedDraftForm(_ app: XCUIApplication) {
        let saved = app.buttons["OpenSavedFieldForms-\(screenshotServiceCallID)"]
        for _ in 0..<14 where !saved.exists || !saved.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(saved)); XCTAssertEqual(saved.label, "Saved forms (1)")
        saved.tap(); XCTAssertTrue(app.navigationBars["Saved Forms"].waitForExistence(timeout: 10))
        let originals = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "SavedFieldFormResponse-"))
        XCTAssertEqual(originals.count, 1)
    }

    @MainActor
    func testJobWorkStageSurfacesRequiredFieldFormsWithoutOverloadingTheWorkspace() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<5 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Work"].tap()

        let readiness = app.descendants(matching: .any)["JobFieldFormsReadiness"]
        for _ in 0..<10 {
            if readiness.exists && readiness.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(readiness.waitForExistence(timeout: 3))
        XCTAssertTrue(readiness.label.localizedCaseInsensitiveContains("0/2 required forms complete"))
        let safetyCheck = app.staticTexts["Complete HVAC Safety Check"]
        for _ in 0..<3 where !safetyCheck.exists {
            app.swipeUp()
        }
        XCTAssertTrue(safetyCheck.exists)
        let serviceDiagnostic = app.staticTexts["Complete Service Diagnostic"]
        for _ in 0..<3 where !serviceDiagnostic.exists {
            app.swipeUp()
        }
        XCTAssertTrue(
            serviceDiagnostic.exists,
            "The second required form was not present in the current iPad accessibility viewport."
        )
        // Both starter forms for a service job are required and listed above, so
        // no empty group is offered, and no other job type's form appears.
        let unexpected = app.staticTexts.matching(NSPredicate(
            format: "label == %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
            "Other and completed forms", "Repair Completion", "Replacement Commissioning", "Install Start-Up"
        ))
        let workEvidence = XCTAttachment(screenshot: app.screenshot())
        workEvidence.name = "Required service forms in the job work stage"
        workEvidence.lifetime = .keepAlways
        add(workEvidence)
        // Rows load as they scroll into view, so look at each position.
        for _ in 0..<3 {
            XCTAssertEqual(unexpected.count, 0)
            app.swipeUp()
        }
        XCTAssertEqual(unexpected.count, 0)
    }

    @MainActor
    func testSavedFieldFormHistoryRetainsOriginalRevisionAndExplainsUnreadableRecords() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedCollectibleJob",
            "-uiTestIsolatedStore", UUID().uuidString, "-uiTestFieldFormHistory"
        ]
        app.launch()
        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        let documentation = app.buttons["OpenDocumentation-\(screenshotServiceCallID)"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(documentation))
        documentation.tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        app.segmentedControls["JobDocumentationStagePicker"].buttons["Work"].tap()
        let savedForms = app.buttons["OpenSavedFieldForms-\(screenshotServiceCallID)"]
        for _ in 0..<12 where !savedForms.exists || !savedForms.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(savedForms))
        XCTAssertEqual(savedForms.label, "Saved forms (2)")
        savedForms.tap()
        XCTAssertTrue(app.navigationBars["Saved Forms"].waitForExistence(timeout: 10))
        let valid = app.buttons["SavedFieldFormResponse-F0F00000-0000-4000-8000-000000000003"]
        let invalid = app.buttons["SavedFieldFormResponse-F0F00000-0000-4000-8000-000000000004"]
        XCTAssertTrue(valid.exists)
        XCTAssertTrue(invalid.exists)
        XCTAssertFalse(app.buttons["SavedFieldFormResponse-F0F00000-0000-4000-8000-000000000005"].exists)
        XCTAssertFalse(app.staticTexts["Another visit's private form"].exists)
        invalid.tap()
        XCTAssertTrue(app.descendants(matching: .any)["FieldFormHistoryNeedsReview"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["FieldFormUnreadableAnswers"].exists)
        XCTAssertFalse(app.buttons["ShareCompletedFieldFormPDF"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["FieldFormExportIssue"].exists,
                       "An already explained review state should not repeat as a second error banner.")
        XCTAssertFalse(app.staticTexts["New coil inspection"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\"version\":99")).firstMatch.exists)
        let reviewEvidence = XCTAttachment(screenshot: app.screenshot())
        reviewEvidence.name = "Saved form needs review without exposing raw data or creating a completion PDF"
        reviewEvidence.lifetime = .keepAlways
        add(reviewEvidence)
        app.navigationBars["Equipment condition"].buttons["Saved Forms"].tap()
        XCTAssertTrue(app.navigationBars["Saved Forms"].waitForExistence(timeout: 10))
        valid.tap()
        let original = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Original drain condition")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 3))
        XCTAssertTrue(original.label.contains("Pass"))
        XCTAssertFalse(app.staticTexts["New coil inspection"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["FieldFormHistoryNeedsReview"].exists)
        XCTAssertTrue(app.buttons["ShareCompletedFieldFormPDF"].waitForExistence(timeout: 5))
        let originalEvidence = XCTAttachment(screenshot: app.screenshot())
        originalEvidence.name = "Original saved form retains retired question and answer after revision"
        originalEvidence.lifetime = .keepAlways
        add(originalEvidence)
        app.navigationBars["Equipment condition"].buttons["Saved Forms"].tap()
        XCTAssertTrue(valid.exists && invalid.exists)
        app.navigationBars["Saved Forms"].buttons["Job Documentation"].tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        XCTAssertTrue(savedForms.exists)
        XCTAssertEqual(savedForms.label, "Saved forms (2)")
    }

    @MainActor
    func testPendingEstimateRequiresTraceableCustomerApprovalEvidence() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPendingEstimate"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let approval = app.buttons["Record Customer Approval"]
        for _ in 0..<10 {
            if approval.exists && approval.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(approval.waitForExistence(timeout: 3))
        approval.tap()

        XCTAssertTrue(app.navigationBars["Customer Approval"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Customer"].exists)
        XCTAssertTrue(app.staticTexts["Total"].exists)
        XCTAssertFalse(app.buttons["Approve"].isEnabled)

        app.buttons["EstimateApprovalMethodPicker"].tap()
        app.buttons["Email approval"].tap()
        let reference = app.textFields["Email subject, message ID, or brief note"]
        XCTAssertTrue(reference.waitForExistence(timeout: 2))
        reference.tap()
        reference.typeText("Approved by reply to estimate email")
        app.typeKey(.escape, modifierFlags: [])
        let confirmation = app.switches["Customer reviewed the scope, total price, and terms"]
        confirmation.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        // Simulator text-entry focus can occasionally consume the first
        // synthesized switch event even after Escape. On a slow hosted runner
        // a tap that did land can also take seconds to show, and a blind
        // second tap then turns the switch back off. So wait long enough to
        // see a late first tap, and tap again only while it still reads off.
        var confirmationAttempts = 1
        while confirmation.value as? String != "1" && confirmationAttempts < 3 {
            let selected = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == '1'"),
                object: confirmation
            )
            if XCTWaiter.wait(for: [selected], timeout: 5) == .completed { break }
            confirmation.tap()
            confirmationAttempts += 1
        }
        let confirmationSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == '1'"),
            object: confirmation
        )
        XCTAssertEqual(XCTWaiter.wait(for: [confirmationSelected], timeout: 5), .completed)
        let approveButton = app.buttons["Approve"]
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"),
            object: approveButton
        )
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 3), .completed)
        approveButton.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Method: Email approval"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testJobBillingSharesOnlyTheExactPendingEstimateInCustomerPortal() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPendingEstimate"
        ]
        app.launchEnvironment["GUNNAIRE_BACKEND_BASE_URL"] = "https://portal-test.example.invalid"
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "google-id-token"
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let job = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !job.exists || !job.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(job.waitForExistence(timeout: 3))
        XCTAssertTrue(job.isHittable)
        job.tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        let workspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Billing"].tap()

        let sharePortal = app.buttons["Share Customer Portal"]
        for _ in 0..<14 where !sharePortal.exists || !sharePortal.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(sharePortal.waitForExistence(timeout: 3))
        XCTAssertTrue(sharePortal.isHittable)
        sharePortal.tap()

        XCTAssertTrue(app.navigationBars["Customer Portal"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Estimate Approval"].exists)
        XCTAssertTrue(app.staticTexts["Estimate"].exists)
        let amount = app.staticTexts["PortalEstimateAmount"]
        XCTAssertTrue(amount.exists)
        XCTAssertEqual(amount.label, "$425.00")
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'exact amount and line-item revision'")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["Create Link"].exists)
    }

    @MainActor
    func testEligibleEstimatePresentsSecureProviderHostedFinancingHandoff() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPendingEstimate",
            "-uiTestCustomerFinancingReady"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let moreActions = app.buttons["EstimateMoreActions"]
        for _ in 0..<10 {
            if moreActions.exists && moreActions.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(moreActions.waitForExistence(timeout: 3))
        moreActions.tap()

        let financing = app.buttons["Offer Customer Financing"]
        XCTAssertTrue(financing.waitForExistence(timeout: 3))
        financing.tap()

        XCTAssertTrue(app.navigationBars["Customer Financing"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["CustomerFinancingProvider"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["CustomerFinancingProvider"].label.contains("Approved HVAC Finance"))
        XCTAssertTrue(app.staticTexts["CustomerFinancingEstimateTotal"].label.contains("$425.00"))
        XCTAssertTrue(app.staticTexts["CustomerFinancingProviderHost"].label.contains("finance.example.com"))
        let privacyBoundary = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'does not collect or store applicant'")
        ).firstMatch
        XCTAssertTrue(privacyBoundary.exists)
        XCTAssertTrue(app.buttons["OpenCustomerFinancingApplication"].isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testAcceptedStandaloneEstimateCreatesOneScheduledWorkOrderAndHandsOffToDispatch() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedAcceptedStandaloneEstimate"
        ]
        app.launch()

        let estimates = app.staticTexts["Estimates"]
        if !estimates.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(estimates.waitForExistence(timeout: 3))
        estimates.tap()
        XCTAssertTrue(app.navigationBars["Estimates"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Accepted Estimates"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Choose the work type and appointment time to create an unassigned work order."].exists)

        let scheduleWork = app.buttons["Schedule Work"]
        for _ in 0..<6 {
            if scheduleWork.exists && scheduleWork.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(scheduleWork.waitForExistence(timeout: 3))
        scheduleWork.tap()

        XCTAssertTrue(app.navigationBars["Schedule Approved Work"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Approved Scope"].exists)
        let unassignedGuidance = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'The work order starts unassigned'")
        ).firstMatch
        XCTAssertTrue(unassignedGuidance.exists)
        let createWorkOrder = app.buttons["Create Work Order"]
        XCTAssertTrue(createWorkOrder.isEnabled)
        createWorkOrder.tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["ServiceCallJobBrief"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Customer: UI Test Collectible Customer"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Technician: Unassigned"].waitForExistence(timeout: 3))
        let jobBriefEvidence = XCTAttachment(screenshot: app.screenshot())
        jobBriefEvidence.name = "Compact Job Brief"
        jobBriefEvidence.lifetime = .keepAlways
        add(jobBriefEvidence)
        let workspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Overview"].tap()
        let propertyName = app.staticTexts["Primary Service Location"]
        for _ in 0..<4 {
            if propertyName.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(propertyName.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["100 Test Air Way"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testAssignedTechnicianAddsInvoiceItemAndUpdatesExistingInvoice() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        XCTAssertTrue(stagePicker.buttons["Billing"].isSelected)
        XCTAssertFalse(app.buttons["Create Invoice"].exists)
        let diagnosticLine = app.staticTexts["HVAC Diagnostic Service"]
        for _ in 0..<6 where !diagnosticLine.exists {
            app.swipeUp()
        }
        XCTAssertTrue(diagnosticLine.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["DocumentDiscountAction"].exists)

        let servicedSystemPicker = app.descendants(matching: .any)["LineEquipmentPicker-\(catalogItemID)"]
        XCTAssertTrue(servicedSystemPicker.waitForExistence(timeout: 3))
        let servicedSystemContext = "\(servicedSystemPicker.label) \(servicedSystemPicker.value ?? "")"
        XCTAssertTrue(servicedSystemContext.contains("Test Heat Pump"))

        let addLineItems = app.buttons["Add Line Items"]
        XCTAssertTrue(addLineItems.exists)
        let createNewItem = app.buttons["Create New Item"]
        XCTAssertTrue(createNewItem.exists)
        createNewItem.tap()

        XCTAssertTrue(app.navigationBars["Create Item"].waitForExistence(timeout: 10))
        let itemName = app.textFields["Item name"]
        XCTAssertTrue(itemName.exists)
        itemName.tap()
        itemName.typeText("UI Test Added Repair")
        let salesPrice = app.textFields["Sales price (optional)"]
        XCTAssertTrue(salesPrice.exists)
        salesPrice.tap()
        salesPrice.typeText("100")
        let saveItem = app.navigationBars["Create Item"].buttons["Save"]
        XCTAssertTrue(saveItem.waitForExistence(timeout: 3))
        XCTAssertTrue(saveItem.isEnabled)
        XCTAssertFalse(saveItem.frame.isEmpty)
        saveItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if app.navigationBars["Create Item"].exists {
            // iPad's decimal keyboard can consume the first toolbar tap solely
            // to resign focus. The second tap activates the still-visible Save.
            saveItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["UI Test Added Repair"].waitForExistence(timeout: 3))
        let catalogState = app.staticTexts.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "CatalogSyncState-")
        ).firstMatch
        XCTAssertTrue(catalogState.waitForExistence(timeout: 3))
        XCTAssertEqual(catalogState.label, "Admin pricebook review")
        let removeAddedRepair = app.buttons.matching(
            NSPredicate(format: "label == %@", "Remove UI Test Added Repair from invoice")
        ).firstMatch
        XCTAssertTrue(removeAddedRepair.waitForExistence(timeout: 3))
        XCTAssertTrue(removeAddedRepair.identifier.hasPrefix("RemoveBillingLine-"))
        XCTAssertTrue(removeAddedRepair.isHittable)
        XCTAssertGreaterThanOrEqual(removeAddedRepair.frame.width, 44)
        XCTAssertGreaterThanOrEqual(removeAddedRepair.frame.height, 44)
        let updateInvoice = app.buttons["Update Invoice"]
        for _ in 0..<5 {
            if updateInvoice.exists && updateInvoice.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(updateInvoice.waitForExistence(timeout: 3))
        XCTAssertTrue(updateInvoice.isEnabled)
        updateInvoice.tap()

        XCTAssertTrue(app.staticTexts["QuickBooks update pending"].waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.staticTexts["Saved locally. Open this document in your verified business workspace and use Sync Saved Document when online."].exists
        )
        XCTAssertTrue(app.buttons["Update Invoice"].exists)
    }

    @MainActor
    func testUnreadableSavedInvoiceKeepsOriginalAndExplainsReviewInJobBilling() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician", "-uiTestSeedCollectibleJob", "-uiTestUnreadableBillingSnapshot"]
        app.launch()
        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable { app.swipeUp() }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3)); XCTAssertTrue(documentation.isHittable)
        documentation.tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let picker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3)); XCTAssertTrue(picker.buttons["Billing"].isSelected)
        let issue = app.staticTexts["SavedBillingLinesNeedReview"]
        for _ in 0..<8 where !issue.exists || !issue.isHittable { app.swipeUp() }
        XCTAssertTrue(issue.waitForExistence(timeout: 3)); XCTAssertTrue(issue.isHittable)
        XCTAssertTrue(issue.label.contains("original document has not changed"))
        XCTAssertTrue(app.buttons["Replace All Saved Lines"].exists)
        XCTAssertEqual(app.staticTexts["SavedDocumentTotal"].label, "$189.00")
        XCTAssertFalse(app.staticTexts["DocumentNetSubtotal"].exists)
        XCTAssertFalse(app.staticTexts["QuickBooks update pending"].exists)
        XCTAssertFalse(app.buttons["Add Line Items"].exists)
        XCTAssertFalse(app.buttons["Create New Item"].exists)
        let frame = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        frame.name = "Unreadable saved invoice retained with ordinary job-billing review"; frame.lifetime = .keepAlways; add(frame)
        let update = app.buttons["Update Invoice"]
        for _ in 0..<8 where !update.exists || !update.isHittable { app.swipeUp() }
        XCTAssertTrue(update.waitForExistence(timeout: 3)); XCTAssertFalse(update.isEnabled)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\"version\":999")).firstMatch.exists)
        let replace = app.buttons["Replace All Saved Lines"]
        for _ in 0..<8 where !replace.isHittable { app.swipeDown() }
        XCTAssertTrue(replace.isHittable); replace.tap()
        let addLines = app.buttons["Add Line Items"]
        XCTAssertTrue(addLines.waitForExistence(timeout: 3)); XCTAssertTrue(addLines.isEnabled)
        XCTAssertFalse(issue.exists)
        XCTAssertFalse(update.isEnabled)
        let back = app.navigationBars["Job Documentation"].buttons.firstMatch
        XCTAssertTrue(back.isHittable); back.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        for _ in 0..<8 where !documentation.exists || !documentation.isHittable { app.swipeUp() }
        XCTAssertTrue(documentation.isHittable); documentation.tap()
        for _ in 0..<8 where !issue.exists || !issue.isHittable { app.swipeUp() }
        XCTAssertTrue(issue.waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["SavedDocumentTotal"].label, "$189.00")
        XCTAssertFalse(app.staticTexts["DocumentNetSubtotal"].exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testFieldBillingKeepsProviderControlsOutOfDocumentScopedDraftFlow() throws {
        let app = XCUIApplication()
        let draftName = "Scoped Draft \(UUID().uuidString.prefix(8))"
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestForceQuickBooksConnected"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 where !documentation.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(documentation))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Sync Catalog"].exists)
        XCTAssertEqual(
            app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Publish ' AND label ENDSWITH ' Pending'")
            ).count,
            0
        )

        let createNewItem = app.buttons["Create New Item"]
        for _ in 0..<6 where !createNewItem.exists || !createNewItem.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(createNewItem.waitForExistence(timeout: 3))
        XCTAssertTrue(createNewItem.isHittable)
        createNewItem.tap()

        XCTAssertTrue(app.navigationBars["Create Item"].waitForExistence(timeout: 10))
        let itemName = app.textFields["Item name"]
        XCTAssertTrue(itemName.waitForExistence(timeout: 3))
        replaceText(in: itemName, with: draftName)
        let hideKeyboard = app.buttons["Hide keyboard"]
        if hideKeyboard.waitForExistence(timeout: 2) {
            if waitForHittable(hideKeyboard, timeout: 10) {
                hideKeyboard.tap()
            }
        }
        let saveItem = app.buttons["Save"]
        XCTAssertTrue(waitForHittable(saveItem))
        saveItem.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let draft = app.staticTexts[draftName]
        for _ in 0..<6 where !draft.exists {
            app.swipeUp()
        }
        XCTAssertTrue(draft.waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "CatalogSyncState-", "Admin pricebook review")
            ).firstMatch.exists
        )
        let removeDraft = app.buttons.matching(
            NSPredicate(format: "label == %@", "Remove \(draftName) from invoice")
        ).firstMatch
        XCTAssertTrue(waitForHittable(removeDraft))
        removeDraft.tap()

        let addLineItems = app.buttons["Add Line Items"]
        for _ in 0..<6 where !addLineItems.exists || !addLineItems.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(addLineItems.waitForExistence(timeout: 3))
        XCTAssertTrue(addLineItems.isHittable)
        addLineItems.tap()
        XCTAssertTrue(app.navigationBars["Select Items"].waitForExistence(timeout: 10))
        let scopedDraft = app.staticTexts[draftName]
        XCTAssertTrue(scopedDraft.waitForExistence(timeout: 3))
        scopedDraft.tap()
        XCTAssertTrue(app.staticTexts["2 lines selected"].waitForExistence(timeout: 3))
        app.buttons["Done"].tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        XCTAssertTrue(
            app.buttons.matching(
                NSPredicate(format: "label == %@", "Remove \(draftName) from invoice")
            ).firstMatch.waitForExistence(timeout: 3)
        )
    }

    @MainActor
    func testAssignedTechnicianSelectsFlatRatePackageWithServicedSystemContext() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedServicePackage"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let addLineItems = app.buttons["Add Line Items"]
        for _ in 0..<6 where !addLineItems.exists || !addLineItems.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(addLineItems.waitForExistence(timeout: 3))
        XCTAssertTrue(addLineItems.isHittable)
        addLineItems.tap()

        XCTAssertTrue(app.navigationBars["Select Items"].waitForExistence(timeout: 10))
        let packageName = app.staticTexts["Cooling Tune-Up Package"]
        XCTAssertTrue(packageName.waitForExistence(timeout: 3))
        let packageDefinition = app.staticTexts["ItemAssemblyContext-\(servicePackageItemID)"]
        XCTAssertTrue(packageDefinition.waitForExistence(timeout: 3))
        XCTAssertTrue(packageDefinition.label.contains("Flat Rate package • 2 included"))
        packageName.tap()
        XCTAssertTrue(app.staticTexts["2 lines selected"].waitForExistence(timeout: 3))
        app.buttons["Done"].tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let packageContext = app.staticTexts["SelectedAssemblyContext-\(servicePackageItemID)"]
        for _ in 0..<4 {
            if packageContext.exists && packageContext.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(packageContext.waitForExistence(timeout: 3))
        XCTAssertTrue(packageContext.label.contains("Flat-rate package"))

        let servicedSystemPicker = app.descendants(matching: .any)["LineEquipmentPicker-\(servicePackageItemID)"]
        for _ in 0..<4 {
            if servicedSystemPicker.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(servicedSystemPicker.waitForExistence(timeout: 3))
        let servicedSystemContext = "\(servicedSystemPicker.label) \(servicedSystemPicker.value ?? "")"
        XCTAssertTrue(servicedSystemContext.contains("Test Heat Pump"))
        let updateInvoice = app.buttons["Update Invoice"]
        for _ in 0..<5 {
            if updateInvoice.exists && updateInvoice.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(updateInvoice.waitForExistence(timeout: 3))
        XCTAssertTrue(updateInvoice.isEnabled)
    }

    @MainActor
    func testAdministratorCreatesExactLockedProgressInvoiceFromApprovedProjectMilestone() throws {
        try exerciseProjectMilestoneInvoice(bundle: false)
    }

    @MainActor
    func testAdministratorCreatesLockedBundleMilestoneInvoiceAndReturnsToOriginalJob() throws {
        try exerciseProjectMilestoneInvoice(bundle: true)
    }

    @MainActor
    private func exerciseProjectMilestoneInvoice(bundle: Bool) throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedProjectMilestones"
        ]
        if bundle { app.launchArguments.append("-uiTestProjectBundleMilestones") }
        app.launch()

        let invoices = revealSidebarDestination("Invoices", in: app)
        invoices.tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Project Milestones Ready"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["$5,550.00"].exists)

        let openReadyMilestone = app.buttons["OpenReadyProjectMilestone-\(projectDepositMilestoneID)"]
        for _ in 0..<8 where !openReadyMilestone.exists || !openReadyMilestone.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(openReadyMilestone.waitForExistence(timeout: 3))
        openReadyMilestone.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 8))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let projectBilling = app.staticTexts["Project Billing"]
        for _ in 0..<8 where !projectBilling.exists {
            app.swipeUp()
        }
        XCTAssertTrue(projectBilling.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["$0.00 invoiced • $0.00 paid • $18,500.00 remaining"].exists)

        let createProgressInvoice = app.buttons["CreateProgressInvoice-\(projectDepositMilestoneID)"]
        for _ in 0..<8 where !createProgressInvoice.exists || !createProgressInvoice.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(createProgressInvoice.waitForExistence(timeout: 3))
        XCTAssertTrue(createProgressInvoice.isHittable)
        createProgressInvoice.tap()

        XCTAssertTrue(app.staticTexts["Create Progress Invoice?"].waitForExistence(timeout: 3))
        let confirm = app.buttons["Create $5,550.00 Invoice"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        confirm.tap()

        let reviewInvoice = app.buttons["ReviewProgressInvoice-\(projectDepositMilestoneID)"]
        if !reviewInvoice.waitForExistence(timeout: 10) {
            // The refusal writes its cause into Project Billing; report it
            // rather than a bare assertion that names nothing.
            let status = app.staticTexts["ProjectBillingStatus"]
            retainNavigationFailure(app, name: "Progress invoice did not reach review")
            XCTFail("Progress invoice was not created: " +
                (status.exists ? status.label : "Project Billing showed no status"))
            return
        }
        reviewInvoice.tap()

        let lockedAllocation = app.descendants(matching: .any)["ProjectMilestoneAllocationLocked"]
        for _ in 0..<12 where !lockedAllocation.exists {
            app.swipeUp()
        }
        XCTAssertTrue(lockedAllocation.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["InvoicePrimaryAction"].exists)
        let savedSubtotal = app.descendants(matching: .any)["ProjectMilestoneSavedSubtotal"]
        XCTAssertTrue(savedSubtotal.waitForExistence(timeout: 3))
        XCTAssertEqual(savedSubtotal.value as? String, "$5,550.00")
        XCTAssertFalse(app.buttons["Create New Item"].exists)
        if bundle {
            let included = app.buttons["Included Items (2)"]
            for _ in 0..<6 where !included.exists || !included.isHittable { app.swipeDown() }
            XCTAssertTrue(included.waitForExistence(timeout: 3))
            XCTAssertTrue(included.isHittable)
            included.tap()
            for position in 0..<2 {
                let member = app.descendants(matching: .any)["ProjectMilestoneMember-0-\(position)"]
                XCTAssertTrue(member.waitForExistence(timeout: 3))
                XCTAssertTrue(member.label.contains("Saved diagnostic labor"))
                XCTAssertTrue(member.label.contains("$2,775.00"))
                XCTAssertTrue(member.label.contains("0.3"))
            }
        }
        let allocationScreen = XCTAttachment(screenshot: app.screenshot())
        allocationScreen.name = bundle ? "Saved bundle allocation and exact subtotal" : "Saved allocation and exact subtotal"
        allocationScreen.lifetime = .keepAlways
        add(allocationScreen)

        let progressInvoice = app.staticTexts["Progress Invoice 1"]
        for _ in 0..<24 where !progressInvoice.exists {
            app.swipeUp()
        }
        XCTAssertTrue(progressInvoice.waitForExistence(timeout: 5))
        let progressInvoiceStatus = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS '$5,550.00' AND label CONTAINS[c] 'Open'")
        ).firstMatch
        for _ in 0..<6 where !progressInvoiceStatus.exists {
            app.swipeUp()
        }
        XCTAssertTrue(progressInvoiceStatus.waitForExistence(timeout: 3))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = bundle ? "Original bundle milestone invoice" : "Original milestone invoice"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testAdministratorAuthorizesAJobSpecificLinePriceWithoutChangingThePricebook() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let adjustPrice = app.buttons["AdjustPrice-A1000000-0000-4000-8000-000000000007"]
        for _ in 0..<5 where !adjustPrice.exists || !adjustPrice.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(adjustPrice.waitForExistence(timeout: 3))
        adjustPrice.tap()

        XCTAssertTrue(app.navigationBars["Discount or Adjust"].waitForExistence(timeout: 10))
        let expectedReason = "Approved service-plan price"
        let reason = app.textFields["PriceAdjustmentReason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 3))
        reason.tap()
        reason.typeText(expectedReason)
        let completeReason = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expectedReason),
            object: reason
        )
        XCTAssertEqual(XCTWaiter.wait(for: [completeReason], timeout: 5), .completed)
        if app.keyboards.firstMatch.exists {
            app.typeKey(.escape, modifierFlags: [])
        }

        let unitPrice = app.textFields["PriceAdjustmentUnitPrice"]
        XCTAssertTrue(unitPrice.waitForExistence(timeout: 3))
        unitPrice.tap()
        let currentPriceText = unitPrice.value as? String ?? "189.00"
        unitPrice.typeText(
            String(
                repeating: XCUIKeyboardKey.delete.rawValue,
                count: max(currentPriceText.count, 1)
            )
        )
        unitPrice.typeText("175")

        let authorize = app.buttons["Authorize Price"]
        let authorizeEnabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"),
            object: authorize
        )
        XCTAssertEqual(XCTWaiter.wait(for: [authorizeEnabled], timeout: 3), .completed)
        authorize.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !app.navigationBars["Discount or Adjust"].waitForNonExistence(timeout: 1) {
            let authorizeAfterKeyboardDismissal = app.buttons["Authorize Price"]
            XCTAssertTrue(authorizeAfterKeyboardDismissal.waitForExistence(timeout: 3))
            XCTAssertTrue(authorizeAfterKeyboardDismissal.isEnabled)
            authorizeAfterKeyboardDismissal
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .tap()
        }

        XCTAssertTrue(
            app.navigationBars["Discount or Adjust"].waitForNonExistence(timeout: 5),
            "The price-adjustment sheet did not finish dismissing after authorization"
        )
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        XCTAssertEqual(adjustPrice.label, "Edit Adjustment")
        XCTAssertTrue(
            app.staticTexts["AuthorizedPriceAdjustment-A1000000-0000-4000-8000-000000000007"]
                .waitForExistence(timeout: 3)
        )

        let updateInvoice = app.buttons["Update Invoice"]
        for _ in 0..<5 where !updateInvoice.exists || !updateInvoice.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(updateInvoice.waitForExistence(timeout: 3))
        XCTAssertTrue(updateInvoice.isEnabled)
        updateInvoice.tap()
        XCTAssertTrue(app.staticTexts["QuickBooks update pending"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testAdministratorAuthorizesDocumentDiscountWithoutChangingCatalogLines() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-\(screenshotServiceCallID)"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let discountAction = app.buttons["DocumentDiscountAction"]
        for _ in 0..<7 where !discountAction.exists || !discountAction.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(discountAction.waitForExistence(timeout: 3))
        XCTAssertEqual(discountAction.label, "Add Document Discount")
        discountAction.tap()

        XCTAssertTrue(app.navigationBars["Add Discount"].waitForExistence(timeout: 10))
        let reason = app.textFields["DocumentDiscountReason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 3))
        let expectedReason = "Plan"
        reason.tap()
        reason.typeText(expectedReason)
        let completeReason = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expectedReason),
            object: reason
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [completeReason], timeout: 5),
            .completed,
            "Discount reason did not finish entering before the keyboard was dismissed. Current value: \(String(describing: reason.value))"
        )
        if app.keyboards.firstMatch.exists {
            app.typeKey(.escape, modifierFlags: [])
        }

        let discountValue = app.textFields["DocumentDiscountValue"]
        XCTAssertTrue(discountValue.waitForExistence(timeout: 3))
        discountValue.tap()
        discountValue.typeText("10")

        let authorize = app.buttons["AuthorizeDocumentDiscount"]
        XCTAssertTrue(authorize.waitForExistence(timeout: 3))
        XCTAssertTrue(authorize.isEnabled)
        authorize.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        // On iPadOS, the first navigation-bar tap can be consumed while the
        // decimal keyboard resigns focus. Retry only when the sheet remains,
        // then continue to require the actual authorization result below.
        if !app.navigationBars["Add Discount"].waitForNonExistence(timeout: 1) {
            let authorizeAfterKeyboardDismissal = app.buttons["AuthorizeDocumentDiscount"]
            XCTAssertTrue(authorizeAfterKeyboardDismissal.waitForExistence(timeout: 3))
            XCTAssertTrue(authorizeAfterKeyboardDismissal.isEnabled)
            authorizeAfterKeyboardDismissal
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .tap()
        }

        XCTAssertTrue(app.navigationBars["Add Discount"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let summary = app.staticTexts["AuthorizedDocumentDiscount"]
        for _ in 0..<6 where !summary.exists {
            app.swipeUp()
        }
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        XCTAssertTrue(summary.label.contains("10%"))
        XCTAssertTrue(
            summary.label.contains(expectedReason),
            "Unexpected authorized discount summary: \(summary.label)"
        )
        XCTAssertFalse(summary.label.contains("@"))
        XCTAssertTrue(app.staticTexts["−$18.90"].exists)
        let netSubtotal = app.staticTexts["DocumentNetSubtotal"]
        for _ in 0..<3 where !netSubtotal.exists {
            app.swipeUp()
        }
        XCTAssertTrue(netSubtotal.waitForExistence(timeout: 3))
        XCTAssertTrue(netSubtotal.label.contains("$170.10"))

        let updateInvoice = app.buttons["Update Invoice"]
        for _ in 0..<6 where !updateInvoice.exists || !updateInvoice.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(updateInvoice.waitForExistence(timeout: 3))
        XCTAssertTrue(updateInvoice.isEnabled)
        updateInvoice.tap()
        XCTAssertTrue(app.staticTexts["QuickBooks update pending"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testTaxableBillingShowsOneClearQuickBooksTotalHandoff() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedPendingQuickBooksTax"
        ]
        app.launch()

        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-\(screenshotServiceCallID)"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let notice = app.staticTexts["QuickBooksTaxCalculationNotice"]
        for _ in 0..<6 where !notice.exists {
            app.swipeUp()
        }
        XCTAssertTrue(notice.waitForExistence(timeout: 3))
        XCTAssertTrue(notice.label.contains("QuickBooks calculates sales tax"))
        XCTAssertTrue(app.staticTexts["DocumentNetSubtotal"].exists)
        XCTAssertFalse(app.staticTexts["Sales Tax Rate"].exists)
        XCTAssertTrue(app.buttons["Discount / Adjust"].exists)
    }

    @MainActor
    func testTaxAddressReviewKeepsDraftPricesAndReturnsToBilling() throws {
        let app = XCUIApplication()
        func requireValue(_ identifier: String, _ text: String) {
            let field = app.textFields[identifier]
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            // Retained recordings show typing and sheet presentation finishing
            // after immediate accessibility snapshots. Require the exact value;
            // never retype or accept partial data to make this test pass.
            let completeValue = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", text), object: field
            )
            XCTAssertEqual(
                XCTWaiter.wait(for: [completeValue], timeout: 5), .completed,
                "Address value did not settle for \(identifier): \(String(describing: field.value))"
            )
            XCTAssertEqual(field.value as? String, text)
        }
        func enter(_ identifier: String, _ text: String, tapToFocus: Bool = true) {
            let field = app.textFields[identifier]
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            if tapToFocus {
                XCTAssertTrue(field.isHittable)
                field.tap()
            }
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4),
                "Address editing must acquire keyboard focus before typing; do not replay lost input.")
            field.typeText(text)
            requireValue(identifier, text)
        }
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedPendingQuickBooksTax"]
        app.launch()
        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        let documentation = app.buttons["OpenDocumentation-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !documentation.exists || !documentation.isHittable { app.swipeUp() }
        XCTAssertTrue(documentation.waitForExistence(timeout: 4)); documentation.tap()
        let stages = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stages.waitForExistence(timeout: 4)); stages.buttons["Billing"].tap()
        let review = app.buttons["BillingTaxAddresses"]
        for _ in 0..<8 where !review.exists || !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.waitForExistence(timeout: 4))
        let originalSubtotal = app.staticTexts["DocumentNetSubtotal"].label
        review.tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["BillingTaxUseAddresses"].isEnabled)
        enter("BillingTaxServiceStreet", "Cancelled address")
        app.buttons["BillingTaxCancel"].tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Job Documentation"].exists)
        review.tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForExistence(timeout: 4))
        requireValue("BillingTaxServiceStreet", "Street address")
        enter("BillingTaxServiceStreet", "12 Main Street")
        // Return advances through the real editor, without separately tapping
        // or injecting state into each next field.
        app.textFields["BillingTaxServiceStreet"].typeText("\n")
        enter("BillingTaxServiceCity", "Raleigh", tapToFocus: false)
        app.textFields["BillingTaxServiceCity"].typeText("\n")
        enter("BillingTaxServiceState", "NC", tapToFocus: false)
        app.textFields["BillingTaxServiceState"].typeText("\n")
        enter("BillingTaxServiceZIP", "27601", tapToFocus: false)
        let done = app.buttons["BillingTaxKeyboardDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 4)); done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        let same = app.switches["BillingTaxSameLocation"]
        // A lazy form stops exposing offscreen fields after scrolling. Locate
        // the form itself so its identity does not depend on a visible child.
        let form = app.collectionViews["BillingTaxAddressForm"]
        XCTAssertTrue(form.exists)
        for _ in 0..<6 where !same.isHittable || !form.frame.insetBy(dx: 0, dy: 24).contains(same.frame) { form.swipeUp() }
        XCTAssertTrue(same.isHittable)
        same.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(same.value as? String, "1")
        let use = app.buttons["BillingTaxUseAddresses"]
        XCTAssertTrue(use.isEnabled)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Reviewed service and sale locations"; capture.lifetime = .keepAlways; add(capture)
        use.tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 4))
        XCTAssertEqual(app.staticTexts["DocumentNetSubtotal"].label, originalSubtotal)
        XCTAssertTrue(review.label.contains("Reviewed"))
        review.tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForExistence(timeout: 4))
        requireValue("BillingTaxServiceStreet", "12 Main Street")
        app.buttons["BillingTaxCancel"].tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForNonExistence(timeout: 4))
        let update = app.buttons["InvoicePrimaryAction"]
        for _ in 0..<6 where !update.exists || !update.isHittable { app.swipeUp() }
        XCTAssertTrue(update.isEnabled); update.tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].exists)
        app.buttons["Minimize"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 4))
        for _ in 0..<8 where !documentation.exists || !documentation.isHittable { app.swipeUp() }
        documentation.tap()
        XCTAssertTrue(stages.waitForExistence(timeout: 4))
        stages.buttons["Billing"].tap()
        for _ in 0..<8 where !review.exists || !review.isHittable { app.swipeUp() }
        review.tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForExistence(timeout: 4))
        requireValue("BillingTaxServiceCity", "Raleigh")
        app.buttons["BillingTaxCancel"].tap()
        XCTAssertTrue(app.navigationBars["Tax addresses"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.navigationBars["Job Documentation"].exists)
    }

    @MainActor
    func testNativeBillingReviewCancelsUnsentProposalAndReturnsToOriginalInvoice() throws {
        try exerciseNativeBillingReview(recover: false)
    }

    @MainActor
    func testNativeBillingBundleReviewShowsRepeatedComponentsAndCancelsOriginalProposal() throws {
        try exerciseNativeBillingReview(recover: false, bundle: true)
    }

    @MainActor
    private func openManagementBillingComposer(_ kind: String, bundle: Bool = false, extraArguments: [String] = [], navigateViaSidebar: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures",
            "-uiTestSeedCollectibleJob", "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingQuickBooksWorkspace", "sales"] + extraArguments
        if !navigateViaSidebar {
            app.launchArguments += ["-GunnAirePendingAppRoute", "quickBooksManagement"]
        }
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        if bundle { app.launchArguments.append("-uiTestBundleComposer") }
        app.launch()
        if navigateViaSidebar { revealSidebarDestination("QuickBooks Management", in: app).tap() }
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let sales = app.segmentedControls["QuickBooksWorkspacePicker"].buttons["Sales"]
        if !sales.isSelected { sales.tap() }
        let create = app.buttons["ManagementCreate\(kind)"]
        for _ in 0..<14 where !create.exists || !create.isHittable { app.swipeUp() }
        XCTAssertTrue(create.waitForExistence(timeout: 4))
        XCTAssertTrue(create.isEnabled, "Offline office work must not require downloaded QuickBooks customers.")
        create.tap()
        XCTAssertTrue(app.navigationBars["New \(kind)"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Create & Send"].exists)
        XCTAssertFalse(app.switches["Email \(kind.lowercased()) after creating"].exists)
        XCTAssertFalse(app.segmentedControls["InvoiceWorkspaceLanePicker"].exists)
        return app
    }

    @MainActor
    private func assertReturnedToManagementSales(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 4))
        let picker = app.segmentedControls["QuickBooksWorkspacePicker"]
        for _ in 0..<14 where !picker.exists || !picker.isHittable { app.swipeDown() }
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        XCTAssertTrue(picker.buttons["Sales"].isSelected)
    }

    @MainActor
    func testManagementBillingComposerCancelsWithoutCreatingOrSending() throws {
        for kind in ["Invoice", "Estimate"] {
            let app = openManagementBillingComposer(kind)
            let input = app.textFields["BillingDocumentNotes"]
            XCTAssertTrue(input.waitForExistence(timeout: 3))
            input.tap(); input.typeText("Keep this unsaved draft")
            app.buttons["ManagementBillingClose"].tap()
            XCTAssertTrue(app.buttons["Keep Editing"].waitForExistence(timeout: 3))
            app.buttons["Keep Editing"].tap()
            XCTAssertTrue((input.value as? String)?.contains("Keep this unsaved draft") == true)
            app.buttons["ManagementBillingClose"].tap()
            app.buttons["Discard Unsaved Document"].tap()
            assertReturnedToManagementSales(app)
            app.terminate()
        }
    }

    @MainActor
    func testManagementBillingComposerSavesOriginalInvoiceAndEstimateOffline() throws {
        for kind in ["Invoice", "Estimate"] {
            let app = openManagementBillingComposer(kind)
            if kind == "Invoice" {
                app.segmentedControls["BillingInvoiceWorkType"].buttons["Repair"].tap()
            }
            let customer = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Select Customer")).firstMatch
            XCTAssertTrue(customer.waitForExistence(timeout: 3)); customer.tap()
            XCTAssertTrue(app.navigationBars["Customer"].waitForExistence(timeout: 10))
            let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blue Ridge Dental")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 3)); choice.tap()
            let search = app.textFields["Search items to add"]
            for _ in 0..<8 where !search.exists || !search.isHittable { app.swipeUp() }
            XCTAssertTrue(search.waitForExistence(timeout: 3))
            search.tap(); search.typeText("HVAC Diagnostic Service")
            let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "HVAC Diagnostic Service")).firstMatch
            for _ in 0..<6 where !item.exists || !item.isHittable { app.swipeUp() }
            XCTAssertTrue(item.waitForExistence(timeout: 3)); item.tap()
            let hideKeyboard = app.buttons["Hide keyboard"]
            if hideKeyboard.exists && hideKeyboard.isHittable { hideKeyboard.tap() }
            let save = app.buttons["SaveBillingDocument"]
            for _ in 0..<10 where !save.exists || !save.isHittable { app.swipeUp() }
            XCTAssertTrue(save.waitForExistence(timeout: 3)); XCTAssertTrue(save.isEnabled); save.tap()
            let savedCustomer = app.staticTexts["ManagementBillingSavedCustomer"]
            XCTAssertTrue(savedCustomer.waitForExistence(timeout: 5))
            let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            evidence.name = "Management - original \(kind.lowercased()) saved offline"
            evidence.lifetime = .keepAlways; self.add(evidence)
            XCTAssertEqual(savedCustomer.label, "Blue Ridge Dental")
            let pdfStatus = app.staticTexts["BillingPDFQueueStatus"].firstMatch
            XCTAssertTrue(pdfStatus.waitForExistence(timeout: 5),
                          "Saving the original \(kind.lowercased()) must report the external PDF archive state.")
            XCTAssertFalse(pdfStatus.label.contains("archived to Google Drive"),
                           "An offline save cannot claim that Google Drive confirmed an archive.")
            if kind == "Invoice" {
                let workType = app.descendants(matching: .any)["ManagementBillingSavedWorkType"]
                XCTAssertTrue(workType.exists)
                XCTAssertEqual(workType.value as? String, "Repair")
            }
            XCTAssertTrue(app.staticTexts["\(kind) Saved"].exists)
            XCTAssertFalse(app.buttons["SaveBillingDocument"].exists, "The completed composer cannot create the same document twice.")
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "BillingReview-")).firstMatch.exists)
            app.buttons["ManagementBillingClose"].tap()
            assertReturnedToManagementSales(app)
            app.terminate()
        }
    }

    @MainActor
    func testNewEstimateOpensMailDraftWithPDFWithoutQuickBooksConnection() throws {
        let app = openManagementBillingComposer("Estimate", extraArguments: [
            "-uiTestSeedMailInbox", "-uiTestMailRejectSend"
        ], navigateViaSidebar: true)
        let customer = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Select Customer")).firstMatch
        XCTAssertTrue(customer.waitForExistence(timeout: 4)); customer.tap()
        XCTAssertTrue(app.navigationBars["Customer"].waitForExistence(timeout: 4))
        let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blue Ridge Dental")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4)); choice.tap()
        let search = app.textFields["Search items to add"]
        for _ in 0..<8 where !search.exists || !search.isHittable { app.swipeUp() }
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap(); search.typeText("HVAC Diagnostic Service")
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "HVAC Diagnostic Service")).firstMatch
        for _ in 0..<6 where !item.exists || !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 4)); item.tap()
        let hideKeyboard = app.buttons["Hide keyboard"]
        if hideKeyboard.exists && hideKeyboard.isHittable { hideKeyboard.tap() }
        let save = app.buttons["SaveBillingDocument"]
        XCTAssertTrue(waitForHittable(save)); XCTAssertTrue(save.isEnabled); save.tap()
        let savedCustomer = app.staticTexts["ManagementBillingSavedCustomer"]
        if !savedCustomer.waitForExistence(timeout: 10) {
            let draftStatus = app.staticTexts["ManagementBillingDraftStatus"]
            XCTFail("Estimate save did not reach confirmation: \(draftStatus.exists ? draftStatus.label : "No save status shown")")
            return
        }
        XCTAssertEqual(savedCustomer.label, "Blue Ridge Dental")
        XCTAssertTrue(app.staticTexts["Estimate Saved"].exists)
        XCTAssertFalse(app.buttons["SaveBillingDocument"].exists)
        let quickBooksSend = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "SendEstimateQuickBooks-"
        )).firstMatch
        for _ in 0..<6 where !quickBooksSend.exists || !quickBooksSend.isHittable { app.swipeUp() }
        XCTAssertTrue(quickBooksSend.exists, "The saved estimate must show its QuickBooks delivery route here.")
        XCTAssertFalse(quickBooksSend.isEnabled, "A disconnected account cannot send through QuickBooks.")
        let quickBooksIssue = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "SendEstimateQuickBooksIssue-"
        )).firstMatch
        XCTAssertTrue(quickBooksIssue.exists)
        XCTAssertTrue(quickBooksIssue.label.contains("Connect QuickBooks in Settings"))

        let sendEstimate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "SendEstimate-")).firstMatch
        for _ in 0..<6 where !sendEstimate.exists || !sendEstimate.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(sendEstimate))
        XCTAssertTrue(sendEstimate.isEnabled, "A locally saved estimate must offer a mail draft without QuickBooks.")
        sendEstimate.tap()
        assertEstimateMailDraft(app)
        XCTAssertFalse(app.navigationBars["New Estimate"].exists, "The saved composer must dismiss before Mail opens.")
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Estimate - saved offline and prepared as an unsent email with PDF"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    @MainActor
    func testSavedEstimateListOpensMailDraftWithPDFWithoutQuickBooksConnection() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedCollectibleJob", "-uiTestSeedPendingEstimate",
            "-uiTestForceQuickBooksDisconnected", "-uiTestSeedMailInbox", "-uiTestMailRejectSend"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        revealSidebarDestination("Estimates", in: app).tap()
        XCTAssertTrue(app.navigationBars["Estimates"].waitForExistence(timeout: 8))
        let sendEstimate = app.buttons["SendEstimate-A1000000-0000-4000-8000-000000000016"]
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Blue Ridge Dental")).firstMatch
        for _ in 0..<14 where !row.exists || !row.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(row)); row.tap()
        for _ in 0..<6 where !sendEstimate.exists || !sendEstimate.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(sendEstimate))
        XCTAssertTrue(sendEstimate.isEnabled)
        XCTAssertEqual(sendEstimate.label, "Send Estimate by Email")
        let quickBooksSend = app.buttons["SendEstimateQuickBooks-A1000000-0000-4000-8000-000000000016"]
        XCTAssertTrue(quickBooksSend.exists, "Saved estimates must show the QuickBooks send route even when disconnected.")
        XCTAssertFalse(quickBooksSend.isEnabled, "A disconnected account cannot send through QuickBooks.")
        let quickBooksIssue = app.staticTexts["SendEstimateQuickBooksIssue-A1000000-0000-4000-8000-000000000016"]
        XCTAssertTrue(quickBooksIssue.exists)
        XCTAssertTrue(quickBooksIssue.label.contains("Connect QuickBooks in Settings"))
        sendEstimate.tap()
        assertEstimateMailDraft(app)
        app.buttons["MailSendButton"].tap()
        let status = app.staticTexts["MailComposeStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 4), "A rejected fixture send must leave the estimate and PDF available for correction.")
        XCTAssertTrue(app.navigationBars["Send Estimate"].exists)
        XCTAssertEqual(app.textFields["MailComposeTo"].value as? String, "office@example.com")
        XCTAssertTrue(app.buttons["MailSendButton"].isEnabled)
        XCTAssertFalse(app.staticTexts["Message sent."].exists)
    }

    @MainActor
    func testUnconfirmedEstimateSendReopensOriginalLockedDraft() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedCollectibleJob", "-uiTestSeedPendingEstimate",
            "-uiTestForceQuickBooksDisconnected", "-uiTestSeedMailInbox", "-uiTestMailUnconfirmedSend"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        revealSidebarDestination("Estimates", in: app).tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Blue Ridge Dental")).firstMatch
        for _ in 0..<14 where !row.exists || !row.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(row)); row.tap()
        let send = app.buttons["SendEstimate-A1000000-0000-4000-8000-000000000016"]
        for _ in 0..<6 where !send.exists || !send.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(send)); send.tap()
        assertEstimateMailDraft(app)
        app.buttons["MailSendButton"].tap()
        let status = app.staticTexts["MailComposeStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 4))
        XCTAssertTrue(status.label.contains("Check Sent in Gmail"))
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled)
        app.navigationBars["Send Estimate"].buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        revealSidebarDestination("Estimates", in: app).tap()
        for _ in 0..<14 where !row.exists || !row.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(row)); row.tap()
        for _ in 0..<6 where !send.exists || !send.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(send)); send.tap()
        XCTAssertTrue(app.navigationBars["Send Estimate"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["MailComposeStatus"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["MailSendButton"].isEnabled, "An uncertain first attempt cannot become a fresh send.")
        XCTAssertEqual(app.textFields["MailComposeTo"].value as? String, "office@example.com")
    }

    @MainActor
    func testEstimateMailOriginSwitchHidesRecipientAndPDF() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedCollectibleJob", "-uiTestSeedPendingEstimate",
            "-uiTestForceQuickBooksDisconnected", "-uiTestSeedMailInbox", "-uiTestMailOriginSwitch"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        revealSidebarDestination("Estimates", in: app).tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Blue Ridge Dental")).firstMatch
        for _ in 0..<14 where !row.exists || !row.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(row)); row.tap()
        let send = app.buttons["SendEstimate-A1000000-0000-4000-8000-000000000016"]
        for _ in 0..<6 where !send.exists || !send.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(send)); send.tap()
        let alert = app.alerts["Estimate Email Needs Attention"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "signed-in account changed")).firstMatch.exists)
        XCTAssertFalse(app.textFields["MailComposeTo"].exists)
        XCTAssertFalse(app.navigationBars["Send Estimate"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", ".pdf")).firstMatch.exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["MailComposeTo"].exists)
    }

    @MainActor
    func testSavedEstimateQuickBooksSendIsEligibleOnlyAfterConnectionAndSync() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures", "-uiTestSeedCollectibleJob", "-uiTestSeedPendingEstimate",
            "-uiTestForceQuickBooksConnected", "-uiTestSeedMailInbox"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        revealSidebarDestination("Estimates", in: app).tap()
        XCTAssertTrue(app.navigationBars["Estimates"].waitForExistence(timeout: 8))
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Blue Ridge Dental")).firstMatch
        for _ in 0..<14 where !row.exists || !row.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(row)); row.tap()
        let quickBooksSend = app.buttons["SendEstimateQuickBooks-A1000000-0000-4000-8000-000000000016"]
        for _ in 0..<6 where !quickBooksSend.exists || !quickBooksSend.isHittable { app.swipeUp() }
        XCTAssertTrue(quickBooksSend.exists)
        XCTAssertFalse(quickBooksSend.isEnabled, "Connection alone is insufficient without an estimate QuickBooks ID.")
        let quickBooksIssue = app.staticTexts["SendEstimateQuickBooksIssue-A1000000-0000-4000-8000-000000000016"]
        XCTAssertTrue(quickBooksIssue.exists)
        XCTAssertTrue(quickBooksIssue.label.contains("Sync Saved Estimate"),
                      "An unlinked saved estimate should direct the user to company-verified publication before email.")
        XCTAssertFalse(app.staticTexts["Message sent."].exists)
        app.terminate()

        app.launchArguments.append("-uiTestDocumentLinkTargets")
        app.launch()
        revealSidebarDestination("Estimates", in: app).tap()
        XCTAssertTrue(app.navigationBars["Estimates"].waitForExistence(timeout: 8))
        let linkedRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Blue Ridge Dental")).firstMatch
        for _ in 0..<14 where !linkedRow.exists || !linkedRow.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(linkedRow)); linkedRow.tap()
        let linkedSend = app.buttons["SendEstimateQuickBooks-A1000000-0000-4000-8000-000000000016"]
        for _ in 0..<6 where !linkedSend.exists || !linkedSend.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(linkedSend))
        XCTAssertTrue(linkedSend.isEnabled, "A connected, synced estimate with customer email and consent must expose explicit send.")
        XCTAssertFalse(app.staticTexts["SendEstimateQuickBooksIssue-A1000000-0000-4000-8000-000000000016"].exists)
        XCTAssertFalse(app.staticTexts["Message sent."].exists, "Opening the saved estimate must never send it automatically.")
    }

    @MainActor
    func testCurrentJobEstimateShowsQuickBooksSendAndPublicationBlocker() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedCollectibleJob",
            "-uiTestSeedPendingEstimate", "-uiTestForceQuickBooksConnected"]
        app.launch()

        revealSidebarDestination("Schedule & Jobs", in: app).tap()
        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 where !documentation.exists || !documentation.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(documentation))
        documentation.tap()
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let send = app.buttons["SendEstimateQuickBooks-A1000000-0000-4000-8000-000000000016"]
        for _ in 0..<10 where !send.exists || !send.isHittable { app.swipeUp() }
        XCTAssertTrue(send.exists, "The job estimate must expose its QuickBooks send action directly.")
        XCTAssertFalse(send.isEnabled, "A connection cannot send an estimate before its QuickBooks identity is confirmed.")
        let issue = app.staticTexts["SendEstimateQuickBooksIssue-A1000000-0000-4000-8000-000000000016"]
        XCTAssertTrue(issue.exists)
        XCTAssertTrue(issue.label.contains("Sync Saved Estimate"))
        XCTAssertTrue(app.buttons["SyncSavedEstimate-A1000000-0000-4000-8000-000000000016"].exists,
                      "The same job card must offer company-verified publication for an unsynced estimate.")
        XCTAssertFalse(app.staticTexts["Message sent."].exists)
    }

    @MainActor
    private func assertEstimateMailDraft(_ app: XCUIApplication) {
        let composeAppeared = app.navigationBars["Send Estimate"].waitForExistence(timeout: 8)
        if !composeAppeared { retainNavigationFailure(app, name: "Estimate email draft did not open") }
        XCTAssertTrue(composeAppeared)
        let recipient = app.textFields["MailComposeTo"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 4))
        XCTAssertEqual(recipient.value as? String, "office@example.com")
        let subject = app.textFields["MailComposeSubject"]
        XCTAssertTrue((subject.value as? String)?.localizedCaseInsensitiveContains("estimate") == true)
        let body = app.textFields["MailComposeBody"]
        XCTAssertTrue((body.value as? String)?.contains("Blue Ridge Dental") == true)
        XCTAssertTrue(body.isEnabled)
        let estimatePDFs = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label ENDSWITH %@", "GunnAire-Estimate-Blue-Ridge-Dental-", ".pdf"
        ))
        XCTAssertTrue(estimatePDFs.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(estimatePDFs.count, 1, "Attach the saved estimate PDF exactly once.")
        XCTAssertTrue(app.staticTexts["EstimateMailReviewNote"].exists)
        let draftStatus = app.staticTexts["MailDraftSaveStatus"]
        XCTAssertTrue(draftStatus.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["MailSendButton"].isEnabled)
        XCTAssertEqual(app.buttons["MailSendButton"].label, "Send Estimate")
        XCTAssertFalse(app.staticTexts["MailComposeStatus"].exists, "Opening a draft must not attempt transmission.")
        XCTAssertFalse(app.staticTexts["Message sent."].exists)
    }

    @MainActor
    func testNewInvoiceOpensMailDraftWithPDFWithoutQuickBooksConnection() throws {
        let app = openManagementBillingComposer("Invoice", extraArguments: [
            "-uiTestSeedMailInbox", "-uiTestMailRejectSend"
        ], navigateViaSidebar: true)
        app.segmentedControls["BillingInvoiceWorkType"].buttons["Repair"].tap()
        let customer = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Select Customer")).firstMatch
        XCTAssertTrue(waitForHittable(customer)); customer.tap()
        XCTAssertTrue(app.navigationBars["Customer"].waitForExistence(timeout: 4))
        let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blue Ridge Dental")).firstMatch
        // Hosted accessibility queries were still in flight when the former
        // ten-second deadline interrupted this otherwise visible customer row.
        let customerReady = waitForHittable(choice, timeout: 20)
        if !customerReady { retainNavigationFailure(app, name: "Invoice customer selection not ready") }
        XCTAssertTrue(customerReady)
        choice.tap()
        let search = app.textFields["Search items to add"]
        for _ in 0..<8 where !search.exists || !search.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(search))
        search.tap(); search.typeText("HVAC Diagnostic Service")
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "HVAC Diagnostic Service")).firstMatch
        for _ in 0..<6 where !item.exists || !item.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(item)); item.tap()
        let hideKeyboard = app.buttons["Hide keyboard"]
        if hideKeyboard.exists && hideKeyboard.isHittable { hideKeyboard.tap() }
        let save = app.buttons["SaveBillingDocument"]
        XCTAssertTrue(waitForHittable(save)); XCTAssertTrue(save.isEnabled); save.tap()
        let savedCustomer = app.staticTexts["ManagementBillingSavedCustomer"]
        XCTAssertTrue(savedCustomer.waitForExistence(timeout: 5))
        XCTAssertEqual(savedCustomer.label, "Blue Ridge Dental")
        let workType = app.descendants(matching: .any)["ManagementBillingSavedWorkType"]
        XCTAssertTrue(workType.exists)
        XCTAssertEqual(workType.value as? String, "Repair")
        XCTAssertTrue(app.staticTexts["Invoice Saved"].exists)
        XCTAssertFalse(app.buttons["SaveBillingDocument"].exists)

        let sendInvoice = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "SendInvoice-")).firstMatch
        for _ in 0..<6 where !sendInvoice.exists || !sendInvoice.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(sendInvoice))
        XCTAssertTrue(sendInvoice.isEnabled, "A locally saved invoice must offer a reviewed mail draft without QuickBooks.")
        sendInvoice.tap()
        assertInvoiceMailDraft(app, workType: "Repair")
        XCTAssertFalse(app.navigationBars["New Invoice"].exists, "The saved composer must dismiss before Mail opens.")
    }

    @MainActor
    func testSavedInvoiceListOpensMailDraftWithPDFWithoutQuickBooksConnection() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-appStoreScreenshotFixtures", "-uiTestSeedCollectibleJob",
            "-uiTestForceQuickBooksDisconnected", "-uiTestSeedMailInbox", "-uiTestMailRejectSend"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        // A launch-argument defaults override would keep forcing "invoices"
        // after Send Invoice stores the real route to Mail.
        revealSidebarDestination("Invoices", in: app).tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blue Ridge Dental")).firstMatch
        for _ in 0..<8 where !row.exists || !row.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(row)); row.tap()
        let sendInvoice = app.buttons["SendInvoice-\(screenshotInvoiceID)"]
        for _ in 0..<6 where !sendInvoice.exists || !sendInvoice.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(sendInvoice))
        XCTAssertTrue(sendInvoice.isEnabled)
        sendInvoice.tap()
        assertInvoiceMailDraft(app, workType: "Service")
    }

    @MainActor
    private func assertInvoiceMailDraft(_ app: XCUIApplication, workType: String) {
        let composeAppeared = app.navigationBars["Compose"].waitForExistence(timeout: 8)
        if !composeAppeared { retainNavigationFailure(app, name: "Invoice email draft did not open") }
        XCTAssertTrue(composeAppeared)
        let recipient = app.textFields["MailComposeTo"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 4))
        XCTAssertEqual(recipient.value as? String, "office@example.com")
        XCTAssertEqual(app.textFields["MailComposeSubject"].value as? String, "GunnAire Invoice - Blue Ridge Dental")
        let body = app.textFields["MailComposeBody"]
        XCTAssertTrue((body.value as? String)?.contains("Hello Blue Ridge Dental,") == true)
        XCTAssertTrue((body.value as? String)?.contains("Attached is your GunnAire invoice.") == true)
        XCTAssertTrue(body.isEnabled)
        let invoicePDFs = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label ENDSWITH %@", "GunnAire-\(workType)-Invoice-Blue-Ridge-Dental-", ".pdf"
        ))
        XCTAssertTrue(invoicePDFs.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(invoicePDFs.count, 1, "Attach the selected saved invoice PDF exactly once.")
        let allPDFs = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", ".pdf"))
        XCTAssertEqual(allPDFs.count, 1, "This fixture has no supporting files; no stale estimate or other invoice may be attached.")
        let draftStatus = app.staticTexts["MailDraftSaveStatus"]
        XCTAssertTrue(draftStatus.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["MailSendButton"].isEnabled)
        XCTAssertFalse(app.staticTexts["MailComposeStatus"].exists, "Opening a draft must not attempt transmission, including a rejected fixture send.")
        XCTAssertFalse(app.staticTexts["Message sent."].exists)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Invoice - \(workType.lowercased()) prepared as an unsent draft with one original PDF"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    @MainActor
    func testInvoiceComposerBrowsesCategoriesEditsRepeatedBundleMembersAndSavesOriginal() throws {
        try exerciseBundleComposer(kind: "Invoice", submitKeyboard: true)
    }

    @MainActor
    func testEstimateBundleComposerSavesEditsWithKeyboardActive() throws {
        try exerciseBundleComposer(kind: "Estimate", submitKeyboard: false)
    }

    @MainActor
    func testBundleComposerSavesAfterHardwareKeyboardSelectAll() throws {
        try exerciseBundleComposer(kind: "Invoice", submitKeyboard: false, hardwareKeys: true)
    }

    @MainActor
    private func exerciseBundleComposer(kind: String, submitKeyboard: Bool, hardwareKeys: Bool = false) throws {
        let app = openManagementBillingComposer(kind, bundle: true)
        if hardwareKeys {
            // Establish physical-keyboard input before the field owns focus.
            // Selection below must still succeed with exactly one Command-A.
            app.typeKey(XCUIKeyboardKey.shift.rawValue, modifierFlags: [])
        }
        func enterQuantity(_ identifier: String, _ value: String) {
            let field = app.textFields[identifier]
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            field.tap()
            if hardwareKeys {
                field.typeKey("a", modifierFlags: .command)
                field.typeKey(value, modifierFlags: [])
                XCTAssertEqual(settledValue(of: field, equals: value), value)
                return
            }
            let clearID = identifier == "BundleQuantity" ? "ClearBundleQuantity" : "ClearBundleMemberQuantity"
            let clear = app.buttons[clearID]
            XCTAssertTrue(clear.waitForExistence(timeout: 4))
            clear.tap()
            field.tap()
            field.typeText(value)
            XCTAssertEqual(settledValue(of: field, equals: value), value)
        }
        let customer = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Select Customer")).firstMatch
        XCTAssertTrue(customer.waitForExistence(timeout: 4)); customer.tap()
        let choice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blue Ridge Dental")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4)); choice.tap()
        let browse = app.buttons["BrowseBillingCatalog"]
        for _ in 0..<10 where !browse.exists || !browse.isHittable { app.swipeUp() }
        XCTAssertTrue(browse.waitForExistence(timeout: 4)); browse.tap()
        XCTAssertTrue(app.navigationBars["Select Items"].waitForExistence(timeout: 4))
        let category = app.buttons["BillingCatalogCategory"]
        XCTAssertTrue(category.waitForExistence(timeout: 4)); category.tap()
        let electrical = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Repairs › Electrical")).firstMatch
        XCTAssertTrue(electrical.waitForExistence(timeout: 3)); electrical.tap()
        let root = "90000000-0000-4000-8000-000000000044"
        let bundle = app.buttons["SelectBillingCatalogItem-\(root)"]
        XCTAssertTrue(bundle.waitForExistence(timeout: 4)); bundle.tap()
        XCTAssertFalse(app.staticTexts["BillingCatalogSelectionError"].exists)
        app.buttons["Done"].tap()
        let members = app.buttons["Included Items (2)"]
        for _ in 0..<8 where !members.exists || !members.isHittable { app.swipeUp() }
        XCTAssertFalse(app.textFields["New item"].exists, "Creating a product stays collapsed while reviewing a selected bundle.")
        XCTAssertTrue(members.waitForExistence(timeout: 4)); members.tap()
        XCTAssertFalse(app.textFields["New item"].exists, "Expanding bundle members must not open the separate Create Item disclosure.")
        app.buttons["EditBundleQuantity-\(root)"].tap()
        XCTAssertTrue(app.navigationBars["Bundle Quantity"].waitForExistence(timeout: 4))
        if submitKeyboard { replaceText(in: app.textFields["BundleQuantity"], with: "2") }
        else { enterQuantity("BundleQuantity", "2") }
        if submitKeyboard { app.textFields["BundleQuantity"].typeText("\n") }
        // Submitting dismisses the keyboard, and on a loaded CI runner the Save
        // control can still be unlaid-out well past four seconds. Use the
        // helper's default, which was raised to 10 s on exactly this evidence.
        XCTAssertTrue(waitForHittable(app.buttons["SaveBundleQuantity"]))
        app.buttons["SaveBundleQuantity"].tap()
        XCTAssertTrue(app.navigationBars["Bundle Quantity"].waitForNonExistence(timeout: 4))
        let second = app.buttons["EditBundleMember-\(root)-1"]
        XCTAssertTrue(second.waitForExistence(timeout: 4)); second.tap()
        XCTAssertTrue(app.navigationBars["Included Item"].waitForExistence(timeout: 4))
        let quantity = app.textFields["BundleMemberQuantity"]
        XCTAssertTrue(quantity.waitForExistence(timeout: 3))
        if submitKeyboard { replaceText(in: quantity, with: "3") }
        else { enterQuantity("BundleMemberQuantity", "3") }
        if submitKeyboard { quantity.typeText("\n") }
        // Same keyboard-dismissal transition as the bundle-quantity save above.
        XCTAssertTrue(waitForHittable(app.buttons["SaveBundleMember"]))
        app.buttons["SaveBundleMember"].tap()
        XCTAssertTrue(app.navigationBars["Included Item"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["EditBundleMember-\(root)-1"].waitForExistence(timeout: 4))
        app.buttons["RemoveBundleMember-\(root)-0"].tap()
        XCTAssertTrue(app.buttons["EditBundleMember-\(root)-1"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["$283.50"].firstMatch.exists)
        let expanded = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        expanded.name = "\(kind) composer - edited bundle retains group and remaining repeated member"
        expanded.lifetime = .keepAlways; add(expanded)
        let save = app.buttons["SaveBillingDocument"]
        let composerNavigation = app.navigationBars["New \(kind)"]
        XCTAssertTrue(composerNavigation.buttons["SaveBillingDocument"].waitForExistence(timeout: 4),
                      "Create must stay in the sheet toolbar, not below the visible form.")
        XCTAssertEqual(app.buttons.matching(identifier: "SaveBillingDocument").count, 1)
        // A single accessibility predicate can consume the four-second override
        // on CI. Use the same bounded readiness wait as the bundle editors.
        let saveIsHittable = waitForHittable(save)
        if !saveIsHittable {
            retainNavigationFailure(app, name: "Edited \(kind.lowercased()) primary action is not reachable")
        }
        XCTAssertTrue(saveIsHittable, "The edited document must be saveable from its toolbar.")
        XCTAssertTrue(composerNavigation.frame.contains(save.frame), "The full primary action must be visible.")
        XCTAssertTrue(save.isEnabled); save.tap()
        let savedCustomer = app.staticTexts["ManagementBillingSavedCustomer"]
        if !savedCustomer.waitForExistence(timeout: 5) {
            retainNavigationFailure(app, name: "Original \(kind.lowercased()) save did not reach confirmation")
        }
        XCTAssertTrue(savedCustomer.exists)
        XCTAssertTrue(waitForHittable(savedCustomer), "Confirmation must open at the saved customer without extra scrolling.")
        XCTAssertEqual(savedCustomer.label, "Blue Ridge Dental")
        app.buttons["Saved Items"].tap()
        let summary = app.staticTexts["ManagementBillingSavedItems"]
        XCTAssertTrue(summary.waitForExistence(timeout: 4))
        XCTAssertTrue(summary.label.contains("Electrical Repair Bundle"))
        XCTAssertTrue(summary.label.contains("$283.50"))
        XCTAssertTrue(summary.label.contains("Qty 3"))
        XCTAssertEqual(summary.label.components(separatedBy: "Saved diagnostic labor").count, 2)
        XCTAssertFalse(summary.label.contains("BC-L1"))
        let saved = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        saved.name = "\(kind) - original edited bundle saved offline"
        saved.lifetime = .keepAlways; add(saved)
        XCTAssertFalse(app.buttons["SaveBillingDocument"].exists)
        app.buttons["ManagementBillingClose"].tap()
        assertReturnedToManagementSales(app)
        app.terminate()
    }

    @MainActor
    func testNativeBillingReviewRecoversAcceptedInvoiceWithoutPublishingAgain() throws {
        try exerciseNativeBillingReview(recover: true)
    }

    @MainActor
    func testMilestoneBillingReviewOpensOriginalInvoiceAndReturnsWithoutDuplicating() throws {
        try exerciseNativeBillingReview(recover: false, milestone: true)
    }

    @MainActor
    func testMilestoneBillingReviewRetainsDraftWhileOriginalCloudKitRecordIsMissing() throws {
        try exerciseNativeBillingReview(recover: false, milestone: true, missingOriginal: true)
    }

    @MainActor
    func testOfficeRetainsUnusedMilestoneDraftAndReopensOriginalFromInvoices() throws {
        try exerciseNativeBillingReview(recover: false, milestone: true, retain: true)
    }

    @MainActor
    func testRetainedMilestoneScheduleCollectsTheOriginalInvoice() throws {
        try exerciseNativeBillingReview(recover: false, milestone: true, retain: true, jobHandoff: "Schedule & Jobs")
    }

    @MainActor
    func testRetainedMilestoneDocumentationQueueCollectsTheOriginalInvoice() throws {
        try exerciseNativeBillingReview(recover: false, milestone: true, retain: true, jobHandoff: "Onsite Documentation")
    }

    @MainActor
    func testDocumentationQueueShowsUnresolvedCloudKitBillingWithoutClaimingPaid() throws {
        try exerciseDocumentationPending(jobCustomerMissing: false)
    }

    @MainActor
    func testDocumentationQueueRetainsJobsWhileTheirCustomersSync() throws {
        try exerciseDocumentationPending(jobCustomerMissing: true)
    }

    @MainActor
    private func exerciseDocumentationPending(jobCustomerMissing: Bool) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures",
            "-uiTestSeedCollectibleJob", "-uiTestDocumentationCustomerPending",
            "-GunnAirePendingAppRoute", "onsiteDocumentation"]
        if jobCustomerMissing { app.launchArguments.append("-uiTestDocumentationJobPending") }
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Onsite Documentation"].waitForExistence(timeout: 8))
        if jobCustomerMissing {
            XCTAssertTrue(app.staticTexts["DocumentationJobSyncStatus"].waitForExistence(timeout: 4))
            XCTAssertFalse(app.buttons["DocumentationQueueOpenDocuments-\(screenshotServiceCallID)"].exists)
        }
        let notice = app.staticTexts["DocumentationInvoiceSyncStatus"]
        for _ in 0..<8 where !notice.exists || !notice.isHittable { app.swipeUp() }
        XCTAssertTrue(notice.waitForExistence(timeout: 4))
        XCTAssertEqual(notice.label, "Some billing records are still syncing. Payment and closeout status are not confirmed yet.")
        XCTAssertFalse(app.staticTexts["All invoices are finalized and paid."].exists)
        XCTAssertFalse(app.buttons["DocumentationQueueCollectPayment-\(screenshotServiceCallID)"].exists)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Documentation - pending customer relationship is not paid"
        evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    func testReceiptJobAndTransactionChangesKeepAttachmentTypeAndIDTogether() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures",
            "-uiTestSeedCollectibleJob", "-uiTestDocumentLinkTargets",
            "-GunnAirePendingAppRoute", "receiptsBills"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        let job = app.buttons["DocumentServiceCallPicker"], type = app.buttons["DocumentAttachTypePicker"]
        let id = app.textFields["DocumentAttachEntityID"]
        for _ in 0..<8 where !job.exists || !job.isHittable { app.swipeUp() }
        XCTAssertTrue(job.waitForExistence(timeout: 4))
        XCTAssertFalse(id.exists, "Technical IDs should be hidden in the normal receipts workflow")
        XCTAssertFalse(type.exists)
        let choose = app.buttons["ReceiptChooseTransaction"]
        XCTAssertTrue(choose.waitForExistence(timeout: 3)); choose.tap()
        XCTAssertTrue(app.navigationBars["Choose Transaction"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Business or QuickBooks access changed. Close this picker and reconnect before choosing a transaction."].waitForExistence(timeout: 3))
        app.buttons["ReceiptTransactionCategory"].tap(); app.buttons["Estimate"].tap()
        XCTAssertTrue(app.buttons["ReceiptTransactionCancel"].waitForExistence(timeout: 5))
        app.buttons["ReceiptTransactionCancel"].tap()
        XCTAssertTrue(job.waitForExistence(timeout: 3))
        XCTAssertFalse(id.exists)
        func selectJob(_ identifier: String) {
            job.tap()
            let option = app.buttons["DocumentServiceCall-\(identifier)"]
            XCTAssertTrue(option.waitForExistence(timeout: 3)); option.tap()
        }
        func expectEmptyID() {
            let predicate = NSPredicate(format: "value == %@ OR value == %@", "", "QuickBooks Entity ID (optional)")
            expectation(for: predicate, evaluatedWith: id)
            waitForExpectations(timeout: 3)
        }
        selectJob(screenshotServiceCallID)
        let summary = app.descendants(matching: .any)["ReceiptSelectedTransaction"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        XCTAssertTrue(summary.label.contains("Invoice"))
        XCTAssertFalse(app.buttons["ReceiptChooseTransaction"].exists, "A job must keep its original billing target")
        let advanced = app.buttons["Advanced QuickBooks linking"]
        XCTAssertTrue(advanced.waitForExistence(timeout: 3)); advanced.tap()
        XCTAssertEqual(id.value as? String, "100")
        type.tap(); app.buttons["Estimate"].tap()
        expectEmptyID()
        app.buttons["ReceiptRestoreJobTransaction"].tap()
        XCTAssertEqual(id.value as? String, "100")
        XCTAssertTrue(type.label.contains("Invoice"))
        selectJob(maintenanceServiceCallID)
        XCTAssertEqual(id.value as? String, "QBO-UI-DOCUMENT-ESTIMATE")
        XCTAssertTrue(type.label.contains("Estimate"))
        advanced.tap()
        XCTAssertFalse(id.exists)
        XCTAssertTrue(summary.label.contains("Estimate"))
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Receipts - estimate target retains correct transaction type"
        evidence.lifetime = .keepAlways; add(evidence)
        advanced.tap()
        selectJob(screenshotServiceCallID)
        XCTAssertEqual(id.value as? String, "100")
        XCTAssertTrue(type.label.contains("Invoice"))
        job.tap(); app.buttons["None"].tap()
        expectEmptyID()
        XCTAssertTrue(type.label.contains("Invoice"))
        app.buttons["ReceiptChooseTransaction"].tap()
        XCTAssertTrue(app.buttons["ReceiptTransactionCategory"].waitForExistence(timeout: 5))
        app.buttons["ReceiptTransactionCategory"].tap(); app.buttons["Estimate"].tap()
        XCTAssertTrue(app.buttons["ReceiptTransactionCancel"].waitForExistence(timeout: 5))
        app.buttons["ReceiptTransactionCancel"].tap()
        XCTAssertTrue(type.waitForExistence(timeout: 3))
        XCTAssertTrue(type.label.contains("Invoice"), "Cancel must not change the committed transaction type")
        expectEmptyID()
        XCTAssertFalse(app.buttons["Sync Receipts and Bills with QuickBooks"].isEnabled)

        app.terminate()
        app.launchArguments.append("-uiTestReceiptTransactions")
        app.launch()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        for _ in 0..<8 where !choose.exists || !choose.isHittable { app.swipeUp() }
        choose.tap()
        let originalChoice = app.buttons["ReceiptTransaction-Invoice:fixture-original"]
        XCTAssertTrue(originalChoice.waitForExistence(timeout: 3))
        let browserEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        browserEvidence.name = "Receipts - searchable business transaction picker"
        browserEvidence.lifetime = .keepAlways; add(browserEvidence)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3)); search.tap(); search.typeText("RECEIPT-42")
        XCTAssertTrue(originalChoice.exists)
        XCTAssertFalse(app.buttons["ReceiptTransaction-Invoice:fixture-other"].exists)
        originalChoice.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        XCTAssertTrue(summary.label.contains("Invoice #RECEIPT-42"))
        XCTAssertTrue(summary.label.contains("Receipt test customer"))
        XCTAssertFalse(summary.label.contains("fixture-original"))
        XCTAssertFalse(id.exists)
        choose.tap()
        XCTAssertTrue(app.buttons["ReceiptTransactionCategory"].waitForExistence(timeout: 5))
        app.buttons["ReceiptTransactionCategory"].tap(); app.buttons["Estimate"].tap()
        XCTAssertTrue(app.buttons["ReceiptTransactionCancel"].waitForExistence(timeout: 5))
        app.buttons["ReceiptTransactionCancel"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        XCTAssertTrue(summary.label.contains("Invoice #RECEIPT-42"))
        advanced.tap()
        XCTAssertEqual(id.value as? String, "fixture-original")
        XCTAssertTrue(type.label.contains("Invoice"))
        advanced.tap()
        let pickerEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        pickerEvidence.name = "Receipts - human-readable original survives search and cancel"
        pickerEvidence.lifetime = .keepAlways; add(pickerEvidence)
        choose.tap()
        XCTAssertTrue(app.buttons["ReceiptTransactionCategory"].waitForExistence(timeout: 5))
        app.buttons["ReceiptTransactionCategory"].tap(); app.buttons["Estimate"].tap()
        let estimateChoice = app.buttons["ReceiptTransaction-Estimate:fixture-original"]
        XCTAssertTrue(estimateChoice.waitForExistence(timeout: 3)); estimateChoice.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        XCTAssertTrue(summary.label.contains("Estimate #RECEIPT-42"))
        advanced.tap()
        XCTAssertEqual(id.value as? String, "fixture-original")
        XCTAssertTrue(type.label.contains("Estimate"), "An equal provider ID in another category still needs the new type")
        advanced.tap()
        XCTAssertTrue(app.buttons["ReceiptRemoveTransaction"].waitForExistence(timeout: 5))
        app.buttons["ReceiptRemoveTransaction"].tap()
        XCTAssertFalse(summary.exists)
        advanced.tap()
        expectEmptyID()
    }

    @MainActor
    func testReceiptRejectsAnotherJobsScheduledEstimateAndRecoversOriginalTarget() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures",
            "-uiTestSeedCollectibleJob", "-uiTestDocumentLinkTargets", "-uiTestScheduledEstimateJobMismatch",
            "-GunnAirePendingAppRoute", "receiptsBills"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        let job = app.buttons["DocumentServiceCallPicker"], id = app.textFields["DocumentAttachEntityID"]
        for _ in 0..<8 where !job.exists || !job.isHittable { app.swipeUp() }
        XCTAssertTrue(job.waitForExistence(timeout: 4))
        XCTAssertFalse(id.exists)
        let advanced = app.buttons["Advanced QuickBooks linking"]
        XCTAssertTrue(advanced.waitForExistence(timeout: 3)); advanced.tap()
        func selectJob(_ identifier: String) {
            job.tap()
            let option = app.buttons["DocumentServiceCall-\(identifier)"]
            XCTAssertTrue(option.waitForExistence(timeout: 3)); option.tap()
        }
        func expectUnresolved() {
            let empty = NSPredicate(format: "value == %@ OR value == %@", "", "QuickBooks Entity ID (optional)")
            expectation(for: empty, evaluatedWith: id); waitForExpectations(timeout: 3)
            XCTAssertTrue(app.staticTexts["The linked transaction needs sync or review. No QuickBooks transaction is selected."].waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons["Sync Receipts and Bills with QuickBooks"].isEnabled)
        }
        selectJob(screenshotServiceCallID)
        expectUnresolved()
        selectJob(maintenanceServiceCallID)
        XCTAssertEqual(id.value as? String, "QBO-UI-DOCUMENT-ESTIMATE")
        XCTAssertTrue(app.buttons["DocumentAttachTypePicker"].label.contains("Estimate"))
        selectJob(screenshotServiceCallID)
        expectUnresolved()
        advanced.tap()
        XCTAssertFalse(id.exists)
        XCTAssertFalse(app.buttons["ReceiptChooseTransaction"].exists)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Receipts - wrong scheduled job leaves original transaction unresolved"
        evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    func testDocumentationBillingReviewReturnsToTheOriginalWorkspace() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures",
            "-uiTestSeedCollectibleJob", "-uiTestUnconfirmedInvoiceBalance"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        revealSidebarDestination("Onsite Documentation", in: app).tap()
        XCTAssertTrue(app.navigationBars["Onsite Documentation"].waitForExistence(timeout: 5))
        let review = app.buttons["DocumentationReviewInvoices"]
        for _ in 0..<8 where !review.exists || !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.waitForExistence(timeout: 4)); review.tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 5))
        revealSidebarDestination("Onsite Documentation", in: app).tap()
        XCTAssertTrue(app.navigationBars["Onsite Documentation"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["DocumentationInvoiceSyncStatus"].exists)
        XCTAssertFalse(app.buttons["DocumentationQueueCollectPayment-\(screenshotServiceCallID)"].exists)
        let status = app.staticTexts["DocumentationInvoiceStatus-\(screenshotInvoiceID)"]
        for _ in 0..<8 where !status.exists || !status.isHittable { app.swipeUp() }
        XCTAssertTrue(status.waitForExistence(timeout: 4))
        XCTAssertEqual(status.label, "$189.00 • Review")
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Documentation - billing review returns without collecting an unverified balance"
        evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    private func exerciseNativeBillingReview(recover: Bool, bundle: Bool = false, milestone: Bool = false, missingOriginal: Bool = false, retain: Bool = false, jobHandoff: String? = nil) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-appStoreScreenshotFixtures",
            "-uiTestSeedCollectibleJob", "-uiTestNativeBillingReview", "-uiTestForceQuickBooksDisconnected"]
        // A launch-domain route stays pinned even after a runtime handoff.
        // Cross-workspace journeys must enter through ordinary navigation.
        if jobHandoff == nil { app.launchArguments += ["-GunnAirePendingAppRoute", "invoices"] }
        if recover { app.launchArguments.append("-uiTestNativeBillingAccepted") }
        if bundle { app.launchArguments.append("-uiTestBillingBundleReview") }
        if milestone { app.launchArguments.append("-uiTestMilestoneOriginalReview") }
        if missingOriginal { app.launchArguments.append("-uiTestMilestoneOriginalMissing") }
        if retain { app.launchArguments.append("-uiTestRetainMilestoneDraft") }
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        if jobHandoff != nil { revealSidebarDestination("Invoices", in: app).tap() }
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))
        let review = app.buttons["BillingReview-\(screenshotInvoiceID)"]
        if !review.exists {
            let customer = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blue Ridge Dental")).firstMatch
            for _ in 0..<8 where !customer.exists || !customer.isHittable { app.swipeUp() }
            XCTAssertTrue(customer.waitForExistence(timeout: 4)); customer.tap()
        }
        for _ in 0..<8 where !review.exists || !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.waitForExistence(timeout: 4)); review.tap()
        XCTAssertTrue(app.navigationBars["Billing Review"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["BillingReviewStatus"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["CustomerRef"].exists)
        XCTAssertFalse(app.staticTexts["connectionRevision"].exists)
        if bundle {
            XCTAssertTrue(app.staticTexts["Saved repair bundle"].waitForExistence(timeout: 4))
            XCTAssertTrue(app.staticTexts["$189.00"].exists, "A bundle displays its component sum, not the zero-price header.")
            XCTAssertFalse(app.staticTexts["First retained labor"].exists)
            let components = app.buttons["BillingBundleComponents"].firstMatch
            XCTAssertTrue(components.waitForExistence(timeout: 4)); components.tap()
            XCTAssertTrue(app.staticTexts["First retained labor"].waitForExistence(timeout: 4))
            XCTAssertTrue(app.staticTexts["Second retained labor"].exists)
            XCTAssertEqual(app.staticTexts.matching(identifier: "1 × $94.50").count, 2, "Repeated members keep separate sold quantities and prices.")
            XCTAssertFalse(app.staticTexts["GroupLineDetail"].exists)
            XCTAssertFalse(app.staticTexts["BILLING-UI-GROUP"].exists)
            let bundleEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            bundleEvidence.name = "Billing - expanded original bundle with repeated components"
            bundleEvidence.lifetime = .keepAlways; add(bundleEvidence)
        }
        if milestone {
            let open = app.buttons["BillingReviewOpenMilestoneOriginal"]
            XCTAssertFalse(app.buttons["BillingReviewPublish"].exists)
            XCTAssertFalse(app.buttons["BillingReviewCancel"].exists)
            if missingOriginal {
                XCTAssertTrue(app.staticTexts["BillingReviewMilestoneSyncPending"].waitForExistence(timeout: 4))
                XCTAssertFalse(open.exists)
                app.buttons["BillingReviewCheckMilestoneOriginal"].tap()
                XCTAssertTrue(app.staticTexts["BillingReviewMilestoneSyncPending"].exists)
                XCTAssertFalse(app.buttons["BillingReviewPublish"].exists)
            } else {
                XCTAssertTrue(open.waitForExistence(timeout: 4)); open.tap()
                XCTAssertTrue(app.navigationBars["Original Invoice"].waitForExistence(timeout: 4))
                XCTAssertTrue(app.staticTexts["ProjectMilestoneAllocationLocked"].exists)
                XCTAssertTrue(app.staticTexts["ProjectMilestoneSavedSubtotal"].exists)
                XCTAssertFalse(app.buttons["InvoicePrimaryAction"].exists)
                let originalEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                originalEvidence.name = "Milestone - original saved invoice handoff"
                originalEvidence.lifetime = .keepAlways; add(originalEvidence)
                app.navigationBars["Original Invoice"].buttons.firstMatch.tap()
                XCTAssertTrue(app.navigationBars["Billing Review"].waitForExistence(timeout: 4))
                XCTAssertTrue(open.waitForExistence(timeout: 4))
                app.buttons["BillingReviewCheckMilestoneOriginal"].tap()
                XCTAssertTrue(open.waitForExistence(timeout: 4))
                XCTAssertFalse(app.staticTexts["BillingReviewMessage"].exists, "Returning and checking again must use a fresh workflow owner, not a cancelled run.")
                XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "CancellationError")).firstMatch.exists)
                if retain {
                    let action = app.buttons["BillingReviewRetainMilestoneDraft"]
                    XCTAssertTrue(action.waitForExistence(timeout: 4)); action.tap()
                    let confirm = app.buttons["Retain duplicate draft"]
                    XCTAssertTrue(confirm.waitForExistence(timeout: 4)); confirm.tap()
                    let retained = app.staticTexts.matching(NSPredicate(format: "label == %@", "Duplicate draft retained")).firstMatch
                    XCTAssertTrue(retained.waitForExistence(timeout: 5))
                    XCTAssertFalse(action.exists)
                    XCTAssertFalse(app.buttons["BillingReviewPublish"].exists)
                    XCTAssertTrue(open.exists)
                    app.buttons["BillingReviewRetainedDraftDetails"].tap()
                    let retainedEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                    retainedEvidence.name = "Milestone - reviewed duplicate remains available without another bill"
                    retainedEvidence.lifetime = .keepAlways; add(retainedEvidence)
                    app.navigationBars["Billing Review"].buttons.firstMatch.tap()
                    XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 4))
                    let disclosure = app.buttons["Retained milestone drafts (1)"]
                    for _ in 0..<12 where !disclosure.exists || !disclosure.isHittable { app.swipeUp() }
                    XCTAssertTrue(disclosure.waitForExistence(timeout: 4)); disclosure.tap()
                    let saved = app.buttons["RetainedMilestoneDraft-\(screenshotInvoiceID)"]
                    XCTAssertTrue(saved.waitForExistence(timeout: 4)); saved.tap()
                    XCTAssertTrue(retained.waitForExistence(timeout: 4))
                    XCTAssertTrue(open.waitForExistence(timeout: 4)); open.tap()
                    XCTAssertTrue(app.navigationBars["Original Invoice"].waitForExistence(timeout: 4))
                    XCTAssertTrue(app.staticTexts["ProjectMilestoneSavedSubtotal"].exists)
                    app.navigationBars["Original Invoice"].buttons.firstMatch.tap()
                    XCTAssertTrue(retained.waitForExistence(timeout: 4))
                }
            }
        } else if recover {
            app.buttons["BillingReviewRecover"].tap()
            let message = app.staticTexts["BillingReviewMessage"]
            XCTAssertTrue(message.waitForExistence(timeout: 4))
            XCTAssertTrue(message.label.contains("recovered without another publication"))
            XCTAssertFalse(app.buttons["BillingReviewPublish"].exists)
        } else {
            let cancel = app.buttons["BillingReviewCancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 4)); cancel.tap()
            let message = app.staticTexts["BillingReviewMessage"]
            XCTAssertTrue(message.waitForExistence(timeout: 4))
            XCTAssertTrue(message.label.contains("No QuickBooks record was deleted"))
        }
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = milestone ? "Milestone - original review after return or sync wait"
            : recover ? "Billing - recover original accepted invoice" : "Billing - cancel only unsent proposal"
        evidence.lifetime = .keepAlways; add(evidence)
        app.navigationBars["Billing Review"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 4))
        if retain {
            XCTAssertTrue(app.buttons["RetainedMilestoneDraft-\(screenshotInvoiceID)"].waitForExistence(timeout: 4))
            XCTAssertFalse(review.exists, "The retained draft must not remain in the active invoice list.")
        } else { XCTAssertTrue(review.waitForExistence(timeout: 4)) }
        if let jobHandoff {
            revealSidebarDestination(jobHandoff, in: app).tap()
            let scheduleHandoff = jobHandoff == "Schedule & Jobs"
            XCTAssertTrue(app.navigationBars[scheduleHandoff ? "Schedule" : "Onsite Documentation"].waitForExistence(timeout: 4))
            let collect = scheduleHandoff ? app.buttons["Collect"].firstMatch
                : app.buttons["DocumentationQueueCollectPayment-\(screenshotServiceCallID)"]
            for _ in 0..<12 where !collect.exists || !collect.isHittable { app.swipeUp() }
            if scheduleHandoff {
                XCTAssertTrue(app.staticTexts["Due $189.00"].exists,
                    "The retained draft's zero contribution must not label the job paid.")
            }
            XCTAssertTrue(collect.waitForExistence(timeout: 4)); collect.tap()
            if scheduleHandoff {
                XCTAssertTrue(app.navigationBars["Finalize Invoice"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.staticTexts["Blue Ridge Dental"].exists)
                XCTAssertTrue(app.staticTexts["Balance due: $189.00"].exists,
                    "A job still linked to the retained draft must collect the reviewed original, never the zero-balance alias.")
            } else {
                // An explicit field "Collect Payment" opens the contactless guide in
                // the Payments workspace (storeFieldPaymentCollectionRoute); the
                // guide and the Collect list must both resolve the reviewed original.
                XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.navigationBars["Contactless Payment"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.staticTexts["Customer, Blue Ridge Dental"].exists)
                let savedBalance = app.descendants(matching: .any)["ContactlessSavedBalance"]
                XCTAssertTrue(savedBalance.waitForExistence(timeout: 4))
                XCTAssertTrue(savedBalance.label.contains("$189.00"),
                    "A job still linked to the retained draft must collect the reviewed original, never the zero-balance alias.")
                XCTAssertTrue(app.descendants(matching: .any)["InvoiceCollectionActions-\(milestoneOriginalInvoiceID)"].exists,
                    "The Collect list must offer the reviewed original invoice.")
                XCTAssertFalse(app.descendants(matching: .any)["InvoiceCollectionActions-\(screenshotInvoiceID)"].exists,
                    "The retained draft must not be offered for collection.")
            }
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Retained duplicate draft.")).firstMatch.exists)
            let handoffEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            handoffEvidence.name = "Retained milestone - \(jobHandoff) opens original collection"
            handoffEvidence.lifetime = .keepAlways; add(handoffEvidence)
            if !scheduleHandoff {
                app.navigationBars["Contactless Payment"].buttons["Done"].tap()
                XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 4))
                XCTAssertTrue(app.segmentedControls["PaymentsWorkspacePicker"].buttons["Collect"].isSelected)
            }
        }
    }

    @MainActor
    func testExistingQuickBooksLinkReviewCancelsAndReturnsToManagement() throws {
        try exerciseExistingQuickBooksLinks(lostReply: false)
    }

    @MainActor
    func testExistingQuickBooksLinkReviewRecoversConfirmedDecisionWithoutAnotherPost() throws {
        try exerciseExistingQuickBooksLinks(lostReply: true)
    }

    @MainActor
    func testExistingQuickBooksLinkReviewCancelsAfterReconnection() throws {
        try exerciseExistingQuickBooksLinks(lostReply: false, reconnected: true)
    }

    @MainActor
    func testExistingQuickBooksLinksOfferOfflineRecoveryWithoutDeviceOAuth() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob", "-uiTestForceQuickBooksDisconnected", "-uiTestExistingQuickBooksLinks",
            "-uiTestExistingLinksOffline", "-GunnAirePendingAppRoute", "quickBooksManagement"]
        app.launch()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let link = app.buttons["ExistingQBOLinksLink"]
        for _ in 0..<8 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 4)); link.tap()
        XCTAssertTrue(app.navigationBars["Existing QuickBooks links"].waitForExistence(timeout: 4))
        let retry = app.buttons["ExistingQBOLinkRetryConnection"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5)); XCTAssertTrue(retry.isEnabled)
        XCTAssertTrue(app.staticTexts["ExistingQBOLinkMessage"].exists)
        XCTAssertFalse(app.buttons["ExistingQBOLinkConfirm"].exists)
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 5)); XCTAssertTrue(retry.isEnabled)
        XCTAssertFalse(app.buttons["ExistingQBOLinkPreview"].exists)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Existing links - offline business connection and retry"
        evidence.lifetime = .keepAlways; add(evidence)
        app.navigationBars["Existing QuickBooks links"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 4))
    }

    @MainActor
    private func exerciseExistingQuickBooksLinks(lostReply: Bool, reconnected: Bool = false) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob", "-uiTestForceQuickBooksDisconnected", "-uiTestExistingQuickBooksLinks",
            "-GunnAirePendingAppRoute", "quickBooksManagement"]
        if lostReply { app.launchArguments.append("-uiTestExistingLinksLostReply") }
        if reconnected { app.launchArguments.append("-uiTestExistingLinksReconnected") }
        app.launch()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let link = app.buttons["ExistingQBOLinksLink"]
        for _ in 0..<8 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 4)); link.tap()
        XCTAssertTrue(app.navigationBars["Existing QuickBooks links"].waitForExistence(timeout: 4))
        let choice = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ExistingQBOSelect-Customer:")).firstMatch
        for _ in 0..<8 where !choice.isHittable { app.swipeUp() }
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        let preview = app.buttons["ExistingQBOLinkPreview"]
        func requireSelection(_ selected: Bool) {
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", selected ? "Selected" : "Not selected"), object: choice)
            // Hosted accessibility snapshots can consume several seconds before
            // the first predicate result. Keep a bounded wait and the exact
            // value/trait/action assertions; never tap again to mask a lost tap.
            let result = XCTWaiter.wait(for: [changed], timeout: 8)
            if result != .completed {
                retainNavigationFailure(app, name: "Existing link selection state did not settle")
            }
            XCTAssertEqual(result, .completed, "The record must report its exact current selection state.")
            XCTAssertEqual(choice.isSelected, selected)
            XCTAssertEqual(preview.label, "Review selected (\(selected ? 1 : 0))")
            if preview.isEnabled != selected {
                let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                evidence.name = "Existing link selection eligibility mismatch"
                evidence.lifetime = .keepAlways; add(evidence)
            }
            XCTAssertEqual(preview.isEnabled, selected)
        }
        requireSelection(false)
        XCTAssertTrue(choice.isEnabled)
        // Selecting the record is a whole-row action, not a switch at a
        // proportional screen coordinate. Each action must change exactly once.
        choice.tap(); requireSelection(true)
        choice.tap(); requireSelection(false)
        choice.tap(); requireSelection(true)
        let selectionEvidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        selectionEvidence.name = "Selected existing QuickBooks records"
        selectionEvidence.lifetime = .keepAlways; add(selectionEvidence)
        for _ in 0..<6 where !preview.isHittable { app.swipeUp() }
        XCTAssertTrue(preview.isEnabled); preview.tap()
        let confirm = app.buttons["ExistingQBOLinkConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        if reconnected {
            app.buttons["ExistingQBOLinkRecover"].tap()
            let explanation = app.staticTexts["QuickBooks was reconnected. Cancel this old review, then review the records with the current connection."]
            XCTAssertTrue(explanation.waitForExistence(timeout: 4))
            XCTAssertFalse(confirm.isEnabled)
        }
        if lostReply {
            confirm.tap()
            let use = app.buttons["Use reviewed links"]
            XCTAssertTrue(use.waitForExistence(timeout: 3)); use.tap()
            XCTAssertTrue(app.staticTexts["ExistingQBOLinkMessage"].waitForExistence(timeout: 4))
            XCTAssertFalse(confirm.exists)
            app.buttons["ExistingQBOLinkRecover"].tap()
            XCTAssertTrue(app.staticTexts["Shared links confirmed"].waitForExistence(timeout: 4))
            XCTAssertFalse(confirm.exists)
        } else {
            app.buttons["ExistingQBOLinkCancel"].tap()
            XCTAssertTrue(app.staticTexts["Review cancelled"].waitForExistence(timeout: 4))
            XCTAssertFalse(confirm.exists)
        }
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = reconnected ? "Reconnected links cancelled" : lostReply ? "Existing links recovered" : "Existing links cancelled"
        screenshot.lifetime = .keepAlways; add(screenshot)
        app.navigationBars["Existing QuickBooks links"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 4))
    }

    @MainActor
    func testAssignedTechnicianRecordsBilledPartUseAgainstTruckStock() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedInventoryJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()

        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))
        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        XCTAssertTrue(stagePicker.buttons["Billing"].isSelected)

        let recordUse = app.buttons["RecordJobMaterialUse-A1000000-0000-4000-8000-000000000013"]
        for _ in 0..<8 {
            if recordUse.exists && recordUse.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(recordUse.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Invoice 1 • Used 0 • Reserved 1"].exists)
        XCTAssertTrue(app.staticTexts["Available to this job: 3"].exists)
        recordUse.tap()

        XCTAssertTrue(app.staticTexts["Stock use recorded"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Invoice 1 • Used 1 • Reserved 0"].exists)
        XCTAssertFalse(recordUse.exists)
    }

    @MainActor
    func testJobMaterialShortageBecomesAnAdministratorReviewedRestockDraft() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedInventoryShortage"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let documentation = app.buttons["OpenDocumentation-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 {
            if documentation.exists && documentation.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(documentation.waitForExistence(timeout: 3))
        documentation.tap()
        XCTAssertTrue(app.navigationBars["Job Documentation"].waitForExistence(timeout: 10))

        let stagePicker = app.segmentedControls["JobDocumentationStagePicker"]
        XCTAssertTrue(stagePicker.waitForExistence(timeout: 3))
        stagePicker.buttons["Billing"].tap()

        let recordUse = app.buttons["RecordJobMaterialUse-A1000000-0000-4000-8000-000000000013"]
        for _ in 0..<8 {
            if recordUse.exists && recordUse.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(recordUse.waitForExistence(timeout: 3))
        recordUse.tap()
        XCTAssertTrue(app.staticTexts["Stock use recorded"].waitForExistence(timeout: 3))

        let requestRestock = app.buttons["RequestRestock-A1000000-0000-4000-8000-000000000013"]
        for _ in 0..<4 {
            if requestRestock.exists && requestRestock.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(requestRestock.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Truck – UI Test Technician needs 1.5 to reach its reorder point"].exists)
        requestRestock.tap()

        let requestStatus = app.staticTexts["RestockRequestStatus-A1000000-0000-4000-8000-000000000013"]
        XCTAssertTrue(requestStatus.waitForExistence(timeout: 3))
        XCTAssertTrue(requestStatus.label.hasPrefix("Requested • PO-"))

        let jobBackButton = app.navigationBars["Job Documentation"].buttons.firstMatch
        XCTAssertTrue(jobBackButton.exists)
        jobBackButton.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let receiptsBills = revealSidebarDestination("Receipts & Bills", in: app)
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))
        let workspacePicker = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Purchasing"].tap()

        let prepareDraft = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'PrepareRestockRequest-'")
        ).firstMatch
        for _ in 0..<10 {
            if prepareDraft.exists && prepareDraft.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(prepareDraft.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Field restock request • review the supplier, quantity, and cost before creating an order."].exists)
        prepareDraft.tap()

        let preparedMessage = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'Prepared PO-'")
        ).firstMatch
        XCTAssertTrue(preparedMessage.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Draft"].exists)
        XCTAssertFalse(prepareDraft.exists)
    }

    @MainActor
    func testAdministratorRecordsSupplierEvidenceBeforeReceivingAPurchaseOrder() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPurchaseOrderDraft"
        ]
        app.launch()

        let receiptsBills = app.staticTexts["Receipts & Bills"]
        if !receiptsBills.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(receiptsBills.waitForExistence(timeout: 3))
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Purchasing"].tap()

        let confirmOrder = app.buttons["ConfirmPurchaseOrder-A1000000-0000-4000-8000-000000000018"]
        for _ in 0..<8 where !confirmOrder.exists || !confirmOrder.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(confirmOrder.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Receive Shipment"].exists)
        confirmOrder.tap()

        XCTAssertTrue(app.navigationBars["Confirm Supplier Order"].waitForExistence(timeout: 10))
        let reference = app.textFields["SupplierOrderReference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 3))
        reference.tap()
        reference.typeText("JS-UI-48291\n")

        let location = app.textFields["SupplierOrderLocation"]
        XCTAssertTrue(location.waitForExistence(timeout: 3))
        location.tap()
        location.typeText("Winston-Salem")

        let recordConfirmation = app.buttons["ConfirmSupplierOrder"]
        XCTAssertTrue(recordConfirmation.isEnabled)
        recordConfirmation.tap()

        XCTAssertFalse(app.navigationBars["Confirm Supplier Order"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))
        XCTAssertTrue(
            app.descendants(matching: .any)["SupplierOrderEvidence-A1000000-0000-4000-8000-000000000018"]
                .waitForExistence(timeout: 3)
        )
        XCTAssertTrue(app.staticTexts["Ordered"].exists)
        let receiveShipment = app.buttons["ReceiveShipment-A1000000-0000-4000-8000-000000000018"]
        XCTAssertTrue(receiveShipment.waitForExistence(timeout: 3))
        XCTAssertFalse(confirmOrder.exists)

        receiveShipment.tap()
        XCTAssertTrue(app.navigationBars["Receive Shipment"].waitForExistence(timeout: 10))

        let note = app.textFields["PurchaseOrderReceiptNote"]
        XCTAssertTrue(waitForHittable(note))
        note.tap()
        note.typeText("Packing slip UI-1; one unit backordered.")

        let doneEditingShipment = app.buttons["Done Editing Shipment"]
        XCTAssertTrue(doneEditingShipment.waitForExistence(timeout: 3))
        doneEditingShipment.tap()

        let quantity = app.textFields["PurchaseOrderReceiptQuantity"]
        XCTAssertTrue(waitForHittable(quantity))
        replaceText(in: quantity, with: "1")
        XCTAssertEqual(quantity.value as? String, "1", app.debugDescription)
        XCTAssertTrue(doneEditingShipment.waitForExistence(timeout: 3))
        doneEditingShipment.tap()

        let confirmReceipt = app.buttons["ConfirmPurchaseOrderReceipt"]
        let receiptEnabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"),
            object: confirmReceipt
        )
        XCTAssertEqual(XCTWaiter.wait(for: [receiptEnabled], timeout: 3), .completed)
        confirmReceipt.tap()

        XCTAssertFalse(app.navigationBars["Receive Shipment"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.staticTexts["Partially Received"].waitForExistence(timeout: 3))
        let receivingSummary = app.staticTexts[
            "PurchaseOrderReceivingSummary-A1000000-0000-4000-8000-000000000018"
        ]
        XCTAssertTrue(receivingSummary.waitForExistence(timeout: 3))
        XCTAssertTrue(receivingSummary.label.contains("1 of 2 received"))
        XCTAssertTrue(receivingSummary.label.contains("1 backordered"))
        XCTAssertTrue(app.buttons["Receive Balance"].exists)

        let recordBill = app.buttons["RecordVendorBill-A1000000-0000-4000-8000-000000000018"]
        for _ in 0..<8 where !recordBill.exists || !recordBill.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(recordBill.waitForExistence(timeout: 3))
        XCTAssertTrue(recordBill.isHittable)
        recordBill.tap()

        XCTAssertTrue(app.navigationBars["Record Vendor Bill"].waitForExistence(timeout: 10))
        let invoiceNumber = app.textFields["PurchaseOrderBillInvoiceNumber"]
        XCTAssertTrue(invoiceNumber.waitForExistence(timeout: 3))
        invoiceNumber.tap()
        invoiceNumber.typeText("JS-UI-INV-1")

        let doneEditingBill = app.buttons["Done Editing Vendor Bill"]
        if doneEditingBill.exists && doneEditingBill.isHittable {
            doneEditingBill.tap()
        }

        let billDocument = app.textFields["PurchaseOrderBillDocumentName"]
        for _ in 0..<6 where !billDocument.exists || !billDocument.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(billDocument.waitForExistence(timeout: 3))
        XCTAssertTrue(billDocument.isHittable)
        billDocument.tap()
        billDocument.typeText("johnstone-ui-invoice.pdf")
        if doneEditingBill.exists && doneEditingBill.isHittable {
            doneEditingBill.tap()
        }

        let quickBooksBillID = app.textFields["PurchaseOrderBillQuickBooksID"]
        for _ in 0..<3 where !quickBooksBillID.exists || !quickBooksBillID.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(quickBooksBillID.waitForExistence(timeout: 3))
        XCTAssertTrue(quickBooksBillID.isHittable)
        quickBooksBillID.tap()
        quickBooksBillID.typeText("QBO-BILL-UI-1")
        if doneEditingBill.exists && doneEditingBill.isHittable {
            doneEditingBill.tap()
        }

        let confirmBill = app.buttons["ConfirmPurchaseOrderBill"]
        XCTAssertTrue(confirmBill.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmBill.isEnabled)
        confirmBill.tap()

        XCTAssertFalse(app.navigationBars["Record Vendor Bill"].waitForExistence(timeout: 1))
        let billMatch = app.staticTexts[
            "PurchaseOrderBillMatch-A1000000-0000-4000-8000-000000000018"
        ]
        XCTAssertTrue(billMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(billMatch.label.contains("1 of 2 billed"))
        XCTAssertTrue(recordBill.exists)
    }

    @MainActor
    func testAdministratorCompletesMultiLinePurchaseOrderReceiptAndBillHandoff() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedMultiLinePurchaseOrderDraft"
        ]
        app.launch()

        let receiptsBills = app.staticTexts["Receipts & Bills"]
        if !receiptsBills.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(receiptsBills.waitForExistence(timeout: 3))
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Purchasing"].tap()

        let confirmOrder = app.buttons["ConfirmPurchaseOrder-A1000000-0000-4000-8000-000000000018"]
        for _ in 0..<8 where !confirmOrder.exists || !confirmOrder.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(confirmOrder.waitForExistence(timeout: 3))
        confirmOrder.tap()

        XCTAssertTrue(app.navigationBars["Confirm Supplier Order"].waitForExistence(timeout: 10))
        let lineCountSummary = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "2 item lines")
        ).firstMatch
        XCTAssertTrue(lineCountSummary.waitForExistence(timeout: 3))
        let reference = app.textFields["SupplierOrderReference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 3))
        reference.tap()
        reference.typeText("JS-UI-MULTI-100")
        let doneSupplier = app.buttons["Done Editing Supplier Order"]
        if doneSupplier.exists && doneSupplier.isHittable {
            doneSupplier.tap()
        }
        let supplierLineCosts = app.textFields.matching(
            NSPredicate(format: "identifier BEGINSWITH 'SupplierOrderUnitCost'")
        )
        for _ in 0..<6 where supplierLineCosts.count < 2 {
            app.swipeUp()
        }
        XCTAssertEqual(supplierLineCosts.count, 2)
        let recordConfirmation = app.buttons["ConfirmSupplierOrder"]
        XCTAssertTrue(recordConfirmation.isEnabled)
        recordConfirmation.tap()

        let receiveShipment = app.buttons["ReceiveShipment-A1000000-0000-4000-8000-000000000018"]
        XCTAssertTrue(receiveShipment.waitForExistence(timeout: 3))
        receiveShipment.tap()
        XCTAssertTrue(app.navigationBars["Receive Shipment"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["PurchaseOrderReceiptLine"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.textFields["PurchaseOrderReceiptQuantity"].value as? String, "2")
        let firstReceipt = app.buttons["ConfirmPurchaseOrderReceipt"]
        XCTAssertTrue(firstReceipt.isEnabled)
        firstReceipt.tap()

        XCTAssertTrue(app.staticTexts["Partially Received"].waitForExistence(timeout: 3))
        let receivingSummary = app.staticTexts[
            "PurchaseOrderReceivingSummary-A1000000-0000-4000-8000-000000000018"
        ]
        XCTAssertTrue(receivingSummary.waitForExistence(timeout: 3))
        XCTAssertTrue(receivingSummary.label.contains("2 of 3 received"))

        let receiveBalance = app.buttons["ReceiveShipment-A1000000-0000-4000-8000-000000000018"]
        XCTAssertTrue(receiveBalance.waitForExistence(timeout: 3))
        receiveBalance.tap()
        XCTAssertTrue(app.navigationBars["Receive Shipment"].waitForExistence(timeout: 10))
        let remainingLine = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Premium Pleated Filter")
        ).firstMatch
        XCTAssertTrue(remainingLine.waitForExistence(timeout: 3))
        XCTAssertEqual(app.textFields["PurchaseOrderReceiptQuantity"].value as? String, "1")
        let finalReceipt = app.buttons["ConfirmPurchaseOrderReceipt"]
        XCTAssertTrue(finalReceipt.isEnabled)
        finalReceipt.tap()

        let completedReceivingMessage = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "PO-UI-CONFIRM is complete")
        ).firstMatch
        XCTAssertTrue(completedReceivingMessage.waitForExistence(timeout: 3))
        let recordBill = app.buttons["RecordVendorBill-A1000000-0000-4000-8000-000000000018"]
        for _ in 0..<8 where !recordBill.exists || !recordBill.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(recordBill.waitForExistence(timeout: 3))
        recordBill.tap()

        XCTAssertTrue(app.navigationBars["Record Vendor Bill"].waitForExistence(timeout: 10))
        let invoiceNumber = app.textFields["PurchaseOrderBillInvoiceNumber"]
        XCTAssertTrue(invoiceNumber.waitForExistence(timeout: 3))
        invoiceNumber.tap()
        invoiceNumber.typeText("JS-UI-MULTI-INV-100")
        let doneBill = app.buttons["Done Editing Vendor Bill"]
        if doneBill.exists && doneBill.isHittable {
            doneBill.tap()
        }
        let billLineQuantities = app.textFields.matching(
            NSPredicate(format: "identifier BEGINSWITH 'PurchaseOrderBillQuantity'")
        )
        for _ in 0..<6 where billLineQuantities.count < 2 {
            app.swipeUp()
        }
        XCTAssertEqual(billLineQuantities.count, 2)
        let confirmBill = app.buttons["ConfirmPurchaseOrderBill"]
        for _ in 0..<6 where !confirmBill.exists || !confirmBill.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(confirmBill.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmBill.isEnabled)
        confirmBill.tap()

        let matchedMessage = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Recorded vendor invoice JS-UI-MULTI-INV-100")
        ).firstMatch
        XCTAssertTrue(matchedMessage.waitForExistence(timeout: 3))
        XCTAssertTrue(matchedMessage.label.contains("Three-Way Matched"))
        XCTAssertTrue(matchedMessage.label.contains("3 billed"))
    }

    @MainActor
    func testAdministratorReceivesSerializedEquipmentAndAddsTheInstalledCustomerSystem() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedSerializedPurchaseOrderDraft"
        ]
        app.launch()

        let receiptsBills = app.staticTexts["Receipts & Bills"]
        if !receiptsBills.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(receiptsBills.waitForExistence(timeout: 3))
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Purchasing"].tap()

        let confirmOrder = app.buttons["ConfirmPurchaseOrder-A1000000-0000-4000-8000-000000000018"]
        for _ in 0..<8 where !confirmOrder.exists || !confirmOrder.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(confirmOrder.waitForExistence(timeout: 3))
        confirmOrder.tap()

        XCTAssertTrue(app.navigationBars["Confirm Supplier Order"].waitForExistence(timeout: 10))
        let reference = app.textFields["SupplierOrderReference"]
        XCTAssertTrue(reference.waitForExistence(timeout: 3))
        reference.tap()
        reference.typeText("LEN-UI-SERIAL-100")
        let doneSupplier = app.buttons["Done Editing Supplier Order"]
        if doneSupplier.exists && doneSupplier.isHittable {
            doneSupplier.tap()
        }
        let recordConfirmation = app.buttons["ConfirmSupplierOrder"]
        XCTAssertTrue(recordConfirmation.waitForExistence(timeout: 3))
        XCTAssertTrue(recordConfirmation.isEnabled)
        recordConfirmation.tap()

        let receiveShipment = app.buttons["ReceiveShipment-A1000000-0000-4000-8000-000000000018"]
        XCTAssertTrue(receiveShipment.waitForExistence(timeout: 3))
        receiveShipment.tap()
        XCTAssertTrue(app.navigationBars["Receive Shipment"].waitForExistence(timeout: 10))
        let manufacturer = app.textFields["PurchaseOrderReceiptManufacturer"]
        for _ in 0..<4 where !manufacturer.exists || !manufacturer.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(manufacturer.waitForExistence(timeout: 3))
        manufacturer.tap()
        manufacturer.typeText("Lennox")
        let doneReceipt = app.buttons["Done Editing Shipment"]
        if doneReceipt.waitForExistence(timeout: 1), doneReceipt.isHittable {
            doneReceipt.tap()
        }

        let model = app.textFields["PurchaseOrderReceiptModel"]
        XCTAssertTrue(model.waitForExistence(timeout: 3))
        model.tap()
        model.typeText("ML17XP1-036")
        if doneReceipt.waitForExistence(timeout: 1), doneReceipt.isHittable {
            doneReceipt.tap()
        }

        let serials = app.textFields["PurchaseOrderReceiptSerialNumbers"]
        XCTAssertTrue(serials.waitForExistence(timeout: 3))
        serials.tap()
        serials.typeText("LEN-UI-9000")
        if doneReceipt.exists && doneReceipt.isHittable {
            doneReceipt.tap()
        }
        let serialCount = app.staticTexts["PurchaseOrderReceiptSerialCount"]
        XCTAssertTrue(serialCount.waitForExistence(timeout: 3))
        XCTAssertTrue(serialCount.label.contains("1 of 1"))

        let confirmReceipt = app.buttons["ConfirmPurchaseOrderReceipt"]
        XCTAssertTrue(confirmReceipt.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmReceipt.isEnabled)
        confirmReceipt.tap()

        let capturedMessage = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Captured 1 serialized asset")
        ).firstMatch
        XCTAssertTrue(capturedMessage.waitForExistence(timeout: 3))

        let shipmentHistory = app.buttons["Shipment history"]
        for _ in 0..<8 where !shipmentHistory.exists || !shipmentHistory.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(shipmentHistory.waitForExistence(timeout: 3))
        shipmentHistory.tap()

        let addCustomerSystem = app.buttons["Add Customer System"]
        for _ in 0..<6 where !addCustomerSystem.exists || !addCustomerSystem.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(addCustomerSystem.waitForExistence(timeout: 3))
        addCustomerSystem.tap()

        XCTAssertTrue(app.navigationBars["Add Customer System"].waitForExistence(timeout: 10))
        let installedSerial = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "LEN-UI-9000")
        ).firstMatch
        XCTAssertTrue(installedSerial.waitForExistence(timeout: 3))
        let equipmentName = app.textFields["PurchaseOrderInstallEquipmentName"]
        for _ in 0..<5 where !equipmentName.exists || !equipmentName.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(equipmentName.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue((equipmentName.value as? String)?.hasPrefix("Lennox Elite Heat") == true)
        let confirmInstallation = app.buttons["ConfirmPurchaseOrderAssetInstallation"]
        XCTAssertTrue(confirmInstallation.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmInstallation.isEnabled)
        confirmInstallation.tap()

        let installedMessage = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Added Lennox Elite Heat Pump")
        ).firstMatch
        XCTAssertTrue(installedMessage.waitForExistence(timeout: 3))
        XCTAssertTrue(installedMessage.label.contains("LEN-UI-9000"))
        XCTAssertFalse(app.buttons["Add Customer System"].exists)
    }

    @MainActor
    func testAdministratorCompletesSerializedSupplierReturnAndVendorCredit() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedSerializedPurchaseOrderDraft"
        ]
        app.launch()

        let receiptsBills = app.staticTexts["Receipts & Bills"]
        if !receiptsBills.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(receiptsBills.waitForExistence(timeout: 3))
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Purchasing"].tap()

        let confirmOrder = app.buttons["ConfirmPurchaseOrder-A1000000-0000-4000-8000-000000000018"]
        for _ in 0..<8 where !confirmOrder.exists || !confirmOrder.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(confirmOrder.waitForExistence(timeout: 3))
        confirmOrder.tap()

        XCTAssertTrue(app.navigationBars["Confirm Supplier Order"].waitForExistence(timeout: 10))
        let supplierReference = app.textFields["SupplierOrderReference"]
        XCTAssertTrue(supplierReference.waitForExistence(timeout: 3))
        supplierReference.tap()
        supplierReference.typeText("LEN-UI-RETURN-100")
        let doneSupplier = app.buttons["Done Editing Supplier Order"]
        if doneSupplier.exists && doneSupplier.isHittable {
            doneSupplier.tap()
        }
        let recordConfirmation = app.buttons["ConfirmSupplierOrder"]
        XCTAssertTrue(recordConfirmation.waitForExistence(timeout: 3))
        XCTAssertTrue(recordConfirmation.isEnabled)
        recordConfirmation.tap()

        let receiveShipment = app.buttons["ReceiveShipment-A1000000-0000-4000-8000-000000000018"]
        XCTAssertTrue(receiveShipment.waitForExistence(timeout: 3))
        receiveShipment.tap()
        XCTAssertTrue(app.navigationBars["Receive Shipment"].waitForExistence(timeout: 10))

        let manufacturer = app.textFields["PurchaseOrderReceiptManufacturer"]
        for _ in 0..<4 where !manufacturer.exists || !manufacturer.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(manufacturer.waitForExistence(timeout: 3))
        manufacturer.tap()
        manufacturer.typeText("Lennox")
        let doneReceipt = app.buttons["Done Editing Shipment"]
        if doneReceipt.exists && doneReceipt.isHittable {
            doneReceipt.tap()
        }

        let model = app.textFields["PurchaseOrderReceiptModel"]
        XCTAssertTrue(model.waitForExistence(timeout: 3))
        model.tap()
        model.typeText("ML17XP1-036")
        if doneReceipt.exists && doneReceipt.isHittable {
            doneReceipt.tap()
        }

        let serials = app.textFields["PurchaseOrderReceiptSerialNumbers"]
        XCTAssertTrue(serials.waitForExistence(timeout: 3))
        serials.tap()
        serials.typeText("LEN-UI-RETURN-9000")
        if doneReceipt.exists && doneReceipt.isHittable {
            doneReceipt.tap()
        }
        XCTAssertTrue(app.staticTexts["PurchaseOrderReceiptSerialCount"].waitForExistence(timeout: 3))

        let confirmReceipt = app.buttons["ConfirmPurchaseOrderReceipt"]
        XCTAssertTrue(confirmReceipt.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmReceipt.isEnabled)
        confirmReceipt.tap()

        let createReturn = app.buttons["CreateVendorReturn-A1000000-0000-4000-8000-000000000018"]
        for _ in 0..<10 where !createReturn.exists || !createReturn.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(createReturn.waitForExistence(timeout: 3))
        createReturn.tap()

        XCTAssertTrue(app.navigationBars["Create Supplier Return"].waitForExistence(timeout: 10))
        let returnReference = app.textFields["VendorReturnReference"]
        XCTAssertTrue(returnReference.waitForExistence(timeout: 3))
        returnReference.tap()
        returnReference.typeText("RMA-UI-RETURN-100")
        let doneReturn = app.buttons["Done Editing Supplier Return"]
        if doneReturn.exists && doneReturn.isHittable {
            doneReturn.tap()
        }
        let returnReason = app.textFields["VendorReturnReason"]
        XCTAssertTrue(returnReason.waitForExistence(timeout: 3))
        returnReason.tap()
        returnReason.typeText("Data plate damage found before installation")
        if doneReturn.exists && doneReturn.isHittable {
            doneReturn.tap()
        }

        let serializedAsset = app.switches.matching(
            NSPredicate(format: "label CONTAINS %@", "LEN-UI-RETURN-9000")
        ).firstMatch
        for _ in 0..<5 where !serializedAsset.exists || !serializedAsset.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(serializedAsset.waitForExistence(timeout: 3))
        let selectAllReturnable = app.buttons["SelectAllVendorReturnItems"]
        XCTAssertTrue(selectAllReturnable.waitForExistence(timeout: 3))
        selectAllReturnable.tap()
        XCTAssertEqual(serializedAsset.value as? String, "1")

        let confirmReturn = app.buttons["ConfirmVendorReturn"]
        XCTAssertTrue(confirmReturn.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmReturn.isEnabled)
        confirmReturn.tap()

        let createdMessage = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Created supplier return RMA-UI-RETURN-100")
        ).firstMatch
        XCTAssertTrue(createdMessage.waitForExistence(timeout: 3))

        let supplierReturns = app.buttons["Supplier returns"]
        for _ in 0..<8 where !supplierReturns.exists || !supplierReturns.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(supplierReturns.waitForExistence(timeout: 3))
        supplierReturns.tap()

        let actionMenu = app.buttons["Return Actions"]
        for _ in 0..<5 where !actionMenu.exists || !actionMenu.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(actionMenu.waitForExistence(timeout: 3))
        actionMenu.tap()
        XCTAssertTrue(app.buttons["Mark Sent"].waitForExistence(timeout: 3))
        app.buttons["Mark Sent"].tap()

        XCTAssertTrue(app.navigationBars["Mark Return Sent"].waitForExistence(timeout: 10))
        let confirmSent = app.buttons["ConfirmVendorReturnAction"]
        XCTAssertTrue(confirmSent.waitForExistence(timeout: 3))
        confirmSent.tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Marked supplier return RMA-UI-RETURN-100 sent")
        ).firstMatch.waitForExistence(timeout: 3))

        for _ in 0..<5 where !actionMenu.exists || !actionMenu.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(actionMenu.waitForExistence(timeout: 3))
        actionMenu.tap()
        XCTAssertTrue(app.buttons["Mark Returned"].waitForExistence(timeout: 3))
        app.buttons["Mark Returned"].tap()

        XCTAssertTrue(app.navigationBars["Mark Return Complete"].waitForExistence(timeout: 10))
        let confirmReturned = app.buttons["ConfirmVendorReturnAction"]
        XCTAssertTrue(confirmReturned.waitForExistence(timeout: 3))
        confirmReturned.tap()
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Completed supplier return RMA-UI-RETURN-100")
        ).firstMatch.waitForExistence(timeout: 3))

        for _ in 0..<5 where !actionMenu.exists || !actionMenu.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(actionMenu.waitForExistence(timeout: 3))
        actionMenu.tap()
        XCTAssertTrue(app.buttons["Record Vendor Credit"].waitForExistence(timeout: 3))
        app.buttons["Record Vendor Credit"].tap()

        XCTAssertTrue(app.navigationBars["Record Vendor Credit"].waitForExistence(timeout: 10))
        let creditReference = app.textFields["VendorCreditReference"]
        XCTAssertTrue(creditReference.waitForExistence(timeout: 3))
        creditReference.tap()
        creditReference.typeText("VC-UI-RETURN-100")
        let doneCredit = app.buttons["Done"].firstMatch
        if doneCredit.exists && doneCredit.isHittable {
            doneCredit.tap()
        }
        let confirmCredit = app.buttons["ConfirmVendorCredit"]
        XCTAssertTrue(confirmCredit.waitForExistence(timeout: 3))
        XCTAssertTrue(confirmCredit.isEnabled)
        confirmCredit.tap()

        let creditMessage = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Recorded supplier credit VC-UI-RETURN-100")
        ).firstMatch
        XCTAssertTrue(creditMessage.waitForExistence(timeout: 3))
        XCTAssertTrue(creditMessage.label.contains("Vendor Credit Matched"))
        XCTAssertFalse(actionMenu.exists)
    }

    @MainActor
    func testServiceCallDetailUsesStateAwareOperationalWorkspaces() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let seededJob = app.buttons["OpenServiceCall-A1000000-0000-4000-8000-000000000002"]
        for _ in 0..<6 {
            if seededJob.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(seededJob.waitForExistence(timeout: 3))
        for _ in 0..<3 {
            if seededJob.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(seededJob.isHittable)
        seededJob.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspacePicker.exists)
        XCTAssertTrue(workspacePicker.buttons["Billing"].isSelected)
        XCTAssertTrue(app.staticTexts["Documentation"].exists)
        XCTAssertFalse(app.staticTexts["Completion Checklist"].exists)

        workspacePicker.buttons["Work"].tap()
        XCTAssertTrue(workspacePicker.buttons["Work"].isSelected)
        XCTAssertTrue(app.staticTexts["Field Forms"].exists)
        XCTAssertTrue(app.staticTexts["Equipment"].exists)
        XCTAssertTrue(app.staticTexts["Completion Checklist"].exists)
        XCTAssertFalse(app.staticTexts["Documentation"].exists)

        let historyWorkspace = workspacePicker.buttons["History"]
        historyWorkspace.tap()
        let historySelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "selected == true"),
            object: historyWorkspace
        )
        XCTAssertEqual(XCTWaiter.wait(for: [historySelected], timeout: 3), .completed)
        XCTAssertTrue(app.staticTexts["Job Activity"].exists)
        XCTAssertTrue(app.staticTexts["Membership & History"].exists)
        XCTAssertFalse(app.staticTexts["Completion Checklist"].exists)

        workspacePicker.buttons["Overview"].tap()
        XCTAssertTrue(workspacePicker.buttons["Overview"].isSelected)
        XCTAssertTrue(app.staticTexts["Customer Contact"].exists)
        XCTAssertFalse(app.staticTexts["Membership & History"].exists)
    }

    @MainActor
    func testPostJobReviewDraftRequiresExplicitCustomerMarketingConsent() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-appStoreScreenshotFixtures",
            "-enableMarketingCampaigns", "YES",
            "-customerReviewURL", "https://review.example.invalid/gunnaire"
        ]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let job = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !job.exists || !job.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(job.waitForExistence(timeout: 3))
        XCTAssertTrue(job.isHittable)
        job.tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        let workspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Overview"].tap()

        // Customer Contact is rendered after the optional review action, so
        // reaching it proves this absence is the consent gate rather than an
        // unexamined portion of the job overview.
        let customerContact = app.staticTexts["Customer Contact"]
        for _ in 0..<12 where !customerContact.exists {
            app.swipeUp()
        }
        XCTAssertTrue(customerContact.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Draft Review Request"].exists)
        XCTAssertFalse(app.staticTexts["Optional marketing follow-up. It opens as a draft and is recorded only after staff sends it."].exists)

        let customers = revealSidebarDestination("Customers", in: app)
        customers.tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))

        let customerRecord = app.buttons["OpenCustomerRecord-\(screenshotCustomerID)"]
        for _ in 0..<6 where !customerRecord.exists || !customerRecord.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(customerRecord.waitForExistence(timeout: 3))
        XCTAssertTrue(customerRecord.isHittable)
        customerRecord.tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 10))

        let marketingConsent = app.switches["Allow marketing email"]
        let customerForm = app.collectionViews.firstMatch
        for _ in 0..<8 where !marketingConsent.exists || !marketingConsent.isHittable {
            customerForm.swipeUp()
        }
        XCTAssertTrue(marketingConsent.waitForExistence(timeout: 3))
        XCTAssertTrue(marketingConsent.isHittable)
        XCTAssertEqual(marketingConsent.value as? String, "0")
        marketingConsent.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(marketingConsent.value as? String, "1")

        let save = app.navigationBars["Edit Customer"].buttons["Save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))

        let scheduleAgain = revealSidebarDestination("Schedule & Jobs", in: app)
        scheduleAgain.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let restoredJob = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !restoredJob.exists || !restoredJob.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(restoredJob.waitForExistence(timeout: 3))
        XCTAssertTrue(restoredJob.isHittable)
        restoredJob.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))

        let restoredWorkspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(restoredWorkspacePicker.waitForExistence(timeout: 3))
        restoredWorkspacePicker.buttons["Overview"].tap()

        let reviewDraft = app.buttons["Draft Review Request"]
        for _ in 0..<12 where !reviewDraft.exists || !reviewDraft.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(reviewDraft.waitForExistence(timeout: 3))
        XCTAssertTrue(reviewDraft.isHittable)
        XCTAssertTrue(app.staticTexts["Optional marketing follow-up. It opens as a draft and is recorded only after staff sends it."].exists)

        // The evidence intentionally stops before launching Mail or Gmail.
        // Screenshot fixtures retain the useful role while suppressing the
        // signed-in account address.
        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        XCTAssertTrue(accountIdentity.exists)
        XCTAssertEqual(accountIdentity.label, "Administrator")
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] '@gunnaire.com'")
        ).firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Consent-gated post-job review draft without account email"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testAdministratorRecordsAppendOnlyWorkAndReviewsTheCustomerSummary() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-appStoreScreenshotFixtures"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let job = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<8 where !job.exists || !job.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(job.waitForExistence(timeout: 3))
        XCTAssertTrue(job.isHittable)
        job.tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        let workspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Work"].tap()

        let addWorkLog = app.buttons["AddWorkPerformedLog"]
        for _ in 0..<10 where !addWorkLog.exists || !addWorkLog.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(addWorkLog.waitForExistence(timeout: 3))
        XCTAssertTrue(addWorkLog.isHittable)

        let firstEntry = "Diagnosed a low-voltage short and isolated the failed contactor circuit."
        addWorkLog.tap()
        XCTAssertTrue(app.navigationBars["Add Work Log"].waitForExistence(timeout: 10))
        let firstEditor = app.textViews["WorkPerformedLogContent"]
        XCTAssertTrue(firstEditor.waitForExistence(timeout: 3))
        firstEditor.tap()
        firstEditor.typeText(firstEntry)
        let firstSave = app.buttons["SaveWorkPerformedLog"]
        XCTAssertTrue(firstSave.isEnabled)
        firstSave.tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[firstEntry].waitForExistence(timeout: 3))

        let secondEntry = "Replaced the failed contactor, verified amp draw, and confirmed normal cooling operation."
        XCTAssertTrue(addWorkLog.isHittable)
        addWorkLog.tap()
        XCTAssertTrue(app.navigationBars["Add Work Log"].waitForExistence(timeout: 10))
        let secondEditor = app.textViews["WorkPerformedLogContent"]
        XCTAssertTrue(secondEditor.waitForExistence(timeout: 3))
        secondEditor.tap()
        secondEditor.typeText(secondEntry)
        let secondSave = app.buttons["SaveWorkPerformedLog"]
        XCTAssertTrue(secondSave.isEnabled)
        secondSave.tap()

        XCTAssertTrue(app.staticTexts[firstEntry].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[secondEntry].waitForExistence(timeout: 3))

        let reviewSummary = app.buttons["ReviewCustomerWorkSummary"]
        XCTAssertTrue(reviewSummary.waitForExistence(timeout: 3))
        XCTAssertTrue(reviewSummary.isEnabled)
        reviewSummary.tap()

        XCTAssertTrue(app.navigationBars["Create Work Summary"].waitForExistence(timeout: 10))
        let summaryEditor = app.textViews["CustomerWorkSummaryContent"]
        XCTAssertTrue(summaryEditor.waitForExistence(timeout: 3))
        let suggestedSummary = summaryEditor.value as? String ?? ""
        XCTAssertTrue(suggestedSummary.contains(firstEntry))
        XCTAssertTrue(suggestedSummary.contains(secondEntry))
        XCTAssertTrue(app.buttons["UseWorkLogsForSummary"].isEnabled)
        app.buttons["UseWorkLogsForSummary"].tap()

        let saveSummary = app.buttons["SaveCustomerWorkSummary"]
        XCTAssertTrue(saveSummary.isEnabled)
        saveSummary.tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["CurrentCustomerWorkSummary"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["1 retained summary revision"].exists)
        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        XCTAssertTrue(accountIdentity.exists)
        XCTAssertEqual(accountIdentity.label, "Administrator")
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] '@gunnaire.com'")
        ).firstMatch.exists)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Append-only work log and reviewed customer summary without account email"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testCorrectiveVisitLinksOriginalAndFollowUpJobs() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedCorrectiveLineage"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let sourceJob = app.buttons["OpenServiceCall-A1000000-0000-4000-8000-000000000008"]
        for _ in 0..<6 {
            if sourceJob.exists && sourceJob.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(sourceJob.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["CorrectiveStatus-A1000000-0000-4000-8000-000000000008"].exists)
        sourceJob.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Overview"].tap()
        XCTAssertTrue(app.staticTexts["Corrective Work"].exists)
        XCTAssertTrue(app.staticTexts["Reason: Workmanship"].exists)

        let openFollowUp = app.buttons["OpenScheduledFollowUpServiceCall"]
        XCTAssertTrue(openFollowUp.waitForExistence(timeout: 3))
        openFollowUp.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))

        let followUpPicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        followUpPicker.buttons["Overview"].tap()
        XCTAssertTrue(app.buttons["OpenOriginatingServiceCall"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Reason: Workmanship"].exists)
    }

    @MainActor
    private func openCustomerPublicationReviewFixture() -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
                               "-uiTestSeedCollectibleJob", "-uiTestCustomerPublicationReview"]
        app.launch()
        revealSidebarDestination("Customers", in: app).tap()
        let record = app.buttons["OpenCustomerRecord-A1000000-0000-4000-8000-000000000001"]
        for _ in 0..<6 {
            if record.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
        let review = app.buttons["OpenCustomerPublicationReview"]
        for _ in 0..<12 {
            if review.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(review.isHittable)
        review.tap()
        XCTAssertTrue(app.navigationBars["Customer sync review"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not sent"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    func testCustomerSyncReviewCancelsOnlyUnsentProposalAndReturnsToOriginalCustomer() throws {
        let app = openCustomerPublicationReviewFixture()
        app.buttons["Cancel unsent customer sync"].tap()
        let confirmation = app.sheets.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["Cancel unsent customer sync"].tap()
        XCTAssertTrue(app.staticTexts["Cancelled before sending"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Recover original customer link"].exists)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Customer sync cancelled without deleting saved work"
        capture.lifetime = .keepAlways
        add(capture)
        app.navigationBars["Customer sync review"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["OpenCustomerPublicationReview"].exists)
        let picker = app.segmentedControls["CustomerProfileWorkspacePicker"]
        for _ in 0..<12 {
            if picker.isHittable { break }
            app.swipeDown()
        }
        XCTAssertTrue(picker.exists)
        XCTAssertTrue(picker.buttons["Overview"].isSelected)
    }

    @MainActor
    func testCustomerSyncReviewRecoversOriginalLinkWithoutAnotherCustomerCreate() throws {
        let app = openCustomerPublicationReviewFixture()
        app.buttons["Recover original customer link"].tap()
        XCTAssertTrue(app.staticTexts["Confirmed in QuickBooks"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Original customer link recovered. Your saved contact details were kept."].exists)
        XCTAssertFalse(app.buttons["Cancel unsent customer sync"].exists)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Original customer link recovered"
        capture.lifetime = .keepAlways
        add(capture)
        app.navigationBars["Customer sync review"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testEditedCustomerAddressAsksAboutTheServiceLocationAndIsSaved() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        revealSidebarDestination("Customers", in: app).tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))
        let record = app.buttons["OpenCustomerRecord-A1000000-0000-4000-8000-000000000001"]
        for _ in 0..<5 where !record.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(record))
        record.tap()

        let editor = app.navigationBars["Edit Customer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let phone = app.textFields["CustomerRecordPhone"]
        for _ in 0..<4 where !phone.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(phone))
        replaceText(in: phone, with: "555-0177")
        let address = app.descendants(matching: .any)["CustomerRecordAddress"].firstMatch
        XCTAssertTrue(waitForHittable(address))
        replaceText(in: address, with: "40 Oak Ave, Durham, NC 27701")
        editor.buttons["Save"].tap()

        let question = app.alerts["Update the service location too?"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Update Both"].tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))

        for _ in 0..<5 where !record.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(record))
        record.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        for _ in 0..<4 where !phone.isHittable { app.swipeUp() }
        XCTAssertEqual(phone.value as? String, "555-0177")
        XCTAssertEqual(address.value as? String, "40 Oak Ave, Durham, NC 27701")
        app.segmentedControls["CustomerProfileWorkspacePicker"].buttons["Systems"].tap()
        XCTAssertTrue(app.staticTexts["40 Oak Ave, Durham, NC 27701"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCustomerRecordUsesFocusedOperationalWorkspaces() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let customers = revealSidebarDestination("Customers", in: app)
        customers.tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))

        let customerRecord = app.buttons["OpenCustomerRecord-A1000000-0000-4000-8000-000000000001"]
        for _ in 0..<5 {
            if customerRecord.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(customerRecord.waitForExistence(timeout: 3))
        XCTAssertTrue(customerRecord.isHittable)
        customerRecord.tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspacePicker.exists)
        XCTAssertTrue(workspacePicker.buttons["Overview"].isSelected)
        XCTAssertTrue(app.staticTexts["Profile Photo"].exists)
        XCTAssertTrue(app.staticTexts["Maintain contact and consent details, review account health, and resolve open balances."].exists)
        let communicationGuidance = app.staticTexts["CustomerCommunicationConsentGuidance"]
        XCTAssertTrue(communicationGuidance.exists)
        XCTAssertTrue(communicationGuidance.label.contains("staff-reviewed Apple Messages drafts"))
        XCTAssertTrue(communicationGuidance.label.contains("Automated SMS requires an approved provider and separate consent"))
        XCTAssertFalse(communicationGuidance.label.contains("this app does not send texts yet"))
        XCTAssertFalse(app.staticTexts["Equipment Profiles"].exists)

        workspacePicker.buttons["Systems"].tap()
        XCTAssertTrue(workspacePicker.buttons["Systems"].isSelected)
        XCTAssertTrue(app.staticTexts["Service Locations"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Primary Service Location"].exists)
        XCTAssertTrue(app.staticTexts["Equipment Profiles"].exists)
        XCTAssertTrue(app.staticTexts["Maintain installed equipment, warranty context, service trends, and maintenance agreements."].exists)
        let agreementGuidance = app.staticTexts["MaintenanceAgreementLifecycleGuidance"]
        for _ in 0..<6 {
            if agreementGuidance.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(agreementGuidance.waitForExistence(timeout: 3))
        let agreementVisitHistory = app.staticTexts["Visit history: 0 completed • 1 scheduled"]
        for _ in 0..<6 {
            if agreementVisitHistory.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(agreementVisitHistory.waitForExistence(timeout: 3))

        let createAgreement = app.buttons["CreateMaintenanceAgreementButton"]
        let customerForm = app.collectionViews.firstMatch
        let visibleCustomerFormBottom = customerForm.frame.maxY - 80
        for _ in 0..<6 {
            if createAgreement.exists,
               createAgreement.isHittable,
               createAgreement.frame.midY < visibleCustomerFormBottom {
                break
            }
            customerForm.swipeUp()
        }
        XCTAssertTrue(createAgreement.waitForExistence(timeout: 3))
        XCTAssertTrue(createAgreement.isHittable)
        XCTAssertLessThan(createAgreement.frame.midY, visibleCustomerFormBottom)
        createAgreement.tap()
        XCTAssertTrue(app.navigationBars["Create Service Agreement"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Save Draft"].exists)
        XCTAssertTrue(app.buttons["Review & Approve"].exists)
        app.navigationBars["Create Service Agreement"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 10))

        let storedPaymentMethods = app.descendants(matching: .any)["CustomerStoredPaymentMethods"]
        for _ in 0..<6 {
            if storedPaymentMethods.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(storedPaymentMethods.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Contact Preferences"].exists)

        for _ in 0..<6 {
            if app.segmentedControls["CustomerProfileWorkspacePicker"].exists { break }
            app.swipeDown()
        }
        let restoredWorkspacePicker = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(restoredWorkspacePicker.waitForExistence(timeout: 3))
        restoredWorkspacePicker.buttons["Files"].tap()
        XCTAssertTrue(restoredWorkspacePicker.buttons["Files"].isSelected)
        XCTAssertTrue(app.staticTexts["Documents & Photos"].exists)
        XCTAssertFalse(app.staticTexts["Service Agreements"].exists)

        restoredWorkspacePicker.buttons["History"].tap()
        XCTAssertTrue(restoredWorkspacePicker.buttons["History"].isSelected)
        XCTAssertTrue(app.staticTexts["Recent Jobs"].exists)
        XCTAssertFalse(app.staticTexts["Documents & Photos"].exists)
    }

    @MainActor
    func testCustomerAccountStatementGeneratesFromTheExistingFilesWorkspace() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        revealSidebarDestination("Customers", in: app).tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))

        let customerRecord = app.buttons["OpenCustomerRecord-\(screenshotCustomerID)"]
        for _ in 0..<5 where !customerRecord.exists || !customerRecord.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(customerRecord.waitForExistence(timeout: 3))
        customerRecord.tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Files"].tap()
        XCTAssertTrue(app.staticTexts["Account Statement"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["$189.00"].exists)
        XCTAssertTrue(app.staticTexts["CustomerAccountStatementSource"].label.contains("not a live"))
        XCTAssertTrue(app.buttons["EmailCustomerAccountStatement"].exists)

        let generate = app.buttons["GenerateCustomerAccountStatement"]
        let customerForm = app.collectionViews.firstMatch
        for _ in 0..<5 where !generate.exists || !generate.isHittable {
            customerForm.swipeUp()
        }
        XCTAssertTrue(generate.waitForExistence(timeout: 3))
        XCTAssertTrue(generate.isHittable)
        generate.tap()

        let previewNavigation = app.navigationBars.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ OR label BEGINSWITH %@", "GunnAire-Account-Statement-", "GunnAire-Account-Statement-")
        ).firstMatch
        XCTAssertTrue(previewNavigation.waitForExistence(timeout: 8))
        let done = previewNavigation.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        done.tap()

        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
        let generatedStatements = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Account Statements (1)")
        ).firstMatch
        for _ in 0..<5 where !generatedStatements.exists {
            customerForm.swipeUp()
        }
        XCTAssertTrue(generatedStatements.waitForExistence(timeout: 3))
    }

    @MainActor
    func testUnreconciledStatementExplainsReviewAndHandsOffToInvoices() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedCollectibleJob", "-uiTestStatementNeedsReview"
        ]
        app.launch()
        revealSidebarDestination("Customers", in: app).tap()
        let record = app.buttons["OpenCustomerRecord-\(screenshotCustomerID)"]
        for _ in 0..<5 where !record.exists || !record.isHittable { app.swipeUp() }
        XCTAssertTrue(record.waitForExistence(timeout: 3))
        record.tap()
        let picker = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        picker.buttons["Files"].tap()
        XCTAssertTrue(app.staticTexts["Review needed"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["CustomerAccountStatementSource"].label.contains("marked paid"))
        XCTAssertFalse(app.buttons["GenerateCustomerAccountStatement"].isEnabled)
        XCTAssertFalse(app.buttons["EmailCustomerAccountStatement"].isEnabled)
        let review = app.buttons["ReviewCustomerStatementInvoices"]
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        review.tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
    }

    @MainActor
    func testBillingIdentityReviewKeepsReportsSafeAndHandsOffToInvoices() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedCollectibleJob", "-uiTestBillingIdentityConflict"
        ]
        app.launch()
        // Navigate normally: a launch-argument UserDefaults override would
        // permanently mask subsequent in-app route changes during this test.
        revealSidebarDestination("Reports", in: app).tap()
        XCTAssertTrue(app.navigationBars["Business Reports"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Billing needs review"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Export CSV"].isEnabled)
        let picker = app.segmentedControls["BusinessReportWorkspacePicker"]
        picker.buttons["Operations"].tap()
        XCTAssertTrue(app.staticTexts["Completed Jobs"].waitForExistence(timeout: 3))
        picker.buttons["Overview"].tap()
        XCTAssertTrue(app.buttons["Review Invoices"].waitForExistence(timeout: 5))
        app.buttons["Review Invoices"].tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
    }

    @MainActor
    func testUnconfirmedInvoiceBalanceUsesTheExistingReviewFlow() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedCollectibleJob", "-uiTestUnconfirmedInvoiceBalance"
        ]
        app.launch()
        revealSidebarDestination("Reports", in: app).tap()
        XCTAssertTrue(app.navigationBars["Business Reports"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Billing needs review"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Export CSV"].isEnabled)
        app.buttons["Review Invoices"].tap()
        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 5))
        let invoice = app.buttons["InvoiceDisclosure-\(screenshotInvoiceID)"]
        for _ in 0..<4 where !invoice.exists || !invoice.isHittable { app.swipeUp() }
        XCTAssertTrue(invoice.waitForExistence(timeout: 3))
        XCTAssertTrue(invoice.label.contains("Review needed"))
        invoice.tap()
        XCTAssertFalse(app.buttons["Collect Payment"].isEnabled)
        let review = app.buttons["Review in QuickBooks"]
        XCTAssertTrue(review.waitForExistence(timeout: 3), app.debugDescription)
        review.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
    }

    @MainActor
    func testAdministratorResolvesDoNotServiceFromCustomerRecordAndRestoresJobStart() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedOperationalAlert"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let alertBadge = app.descendants(matching: .any)["ScheduleOperationalAlert-\(screenshotServiceCallID)"]
        for _ in 0..<6 where !alertBadge.exists {
            app.swipeUp()
        }
        XCTAssertTrue(alertBadge.waitForExistence(timeout: 3))
        XCTAssertTrue(alertBadge.label.localizedCaseInsensitiveContains("Do Not Service"))

        let job = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        XCTAssertTrue(job.waitForExistence(timeout: 3))
        job.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        let jobWorkspace = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(jobWorkspace.waitForExistence(timeout: 3))
        jobWorkspace.buttons["Overview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["ServiceCallOperationalAlerts"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Start Job"].isEnabled)

        app.navigationBars["Call Details"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        let sidebarButton = app.buttons["GunnAire Ops"]
        if sidebarButton.waitForExistence(timeout: 2) {
            sidebarButton.tap()
        }
        let customers = app.staticTexts["Customers"]
        XCTAssertTrue(customers.waitForExistence(timeout: 3))
        customers.tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))

        let customerRecord = app.buttons["OpenCustomerRecord-\(screenshotCustomerID)"]
        for _ in 0..<5 where !customerRecord.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(customerRecord.waitForExistence(timeout: 3))
        customerRecord.tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 10))
        let alertSummary = app.staticTexts["CustomerOperationalAlertSummary"]
        for _ in 0..<6 where !alertSummary.exists {
            app.swipeUp()
        }
        XCTAssertTrue(alertSummary.waitForExistence(timeout: 3))
        let alertReason = app.staticTexts["Management review hold"]
        for _ in 0..<3 where !alertReason.exists {
            app.swipeUp()
        }
        XCTAssertTrue(alertReason.waitForExistence(timeout: 3))

        let manage = app.buttons["ManageCustomerOperationalAlerts"]
        for _ in 0..<4 where !manage.exists || !manage.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(manage.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(manage.isHittable)
        manage.tap()
        XCTAssertTrue(app.navigationBars["Operational Alerts"].waitForExistence(timeout: 10))
        let resolve = app.buttons["ResolveOperationalAlert-\(operationalAlertID)"]
        XCTAssertTrue(resolve.waitForExistence(timeout: 3))
        resolve.tap()
        XCTAssertTrue(app.navigationBars["Resolve Alert"].waitForExistence(timeout: 10))

        let resolution = app.textFields["OperationalAlertResolutionNote"]
        XCTAssertTrue(resolution.waitForExistence(timeout: 3))
        resolution.tap()
        resolution.typeText("Management reviewed the account and approved continued service.")
        let confirm = app.buttons["ConfirmResolveOperationalAlert"]
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()

        XCTAssertTrue(app.navigationBars["Operational Alerts"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["ResolveOperationalAlert-\(operationalAlertID)"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No active customer or site alerts"].waitForExistence(timeout: 3))

        app.navigationBars["Edit Customer"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))
        let customersSidebarButton = app.buttons["GunnAire Ops"]
        if customersSidebarButton.waitForExistence(timeout: 2) {
            customersSidebarButton.tap()
        }
        let scheduleAgain = app.staticTexts["Schedule & Jobs"]
        XCTAssertTrue(scheduleAgain.waitForExistence(timeout: 3))
        scheduleAgain.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let restoredJob = app.buttons["OpenServiceCall-\(screenshotServiceCallID)"]
        for _ in 0..<6 where !restoredJob.exists {
            app.swipeUp()
        }
        XCTAssertTrue(restoredJob.waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["ScheduleOperationalAlert-\(screenshotServiceCallID)"].exists)
        restoredJob.tap()
        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Start Job"].isEnabled)
    }

    @MainActor
    func testAdministratorCompletesAuditedCustomerJobTaskFromCommandCenter() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedBusinessTask",
            "-GunnAirePendingAppRoute", "commandCenter"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 5))

        let taskQuickAction = app.buttons["Tasks"]
        XCTAssertTrue(taskQuickAction.waitForExistence(timeout: 3))
        taskQuickAction.tap()
        XCTAssertTrue(app.navigationBars["Team Tasks"].waitForExistence(timeout: 10))

        let taskRow = app.buttons["BusinessTask-\(businessTaskID)"]
        XCTAssertTrue(taskRow.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(taskRow.label.localizedCaseInsensitiveContains("overdue"))
        XCTAssertFalse(taskRow.label.localizedCaseInsensitiveContains("@gunnaire.com"))
        taskRow.tap()
        XCTAssertTrue(app.navigationBars["Task Details"].waitForExistence(timeout: 10))

        let completionNote = app.descendants(matching: .any)["BusinessTaskCompletionNote"]
        XCTAssertTrue(completionNote.waitForExistence(timeout: 3))
        completionNote.tap()
        completionNote.typeText("Property manager confirmed the roof key and access window.")
        let complete = app.buttons["CompleteBusinessTask"]
        XCTAssertTrue(complete.isEnabled)
        complete.tap()

        XCTAssertTrue(app.buttons["Reopen Task"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Property manager confirmed the roof key and access window."].exists)
        app.navigationBars["Task Details"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Team Tasks"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No Open Tasks"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["BusinessTask-\(businessTaskID)"].exists)
    }

    @MainActor
    func testAdministratorApprovesTimeOffWithoutMovingAssignedJobsOrExposingPrivateReasonOnDashboard() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedTimeOffRequest"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 5))
        let reviewPriority = app.buttons["ReviewTimeOffRequest"]
        XCTAssertTrue(reviewPriority.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(reviewPriority.label.localizedCaseInsensitiveContains("capacity review required"))
        XCTAssertFalse(reviewPriority.label.localizedCaseInsensitiveContains("private appointment"))
        XCTAssertFalse(reviewPriority.label.localizedCaseInsensitiveContains("@gunnaire.com"))
        reviewPriority.tap()

        XCTAssertTrue(app.navigationBars["Time-Off Review"].waitForExistence(timeout: 10))
        let request = app.buttons["TimeOffRequest-\(timeOffRequestID)"]
        XCTAssertTrue(request.waitForExistence(timeout: 3), app.debugDescription)
        request.tap()

        XCTAssertTrue(app.navigationBars["Time-Off Request"].waitForExistence(timeout: 10))
        let privateReason = app.descendants(matching: .any)["TimeOffPrivateReasonValue"]
        XCTAssertTrue(privateReason.exists)
        XCTAssertTrue(privateReason.label.localizedCaseInsensitiveContains("Private appointment"))
        let approve = app.buttons["ApproveTimeOffRequest"]
        XCTAssertTrue(approve.exists)
        XCTAssertTrue(approve.isEnabled)
        approve.tap()

        XCTAssertTrue(app.navigationBars["Time-Off Review"].waitForExistence(timeout: 10))
        let approvedHistory = app.buttons["TimeOffRequestHistory-\(timeOffRequestID)"]
        XCTAssertTrue(approvedHistory.waitForExistence(timeout: 3))
        XCTAssertTrue(approvedHistory.label.localizedCaseInsensitiveContains("Approved"))
        XCTAssertFalse(app.buttons["TimeOffRequest-\(timeOffRequestID)"].exists)
    }

    @MainActor
    func testAdministratorCreatesAndRetiresCompactRecurringTechnicianHours() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-appStoreScreenshotFixtures"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let availability = app.buttons["ManageTechnicianAvailability"]
        XCTAssertTrue(availability.waitForExistence(timeout: 3), app.debugDescription)
        availability.tap()
        XCTAssertTrue(app.navigationBars["Technician Availability"].waitForExistence(timeout: 10))
        let technicianPicker = app.descendants(matching: .any)["TechnicianAvailabilityPicker"]
        for _ in 0..<6 where !technicianPicker.exists {
            app.swipeUp()
        }
        XCTAssertTrue(technicianPicker.waitForExistence(timeout: 3))
        let noRecurringHours = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'No recurring hours are configured'")
        ).firstMatch
        for _ in 0..<4 where !noRecurringHours.exists {
            app.swipeUp()
        }
        XCTAssertTrue(noRecurringHours.waitForExistence(timeout: 3), app.debugDescription)

        let addShift = app.buttons["AddRecurringTechnicianShift"]
        XCTAssertTrue(addShift.waitForExistence(timeout: 3))
        addShift.tap()
        XCTAssertTrue(app.navigationBars["Recurring Work Shift"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Regular"].exists)
        XCTAssertTrue(app.switches["RecurringShiftDay-2"].isEnabled)
        if !app.switches["RecurringShiftDay-6"].exists {
            app.swipeUp()
        }
        XCTAssertTrue(app.switches["RecurringShiftDay-6"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.switches["RecurringShiftDay-6"].isEnabled)

        let save = app.buttons["SaveRecurringTechnicianShift"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.navigationBars["Technician Availability"].waitForExistence(timeout: 4))

        let shiftRows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'TechnicianWorkShift-'")
        )
        XCTAssertTrue(shiftRows.firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        let activeShiftCount = app.staticTexts["ActiveTechnicianWorkShiftCount"]
        XCTAssertTrue(activeShiftCount.waitForExistence(timeout: 2))
        XCTAssertEqual(activeShiftCount.label, "5 active")
        XCTAssertTrue(shiftRows.firstMatch.label.localizedCaseInsensitiveContains("regular"))
        XCTAssertFalse(shiftRows.firstMatch.label.localizedCaseInsensitiveContains("@gunnaire.com"))

        let created = XCTAttachment(screenshot: app.screenshot())
        created.name = "Compact recurring technician hours without account email"
        created.lifetime = .keepAlways
        add(created)

        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        let weekBoard = app.buttons["Week Board"]
        XCTAssertTrue(weekBoard.waitForExistence(timeout: 3))
        weekBoard.tap()
        XCTAssertTrue(app.navigationBars["Dispatch Week"].waitForExistence(timeout: 10))
        let nextWeek = app.buttons["Next week"]
        XCTAssertTrue(nextWeek.exists)
        nextWeek.tap()
        let nextMonday = Calendar.current.date(
            byAdding: .day,
            value: 7,
            to: startOfDispatchWeek(containing: Date())
        ) ?? Date()
        let mondayCapacity = app.descendants(matching: .any)[dispatchCapacityIdentifier(for: nextMonday)]
        XCTAssertTrue(mondayCapacity.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(mondayCapacity.label.localizedCaseInsensitiveContains("9 hours open"))
        XCTAssertTrue(mondayCapacity.label.localizedCaseInsensitiveContains("9 hours staffed"))
        XCTAssertTrue(mondayCapacity.label.localizedCaseInsensitiveContains("0 minutes booked"))
        XCTAssertFalse(mondayCapacity.label.localizedCaseInsensitiveContains("@gunnaire.com"))

        mondayCapacity.tap()
        XCTAssertTrue(app.navigationBars["Team Capacity"].waitForExistence(timeout: 10), app.debugDescription)
        let technicianCapacity = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'DispatchTechnicianCapacity-' AND label CONTAINS[c] '9 hours staffed'"
            )
        ).firstMatch
        XCTAssertTrue(technicianCapacity.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(technicianCapacity.label.localizedCaseInsensitiveContains("9 hours staffed"), technicianCapacity.label)
        XCTAssertTrue(technicianCapacity.label.localizedCaseInsensitiveContains("0 minutes booked"), technicianCapacity.label)
        XCTAssertTrue(technicianCapacity.label.localizedCaseInsensitiveContains("9 hours open"), technicianCapacity.label)
        XCTAssertFalse(technicianCapacity.label.localizedCaseInsensitiveContains("@gunnaire.com"))

        technicianCapacity.tap()
        XCTAssertTrue(app.navigationBars["Technician Day"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["No assigned appointments"].waitForExistence(timeout: 2), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Regular hours"].waitForExistence(timeout: 2), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["DispatchTechnicianDaySchedule"].label.localizedCaseInsensitiveContains("@gunnaire.com"))

        let scheduleEvidence = XCTAttachment(screenshot: app.screenshot())
        scheduleEvidence.name = "Configured technician day hours without dashboard overload"
        scheduleEvidence.lifetime = .keepAlways
        add(scheduleEvidence)

        let teamCapacityBack = app.navigationBars["Technician Day"].buttons["Team Capacity"]
        XCTAssertTrue(teamCapacityBack.waitForExistence(timeout: 2), app.debugDescription)
        teamCapacityBack.tap()
        XCTAssertTrue(app.navigationBars["Team Capacity"].waitForExistence(timeout: 10))

        let detailEvidence = XCTAttachment(screenshot: app.screenshot())
        detailEvidence.name = "Progressive technician capacity detail without account email"
        detailEvidence.lifetime = .keepAlways
        add(detailEvidence)

        app.buttons["DispatchCapacityDetailDone"].tap()
        XCTAssertTrue(app.navigationBars["Dispatch Week"].waitForExistence(timeout: 10))

        let capacityEvidence = XCTAttachment(screenshot: app.screenshot())
        capacityEvidence.name = "Weekly dispatch capacity from recurring technician hours"
        capacityEvidence.lifetime = .keepAlways
        add(capacityEvidence)

        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))
        XCTAssertTrue(availability.waitForExistence(timeout: 3))
        availability.tap()
        XCTAssertTrue(app.navigationBars["Technician Availability"].waitForExistence(timeout: 10))
        XCTAssertEqual(activeShiftCount.label, "5 active")

        shiftRows.firstMatch.swipeLeft()
        let retire = app.buttons["Retire"]
        XCTAssertTrue(retire.waitForExistence(timeout: 3))
        retire.tap()
        XCTAssertTrue(app.navigationBars["Retire Work Shift"].waitForExistence(timeout: 10))
        let reason = app.descendants(matching: .any)["RecurringShiftRetirementReason"]
        XCTAssertTrue(reason.exists)
        reason.tap()
        reason.typeText("Changed summer coverage hours")
        let confirm = app.buttons["ConfirmRecurringShiftRetirement"]
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()

        XCTAssertTrue(app.navigationBars["Technician Availability"].waitForExistence(timeout: 4))
        XCTAssertEqual(activeShiftCount.label, "4 active")
        let retiredHistory = app.buttons["Retired History"]
        for _ in 0..<3 where !retiredHistory.exists {
            app.swipeUp()
        }
        XCTAssertTrue(retiredHistory.waitForExistence(timeout: 3))
        retiredHistory.tap()
        let retirementReason = app.staticTexts["Retired: Changed summer coverage hours"]
        if !retirementReason.waitForExistence(timeout: 2) {
            app.swipeUp()
        }
        XCTAssertTrue(retirementReason.waitForExistence(timeout: 3))
    }

    @MainActor
    func testEquipmentProfileActionsStayCompactAndRequireDeleteConfirmation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures",
            "-GunnAirePendingAppRoute", "customers",
            "-GunnAirePendingCustomerID", screenshotCustomerID
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
        let workspace = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        workspace.buttons["Systems"].tap()
        XCTAssertTrue(app.staticTexts["Equipment Profiles"].waitForExistence(timeout: 3))

        let deleteEquipment = app.buttons["DeleteEquipment-\(screenshotEquipmentID)"]
        let compactActions = app.descendants(matching: .any)["EquipmentActionsMenu-\(screenshotEquipmentID)"]
        let customerForm = app.collectionViews.firstMatch
        for _ in 0..<10 {
            if deleteEquipment.isHittable || compactActions.isHittable { break }
            customerForm.swipeUp()
        }

        if compactActions.exists {
            XCTAssertTrue(compactActions.waitForExistence(timeout: 3))
            XCTAssertTrue(compactActions.isHittable)
            compactActions.tap()
            XCTAssertTrue(deleteEquipment.waitForExistence(timeout: 3))
        } else {
            XCTAssertTrue(deleteEquipment.waitForExistence(timeout: 3))
        }

        XCTAssertTrue(deleteEquipment.isHittable)
        deleteEquipment.tap()
        XCTAssertTrue(app.staticTexts["Delete Main Office Heat Pump?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["ConfirmDeleteEquipment"].exists)
        let deleteMessage = "This removes the installed-system profile from this customer. Linked job history and files remain preserved under the customer, but the equipment profile cannot be restored."
        let deleteMessageText = app.staticTexts.matching(NSPredicate(format: "label == %@", deleteMessage)).firstMatch
        XCTAssertTrue(deleteMessageText.exists)

        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Main Office Heat Pump"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testEquipmentEditorUsesProgressiveDisclosureInTheCustomerRecord() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures",
            "-GunnAirePendingAppRoute", "customers",
            "-GunnAirePendingCustomerID", screenshotCustomerID
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
        let workspace = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        workspace.buttons["Systems"].tap()
        XCTAssertTrue(app.staticTexts["Equipment Profiles"].waitForExistence(timeout: 3))
        let editor = app.staticTexts["EquipmentProfileEditor"]
        XCTAssertFalse(editor.exists)

        let customerForm = app.collectionViews.firstMatch
        let lifecycle = app.staticTexts["EquipmentLifecycle-\(screenshotEquipmentID)"]
        for _ in 0..<10 {
            if lifecycle.exists { break }
            customerForm.swipeUp()
        }
        XCTAssertTrue(lifecycle.waitForExistence(timeout: 3))
        XCTAssertTrue(lifecycle.label.contains("Installed"))
        XCTAssertTrue(lifecycle.label.contains("Warranty active through"))

        let addEquipment = app.buttons["StartAddEquipmentProfile"]
        for _ in 0..<10 {
            if addEquipment.exists && addEquipment.isHittable { break }
            customerForm.swipeUp()
        }
        XCTAssertTrue(addEquipment.waitForExistence(timeout: 3))
        XCTAssertTrue(addEquipment.isHittable)
        addEquipment.tap()

        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        XCTAssertEqual(editor.label, "New Equipment")

        let nameplateButton = app.buttons["ReadCustomerEquipmentNameplate"]
        for _ in 0..<6 {
            if nameplateButton.exists && nameplateButton.isHittable { break }
            customerForm.swipeUp()
        }
        XCTAssertTrue(nameplateButton.waitForExistence(timeout: 3))
        XCTAssertTrue(nameplateButton.isHittable)
        nameplateButton.tap()

        XCTAssertTrue(app.navigationBars["Read Equipment Data Plate"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Recognition runs on this device. Review every suggested value before applying it to the open equipment editor."].exists)
        let manualPlateText = app.textViews["EquipmentNameplateManualText"]
        XCTAssertTrue(manualPlateText.waitForExistence(timeout: 3))
        manualPlateText.tap()
        manualPlateText.typeText("LENNOX MODEL: ML14XC1-036-230 SERIAL: 1926A12345")
        app.buttons["ReadEquipmentNameplateText"].tap()

        let manufacturerSuggestion = app.textFields["EquipmentNameplateManufacturer"]
        XCTAssertTrue(manufacturerSuggestion.waitForExistence(timeout: 3))
        XCTAssertEqual(manufacturerSuggestion.value as? String, "Lennox")
        let nameplateForm = app.collectionViews.firstMatch
        let modelSuggestion = app.textFields["EquipmentNameplateModel"]
        for _ in 0..<4 {
            if modelSuggestion.exists { break }
            nameplateForm.swipeUp()
        }
        XCTAssertTrue(modelSuggestion.waitForExistence(timeout: 3))
        XCTAssertEqual(modelSuggestion.value as? String, "ML14XC1-036-230")
        let serialSuggestion = app.textFields["EquipmentNameplateSerial"]
        for _ in 0..<4 {
            if serialSuggestion.exists { break }
            nameplateForm.swipeUp()
        }
        XCTAssertTrue(serialSuggestion.waitForExistence(timeout: 3))
        XCTAssertEqual(serialSuggestion.value as? String, "1926A12345")
        let applyNameplate = app.buttons["ApplyEquipmentNameplate"]
        for _ in 0..<4 {
            if applyNameplate.exists && applyNameplate.isHittable { break }
            nameplateForm.swipeUp()
        }
        XCTAssertTrue(applyNameplate.waitForExistence(timeout: 3))
        XCTAssertTrue(applyNameplate.isHittable)
        applyNameplate.tap()
        XCTAssertFalse(app.navigationBars["Read Equipment Data Plate"].waitForExistence(timeout: 1))

        let cancel = app.buttons["CancelEquipmentProfileEdit"]
        for _ in 0..<5 {
            if cancel.exists && cancel.isHittable { break }
            customerForm.swipeUp()
        }
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        cancel.tap()
        XCTAssertFalse(editor.waitForExistence(timeout: 1))

        let editEquipment = app.buttons["EditEquipment-\(screenshotEquipmentID)"]
        for _ in 0..<10 {
            if editEquipment.exists && editEquipment.isHittable { break }
            customerForm.swipeDown()
        }
        XCTAssertTrue(editEquipment.waitForExistence(timeout: 3))
        XCTAssertTrue(editEquipment.isHittable)
        editEquipment.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        XCTAssertEqual(editor.label, "Edit Equipment")
    }

    @MainActor
    func testEquipmentPlanningCueConsolidatesRepairHistoryWithoutOverloadingSystems() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedEquipmentDecision",
            "-GunnAirePendingAppRoute", "customers",
            "-GunnAirePendingCustomerID", screenshotCustomerID
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
        let workspace = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        workspace.buttons["Systems"].tap()
        XCTAssertTrue(app.staticTexts["Equipment Profiles"].waitForExistence(timeout: 3))

        let customerForm = app.collectionViews.firstMatch
        let planningCue = app.descendants(matching: .any)["EquipmentServicePlanning-\(screenshotEquipmentID)"]
        for _ in 0..<10 {
            if planningCue.exists && planningCue.isHittable { break }
            customerForm.swipeUp()
        }
        XCTAssertTrue(planningCue.waitForExistence(timeout: 3))
        XCTAssertTrue(
            planningCue.label.contains("Repair vs. replacement review"),
            "Unexpected equipment planning title in accessibility label: \(planningCue.label)"
        )
        XCTAssertTrue(
            planningCue.label.contains("2 service visits in the past 12 months"),
            "Unexpected equipment planning summary in accessibility label: \(planningCue.label)"
        )
        XCTAssertTrue(
            planningCue.label.contains("Planning cue only"),
            "Missing advisory language in equipment planning accessibility label: \(planningCue.label)"
        )

        let evidence = app.descendants(matching: .any)["EquipmentServiceEvidence-\(screenshotEquipmentID)"]
        let evidenceDetails = app.staticTexts["EquipmentServiceEvidenceDetails-\(screenshotEquipmentID)"]
        XCTAssertTrue(evidence.waitForExistence(timeout: 3))
        XCTAssertFalse(evidenceDetails.exists)
        evidence.tap()
        XCTAssertTrue(evidenceDetails.waitForExistence(timeout: 3))
    }

    @MainActor
    func testAdministratorSubmitsAnEquipmentWarrantyClaimWithLinkedEvidence() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedWarrantyClaim",
            "-GunnAirePendingAppRoute", "customers",
            "-GunnAirePendingCustomerID", screenshotCustomerID
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 5))
        let workspace = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        workspace.buttons["Systems"].tap()
        XCTAssertTrue(app.staticTexts["Equipment Profiles"].waitForExistence(timeout: 3))

        let openClaims = app.buttons["OpenEquipmentWarrantyClaims-\(screenshotEquipmentID)"]
        let customerForm = app.collectionViews.firstMatch
        for _ in 0..<10 {
            if openClaims.exists && openClaims.isHittable { break }
            customerForm.swipeUp()
        }
        XCTAssertTrue(openClaims.waitForExistence(timeout: 3))
        XCTAssertTrue(openClaims.label.contains("1 open warranty claim"))
        openClaims.tap()

        XCTAssertTrue(app.navigationBars["Warranty Claims"].waitForExistence(timeout: 10))
        let claim = app.buttons["WarrantyClaim-\(warrantyClaimID)"]
        XCTAssertTrue(claim.waitForExistence(timeout: 3))
        XCTAssertTrue(claim.label.contains("Requested"))
        claim.tap()

        let submit = app.buttons["SubmitWarrantyClaim-\(warrantyClaimID)"]
        let claimList = app.collectionViews.firstMatch
        for _ in 0..<5 {
            if submit.exists && submit.isHittable { break }
            claimList.swipeUp()
        }
        XCTAssertTrue(submit.waitForExistence(timeout: 3))
        submit.tap()

        XCTAssertTrue(app.navigationBars["Submit Warranty Claim"].waitForExistence(timeout: 10))
        let claimNumber = app.textFields["WarrantyClaimNumber"]
        XCTAssertTrue(claimNumber.waitForExistence(timeout: 3))
        claimNumber.tap()
        claimNumber.typeText("UI-WARRANTY-100")
        XCTAssertTrue(app.staticTexts["UI Warranty Failure Evidence.jpg"].exists)

        let confirm = app.buttons["ConfirmWarrantySubmission"]
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        XCTAssertTrue(app.navigationBars["Warranty Claims"].waitForExistence(timeout: 10))
        XCTAssertTrue(claim.waitForExistence(timeout: 3))
        XCTAssertTrue(claim.label.contains("UI-WARRANTY-100"))
        XCTAssertTrue(claim.label.contains("Submitted"))
    }

    @MainActor
    func testPurchasingShowsTheCompactWarrantyRecoveryQueue() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedWarrantyClaim"
        ]
        app.launch()

        let receiptsBills = app.staticTexts["Receipts & Bills"]
        if !receiptsBills.waitForExistence(timeout: 3) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(receiptsBills.waitForExistence(timeout: 3))
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))
        let workspace = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        workspace.buttons["Purchasing"].tap()

        XCTAssertTrue(app.staticTexts["Warranty Claims"].waitForExistence(timeout: 3))
        let queueClaim = app.buttons["OpenWarrantyQueueClaim-\(warrantyClaimID)"]
        XCTAssertTrue(queueClaim.waitForExistence(timeout: 3))
        XCTAssertTrue(queueClaim.label.contains("Office submission needed"))
        queueClaim.tap()
        XCTAssertTrue(app.navigationBars["Warranty Claims"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["WarrantyClaim-\(warrantyClaimID)"].exists)
    }

    @MainActor
    func testAccountingCanReachWarrantyCreditRecoveryWithoutPurchasingAuthority() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAccounting",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedWarrantyClaim"
        ]
        app.launch()

        let receiptsBills = app.staticTexts["Receipts & Bills"]
        if !receiptsBills.waitForExistence(timeout: 3) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(receiptsBills.waitForExistence(timeout: 3))
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))

        let workspace = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        XCTAssertEqual(workspace.buttons.count, 2)
        XCTAssertTrue(workspace.buttons["Documents"].exists)
        XCTAssertTrue(workspace.buttons["Purchasing"].exists)
        XCTAssertFalse(workspace.buttons["Inventory"].exists)
        XCTAssertFalse(workspace.buttons["Recovery"].exists)

        workspace.buttons["Purchasing"].tap()
        XCTAssertTrue(app.staticTexts["Warranty Claims"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Purchase Orders"].exists)
        let queueClaim = app.buttons["OpenWarrantyQueueClaim-\(warrantyClaimID)"]
        XCTAssertTrue(queueClaim.waitForExistence(timeout: 3))
        queueClaim.tap()
        XCTAssertTrue(app.navigationBars["Warranty Claims"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["WarrantyClaim-\(warrantyClaimID)"].exists)
        XCTAssertFalse(app.buttons["SubmitWarrantyClaim-\(warrantyClaimID)"].exists)
    }

    @MainActor
    func testAccountingReviewsAndCreatesOneDueMaintenanceAgreementInvoice() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAccounting",
            "-uiTestSeedAgreementBilling",
            "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingAppRoute", "invoices"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))
        let dueHeader = app.staticTexts["Service Agreements Due for Billing"]
        XCTAssertTrue(dueHeader.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer"].exists)
        XCTAssertTrue(app.staticTexts["Comfort Care • Monthly"].exists)

        let review = app.buttons["Review & Create Invoice"]
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        review.tap()

        XCTAssertTrue(app.navigationBars["Review Agreement Invoice"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Approved amount"].exists)
        XCTAssertTrue(app.staticTexts["$49.00"].exists)
        let mappedItem = app.staticTexts["HVAC Diagnostic Service"]
        let compactMappedItem = app.staticTexts["Catalog item, HVAC Diagnostic Service"]
        for _ in 0..<3 where !(mappedItem.exists || compactMappedItem.exists) {
            app.swipeUp()
        }
        XCTAssertTrue(mappedItem.exists || compactMappedItem.waitForExistence(timeout: 3))
        let noAutomaticChargeNotice = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'does not charge a saved card'")
        ).firstMatch
        for _ in 0..<3 where !noAutomaticChargeNotice.exists {
            app.swipeUp()
        }
        XCTAssertTrue(noAutomaticChargeNotice.waitForExistence(timeout: 3))
        let quickBooksQueueNotice = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'queued for QuickBooks publication'")
        ).firstMatch
        XCTAssertTrue(quickBooksQueueNotice.waitForExistence(timeout: 3))

        let create = app.buttons["CreateAgreementInvoice"]
        XCTAssertTrue(create.exists)
        XCTAssertTrue(create.isEnabled)
        create.tap()

        XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 5))
        let queueCleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: dueHeader
        )
        let queueResult = XCTWaiter.wait(for: [queueCleared], timeout: 5)
        var queueFailureDetails = ""
        if queueResult != .completed {
            let errorPrefixes = [
                "Only Accounting or an administrator can issue",
                "Choose an administrator-approved pricebook item",
                "This billing cycle changed",
                "The approved agreement line could not be captured",
                "The agreement invoice was not committed"
            ]
            let sheetError = app.staticTexts.allElementsBoundByIndex.map(\.label)
                .first { label in errorPrefixes.contains { label.hasPrefix($0) } } ?? "<none visible>"
            let actionStatus = app.staticTexts["ManagementBillingSavedStatus"].firstMatch
            queueFailureDetails = "Review sheet visible: \(app.navigationBars["Review Agreement Invoice"].exists); " +
                "sheet error: \(sheetError); action status: \(actionStatus.exists ? actionStatus.label : "<none visible>")."
            retainNavigationFailure(app, name: "Agreement invoice due queue did not clear")
        }
        XCTAssertEqual(queueResult, .completed, queueFailureDetails)
        XCTAssertTrue(app.staticTexts["Balance due: $49.00"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCustomerHistoryShowsTypedCommunicationEvidence() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCustomerCommunication"
        ]
        app.launch()

        let customers = revealSidebarDestination("Customers", in: app)
        customers.tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))

        let customerRecord = app.buttons["OpenCustomerRecord-A1000000-0000-4000-8000-000000000001"]
        for _ in 0..<5 {
            if customerRecord.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(customerRecord.waitForExistence(timeout: 3))
        customerRecord.tap()
        XCTAssertTrue(app.navigationBars["Edit Customer"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["History"].tap()

        XCTAssertTrue(app.staticTexts["Sent Documents & Emails"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Appointment confirmation"].exists)
        XCTAssertTrue(app.staticTexts["Your GunnAire appointment is confirmed"].exists)
        XCTAssertTrue(app.staticTexts["By eric.gunn@gunnaire.com • appointmentConfirmation-v1"].exists)
        XCTAssertTrue(app.buttons["Job"].exists)
        XCTAssertFalse(app.staticTexts["Company history sync will retry"].exists)
    }

    @MainActor
    func testScheduledMaintenanceAgreementOpensItsExistingVisitWithoutDuplicatingIt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let workQueue = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Work Queue'")
        ).firstMatch
        for _ in 0..<4 where !workQueue.exists || !workQueue.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(workQueue.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["MaintenanceVisitAction-A1000000-0000-4000-8000-000000000011"].exists)
        workQueue.tap()

        let agreementAction = app.buttons["MaintenanceVisitAction-A1000000-0000-4000-8000-000000000011"]
        for _ in 0..<8 {
            if agreementAction.exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(agreementAction.waitForExistence(timeout: 3))
        XCTAssertEqual(agreementAction.label, "Open Scheduled Visit")
        agreementAction.tap()

        XCTAssertTrue(app.navigationBars["Call Details"].waitForExistence(timeout: 10))
        let workspacePicker = app.segmentedControls["ServiceCallWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Overview"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["LinkedMaintenanceAgreementVisit"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Comfort Care"].exists)
    }

    @MainActor
    func testFieldTechnicianScheduleHidesAgreementManagementAttention() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let schedule = revealSidebarDestination("Schedule & Jobs", in: app)
        schedule.tap()
        XCTAssertTrue(app.navigationBars["Schedule"].waitForExistence(timeout: 10))

        let workQueue = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Work Queue'")
        ).firstMatch
        if workQueue.waitForExistence(timeout: 3) {
            workQueue.tap()
        }
        for _ in 0..<8 {
            XCTAssertFalse(app.staticTexts["Maintenance Attention"].exists)
            XCTAssertFalse(app.buttons["MaintenanceVisitAction-A1000000-0000-4000-8000-000000000011"].exists)
            app.swipeUp()
        }
    }

    @MainActor
    func testStandardCustomerRecordIsReadOnlyAndKeepsReviewNavigation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedStandard",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let customers = revealSidebarDestination("Customers", in: app)
        customers.tap()
        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Add Customer"].exists)
        XCTAssertFalse(app.buttons["Sync"].exists)

        let customerRecord = app.buttons["OpenCustomerRecord-A1000000-0000-4000-8000-000000000001"]
        for _ in 0..<5 {
            if customerRecord.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(customerRecord.waitForExistence(timeout: 3))
        customerRecord.tap()
        XCTAssertTrue(app.navigationBars["Customer Record"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["CustomerRecordReadOnlyNotice"].exists)
        XCTAssertFalse(app.buttons["Save"].exists)
        XCTAssertTrue(app.buttons["Done"].exists)

        let workspacePicker = app.segmentedControls["CustomerProfileWorkspacePicker"]
        XCTAssertTrue(workspacePicker.exists)
        workspacePicker.buttons["Systems"].tap()
        XCTAssertTrue(app.staticTexts["Equipment Profiles"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["CustomerStoredPaymentMethods"].exists)
        XCTAssertFalse(app.buttons["Add Equipment Profile"].exists)
        XCTAssertFalse(app.buttons["Edit"].exists)

        workspacePicker.buttons["Files"].tap()
        XCTAssertTrue(app.staticTexts["Documents & Photos"].exists)
        XCTAssertFalse(app.buttons["Camera"].exists)
        XCTAssertFalse(app.staticTexts["Attachment Type"].exists)
    }

    @MainActor
    func testPricebookReviewCorrectsFieldItemBeforeApprovalWithoutLosingDocumentPriority() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPricebookReview",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))

        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let reviewItem = app.buttons["ReviewPricebookItem-\(catalogItemID)"]
        for _ in 0..<8 where !reviewItem.exists {
            app.swipeUp()
        }
        XCTAssertTrue(reviewItem.waitForExistence(timeout: 3))

        let impact = app.staticTexts["PricebookReviewImpact-\(catalogItemID)"]
        XCTAssertTrue(impact.exists)
        XCTAssertEqual(impact.label, "Required by 1 estimate and 1 invoice waiting for QuickBooks.")

        reviewItem.tap()
        XCTAssertTrue(app.navigationBars["Review Pricebook Item"].waitForExistence(timeout: 10))
        let itemType = app.segmentedControls["PricebookReviewItemType"]
        XCTAssertTrue(itemType.exists)
        // Exercise a type switch while the name field owns keyboard focus.
        let editName = app.textFields["CatalogEditName"]
        XCTAssertTrue(editName.waitForExistence(timeout: 3))
        let nameBeforeTypeChange = editName.value as? String
        editName.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        itemType.buttons["Non-inventory"].tap()
        // The keyboard must dismiss within the bound while preserving the name.
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                      "Keyboard must dismiss within 5 seconds of changing item type.")
        XCTAssertEqual(editName.value as? String, nameBeforeTypeChange,
                       "Switching item type with the name focused must not alter the name.")
        XCTAssertTrue(app.buttons["SavePricebookReviewChanges"].waitForExistence(timeout: 5))
        app.buttons["SavePricebookReviewChanges"].tap()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 10))
        let approveItem = app.buttons["ApprovePricebookItem-\(catalogItemID)"]
        for _ in 0..<6 where !approveItem.exists {
            app.swipeUp()
        }
        XCTAssertTrue(approveItem.waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS[c] 'NonInventory'")
            ).firstMatch.exists
        )
        XCTAssertTrue(reviewItem.exists)

        approveItem.tap()
        XCTAssertTrue(app.buttons["ConfirmQuickBooksCatalogPublication"].waitForExistence(timeout: 3))
        // The iPad confirmation popover exposes its button and backing button
        // under the same identifier. Activate the visible outer control.
        app.buttons["ConfirmQuickBooksCatalogPublication"].firstMatch.tap()
        let approved = app.staticTexts["No field-created catalog items need review."]
        for _ in 0..<10 where !approved.isHittable { app.swipeUp() }
        XCTAssertTrue(approved.waitForExistence(timeout: 3))
        XCTAssertFalse(approveItem.exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Shared catalog - approved item retained offline"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testLinkedPricebookApprovalStagesComparisonWithoutChoosingQuickBooksValues() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedLinkedPricebookReview",
            "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let approveItem = app.buttons["ApprovePricebookItem-\(catalogItemID)"]
        for _ in 0..<8 where !approveItem.exists {
            app.swipeUp()
        }
        XCTAssertTrue(approveItem.waitForExistence(timeout: 3))
        XCTAssertEqual(approveItem.label, "Approve & Compare")
        XCTAssertTrue(app.staticTexts["$189.00"].exists)
        approveItem.tap()

        let approvalMessage = app.staticTexts["QuickBooksActionMessage"]
        XCTAssertTrue(approvalMessage.waitForExistence(timeout: 3))
        XCTAssertTrue(approvalMessage.label.contains("Approved and linked HVAC Diagnostic Service"))
        XCTAssertFalse(approveItem.exists)
        XCTAssertTrue(app.staticTexts["QuickBooksCatalogReconciliationQueue"].waitForExistence(timeout: 3))
        let comparison = app.staticTexts["QBO QBO-UI-PRICEBOOK-REVIEW • 1 changed field"]
        for _ in 0..<4 where !comparison.exists {
            app.swipeUp()
        }
        XCTAssertTrue(comparison.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Sales price"].exists)
        XCTAssertTrue(app.staticTexts["$189.00"].exists)
        XCTAssertTrue(app.staticTexts["$239.00"].exists)
        XCTAssertTrue(app.buttons["Use QuickBooks Version"].exists)
        XCTAssertTrue(app.buttons["Publish GunnAire Version"].exists)
    }

    @MainActor
    func testUnlinkedPricebookApprovalRequiresExactQuickBooksPublicationConfirmation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPricebookReview",
            "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let approveItem = app.buttons["ApprovePricebookItem-\(catalogItemID)"]
        for _ in 0..<8 where !approveItem.exists {
            app.swipeUp()
        }
        XCTAssertTrue(approveItem.waitForExistence(timeout: 3))
        XCTAssertEqual(approveItem.label, "Approve & Publish")
        approveItem.tap()

        XCTAssertTrue(app.staticTexts["Publish to QuickBooks?"].waitForExistence(timeout: 3))
        let details = app.staticTexts.matching(
            NSPredicate(
                format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@ AND label CONTAINS[c] %@",
                "HVAC Diagnostic Service",
                "No SKU",
                "No invoice is created"
            )
        ).firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["ConfirmQuickBooksCatalogPublication"].exists)
        // iPad presents confirmationDialog as a popover and dismisses it by
        // tapping outside rather than exposing the iPhone-style Cancel row.
        // Leave the dialog open so this test can never publish to QuickBooks.
        XCTAssertTrue(approveItem.exists)
        XCTAssertFalse(app.staticTexts["No field-created catalog items need review."].exists)
    }

    @MainActor
    func testAdministratorEditsCompanyPricebookOfflineAndStagesQuickBooksComparison() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedOfflineCompanyPricebook",
            "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let companyPricebook = app.buttons["CompanyPricebookDisclosure"]
        for _ in 0..<14 where !(companyPricebook.exists && companyPricebook.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(companyPricebook))
        companyPricebook.tap()

        let syncStatus = app.staticTexts["CompanyPricebookSyncStatus-\(catalogItemID)"]
        for _ in 0..<12 where !(syncStatus.exists && syncStatus.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(syncStatus))
        XCTAssertEqual(syncStatus.label, "Synced with QuickBooks")
        XCTAssertTrue(app.staticTexts["$189.00"].exists)

        let edit = app.buttons["Edit HVAC Diagnostic Service"]
        XCTAssertTrue(waitForHittable(edit))
        edit.tap()

        XCTAssertTrue(app.navigationBars["Edit Catalog Item"].waitForExistence(timeout: 10))
        let salesPrice = app.textFields["CatalogEditSalesPrice"]
        XCTAssertTrue(salesPrice.waitForExistence(timeout: 3))
        replaceText(in: salesPrice, with: "215")
        let doneEditing = app.buttons["DoneEditingCatalogItem"]
        XCTAssertTrue(doneEditing.waitForExistence(timeout: 3))
        doneEditing.tap()
        let editorNavigation = app.navigationBars["Edit Catalog Item"]
        let stage = editorNavigation.buttons["Stage Changes"]
        XCTAssertTrue(waitForHittable(stage))
        XCTAssertTrue(stage.isEnabled)
        stage.tap()

        let editorDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.navigationBars["Edit Catalog Item"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [editorDismissed], timeout: 3), .completed)
        let comparisonPending = app.staticTexts["QuickBooks comparison pending"]
        for _ in 0..<10 where !comparisonPending.exists || !comparisonPending.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(comparisonPending.waitForExistence(timeout: 3))
        XCTAssertTrue(comparisonPending.isHittable)
        XCTAssertTrue(app.staticTexts["$215.00"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Publish GunnAire Version"].exists)
    }

    @MainActor
    func testAdministratorCreatesTaxableCatalogItemOfflineBeforeQuickBooksPublication() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let addCatalogItem = app.buttons["Add Catalog Item"]
        for _ in 0..<14 where !addCatalogItem.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(addCatalogItem))
        addCatalogItem.tap()

        XCTAssertTrue(app.navigationBars["Add Catalog Item"].waitForExistence(timeout: 10))
        let name = app.textFields["QuickBooksCatalogItemName"]
        let sku = app.textFields["QuickBooksCatalogItemSKU"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        replaceText(in: name, with: "Offline Taxable Capacitor")
        replaceText(in: sku, with: "OFF-CAP-45")
        let returnKey = app.keyboards.buttons["Return"]
        if returnKey.exists {
            returnKey.tap()
        }
        let taxable = app.switches["QuickBooksCatalogItemTaxable"]
        XCTAssertTrue(taxable.exists)
        if (taxable.value as? String) != "1" {
            taxable.tap()
        }

        let create = app.buttons["CreateQuickBooksCatalogItem"]
        XCTAssertTrue(create.exists)
        XCTAssertTrue(create.isEnabled)
        XCTAssertTrue(waitForHittable(create))
        create.tap()

        let composerDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.navigationBars["Add Catalog Item"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [composerDismissed], timeout: 3), .completed)
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].exists)
        let result = app.staticTexts["QuickBooksActionMessage"]
        for _ in 0..<14 where !result.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(waitForHittable(result))
        XCTAssertEqual(
            result.label,
            "The shared catalog service is unavailable. Your item is saved. No direct QuickBooks retry was sent."
        )

        let queuedItem = app.staticTexts["Offline Taxable Capacitor"]
        for _ in 0..<14 where !queuedItem.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(queuedItem))
        XCTAssertTrue(app.staticTexts["SKU OFF-CAP-45 • Service"].exists)
        XCTAssertTrue(app.staticTexts["Publication pending"].exists)
        let retry = app.buttons["Retry publication for Offline Taxable Capacitor"]
        XCTAssertTrue(retry.exists)
        XCTAssertTrue(retry.isEnabled)
    }

    @MainActor
    func testAdministratorCreatesInventoryOfflineAndReopensExactSetup() throws {
        XCUIDevice.shared.orientation = .portrait
        // The existing UI-fixture reset removes only these scoped test drafts
        // on launch. Other saved catalog items must not change this journey.
        let itemName = "Scoped Draft Inventory Capacitor"
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-GunnAirePendingAppRoute", "quickBooksManagement"]
        app.launch()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        app.segmentedControls["QuickBooksWorkspacePicker"].buttons["Sales"].tap()
        let addItem = app.buttons["Add Catalog Item"]
        for _ in 0..<14 where !addItem.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(addItem)); addItem.tap()
        XCTAssertTrue(app.navigationBars["Add Catalog Item"].waitForExistence(timeout: 10))
        let composeForm = app.collectionViews["CatalogItemComposeForm"]
        XCTAssertTrue(composeForm.waitForExistence(timeout: 3))
        replaceText(in: app.textFields["QuickBooksCatalogItemName"], with: itemName)
        replaceText(in: app.textFields["QuickBooksCatalogItemSKU"], with: "INV-CAP-45")
        replaceText(in: app.textFields["QuickBooksCatalogItemPrice"], with: "125.375")
        // The iPad numeric keyboard must not cover the item-type control.
        let priceKeyboardEvidence = XCTAttachment(screenshot: app.screenshot())
        priceKeyboardEvidence.name = "Inventory price keyboard before changing type"
        priceKeyboardEvidence.lifetime = .keepAlways; add(priceKeyboardEvidence)
        let inventoryType = app.segmentedControls["QuickBooksCatalogItemType"].buttons["Inventory"]
        XCTAssertTrue(waitForHittable(inventoryType)); inventoryType.tap()
        func requireKeyboardDismissed() {
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
            // Keyboard teardown is the transition this suite has repeatedly
            // measured running past a short bound on a loaded runner. Match the
            // ten seconds waitForHittable already uses for the same reason; the
            // wait still returns the moment the keyboard is gone.
            let result = XCTWaiter.wait(for: [dismissed], timeout: 10)
            if result != .completed { retainNavigationFailure(app, name: "Catalog keyboard did not dismiss") }
            XCTAssertEqual(result, .completed, "Catalog controls must release the keyboard without losing the draft.")
        }
        requireKeyboardDismissed()
        let quantity = app.textFields["InventoryOpeningQuantity"]
        for _ in 0..<8 where !quantity.isHittable { composeForm.swipeUp() }
        if !waitForHittable(quantity) { retainNavigationFailure(app, name: "Inventory opening quantity is not reachable") }
        XCTAssertTrue(waitForHittable(quantity)); replaceInventoryQuantityText(app, quantity, in: composeForm, with: "4.25")
        let createInventory = app.buttons["CreateQuickBooksCatalogItem"]
        replaceInventoryQuantityText(app, quantity, in: composeForm, with: "invalid", alreadyFocused: true)
        XCTAssertFalse(createInventory.isEnabled, "Invalid quantity must not create an item with an old or empty value.")
        XCTAssertTrue(app.staticTexts["InventoryOpeningQuantityValidation"].exists)
        replaceInventoryQuantityText(app, quantity, in: composeForm, with: "4.25", alreadyFocused: true)
        XCTAssertTrue(createInventory.isEnabled)
        let done = app.buttons["DoneEditingCatalogItem"]
        XCTAssertTrue(waitForHittable(done)); done.tap()
        requireKeyboardDismissed()
        let date = app.textFields["InventoryOpeningDate"]
        for _ in 0..<8 where !date.isHittable { composeForm.swipeUp() }
        XCTAssertTrue(waitForHittable(date))
        // On CI this entry has intermittently left the app never reporting
        // idle again (every later action waits 60 s). Keep what is on screen
        // when it happens; healthy entry takes a few seconds.
        let dateEntryStart = Date()
        replaceText(in: date, with: "2026-09-08")
        if Date().timeIntervalSince(dateEntryStart) > 30 {
            retainNavigationFailure(app, name: "Inventory date entry did not settle")
        }
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2026-09-08"), object: date)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 5), .completed)
        XCTAssertTrue(waitForHittable(done)); done.tap()
        requireKeyboardDismissed()
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Inventory opening setup offline"; evidence.lifetime = .keepAlways; add(evidence)
        app.buttons["CreateQuickBooksCatalogItem"].tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 5))
        let browse = app.buttons["CompanyPricebookDisclosure"]
        for _ in 0..<14 where !browse.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(browse)); browse.tap()
        let edit = app.buttons["Edit \(itemName)"]
        for _ in 0..<8 where !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(edit)); edit.tap()
        XCTAssertTrue(app.navigationBars["Edit Catalog Item"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["CatalogEditSalesPrice"].value as? String, "125.375")
        let editForm = app.collectionViews["CatalogItemEditForm"]
        XCTAssertTrue(editForm.exists)
        for label in ["Item name", "SKU", "Sales price", "Purchase cost"] {
            let fieldLabel = editForm.staticTexts[label].firstMatch
            func labelIsVisible() -> Bool {
                guard fieldLabel.exists else { return false }
                let frame = fieldLabel.frame
                let viewport = editForm.frame.intersection(app.frame)
                return !frame.isEmpty && !frame.isInfinite && viewport.contains(frame)
                    && frame.minY >= app.navigationBars["Edit Catalog Item"].frame.maxY
            }
            // A passive label need not be a separate hit target: its labeled
            // field handles row activation. Require the actual text on-screen.
            for _ in 0..<8 where !labelIsVisible() { editForm.swipeUp() }
            XCTAssertTrue(fieldLabel.exists, "Entered catalog values need persistent labels.")
            XCTAssertTrue(labelIsVisible(), "The complete field label must be visible in the form.")
        }
        let savedQuantity = app.textFields["InventoryOpeningQuantity"]
        for _ in 0..<8 where !savedQuantity.isHittable { editForm.swipeUp() }
        XCTAssertTrue(waitForHittable(savedQuantity))
        XCTAssertEqual(savedQuantity.value as? String, "4.25")
        XCTAssertEqual(app.textFields["InventoryOpeningDate"].value as? String, "2026-09-08")
        savedQuantity.tap()
        XCTAssertTrue(waitForHittable(done)); done.tap()
        requireKeyboardDismissed()

        // Empty space in the labeled row must focus its input too. Derive a
        // visible gap so this cannot pass by accidentally tapping the field.
        guard done.waitForNonExistence(timeout: 5) else {
            XCTFail("Done Editing must close the prior editing session before testing row activation.")
            return
        }
        let quantityLabel = editForm.staticTexts["Opening quantity"]
        guard waitForHittable(quantityLabel), waitForHittable(savedQuantity) else {
            XCTFail("The quantity label and input must be reachable before testing row activation.")
            return
        }
        let labelFrame = quantityLabel.frame
        let fieldFrame = savedQuantity.frame
        let visibleForm = app.frame.intersection(editForm.frame)
        guard !labelFrame.isEmpty, !fieldFrame.isEmpty,
              visibleForm.contains(labelFrame), visibleForm.contains(fieldFrame) else {
            XCTFail("The complete label and input must be visible before testing their gap.")
            return
        }
        let gapPoint: CGPoint
        if labelFrame.maxY < fieldFrame.minY {
            gapPoint = CGPoint(x: fieldFrame.midX, y: (labelFrame.maxY + fieldFrame.minY) / 2)
        } else if labelFrame.maxX < fieldFrame.minX {
            let top = max(labelFrame.minY, fieldFrame.minY)
            let bottom = min(labelFrame.maxY, fieldFrame.maxY)
            guard top < bottom else {
                XCTFail("The horizontal row must share a vertical interval to locate its gap.")
                return
            }
            gapPoint = CGPoint(x: (labelFrame.maxX + fieldFrame.minX) / 2, y: (top + bottom) / 2)
        } else {
            XCTFail("No distinct row gap is exposed; re-derive this activation check for the new layout.")
            return
        }
        guard visibleForm.contains(gapPoint), !labelFrame.contains(gapPoint),
              !fieldFrame.contains(gapPoint) else {
            XCTFail("The row activation point must be visible and outside both child elements.")
            return
        }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: gapPoint.x - app.frame.minX, dy: gapPoint.y - app.frame.minY))
            .tap()
        XCTAssertTrue(waitForHittable(done), "Tapping the row's empty area must begin editing.")
        done.tap()
        requireKeyboardDismissed()
        XCTAssertEqual(app.textFields["InventoryOpeningDate"].value as? String, "2026-09-08")
        XCTAssertEqual(savedQuantity.value as? String, "4.25", "Done must not reset the saved opening quantity.")
        XCTAssertTrue(app.staticTexts["Opening quantity"].exists)
        XCTAssertTrue(app.staticTexts["Opening date"].exists)
        let saved = XCTAttachment(screenshot: app.screenshot())
        saved.name = "Saved inventory setup and original price"; saved.lifetime = .keepAlways; add(saved)
        // Physical-keyboard editing and Cancel must preserve the saved item,
        // including its original precision and opening-stock evidence.
        // Initialize synthesized hardware input before focusing, matching
        // exerciseBundleComposer(hardwareKeys:). Preserve Command-A and per-key
        // entry so the exact-value assertions still detect selection failures.
        app.typeKey(XCUIKeyboardKey.shift.rawValue, modifierFlags: [])
        savedQuantity.tap()
        // Changing from the software keyboard to hardware input can move the
        // sheet. Confirm focus and an unobstructed action before Command-A.
        let hardwareReady = waitForHittable(done)
        if !hardwareReady { retainNavigationFailure(app, name: "Inventory keyboard transition did not settle") }
        XCTAssertTrue(hardwareReady, "The inventory editor must be active before hardware selection.")
        let hardwareEntryStart = Date()
        savedQuantity.typeKey("a", modifierFlags: .command)
        for key in "6.5" { savedQuantity.typeKey(String(key), modifierFlags: []) }
        if Date().timeIntervalSince(hardwareEntryStart) > 30 {
            retainNavigationFailure(app, name: "Hardware inventory selection or entry did not settle")
        }
        let hardwareDraft = settledValue(of: savedQuantity, equals: "6.5")
        if hardwareDraft != "6.5" {
            retainNavigationFailure(app, name: "Hardware quantity draft did not retain the full decimal")
        }
        XCTAssertEqual(hardwareDraft, "6.5")
        XCTAssertTrue(waitForHittable(done)); done.tap()
        requireKeyboardDismissed()
        XCTAssertEqual(settledValue(of: savedQuantity, equals: "6.5"), "6.5")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].exists)
        XCTAssertTrue(waitForHittable(edit)); edit.tap()
        XCTAssertTrue(app.navigationBars["Edit Catalog Item"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["CatalogEditSalesPrice"].value as? String, "125.375")
        for _ in 0..<8 where !savedQuantity.isHittable { editForm.swipeUp() }
        XCTAssertTrue(waitForHittable(savedQuantity))
        XCTAssertEqual(savedQuantity.value as? String, "4.25", "Cancel must discard only this unsaved edit.")
        XCTAssertEqual(app.textFields["InventoryOpeningDate"].value as? String, "2026-09-08")
        let stage = app.buttons["StageCatalogChanges"]
        replaceInventoryQuantityText(app, savedQuantity, in: editForm, with: ".")
        XCTAssertFalse(stage.isEnabled, "Invalid quantity must not stage the prior saved setup.")
        XCTAssertTrue(app.staticTexts["InventoryOpeningQuantityValidation"].exists)
        replaceInventoryQuantityText(app, savedQuantity, in: editForm, with: "6.5", alreadyFocused: true)
        XCTAssertTrue(stage.isEnabled)
        XCTAssertTrue(waitForHittable(stage)); stage.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitForHittable(edit)); edit.tap()
        XCTAssertTrue(app.navigationBars["Edit Catalog Item"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.textFields["CatalogEditSalesPrice"].value as? String, "125.375")
        for _ in 0..<8 where !savedQuantity.isHittable { editForm.swipeUp() }
        XCTAssertTrue(waitForHittable(savedQuantity))
        XCTAssertEqual(savedQuantity.value as? String, "6.5", "Save must use the current draft even with the keyboard active.")
        XCTAssertEqual(app.textFields["InventoryOpeningDate"].value as? String, "2026-09-08")
        let savedDecimal = XCTAttachment(screenshot: app.screenshot())
        savedDecimal.name = "Saved fractional inventory with labeled catalog values"
        savedDecimal.lifetime = .keepAlways; add(savedDecimal)
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testCatalogEditingControlsStayInsideTheSheetAcrossRotation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-GunnAirePendingAppRoute", "quickBooksManagement"]
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        app.segmentedControls["QuickBooksWorkspacePicker"].buttons["Sales"].tap()
        let addItem = app.buttons["Add Catalog Item"]
        for _ in 0..<14 where !addItem.isHittable { app.swipeUp() }
        XCTAssertTrue(waitForHittable(addItem)); addItem.tap()
        let navigation = app.navigationBars["Add Catalog Item"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 3))
        let controls = app.otherElements["CatalogEditingControls"].firstMatch
        let done = controls.buttons["DoneEditingCatalogItem"]
        XCTAssertFalse(controls.exists, "An idle form should not show extra editing controls.")

        func requireContextualControl(_ evidenceName: String) {
            if !waitForHittable(done) { retainNavigationFailure(app, name: evidenceName) }
            XCTAssertTrue(waitForHittable(done))
            // Right after a rotation the accessibility tree can briefly hold the
            // outgoing and incoming copies of the control. Wait for it to settle;
            // a duplicate that persists still fails here.
            let doneControls = app.buttons.matching(identifier: "DoneEditingCatalogItem")
            let single = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 1"), object: doneControls)
            XCTAssertEqual(XCTWaiter.wait(for: [single], timeout: 3), .completed,
                           "Exactly one Done Editing control must remain once the layout settles (found \(doneControls.count)).")
            XCTAssertEqual(done.label, "Done Editing Catalog Item")
            // The sheet's navigation bar establishes its horizontal bounds.
            // A global keyboard accessory outside the sheet must not pass.
            let actionFrame = done.frame
            let sheetTop = navigation.frame
            XCTAssertGreaterThanOrEqual(actionFrame.width, 44)
            XCTAssertGreaterThanOrEqual(actionFrame.height, 44)
            XCTAssertGreaterThanOrEqual(actionFrame.minX, sheetTop.minX)
            XCTAssertLessThanOrEqual(actionFrame.maxX, sheetTop.maxX)
            XCTAssertGreaterThanOrEqual(actionFrame.minY, sheetTop.maxY)
            if app.keyboards.firstMatch.exists {
                XCTAssertFalse(actionFrame.intersects(app.keyboards.firstMatch.frame))
            }
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = evidenceName; attachment.lifetime = .keepAlways; add(attachment)
        }
        func requireEditingEnded() {
            let ended = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: controls)
            XCTAssertEqual(XCTWaiter.wait(for: [ended], timeout: 10), .completed,
                           "Done Editing must clear the focused field and remove the sheet control.")
            XCTAssertTrue(navigation.exists, "Ending field editing must not save or dismiss the item.")
        }
        func rotateDevice(to orientation: UIDeviceOrientation) {
            XCUIDevice.shared.orientation = orientation
            let expectsLandscape = orientation == .landscapeLeft
            let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                (app.frame.width > app.frame.height) == expectsLandscape
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed,
                           "The app must adopt the requested orientation before checking its controls.")
        }

        let name = app.textFields["QuickBooksCatalogItemName"]
        let price = app.textFields["QuickBooksCatalogItemPrice"]
        replaceText(in: name, with: "Scoped Draft Inventory Capacitor")
        replaceText(in: price, with: "125.375")
        requireContextualControl("Item editing action inside portrait sheet")
        rotateDevice(to: .landscapeLeft)
        requireContextualControl("Item editing action inside landscape sheet")
        XCTAssertEqual(price.value as? String, "125.375")
        done.tap(); requireEditingEnded()
        XCTAssertEqual(price.value as? String, "125.375")
        let create = app.buttons["CreateQuickBooksCatalogItem"]
        XCTAssertTrue(create.isEnabled)

        app.segmentedControls["QuickBooksCatalogItemType"].buttons["Inventory"].tap()
        let form = app.collectionViews["CatalogItemComposeForm"]
        let quantity = app.textFields["InventoryOpeningQuantity"]
        for _ in 0..<8 where !quantity.isHittable { form.swipeUp() }
        XCTAssertTrue(waitForHittable(quantity))
        let initialQuantity = quantity.value as? String ?? ""
        XCTAssertTrue(initialQuantity.isEmpty || initialQuantity == quantity.placeholderValue)
        // The companion largest-text inventory setup test keeps the hardware
        // Command-A/per-key decimal coverage. This rotation acceptance focuses
        // the same field in landscape and verifies exact decimal replacement
        // without letting XCTest's hardware-key idle wait dominate the layout
        // assertion this test owns.
        replaceInventoryQuantityText(app, quantity, in: form, with: "4.25")
        XCTAssertEqual(quantity.value as? String, "4.25")
        replaceInventoryQuantityText(app, quantity, in: form, with: "6.5", alreadyFocused: true)
        XCTAssertEqual(quantity.value as? String, "6.5")
        requireContextualControl("Inventory action after exact quantity entry")
        rotateDevice(to: .portrait)
        requireContextualControl("Inventory action after returning to portrait")
        done.tap(); requireEditingEnded()
        XCTAssertEqual(quantity.value as? String, "6.5")
        // On the hosted iPad the first post-rotation hit test took
        // more than ten seconds while checking the keyboard and Cancel.
        let cancelCatalog = app.buttons["Cancel"]
        let cancelReady = waitForHittable(cancelCatalog, timeout: 20)
        if !cancelReady { retainNavigationFailure(app, name: "Catalog Cancel unavailable after keyboard dismissal") }
        XCTAssertTrue(cancelReady, "Cancel must remain tappable after returning to portrait.")
        cancelCatalog.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitForHittable(addItem)); addItem.tap()
        XCTAssertTrue(navigation.waitForExistence(timeout: 3))
        XCTAssertFalse(controls.exists)
        XCTAssertEqual(name.value as? String, "Name", "Cancel must not leave an unsaved item in the next composer.")
        XCTAssertFalse(create.isEnabled)
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testAdministratorCreatesCustomerOfflineAndHandsItToCustomerSync() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let addCustomer = app.buttons["Add Customer"]
        for _ in 0..<14 where !addCustomer.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(addCustomer))
        XCTAssertTrue(addCustomer.isEnabled)
        addCustomer.tap()

        XCTAssertTrue(app.navigationBars["Add Customer"].waitForExistence(timeout: 10))
        let name = app.textFields["QuickBooksCustomerName"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        replaceText(in: name, with: "Offline QBO Customer")
        let create = app.buttons["CreateQuickBooksCustomer"]
        XCTAssertTrue(create.exists)
        XCTAssertTrue(create.isEnabled)
        create.tap()

        let composerDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.navigationBars["Add Customer"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [composerDismissed], timeout: 3), .completed)
        let result = app.staticTexts["QuickBooksActionMessage"]
        XCTAssertTrue(waitForHittable(result))
        XCTAssertEqual(
            result.label,
            "Saved Offline QBO Customer locally. Connect QuickBooks or use Customers → Sync to publish it."
        )

        let sidebar = revealSidebar(in: app)
        let customers = sidebar.staticTexts["Customers"]
        for _ in 0..<18 where !customers.isHittable {
            sidebar.swipeDown()
        }
        XCTAssertTrue(waitForHittable(customers))
        customers.tap()

        XCTAssertTrue(app.navigationBars["Customers"].waitForExistence(timeout: 10))
        let createdCustomer = app.staticTexts["Offline QBO Customer"]
        for _ in 0..<10 where !createdCustomer.exists {
            app.swipeUp()
        }
        XCTAssertTrue(createdCustomer.waitForExistence(timeout: 3))
        let sync = app.buttons["Sync"]
        XCTAssertTrue(sync.exists)
        XCTAssertFalse(sync.isEnabled)
    }

    @MainActor
    func testAdministratorCreatesVendorOfflineAndQueuesOneSafePublication() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Expenses"].tap()

        let addVendor = app.buttons["Add Vendor"]
        for _ in 0..<24 where !addVendor.isHittable {
            app.swipeUp()
        }
        for _ in 0..<6 where !addVendor.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(waitForHittable(addVendor))
        XCTAssertTrue(addVendor.isEnabled)
        addVendor.tap()

        XCTAssertTrue(app.navigationBars["Add Vendor"].waitForExistence(timeout: 10))
        let name = app.textFields["QuickBooksVendorName"]
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        replaceText(in: name, with: "Offline QBO Vendor")
        let create = app.buttons["CreateQuickBooksVendor"]
        XCTAssertTrue(create.exists)
        XCTAssertTrue(create.isEnabled)
        create.tap()

        let composerDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.navigationBars["Add Vendor"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [composerDismissed], timeout: 3), .completed)

        let result = app.staticTexts["QuickBooksActionMessage"]
        XCTAssertTrue(waitForHittable(result))
        XCTAssertEqual(
            result.label,
            "Saved Offline QBO Vendor locally. Connect QuickBooks, then publish it from the pending vendor queue."
        )

        let pendingCount = app.descendants(matching: .any)["PendingQuickBooksVendorCount"]
        for _ in 0..<12 where !pendingCount.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(pendingCount))
        XCTAssertEqual(pendingCount.label, "1 local vendor awaiting QuickBooks")

        let publish = app.buttons["PublishPendingQuickBooksVendors"]
        XCTAssertTrue(publish.exists)
        XCTAssertFalse(publish.isEnabled)

        for _ in 0..<6 where !addVendor.isHittable {
            app.swipeDown()
        }
        XCTAssertTrue(waitForHittable(addVendor))
        addVendor.tap()
        XCTAssertTrue(app.navigationBars["Add Vendor"].waitForExistence(timeout: 10))
        let duplicateName = app.textFields["QuickBooksVendorName"]
        XCTAssertTrue(duplicateName.waitForExistence(timeout: 3))
        replaceText(in: duplicateName, with: "Offline QBO Vendor")
        app.buttons["CreateQuickBooksVendor"].tap()

        let duplicateComposerDismissed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: app.navigationBars["Add Vendor"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [duplicateComposerDismissed], timeout: 3), .completed)
        XCTAssertTrue(waitForHittable(result))
        XCTAssertEqual(
            result.label,
            "Offline QBO Vendor is already saved locally. Review it in the pending vendor queue before publishing."
        )
        XCTAssertEqual(pendingCount.label, "1 local vendor awaiting QuickBooks")
    }

    @MainActor
    func testQuickBooksManagementUsesFocusedAccountingWorkspaces() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedPricebookReview"
        ]
        app.launch()

        let quickBooks = revealSidebarDestination("QuickBooks Management", in: app)
        quickBooks.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.exists)
        XCTAssertTrue(workspacePicker.buttons["Overview"].isSelected)
        XCTAssertTrue(app.staticTexts["Connection"].exists)
        let syncHealth = app.staticTexts["Sync Health"]
        for _ in 0..<5 where !syncHealth.exists {
            app.swipeUp()
        }
        XCTAssertTrue(syncHealth.waitForExistence(timeout: 3))
        XCTAssertTrue(
            app.descendants(matching: .any)["QuickBooksWebhookPendingCount"].waitForExistence(timeout: 3)
        )

        let salesWorkspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        for _ in 0..<8 where !salesWorkspacePicker.exists {
            app.swipeDown()
        }
        XCTAssertTrue(salesWorkspacePicker.waitForExistence(timeout: 3))
        let salesWorkspace = salesWorkspacePicker.buttons["Sales"]
        XCTAssertTrue(waitForHittable(salesWorkspace))
        salesWorkspace.tap()
        XCTAssertTrue(salesWorkspace.isSelected)
        let estimatePublication = app.staticTexts["Local Estimate Publication"]
        for _ in 0..<5 where !estimatePublication.exists {
            app.swipeUp()
        }
        XCTAssertTrue(estimatePublication.waitForExistence(timeout: 3))
        let estimateQueue = app.buttons["Review 1 open estimate"]
        XCTAssertTrue(estimateQueue.waitForExistence(timeout: 3))
        estimateQueue.tap()
        let recoverEstimate = app.buttons["Recover or Publish"]
        for _ in 0..<5 where !recoverEstimate.exists {
            app.swipeUp()
        }
        XCTAssertTrue(recoverEstimate.waitForExistence(timeout: 3))
        XCTAssertFalse(recoverEstimate.isEnabled)
        let invoicePublication = app.staticTexts["Local Invoice Publication"]
        for _ in 0..<6 where !invoicePublication.exists {
            app.swipeUp()
        }
        XCTAssertTrue(invoicePublication.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Retry Publication"].exists)
        let invoiceQueue = app.buttons["Review 1 pending invoice"]
        for _ in 0..<3 where !invoiceQueue.exists {
            app.swipeUp()
        }
        XCTAssertTrue(invoiceQueue.waitForExistence(timeout: 3))
        XCTAssertEqual(invoiceQueue.label, "Review 1 pending invoice")
        invoiceQueue.tap()
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer"].exists)
        XCTAssertTrue(app.buttons["Retry Publication"].exists)
        XCTAssertFalse(app.buttons["Retry Publication"].isEnabled)
        XCTAssertTrue(app.buttons["Open Job Billing"].exists)
        let pricebookReview = app.staticTexts["Pricebook Review"]
        for _ in 0..<6 where !pricebookReview.exists {
            app.swipeUp()
        }
        XCTAssertTrue(pricebookReview.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["HVAC Diagnostic Service"].waitForExistence(timeout: 3))
        let approvePricebookItem = app.buttons["ApprovePricebookItem-\(catalogItemID)"]
        for _ in 0..<3 where !approvePricebookItem.exists {
            app.swipeUp()
        }
        XCTAssertTrue(approvePricebookItem.waitForExistence(timeout: 3))
        approvePricebookItem.tap()
        XCTAssertTrue(app.staticTexts["No field-created catalog items need review."].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Customers"].exists)
        XCTAssertTrue(app.staticTexts["Company Pricebook"].exists)
        let quickBooksCatalog = app.staticTexts["QuickBooks Catalog"]
        for _ in 0..<4 where !quickBooksCatalog.exists {
            app.swipeUp()
        }
        XCTAssertTrue(quickBooksCatalog.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Record QB Payment"].exists)
        XCTAssertFalse(app.staticTexts["Sync Health"].exists)

        let paymentsWorkspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        for _ in 0..<12 where !paymentsWorkspacePicker.exists {
            app.swipeDown()
        }
        XCTAssertTrue(paymentsWorkspacePicker.waitForExistence(timeout: 3))
        paymentsWorkspacePicker.buttons["Payments"].tap()
        XCTAssertTrue(paymentsWorkspacePicker.buttons["Payments"].isSelected)
        XCTAssertTrue(app.buttons["Record Payment"].exists)
        let linkedPaymentMethods = app.descendants(matching: .any)["QuickBooksLinkedPaymentMethods"]
        for _ in 0..<8 where !linkedPaymentMethods.exists {
            app.swipeUp()
        }
        XCTAssertTrue(linkedPaymentMethods.waitForExistence(timeout: 3))
    }

    @MainActor
    func testAdministratorReviewsRealmBoundQuickBooksAccountingMappings() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedQBOAccountingMappings",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let status = app.staticTexts["QBOAccountingMappingStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertTrue(status.label.localizedCaseInsensitiveContains("Ready for this company"))

        let reviewMappings = app.buttons["QBOAccountingMappingsButton"]
        for _ in 0..<4 where !reviewMappings.exists {
            app.swipeUp()
        }
        XCTAssertTrue(reviewMappings.waitForExistence(timeout: 3))
        XCTAssertTrue(reviewMappings.isEnabled)
        reviewMappings.tap()

        XCTAssertTrue(app.navigationBars["Accounting Mappings"].waitForExistence(timeout: 10))
        let realmValue = app.staticTexts["QBOAccountingRealmValue"]
        XCTAssertTrue(realmValue.waitForExistence(timeout: 3))
        XCTAssertTrue(realmValue.label.contains("9341455327810551"))
        XCTAssertTrue(app.descendants(matching: .any)["QBOAccountingSalesItemPicker"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["QBOAccountingIncomePicker"].exists)

        let expensePicker = app.descendants(matching: .any)["QBOAccountingExpensePicker"]
        let accountsPayablePicker = app.descendants(matching: .any)["QBOAccountingAPPicker"]
        let bankPicker = app.descendants(matching: .any)["QBOAccountingBankPicker"]
        let creditCardPicker = app.descendants(matching: .any)["QBOAccountingCreditCardPicker"]
        for _ in 0..<6 where !creditCardPicker.exists {
            app.swipeUp()
        }
        XCTAssertTrue(expensePicker.exists)
        XCTAssertTrue(accountsPayablePicker.exists)
        XCTAssertTrue(bankPicker.exists)
        XCTAssertTrue(creditCardPicker.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Accounts Payable"].exists)
        XCTAssertTrue(app.staticTexts["Operating Checking"].exists)
        XCTAssertTrue(app.staticTexts["Company Card"].exists)

        let save = app.buttons["QBOAccountingSaveButton"]
        XCTAssertTrue(save.exists)
        XCTAssertTrue(save.isEnabled)
        save.tap()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 10))
        XCTAssertTrue(status.waitForExistence(timeout: 3))
        XCTAssertTrue(status.label.localizedCaseInsensitiveContains("Ready for this company"))
    }

    @MainActor
    func testCatalogPublicationReviewCancelsOnlyAnUnsentProposalAndReturnsToCatalog() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob", "-uiTestSeedCatalogReconciliation", "-uiTestForceQuickBooksDisconnected",
            "-uiTestCatalogPublicationReview", "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        app.segmentedControls["QuickBooksWorkspacePicker"].buttons["Sales"].tap()
        let review = app.buttons["Catalog publication review"].firstMatch
        for _ in 0..<12 where !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        review.tap()
        XCTAssertTrue(app.navigationBars["Catalog publication review"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Not sent"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Recover original link"].exists)
        let cancel = app.buttons["Cancel unsent proposal"].firstMatch
        XCTAssertTrue(cancel.isEnabled)
        cancel.tap()
        let confirmationSheet = app.sheets["Cancel this unsent proposal?"]
        XCTAssertTrue(confirmationSheet.waitForExistence(timeout: 3))
        let confirmation = confirmationSheet.buttons["Cancel unsent proposal"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 2))
        confirmation.tap()
        XCTAssertTrue(app.staticTexts["Cancelled before sending"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Recover original link"].exists)
        XCTAssertFalse(app.buttons["Cancel unsent proposal"].exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Catalog publication review - retained unsent proposal"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["HVAC Diagnostic Service"].exists)
    }


    @MainActor
    func testAdministratorReviewsLinkedCatalogDifferencesBeforeChoosingAQuickBooksDirection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedCatalogReconciliation",
            "-uiTestForceQuickBooksDisconnected",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))

        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let reconciliationQueue = app.descendants(matching: .any)["QuickBooksCatalogReconciliationQueue"]
        for _ in 0..<8 where !reconciliationQueue.exists {
            app.swipeUp()
        }
        XCTAssertTrue(reconciliationQueue.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Catalog Reconciliation"].exists)
        XCTAssertTrue(app.staticTexts["HVAC Diagnostic Service"].exists)
        XCTAssertTrue(app.staticTexts["Sales price"].exists)
        XCTAssertTrue(app.staticTexts["GunnAire"].exists)
        XCTAssertTrue(app.staticTexts["QuickBooks"].exists)

        let publish = app.buttons["Publish GunnAire Version"]
        let useQuickBooks = app.buttons["Use QuickBooks Version"]
        for _ in 0..<4 where !useQuickBooks.exists {
            app.swipeUp()
        }
        XCTAssertTrue(publish.exists)
        XCTAssertTrue(publish.isEnabled)

        XCTAssertTrue(useQuickBooks.exists)
        XCTAssertTrue(useQuickBooks.isEnabled)
        useQuickBooks.tap()

        let resolved = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !reconciliationQueue.exists },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [resolved], timeout: 3), .completed)
    }

    @MainActor
    func testOfflineSharedCatalogComparisonRetainsPricesWithoutDeviceOAuth() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedCollectibleJob", "-uiTestSeedCatalogReconciliation",
            "-uiTestForceQuickBooksDisconnected", "-uiTestSharedCatalogOffline",
            "-GunnAirePendingAppRoute", "quickBooksManagement"]
        app.launch()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        app.segmentedControls["QuickBooksWorkspacePicker"].buttons["Sales"].tap()
        let useProvider = app.buttons["Use QuickBooks Version"]
        for _ in 0..<12 where !useProvider.exists { app.swipeUp() }
        XCTAssertTrue(useProvider.waitForExistence(timeout: 3))
        XCTAssertTrue(useProvider.isEnabled)
        useProvider.tap()
        let failure = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Your item is saved.")).firstMatch
        for _ in 0..<14 where !failure.isHittable { app.swipeDown() }
        XCTAssertTrue(failure.waitForExistence(timeout: 3))
        for _ in 0..<14 where !useProvider.isHittable { app.swipeUp() }
        XCTAssertTrue(useProvider.isEnabled)
        XCTAssertTrue(app.buttons["Publish GunnAire Version"].isEnabled)
        XCTAssertTrue(app.staticTexts["Sales price"].exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Shared catalog - offline original prices retained"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testAdministratorRestoresArchivedCatalogItemIntoExplicitQuickBooksReconciliation() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedArchivedCatalog",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let archivedSection = app.staticTexts["ArchivedPricebookSection"]
        for _ in 0..<10 where !archivedSection.exists {
            app.swipeUp()
        }
        XCTAssertTrue(archivedSection.waitForExistence(timeout: 3))
        let disclosure = app.buttons["Review 1 archived item"]
        for _ in 0..<4 where !(disclosure.exists && disclosure.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(waitForHittable(disclosure))
        disclosure.tap()
        let archivedItem = app.staticTexts["Archived Blower Motor"]
        for _ in 0..<4 where !archivedItem.exists {
            app.swipeUp()
        }
        XCTAssertTrue(archivedItem.waitForExistence(timeout: 3))

        let restore = app.buttons["RestoreArchivedCatalogItem-\(archivedCatalogItemID)"]
        for _ in 0..<4 where !restore.exists {
            app.swipeUp()
        }
        XCTAssertTrue(restore.waitForExistence(timeout: 3))
        restore.tap()

        let archivedRemoved = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: archivedSection
        )
        XCTAssertEqual(XCTWaiter.wait(for: [archivedRemoved], timeout: 3), .completed)
        let comparisonWaiting = app.staticTexts["QuickBooksCatalogComparisonWaiting"]
        for _ in 0..<12 where !comparisonWaiting.exists || !comparisonWaiting.isHittable {
            app.swipeDown()
        }
        if !comparisonWaiting.exists || !comparisonWaiting.isHittable {
            for _ in 0..<18 where !comparisonWaiting.exists || !comparisonWaiting.isHittable {
                app.swipeUp()
            }
        }
        XCTAssertTrue(comparisonWaiting.waitForExistence(timeout: 3))
        XCTAssertTrue(comparisonWaiting.isHittable)
        XCTAssertTrue(app.staticTexts["QBO QBO-UI-ARCHIVED-CATALOG • Staged locally"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testStagedCatalogUpdateRemainsVisibleWhileQuickBooksComparisonIsUnavailable() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedCatalogReconciliation",
            "-uiTestCatalogComparisonUnavailable",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let waiting = app.staticTexts["QuickBooksCatalogComparisonWaiting"]
        for _ in 0..<8 where !waiting.exists {
            app.swipeUp()
        }
        XCTAssertTrue(waiting.waitForExistence(timeout: 3))
        XCTAssertEqual(waiting.label, "Waiting for a live QuickBooks comparison")
        XCTAssertTrue(app.staticTexts["HVAC Diagnostic Service"].exists)
        XCTAssertTrue(app.staticTexts["QBO QBO-UI-CATALOG-RECONCILE • Staged locally"].exists)
        XCTAssertTrue(app.staticTexts["Your changes are saved. Check the business connection for this item before choosing a version."].exists)
        let refresh = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "RefreshQuickBooksCatalogComparison-")).firstMatch
        XCTAssertTrue(refresh.exists)
        XCTAssertTrue(refresh.isEnabled)
        let catalogPublicationRetries = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "RetryCatalogPublication-")
        )
        XCTAssertEqual(catalogPublicationRetries.count, 0)
    }

    @MainActor
    func testAdministratorResolvesDuplicateQuickBooksCatalogMappingWithoutDeletingLocalItems() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedCatalogMappingConflict",
            "-GunnAirePendingAppRoute", "quickBooksManagement"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 8))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Sales"].tap()

        let conflictQueue = app.descendants(matching: .any)["QuickBooksCatalogMappingConflictQueue"]
        for _ in 0..<8 where !conflictQueue.exists {
            app.swipeUp()
        }
        XCTAssertTrue(conflictQueue.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Catalog Mapping Conflicts"].exists)

        let keepCanonical = app.buttons["KeepCatalogMapping-\(catalogItemID)"]
        for _ in 0..<4 where !keepCanonical.exists {
            app.swipeUp()
        }
        XCTAssertTrue(keepCanonical.waitForExistence(timeout: 3))
        keepCanonical.tap()

        XCTAssertTrue(app.buttons["Keep QBO Link"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Keep this QuickBooks mapping?"].exists)
        app.buttons["Keep QBO Link"].tap()

        let resolved = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !conflictQueue.exists },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [resolved], timeout: 3), .completed)
        XCTAssertTrue(app.staticTexts["Catalog Publication"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["After-Hours HVAC Diagnostic"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Publication pending"].exists)
    }

    @MainActor
    func testSyncIntegrationsUsesCompactRecoveryBreakdown() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestForceQuickBooksDisconnected",
            "-uiTestSeedSyncRecovery"
        ]
        app.launch()

        let syncIntegrations = revealSidebarDestination("Sync & Integrations", in: app)
        syncIntegrations.tap()
        // On iPadOS 26 a nested NavigationStack inside the split view does not
        // consistently expose its title as an XCUI navigation bar. A unique
        // first-section label is the stable screen-ready boundary.
        XCTAssertTrue(app.staticTexts["Sync Status"].waitForExistence(timeout: 8))

        let recoveryDisclosure = app.buttons["SyncRecoveryDisclosure"]
        XCTAssertTrue(recoveryDisclosure.waitForExistence(timeout: 3))
        let recoveryCount = recoveryDisclosure.label
            .split(separator: " ")
            .dropFirst()
            .first
            .flatMap { Int($0) }
        XCTAssertGreaterThanOrEqual(
            recoveryCount ?? 0,
            2,
            "Expected at least the two seeded recovery items: \(recoveryDisclosure.label)"
        )
        recoveryDisclosure.tap()

        XCTAssertTrue(app.buttons["SyncRecoveryQuickBooksDocuments"].waitForExistence(timeout: 3))
        let pricebookRecovery = app.buttons["SyncRecoveryPricebook"]
        XCTAssertTrue(pricebookRecovery.exists)
        XCTAssertFalse(app.buttons["SyncRecoveryPayments"].exists)
        XCTAssertFalse(app.buttons["SyncRecoveryCalendar"].exists)

        pricebookRecovery.tap()
        XCTAssertTrue(app.navigationBars["QuickBooks Management"].waitForExistence(timeout: 10))
        let workspacePicker = app.segmentedControls["QuickBooksWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        XCTAssertTrue(workspacePicker.buttons["Sales"].isSelected)
        XCTAssertTrue(app.staticTexts["Catalog Publication"].exists)

        let catalogDisclosure = app.buttons["QuickBooksCatalogPublicationDisclosure"]
        for _ in 0..<4 where !catalogDisclosure.exists {
            app.swipeUp()
        }
        XCTAssertTrue(catalogDisclosure.waitForExistence(timeout: 3))
        catalogDisclosure.tap()

        let retryCatalogPublication = app.buttons["Retry publication for HVAC Diagnostic Service"]
        XCTAssertTrue(app.staticTexts["HVAC Diagnostic Service"].waitForExistence(timeout: 3))
        XCTAssertTrue(retryCatalogPublication.exists)
        XCTAssertFalse(retryCatalogPublication.isEnabled)
    }

    @MainActor
    func testGoogleDriveArchiveIsCompactRoleAwareAndFailsClosedUntilAuthorized() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedWarrantyClaim"
        ]
        app.launch()

        let syncIntegrations = revealSidebarDestination("Sync & Integrations", in: app)
        syncIntegrations.tap()
        XCTAssertTrue(app.staticTexts["Sync Status"].waitForExistence(timeout: 8))

        let driveSection = app.descendants(matching: .any)["GoogleDriveArchiveSection"]
        for _ in 0..<8 where !driveSection.exists {
            app.swipeUp()
        }
        XCTAssertTrue(driveSection.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Google Drive Archive"].exists)
        XCTAssertTrue(app.staticTexts["Connect Google"].exists)
        let waitingCount = app.descendants(matching: .any)["GoogleDriveWaitingCount"]
        for _ in 0..<3 where !waitingCount.exists {
            app.swipeUp()
        }
        XCTAssertTrue(waitingCount.waitForExistence(timeout: 3))
        XCTAssertTrue(waitingCount.label.contains("1"), "Unexpected Drive waiting count: \(waitingCount.label)")

        let archivePending = app.buttons["ArchivePendingGoogleDriveFiles"]
        XCTAssertTrue(archivePending.exists)
        XCTAssertFalse(archivePending.isEnabled)
        XCTAssertTrue(app.buttons["GoogleDriveArchiveQueue"].exists)
        XCTAssertFalse(app.buttons["ReconnectGoogleForDrive"].exists)
    }


    @MainActor
    func testInterruptedPaymentReviewIsFocusedAndReturnsToHistory() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin", "-uiTestSeedCollectibleJob"
        ]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let landscape = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in window.frame.width > window.frame.height }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 6), .completed)
        revealSidebarDestination("Payments", in: app).tap()
        let picker = app.segmentedControls["PaymentsWorkspacePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.buttons["History"].tap()
        let review = app.buttons["Review interrupted payments"]
        XCTAssertTrue(waitForHittable(review))
        review.tap()
        XCTAssertTrue(app.navigationBars["Payment review"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Choose an invoice"].exists)
        XCTAssertTrue(app.staticTexts["Review an interrupted payment here. Verification restores its records; it never sends another charge or refund."].exists)
        XCTAssertFalse(app.textFields["Original QuickBooks transaction ID"].exists)
        XCTAssertFalse(app.buttons["Verify and restore records"].exists)
        XCTAssertFalse(app.buttons["Release unsent reservation"].exists)
        let readyAt = Date().addingTimeInterval(4)
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            Date() >= readyAt && window.exists && window.frame.width > window.frame.height &&
                app.buttons["Done"].isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 6), .completed)
        waitForSystemBannerToClear(beforeCapturing: "Payment review")
        // Capture the display coordinate space, not a landscape app-window
        // crop that can be offset under iPadOS window management.
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Focused payment review - no invoice selected"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["Done"].tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        XCTAssertTrue(picker.buttons["History"].isSelected)
    }

    @MainActor
    func testPaymentsUsesFocusedCollectionWorkspaces() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob"
        ]
        app.launch()

        let payments = revealSidebarDestination("Payments", in: app)
        payments.tap()
        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["PaymentsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.exists)
        XCTAssertTrue(workspacePicker.buttons["Overview"].isSelected)
        XCTAssertTrue(app.staticTexts["Collections Dashboard"].exists)
        XCTAssertTrue(app.staticTexts["Payment Status"].exists)
        XCTAssertFalse(app.staticTexts["Outstanding Invoices"].exists)

        workspacePicker.buttons["Collect"].tap()
        XCTAssertTrue(workspacePicker.buttons["Collect"].isSelected)
        XCTAssertTrue(app.staticTexts["Outstanding Invoices"].exists)
        let recordPayment = app.staticTexts["Record Payment"]
        for _ in 0..<5 where !recordPayment.exists {
            app.swipeUp()
        }
        XCTAssertTrue(recordPayment.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Collections Dashboard"].exists)

        for _ in 0..<6 {
            app.swipeDown()
        }
        let historyWorkspace = app.segmentedControls["PaymentsWorkspacePicker"].buttons["History"]
        XCTAssertTrue(waitForHittable(historyWorkspace))
        historyWorkspace.tap()
        let sharedCollections = app.staticTexts["Shared Field Collections"]
        for _ in 0..<5 where !sharedCollections.exists {
            app.swipeUp()
        }
        XCTAssertTrue(sharedCollections.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Payment History"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Outstanding Invoices"].exists)
    }

    @MainActor
    func testIPadOutstandingInvoiceActionsKeepFieldHandoffReachable() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedQuickBooksLinkedCollection"
        ]
        app.launch()

        guard app.windows.firstMatch.frame.width >= 700 else {
            throw XCTSkip("This assertion verifies the primary iPad collection layout.")
        }

        let payments = app.staticTexts["Payments"]
        XCTAssertTrue(payments.waitForExistence(timeout: 5))
        payments.tap()
        let workspacePicker = app.segmentedControls["PaymentsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Collect"].tap()

        let actionGrid = app.descendants(matching: .any)["InvoiceCollectionActions-\(screenshotInvoiceID)"]
        XCTAssertTrue(actionGrid.waitForExistence(timeout: 10))
        let sendToFieldIPhone = actionGrid.buttons["Send to Field iPhone"]
        for _ in 0..<4 where !sendToFieldIPhone.exists || !sendToFieldIPhone.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(sendToFieldIPhone.exists)
        XCTAssertTrue(sendToFieldIPhone.isHittable)
        sendToFieldIPhone.tap()

        app.swipeDown()
        let handoffStatus = app.descendants(matching: .any)["ActiveFieldPaymentHandoffStatus"]
        XCTAssertTrue(handoffStatus.waitForExistence(timeout: 5))
        XCTAssertTrue(handoffStatus.label.contains("Ready for nearby iPhone"))

        let requirementsDetail = "Handoff requires the nearby iPad or Mac and iPhone to use the same approved business Apple Account, with Wi-Fi, Bluetooth, and Handoff enabled."
        let handoffHelp = app.buttons["ActiveFieldPaymentHandoffHelp"]
        XCTAssertTrue(handoffHelp.exists)
        XCTAssertTrue(handoffHelp.label.contains("Handoff help"))
        let requirementsText = app.staticTexts.matching(
            NSPredicate(format: "label == %@", requirementsDetail)
        ).firstMatch
        XCTAssertFalse(requirementsText.exists)
        handoffHelp.tap()
        XCTAssertTrue(requirementsText.waitForExistence(timeout: 3))

        let stopFieldHandoff = app.buttons["Stop Field Handoff"]
        XCTAssertTrue(stopFieldHandoff.waitForExistence(timeout: 3))

        // The Handoff activity is app-scoped while status copy is view-local. Recreate
        // the Payments screen and prove that cancellation never disappears with the
        // transient message state.
        app.staticTexts["Command Center"].tap()
        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 10))
        app.staticTexts["Payments"].tap()
        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Stop Field Handoff"].waitForExistence(timeout: 3))
        app.buttons["Stop Field Handoff"].tap()
        XCTAssertFalse(app.buttons["Stop Field Handoff"].exists)
    }

    @MainActor
    func testFieldCollectionPromptOpensAuthorizedInvoiceFromAnyWorkspace() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedQuickBooksLinkedCollection",
            "-uiTestSeedFieldCollectionPrompt",
            "-uiTestFieldPaymentReview"
        ]
        app.launch()

        // The compact iPhone root does not expose the split-view navigation title that
        // appears on iPad. The app-wide prompt is the platform-neutral launch boundary.
        XCTAssertTrue(app.descendants(matching: .any)["AppWideFieldCollectionPrompt"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Field collection assigned"].exists)
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer • $189.00"].exists)

        app.buttons["View Task"].tap()

        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Contactless Payment"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer"].exists)
        XCTAssertTrue(app.staticTexts["Use Tap to Pay on iPhone in QuickBooks"].exists)
        let quickBooksInvoiceID = app.descendants(matching: .any)["ContactlessQuickBooksInvoiceNumber"]
        XCTAssertTrue(quickBooksInvoiceID.waitForExistence(timeout: 5))
        XCTAssertTrue(quickBooksInvoiceID.label.contains("1069"))
        XCTAssertFalse(quickBooksInvoiceID.label.contains("QBO-UI-INVOICE-189"))
        let quickBooksAppHandoff = app.buttons["Copy Invoice Number & Open QuickBooks"]
        let goPaymentAppHandoff = app.buttons["Copy Invoice Number & Open GoPayment"]
        for _ in 0..<3 where !quickBooksAppHandoff.exists || !goPaymentAppHandoff.exists {
            app.swipeUp()
        }
        XCTAssertTrue(quickBooksAppHandoff.exists)
        XCTAssertTrue(goPaymentAppHandoff.exists)
        let collectionSteps = app.buttons["Show collection steps"]
        XCTAssertTrue(collectionSteps.exists)
        collectionSteps.tap()
        let firstCollectionStep = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "owner or company admin")
        ).firstMatch
        for _ in 0..<3 where !firstCollectionStep.exists {
            app.swipeUp()
        }
        XCTAssertTrue(firstCollectionStep.exists)
        XCTAssertTrue(firstCollectionStep.label.localizedCaseInsensitiveContains("approved team members"))
        let accountingInstruction = app.staticTexts["ContactlessReadOnlyReviewNotice"]
        for _ in 0..<3 where !accountingInstruction.exists {
            app.swipeUp()
        }
        XCTAssertTrue(accountingInstruction.exists)
        XCTAssertTrue(accountingInstruction.label.contains("does not send a charge"))
        let verify = app.buttons["VerifyContactlessQuickBooksPayment"]
        for _ in 0..<6 where !verify.isHittable { app.swipeDown() }
        XCTAssertTrue(verify.isHittable)
        verify.tap()
        XCTAssertTrue(quickBooksInvoiceID.waitForExistence(timeout: 8))
    }

    @MainActor
    func testFinancialContactlessGuideKeepsVerificationBesideTheHandoff() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        for role in ["-uiTestAuthenticatedAdmin", "-uiTestAuthenticatedAccounting"] {
            app.launchArguments = [
                "-enableSplashVideo", "NO", "-disableCloudKitForTesting", role,
                "-uiTestSeedCollectibleJob", "-uiTestSeedQuickBooksLinkedCollection",
                "-uiTestForceQuickBooksDisconnected", "-uiTestFieldPaymentReview",
                "-GunnAirePendingAppRoute", "payments", "-GunnAirePendingInvoiceID", screenshotInvoiceID,
                "-GunnAirePendingOpenPaymentCollection", "YES", "-GunnAirePendingContactlessPaymentGuide", "YES"
            ]
            app.launch()
            XCTAssertTrue(app.navigationBars["Contactless Payment"].waitForExistence(timeout: 8))
            let number = app.descendants(matching: .any)["ContactlessQuickBooksInvoiceNumber"]
            XCTAssertTrue(number.waitForExistence(timeout: 8))
            XCTAssertTrue(number.label.contains("1069"))
            let verify = app.buttons["VerifyContactlessQuickBooksPayment"]
            for _ in 0..<4 where !verify.isHittable { app.swipeUp() }
            XCTAssertTrue(verify.isHittable)
            XCTAssertTrue(verify.isEnabled)
            verify.tap()
            XCTAssertTrue(number.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["ConnectQuickBooksForContactlessVerification"].exists)
            let other = app.buttons["Record Cash, Check, or Another Verified Payment"]
            for _ in 0..<6 where !other.isHittable { app.swipeUp() }
            XCTAssertTrue(other.isHittable)
            XCTAssertTrue(other.isEnabled)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "Shared contactless review without device QuickBooks OAuth"
            image.lifetime = .keepAlways; add(image)
            app.terminate()
        }
    }

    @MainActor
    func testSharedContactlessReviewHandlesOfflineMissingNumberAndOpenPayment() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let scenarios = [
            ("-uiTestFieldPaymentReviewOffline", "ContactlessReviewMessage"),
            ("-uiTestFieldPaymentReviewNoNumber", "ContactlessMissingInvoiceNumber"),
            ("-uiTestFieldPaymentReviewHold", "ContactlessOpenAttemptHold"),
            ("-uiTestFieldPaymentReviewPaid", "ContactlessVerifiedBalance")
        ]
        for (flag, identifier) in scenarios {
            app.launchArguments = [
                "-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedTechnician",
                "-uiTestSeedCollectibleJob", "-uiTestSeedQuickBooksLinkedCollection", "-uiTestFieldPaymentReview", flag,
                "-GunnAirePendingAppRoute", "payments", "-GunnAirePendingInvoiceID", screenshotInvoiceID,
                "-GunnAirePendingOpenPaymentCollection", "YES", "-GunnAirePendingContactlessPaymentGuide", "YES"
            ]
            app.launch()
            XCTAssertTrue(app.navigationBars["Contactless Payment"].waitForExistence(timeout: 8))
            let expected = app.descendants(matching: .any)[identifier]
            XCTAssertTrue(expected.waitForExistence(timeout: 8))
            XCTAssertFalse(app.staticTexts["QBO-UI-INVOICE-189"].exists)
            if flag == "-uiTestFieldPaymentReviewNoNumber" {
                XCTAssertFalse(app.descendants(matching: .any)["ContactlessQuickBooksInvoiceNumber"].exists)
            } else {
                XCTAssertFalse(app.buttons["CopyInvoiceNumberAndOpenQuickBooks"].exists)
            }
            if flag == "-uiTestFieldPaymentReviewPaid" {
                XCTAssertTrue(expected.label.contains("$0.00"))
                let savedBalance = app.descendants(matching: .any)["ContactlessSavedBalance"]
                XCTAssertTrue(savedBalance.label.contains("$189.00"))
                let save = app.buttons["SaveContactlessAccountingReview"]
                for _ in 0..<4 where !save.isHittable { app.swipeUp() }
                XCTAssertTrue(save.isHittable)
                save.tap()
                let savedMessage = app.staticTexts["ContactlessSaveMessage"]
                XCTAssertTrue(savedMessage.waitForExistence(timeout: 8))
                XCTAssertTrue(savedMessage.label.contains("No new payment"))
                for _ in 0..<4 where !savedBalance.isHittable { app.swipeDown() }
                XCTAssertTrue(savedBalance.label.contains("$0.00"))
                XCTAssertTrue(app.staticTexts["ContactlessSavedReceipt"].exists)
                // A repeat is a fresh read of the same original invoice, not a
                // second Payment. The saved balance stays zero.
                for _ in 0..<4 where !save.isHittable { app.swipeUp() }
                XCTAssertTrue(save.isHittable)
                save.tap()
                XCTAssertTrue(savedMessage.waitForExistence(timeout: 8))
                XCTAssertTrue(savedMessage.label.contains("No new payment"))
                for _ in 0..<4 where !savedBalance.isHittable { app.swipeDown() }
                let verifiedBalance = app.descendants(matching: .any)["ContactlessVerifiedBalance"]
                XCTAssertTrue(verifiedBalance.waitForExistence(timeout: 8))
                XCTAssertTrue(verifiedBalance.label.contains("$0.00"))
                XCTAssertTrue(savedBalance.label.contains("$0.00"))
            }
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "Shared contactless review " + flag
            image.lifetime = .keepAlways; add(image)
            let other = app.buttons["Record Cash, Check, or Another Verified Payment"]
            for _ in 0..<6 where !other.exists { app.swipeUp() }
            XCTAssertTrue(other.exists)
            if flag == "-uiTestFieldPaymentReviewHold" || flag == "-uiTestFieldPaymentReviewPaid" || flag == "-uiTestFieldPaymentReviewOffline" {
                XCTAssertFalse(other.isEnabled)
            }
            if flag == "-uiTestFieldPaymentReviewPaid" {
                app.buttons["Done"].tap()
                revealSidebarDestination("Invoices", in: app).tap()
                XCTAssertTrue(app.navigationBars["Invoices"].waitForExistence(timeout: 8))
                // Resolve the original row's actionable button, not its
                // combined static label, which shares the row identifier.
                let invoice = app.buttons["InvoiceDisclosure-\(screenshotInvoiceID)"]
                for _ in 0..<8 where !invoice.isHittable { app.swipeUp() }
                XCTAssertTrue(invoice.isHittable, app.debugDescription)
                invoice.tap()
                // Open the visible nested control after resolving the exact
                // original invoice. Its action must not collapse the parent.
                let savedCheck = app.buttons["Saved accounting check"]
                for _ in 0..<5 where !savedCheck.isHittable { app.swipeUp() }
                XCTAssertTrue(savedCheck.isHittable, app.debugDescription)
                savedCheck.tap()
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "1069")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Balance at check")).firstMatch.exists)
                XCTAssertTrue(app.navigationBars["Invoices"].exists)
                // A paid/held invoice must not need collection eligibility to
                // refresh its own accounting evidence. Stay in this invoice.
                let refreshCheck = app.buttons["RefreshSavedInvoiceAccountingCheck"]
                for _ in 0..<5 where !refreshCheck.isHittable { app.swipeUp() }
                XCTAssertTrue(refreshCheck.isHittable, app.debugDescription)
                refreshCheck.tap()
                let refreshMessage = app.staticTexts["SavedInvoiceAccountingRefreshMessage"]
                XCTAssertTrue(refreshMessage.waitForExistence(timeout: 8))
                XCTAssertTrue(refreshMessage.label.contains("No new payment"))
                XCTAssertTrue(app.navigationBars["Invoices"].exists)
                XCTAssertFalse(app.navigationBars["Contactless Payment"].exists)
                let evidence = XCTAttachment(screenshot: app.screenshot())
                evidence.name = "Original invoice retains its accounting check after field handoff"
                evidence.lifetime = .keepAlways; add(evidence)
            }
            app.terminate()
        }
    }

    @MainActor
    func testContactlessCollectionExplainsQuickBooksPublicationAndRecoversToVerifiedEntry() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-uiTestSeedCollectibleJob",
            "-GunnAirePendingAppRoute", "payments",
            "-GunnAirePendingInvoiceID", screenshotInvoiceID,
            "-GunnAirePendingOpenPaymentCollection", "YES",
            "-GunnAirePendingContactlessPaymentGuide", "YES"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Contactless Payment"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["QuickBooks Invoice Required"].exists)
        XCTAssertTrue(app.staticTexts["Contactless collection is waiting for QuickBooks publication."].exists)
        XCTAssertFalse(app.staticTexts["Use Tap to Pay on iPhone in QuickBooks"].exists)

        app.buttons["Record Cash, Check, or Another Verified Payment"].tap()

        XCTAssertTrue(app.navigationBars["Record Payment"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["UI Test Collectible Customer"].exists)
    }

    @MainActor
    func testFieldCollectionHandoffWaitsForAuthorizedInvoiceSyncWithoutLosingRoute() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-GunnAirePendingAppRoute", "payments",
            "-GunnAirePendingInvoiceID", "B2000000-0000-4000-8000-000000000001",
            "-GunnAirePendingOpenPaymentCollection", "YES"
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Collection Handoff"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Waiting for the assigned invoice"].exists)
        XCTAssertTrue(app.buttons["Retry"].exists)
        XCTAssertTrue(app.buttons["Dismiss"].exists)
        XCTAssertFalse(app.navigationBars["Record Payment"].exists)

        let commandCenter = app.staticTexts["Command Center"]
        if !commandCenter.exists {
            let compactBack = app.navigationBars["Payments"].buttons.firstMatch
            XCTAssertTrue(compactBack.waitForExistence(timeout: 3))
            compactBack.tap()
        }
        XCTAssertTrue(commandCenter.waitForExistence(timeout: 3))
        commandCenter.tap()
        XCTAssertTrue(app.navigationBars["Command Center"].waitForExistence(timeout: 10))
        let paymentsDestination = app.staticTexts["Payments"]
        let compactCollectDestination = app.staticTexts["Collect"]
        let visiblePaymentDestination = paymentsDestination.exists
            ? paymentsDestination
            : compactCollectDestination
        XCTAssertTrue(visiblePaymentDestination.waitForExistence(timeout: 3))
        visiblePaymentDestination.tap()
        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Waiting for the assigned invoice"].waitForExistence(timeout: 3))
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.staticTexts["Waiting for the assigned invoice"].exists)
    }

    @MainActor
    func testExpiredFieldCollectionHandoffClearsWithoutOpeningAnInvoice() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        let expiresAt = Date().addingTimeInterval(10).timeIntervalSince1970
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician",
            "-GunnAirePendingAppRoute", "payments",
            "-GunnAirePendingInvoiceID", "B2000000-0000-4000-8000-000000000002",
            "-GunnAirePendingOpenPaymentCollection", "YES",
            "-GunnAirePendingContactlessPaymentGuide", "YES",
            "-GunnAirePendingPaymentCollectionExpiresAt", String(expiresAt)
        ]
        app.launch()

        XCTAssertTrue(app.navigationBars["Payments"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Waiting for the assigned invoice"].waitForExistence(timeout: 5))

        let expiredMessage = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "nearby-device handoff expired")
        ).firstMatch
        XCTAssertTrue(expiredMessage.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Waiting for the assigned invoice"].exists)
        XCTAssertFalse(app.navigationBars["Contactless Payment"].exists)
        XCTAssertFalse(app.navigationBars["Record Payment"].exists)
    }

    @MainActor
    private func originalFilesApp(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting", "-uiTestAuthenticatedAdmin",
            "-uiTestOriginalFiles", "-GunnAirePendingAppRoute", "receiptsBills"] + extra
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launchEnvironment["GUNNAIRE_ORIGINAL_FILE_FIXTURE"] = UUID().uuidString
        return app
    }

    @MainActor
    private func openOriginalFiles(_ app: XCUIApplication, completed: Bool = false) {
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        app.segmentedControls["ReceiptsBillsWorkspacePicker"].buttons["Recovery"].tap()
        XCTAssertTrue(app.staticTexts["File Recovery"].waitForExistence(timeout: 5))
        if completed {
            let recent = app.buttons["Recent Uploads"]
            XCTAssertTrue(recent.waitForExistence(timeout: 4)); recent.tap()
        }
        let row = app.buttons["OriginalUpload-D1000000-0000-4000-8000-000000000002"]
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        let opened = app.navigationBars["Original File"].waitForExistence(timeout: 4)
        if !opened {
            let image = XCTAttachment(screenshot: app.screenshot()); image.name = "Original file presentation failure"
            image.lifetime = .keepAlways; add(image)
            let tree = XCTAttachment(string: app.debugDescription); tree.name = "Original file accessibility tree"
            tree.lifetime = .keepAlways; add(tree)
        }
        XCTAssertTrue(opened)
    }

    @MainActor
    func testOriginalFileRecoverySurvivesLostReplyRelaunchAndExportCancellation() throws {
        let app = originalFilesApp(extra: ["-uiTestOriginalFilesLostReply"])
        app.launch(); openOriginalFiles(app)
        XCTAssertEqual(app.staticTexts["OriginalUploadStatus"].label, "Saved on this device")
        app.buttons["OriginalUploadSend"].tap()
        let unknown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Check original upload"),
                                                 object: app.staticTexts["OriginalUploadStatus"])
        XCTAssertEqual(XCTWaiter.wait(for: [unknown], timeout: 6), .completed)
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadCancel"].exists)
        app.terminate(); app.launch(); openOriginalFiles(app)
        XCTAssertEqual(app.staticTexts["OriginalUploadStatus"].label, "Check original upload")
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadCancel"].exists)
        app.buttons["OriginalUploadCheck"].tap()
        let confirmed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Saved in QuickBooks"),
                                                   object: app.staticTexts["OriginalUploadStatus"])
        XCTAssertEqual(XCTWaiter.wait(for: [confirmed], timeout: 6), .completed)
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadCancel"].exists)
        app.buttons["OriginalUploadExport"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Original File"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["OriginalUploadExport"].exists)
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Original file recovered after lost reply and relaunch"
        evidence.lifetime = .keepAlways; add(evidence)
        app.navigationBars["Original File"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["No uploads need attention"].exists)
        app.terminate(); app.launch(); openOriginalFiles(app, completed: true)
        XCTAssertEqual(app.staticTexts["OriginalUploadStatus"].label, "Saved in QuickBooks")
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
    }

    @MainActor
    func testOriginalFileCancellationRetainsBytesAndCannotResendAfterRelaunch() throws {
        let app = originalFilesApp()
        app.launch(); openOriginalFiles(app)
        app.buttons["OriginalUploadCancel"].tap()
        let confirm = app.sheets["Cancel this unsent upload?"].buttons["Cancel Unsent Upload"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4)); confirm.tap()
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Cancelled — original retained"),
                                                   object: app.staticTexts["OriginalUploadStatus"])
        XCTAssertEqual(XCTWaiter.wait(for: [cancelled], timeout: 6), .completed)
        XCTAssertTrue(app.buttons["OriginalUploadExport"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        app.terminate(); app.launch(); openOriginalFiles(app, completed: true)
        XCTAssertEqual(app.staticTexts["OriginalUploadStatus"].label, "Cancelled — original retained")
        XCTAssertTrue(app.buttons["OriginalUploadExport"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadCancel"].exists)
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Cancelled original file retained after relaunch"
        evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor
    func testSharedOriginalFileRestoresAndExportsOfflineAfterRelaunchWithoutResending() throws {
        let app = originalFilesApp(extra: ["-uiTestSharedOriginalFiles"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        app.segmentedControls["ReceiptsBillsWorkspacePicker"].buttons["Recovery"].tap()
        XCTAssertTrue(app.buttons["BrowseSharedOriginalFiles"].waitForExistence(timeout: 5))
        app.buttons["BrowseSharedOriginalFiles"].tap()
        XCTAssertTrue(app.navigationBars["Business Files"].waitForExistence(timeout: 5))
        let shared = app.buttons["SharedOriginal-D1000000-0000-4000-8000-000000000003"]
        XCTAssertTrue(shared.waitForExistence(timeout: 6)); shared.tap()
        XCTAssertTrue(app.buttons["SharedOriginalRestore"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["SharedOriginalStatus"].label, "Saved in QuickBooks")
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        app.buttons["SharedOriginalRestore"].tap()
        XCTAssertTrue(app.staticTexts["OriginalUploadStatus"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["OriginalUploadStatus"].label, "Saved in QuickBooks")
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadCancel"].exists)
        app.terminate(); app.launchArguments.append("-uiTestSharedOriginalFilesOffline")
        app.launch(); openOriginalFiles(app, completed: true)
        XCTAssertEqual(app.staticTexts["OriginalUploadFilename"].label, "Shared service report.txt")
        app.buttons["OriginalUploadExport"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5)); app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["OriginalUploadExport"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = "Shared original retained and exportable offline"
        image.lifetime = .keepAlways; add(image)
        app.navigationBars["Original File"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSharedOriginalHistoryOfflineFailureReturnsToRecoveryWithoutAnEmptySuccess() throws {
        let app = originalFilesApp(extra: ["-uiTestSharedOriginalFiles", "-uiTestSharedOriginalFilesOffline"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        app.segmentedControls["ReceiptsBillsWorkspacePicker"].buttons["Recovery"].tap()
        XCTAssertTrue(app.buttons["BrowseSharedOriginalFiles"].waitForExistence(timeout: 5))
        app.buttons["BrowseSharedOriginalFiles"].tap()
        XCTAssertTrue(app.navigationBars["Business Files"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["File recovery is unavailable. Your original file is retained; no direct QuickBooks retry was sent."].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["No saved files on this page."].exists)
        XCTAssertFalse(app.buttons["SharedOriginalRestore"].exists)
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = "Shared file history offline recovery"
        image.lifetime = .keepAlways; add(image)
        app.navigationBars["Business Files"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["BrowseSharedOriginalFiles"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOriginalFileRecoveryRequiresVerifiedBusinessAccess() throws {
        let app = originalFilesApp(extra: ["-uiTestOriginalFilesDenied"])
        app.launch()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        app.segmentedControls["ReceiptsBillsWorkspacePicker"].buttons["Recovery"].tap()
        XCTAssertTrue(app.staticTexts["Verify administrator access to this business to review saved files."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["OriginalUpload-D1000000-0000-4000-8000-000000000002"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadSend"].exists)
        XCTAssertFalse(app.buttons["OriginalUploadExport"].exists)
        XCTAssertFalse(app.buttons["BrowseSharedOriginalFiles"].exists)
    }

    @MainActor
    func testReceiptsBillsUsesRoleAwareOperationalWorkspaces() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin"
        ]
        app.launch()

        let receiptsBills = revealSidebarDestination("Receipts & Bills", in: app)
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.exists)
        XCTAssertTrue(workspacePicker.buttons["Documents"].isSelected)
        XCTAssertTrue(app.staticTexts["Upload Receipts"].exists)
        XCTAssertTrue(app.staticTexts["File Destination"].exists)
        XCTAssertFalse(app.textFields["DocumentAttachEntityID"].exists)
        XCTAssertFalse(app.staticTexts["Purchase Orders"].exists)

        workspacePicker.buttons["Purchasing"].tap()
        XCTAssertTrue(workspacePicker.buttons["Purchasing"].isSelected)
        XCTAssertTrue(app.staticTexts["Purchase Orders"].exists)
        XCTAssertFalse(app.staticTexts["Upload Receipts"].exists)

        workspacePicker.buttons["Inventory"].tap()
        XCTAssertTrue(workspacePicker.buttons["Inventory"].isSelected)
        XCTAssertTrue(app.staticTexts["Stock & Replenishment"].exists)
        XCTAssertFalse(app.staticTexts["Purchase Orders"].exists)

        workspacePicker.buttons["Recovery"].tap()
        XCTAssertTrue(workspacePicker.buttons["Recovery"].isSelected)
        XCTAssertTrue(app.staticTexts["File Recovery"].exists)
        XCTAssertFalse(app.buttons["Retry Pending Uploads"].exists)
        XCTAssertFalse(app.buttons["Purge Missing Files"].exists)
        XCTAssertFalse(app.buttons["Clear Queue"].exists)
        XCTAssertFalse(app.staticTexts["Stock & Replenishment"].exists)

        app.terminate()
        app.launchArguments = ["-enableSplashVideo", "NO", "-disableCloudKitForTesting",
            "-uiTestAuthenticatedTechnician", "-GunnAirePendingAppRoute", "receiptsBills"]
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        app.launch()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Upload Receipts"].exists)
        XCTAssertFalse(app.buttons["ReceiptChooseTransaction"].exists)
        XCTAssertFalse(app.buttons["Advanced QuickBooks linking"].exists)
        XCTAssertFalse(app.textFields["DocumentAttachEntityID"].exists)
        XCTAssertFalse(app.buttons["Sync Receipts and Bills with QuickBooks"].exists)
        XCTAssertFalse(app.staticTexts["Purchase Orders"].exists)
        XCTAssertFalse(app.staticTexts["Stock & Replenishment"].exists)
    }

    @MainActor
    func testAdministratorReconcilesAPhysicalInventoryCountWithAuditEvidence() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-uiTestAuthenticatedAdmin",
            "-uiTestSeedCollectibleJob",
            "-uiTestSeedInventoryJob"
        ]
        app.launch()

        let receiptsBills = app.staticTexts["Receipts & Bills"]
        if !receiptsBills.waitForExistence(timeout: 2) {
            let sidebarButton = app.buttons["GunnAire Ops"]
            XCTAssertTrue(sidebarButton.waitForExistence(timeout: 3))
            sidebarButton.tap()
        }
        XCTAssertTrue(receiptsBills.waitForExistence(timeout: 3))
        receiptsBills.tap()
        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))

        let workspacePicker = app.segmentedControls["ReceiptsBillsWorkspacePicker"]
        XCTAssertTrue(workspacePicker.waitForExistence(timeout: 3))
        workspacePicker.buttons["Inventory"].tap()

        let itemPicker = app.buttons["InventoryItemPicker"]
        XCTAssertTrue(itemPicker.waitForExistence(timeout: 3))
        itemPicker.tap()
        let capacitor = app.buttons["45/5 Dual Run Capacitor"]
        XCTAssertTrue(capacitor.waitForExistence(timeout: 3))
        capacitor.tap()

        let startCount = app.buttons["StartInventoryCount"]
        for _ in 0..<6 where !startCount.exists || !startCount.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(startCount.waitForExistence(timeout: 3))
        startCount.tap()

        XCTAssertTrue(app.navigationBars["Count Inventory"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Ledger quantity"].exists)

        let count = app.textFields["InventoryCountQuantity"]
        XCTAssertTrue(count.waitForExistence(timeout: 3))
        count.tap()
        count.typeText("2.5")
        let doneEditingCount = app.buttons["Done Editing Inventory Count"]
        XCTAssertTrue(doneEditingCount.waitForExistence(timeout: 3))
        doneEditingCount.tap()

        let reason = app.textFields["InventoryCountReason"]
        XCTAssertTrue(reason.waitForExistence(timeout: 3))
        XCTAssertTrue(reason.isHittable)
        reason.tap()
        reason.typeText("Damaged during truck bin inspection")
        XCTAssertTrue(doneEditingCount.waitForExistence(timeout: 3))
        doneEditingCount.tap()

        let save = app.buttons["SaveInventoryCount"]
        XCTAssertTrue(save.isEnabled)
        save.tap()

        XCTAssertTrue(app.navigationBars["Receipts & Bills"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["InventoryActionMessage"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["On hand: 2.5 • Reserved: 1 • Available: 1.5"].exists)
        let recentCount = app.staticTexts["Inventory count: 45/5 Dual Run Capacitor"]
        for _ in 0..<8 where !recentCount.exists {
            app.swipeUp()
        }
        XCTAssertTrue(recentCount.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Damaged during truck bin inspection"].exists)
    }

    /// Produces customer-safe, repeatable App Store assets from Debug-only
    /// fixture data. The same route-driven workflow runs on iPad and iPhone;
    /// the capture command selects the appropriate simulator and orientation.
    @MainActor
    func testCaptureAppStoreScreenshots() throws {
        XCUIDevice.shared.orientation = .portrait

        captureAppStoreScreenshot(
            name: "01-command-center",
            route: "commandCenter",
            expectedNavigationTitle: "Command Center"
        )
        captureAppStoreScreenshot(
            name: "02-schedule",
            route: "scheduleAndJobs",
            expectedNavigationTitle: "Schedule"
        )
        captureAppStoreScreenshot(
            name: "03-customer-systems",
            route: "customers",
            extraArguments: ["-GunnAirePendingCustomerID", screenshotCustomerID],
            expectedNavigationTitle: "Edit Customer",
            afterLaunch: { app in
                let workspace = app.segmentedControls["CustomerProfileWorkspacePicker"]
                XCTAssertTrue(workspace.waitForExistence(timeout: 5))
                workspace.buttons["Systems"].tap()
                XCTAssertTrue(app.staticTexts["Equipment Profiles"].waitForExistence(timeout: 3))
                let editEquipment = app.buttons["EditEquipment-\(screenshotEquipmentID)"]
                let assetLabel = app.buttons["EquipmentAssetLabel-\(screenshotEquipmentID)"]
                let actionsMenu = app.buttons["EquipmentActionsMenu-\(screenshotEquipmentID)"]
                let customerForm = app.collectionViews.firstMatch
                let visibleCustomerFormBottom = customerForm.frame.maxY - 80
                for _ in 0..<10 {
                    if editEquipment.waitForExistence(timeout: 1),
                       editEquipment.isHittable,
                       assetLabel.exists,
                       assetLabel.isHittable,
                       actionsMenu.exists,
                       actionsMenu.isHittable,
                       actionsMenu.frame.midY < visibleCustomerFormBottom {
                        break
                    }
                    customerForm.swipeUp()
                }
                XCTAssertTrue(editEquipment.waitForExistence(timeout: 5))
                XCTAssertTrue(editEquipment.isHittable)
                XCTAssertTrue(assetLabel.exists)
                XCTAssertTrue(assetLabel.isHittable)
                XCTAssertTrue(actionsMenu.exists)
                XCTAssertTrue(actionsMenu.isHittable)
                XCTAssertLessThan(actionsMenu.frame.midY, visibleCustomerFormBottom)
                XCTAssertFalse(app.buttons["EquipmentStatus-\(screenshotEquipmentID)"].exists)
                XCTAssertFalse(app.buttons["DeleteEquipment-\(screenshotEquipmentID)"].exists)
            }
        )
        captureAppStoreScreenshot(
            name: "04-job-billing",
            route: "onsiteDocumentation",
            extraArguments: ["-GunnAirePendingServiceCallID", screenshotServiceCallID],
            expectedNavigationTitle: "Job Documentation"
        )
        captureAppStoreScreenshot(
            name: "05-field-collection",
            route: "payments",
            extraArguments: [
                "-GunnAirePendingInvoiceID", screenshotInvoiceID,
                "-GunnAirePendingOpenPaymentCollection", "YES"
            ],
            expectedNavigationTitle: "Record Payment",
            afterLaunch: { app in
                let staleServerError = app.staticTexts.matching(
                    NSPredicate(
                        format: "label CONTAINS[c] %@",
                        "before accessing the shared business server"
                    )
                ).firstMatch
                XCTAssertFalse(
                    staleServerError.exists,
                    "App Store payment fixture exposed a stale shared-server authentication error"
                )
            }
        )
        captureAppStoreScreenshot(
            name: "06-quickbooks-sales",
            route: "quickBooksManagement",
            expectedNavigationTitle: "QuickBooks Management",
            afterLaunch: { app in
                let workspace = app.segmentedControls["QuickBooksWorkspacePicker"]
                XCTAssertTrue(workspace.waitForExistence(timeout: 5))
                workspace.buttons["Sales"].tap()
                XCTAssertTrue(app.staticTexts["Local Invoice Publication"].waitForExistence(timeout: 3))
            }
        )
    }

    @MainActor
    private func captureAppStoreScreenshot(
        name: String,
        route: String? = nil,
        extraArguments: [String] = [],
        expectedNavigationTitle: String,
        afterLaunch: (XCUIApplication) -> Void = { _ in }
    ) {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting",
            "-appStoreScreenshotFixtures"
        ]
        // Keep App Store fixture capture deterministic without changing the
        // production app. An unsupported test-process auth mode makes the
        // shared backend intentionally unconfigured for these launches only.
        app.launchEnvironment["GUNNAIRE_BACKEND_AUTH_MODE"] = "disabled-for-screenshot"
        if let route {
            app.launchArguments += ["-GunnAirePendingAppRoute", route]
        }
        app.launchArguments += extraArguments
        app.launch()

        XCTAssertTrue(
            app.navigationBars[expectedNavigationTitle].waitForExistence(timeout: 8),
            "Failed to reach screenshot route \(name)"
        )
        let window = app.windows.firstMatch
        let orientationExpectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in window.frame.height > window.frame.width },
            object: nil
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [orientationExpectation], timeout: 5),
            .completed,
            "App window did not finish rotating for screenshot \(name)"
        )
        afterLaunch(app)
        settlePersistentSidebarForScreenshot(app, screenshotName: name)
        waitForAppStoreScreenshotSurfaceToSettle(app, screenshotName: name)

        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        if accountIdentity.exists {
            XCTAssertEqual(
                accountIdentity.label,
                "Administrator",
                "App Store screenshot \(name) did not retain the role-only account context"
            )
            XCTAssertFalse(
                accountIdentity.label.contains("@"),
                "App Store screenshot \(name) exposed an account address"
            )
        }
        XCTAssertFalse(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS[c] '@gunnaire.com'")
            ).firstMatch.exists,
            "App Store screenshot \(name) exposed a GunnAire account address"
        )
        waitForSystemBannerToClear(beforeCapturing: name)

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
    }

    @MainActor
    private func settlePersistentSidebarForScreenshot(
        _ app: XCUIApplication,
        screenshotName: String
    ) {
        // Rapid fixture relaunches can leave iPadOS's split-view sidebar in
        // an incomplete clipping transition even when its accessibility tree
        // says it is ready. Capture the unobscured detail surface after the
        // native sidebar closes; production sidebar behavior is unchanged.
        let accountIdentity = app.staticTexts["SidebarAccountIdentity"]
        guard accountIdentity.exists, accountIdentity.isHittable else { return }

        let sidebarButton = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "sidebar")
        ).firstMatch
        guard sidebarButton.waitForExistence(timeout: 2) else { return }
        sidebarButton.tap()
        let sidebarClosed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !accountIdentity.isHittable },
            object: nil
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [sidebarClosed], timeout: 5),
            .completed,
            "Persistent iPad sidebar did not close for \(screenshotName)"
        )
    }

    @MainActor
    private func waitForAppStoreScreenshotSurfaceToSettle(
        _ app: XCUIApplication,
        screenshotName: String
    ) {
        // Route restoration and split-view disclosure can report the expected
        // navigation bar before their visual transition has completed. Wait
        // through a short stable window so retained App Store evidence cannot
        // capture clipped sidebar labels or a partially shifted phone route.
        // The iOS simulator can finish the app's transition while SpringBoard
        // is still repositioning the status bar after a rapid terminate/launch
        // cycle. Four seconds consistently spans both surfaces.
        let readyAt = Date().addingTimeInterval(4)
        let window = app.windows.firstMatch
        let settled = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                Date() >= readyAt &&
                    window.exists &&
                    window.frame.height > window.frame.width
            },
            object: nil
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [settled], timeout: 6),
            .completed,
            "App Store screenshot surface did not settle for \(screenshotName)"
        )
    }

    @MainActor
    private func waitForSystemBannerToClear(beforeCapturing screenshotName: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)["NotificationShortLookView"]
        guard banner.exists else { return }

        let bannerCleared = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: banner
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [bannerCleared], timeout: 12),
            .completed,
            "System notification obscured App Store screenshot \(screenshotName)"
        )
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        let app = XCUIApplication()
        // Keep the performance launch on the same isolated SwiftData path as
        // the other UI tests. The simulator has no production CloudKit
        // entitlement, and allowing this one test to initialize the private
        // store can interfere with later model-container tests.
        app.launchArguments = [
            "-enableSplashVideo", "NO",
            "-disableCloudKitForTesting"
        ]
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            app.launch()
        }
    }
}
