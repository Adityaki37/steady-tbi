import XCTest

/// UI tests for the local single-device demo. Every launch passes -STEADY_UITEST so the
/// app wipes its saved state first and starts from the fictional seed data.
final class SteadyUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-STEADY_UITEST", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
    }

    // MARK: Helpers

    private func launch(extraArguments: [String] = []) {
        app.launchArguments += extraArguments
        app.launch()
        let settings = app.buttons["openDemoSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "Signed-out demo settings did not appear")
        settings.tap()
        chooseDemoRole("Survivor")
        XCTAssertTrue(app.buttons["primaryAddButton"].waitForExistence(timeout: 20), "Today screen did not appear")
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Any element whose accessibility label contains the text (rows combine their children).
    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func switchRole(_ title: String) {
        openTab("Demo settings")
        chooseDemoRole(title)
        XCTAssertTrue(app.tabBars.buttons["Journal"].waitForExistence(timeout: 10))
    }

    private func chooseDemoRole(_ title: String) {
        let button = app.buttons["Preview \(title)"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Role button \(title) missing")
        button.tap()
    }

    private func openTab(_ title: String) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "Tab \(title) missing")
        tab.tap()
    }

    /// The menu-style picker's button label also carries the current value ("Entry type, Observations"),
    /// so find it by identifier or label prefix, then pick the item from the opened menu.
    private func chooseEntryType(_ title: String) {
        let byID = app.buttons["entryTypePicker"]
        let byLabel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Entry type")).firstMatch
        let picker = byID.waitForExistence(timeout: 10) ? byID : byLabel
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "Entry type picker missing")
        picker.tap()
        let item = app.buttons[title].exists ? app.buttons[title] : app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "Menu item \(title) missing")
        item.tap()
    }

    private func scrollUntilHittable(_ element: XCUIElement, maxSwipes: Int = 8) {
        _ = element.waitForExistence(timeout: 10)
        var swipes = 0
        while !element.isHittable && swipes < maxSwipes { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(element.isHittable, "Could not scroll to \(element)")
    }

    /// Waits for the app's notice alert, checks its title, captures it, taps OK and waits for it to go away.
    private func dismissAlert(expectingTitle title: String, screenshot name: String) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "Expected alert \"\(title)\" did not appear")
        XCTAssertTrue(alert.label.contains(title) || alert.staticTexts[title].exists, "Unexpected alert: \(alert.debugDescription)")
        shot(name)
        let ok = alert.buttons["OK"]
        XCTAssertTrue(ok.exists, "Alert has no OK button")
        ok.tap()
        XCTAssertTrue(waitForDisappearance(alert), "Alert \"\(title)\" did not dismiss")
    }

    private func addEntry(title: String, body: String, intensityTaps: Int = 0) {
        let add = app.buttons["primaryAddButton"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let titleField = app.textFields["entryTitle"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 10))
        titleField.tap()
        titleField.typeText(title)
        let bodyField = app.textFields["entryBody"].exists ? app.textFields["entryBody"] : app.textViews["entryBody"]
        XCTAssertTrue(bodyField.waitForExistence(timeout: 5))
        // The editable line is at the top of the empty multiline field.
        bodyField.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.12)).tap()
        bodyField.typeText(body)
        if intensityTaps > 0 {
            let stepper = app.steppers["intensityStepper"]
            XCTAssertTrue(stepper.waitForExistence(timeout: 5))
            for _ in 0..<intensityTaps { stepper.buttons.element(boundBy: 1).tap() }
        }
        shot("editor-\(title)")
        let save = app.buttons["saveEntry"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.buttons["primaryAddButton"].waitForExistence(timeout: 10), "Editor did not close")
    }

    private func setGrant(role: String, action: String, kind: String) {
        let disclosure = app.buttons["disclosure-\(role)-\(kind)"]
        scrollUntilHittable(disclosure)
        disclosure.tap()
        XCTAssertEqual(disclosure.value as? String, "Expanded")
        let toggle = app.switches["grant-\(role)-\(action)-\(kind)"]
        scrollUntilHittable(toggle)
        // Tap the trailing edge so the switch itself, not the label, receives the tap.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    }

    // MARK: Flows

    func testClinicianPreviewIsOnlyAvailableThroughDemoSettings() {
        launch()
        XCTAssertFalse(app.buttons["Preview Clinician"].exists)
        switchRole("Clinician")
        XCTAssertTrue(app.buttons["primaryAddButton"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["primaryAddButton"].label, "Add a clinician note")
        XCTAssertFalse(app.buttons["Activity log"].exists)
        openTab("Demo settings")
        app.buttons["Back to sign in"].tap()
        XCTAssertTrue(app.buttons["openDemoSettings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["Journal"].exists)
    }

    func testBackArrowReturnsToThePreviousTab() {
        launch()
        // Demo settings -> Today (role picked) -> Journal -> Files.
        openTab("Journal")
        openTab("Files")
        let back = app.buttons["tabBack"]
        XCTAssertTrue(back.waitForExistence(timeout: 5), "Back arrow missing")
        shot("tab-back-arrow")
        back.tap()
        XCTAssertTrue(app.tabBars.buttons["Journal"].isSelected, "Back should return to Journal")
        app.buttons["tabBack"].tap()
        XCTAssertTrue(app.tabBars.buttons["Today"].isSelected, "Back should return to Today")
        app.buttons["tabBack"].tap()
        XCTAssertTrue(app.tabBars.buttons["Demo settings"].isSelected, "Back should return to Demo settings")
        XCTAssertFalse(app.buttons["tabBack"].exists, "No Back arrow once history is empty")
    }

    func testLogAndReopenAnActivity() {
        launch()
        let log = app.buttons["Activity log"]
        scrollUntilHittable(log)
        log.tap()
        app.buttons["Log activity"].tap()
        let name = app.textFields["activityName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        app.typeText("Fictional reading session")
        // Start and end default to the half hour that just ended.
        XCTAssertTrue(app.datePickers["activityStart"].exists || app.otherElements["activityStart"].exists)
        XCTAssertTrue(app.datePickers["activityEnd"].exists || app.otherElements["activityEnd"].exists)
        app.buttons["activityFatigue"].tap()
        let rating = app.buttons["3"].exists ? app.buttons["3"] : app.menuItems["3"]
        XCTAssertTrue(rating.waitForExistence(timeout: 5))
        rating.tap()
        let symptoms = app.textFields["activitySymptoms"].exists ? app.textFields["activitySymptoms"] : app.textViews["activitySymptoms"]
        scrollUntilHittable(symptoms)
        symptoms.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.12)).tap()
        app.typeText("Headache")
        app.buttons["saveActivity"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fictional reading session")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue(saved.label.contains("30 min"))
        XCTAssertTrue(saved.label.contains("Headache"))
        saved.tap()
        XCTAssertEqual(name.value as? String, "Fictional reading session")
        XCTAssertTrue(app.buttons["activityFatigue"].label.contains("3") || (app.buttons["activityFatigue"].value as? String) == "3")
    }

    func testSurvivorLogsSymptomAndJournalShowsIt() {
        launch()
        shot("01-today-survivor")
        addEntry(title: "Bright lights tiring", body: "Fictional UI test entry", intensityTaps: 1)
        openTab("Journal")
        let row = element(containing: "Bright lights tiring")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Logged symptom missing from Journal")
        XCTAssertTrue(element(containing: "Intensity 3 of 5").exists, "Intensity not shown in Journal")
        shot("02-journal-with-new-symptom")
    }

    func testFilesTabPreviewOfFictionalMRI() {
        launch()
        openTab("Files")
        XCTAssertTrue(app.staticTexts["Preview the sample MRI illustration or import a PDF, PNG or JPEG up to 15 MB."].waitForExistence(timeout: 10))
        let preview = app.buttons["previewFile"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "Sample MRI row missing")
        shot("03-files-list")
        preview.tap()
        XCTAssertTrue(app.navigationBars["File preview"].waitForExistence(timeout: 15), "Preview sheet did not appear")
        let image = app.images["filePreviewImage"]
        XCTAssertTrue(image.waitForExistence(timeout: 10), "Preview image did not render")
        XCTAssertFalse(image.frame.isEmpty, "Preview image has an empty frame")
        XCTAssertGreaterThan(image.frame.width, 0)
        XCTAssertGreaterThan(image.frame.height, 0)
        shot("04-quicklook-fictional-mri")
        app.navigationBars["File preview"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["File preview"].waitForNonExistence(timeout: 10), "Preview sheet did not close")
        XCTAssertTrue(app.staticTexts["Preview the sample MRI illustration or import a PDF, PNG or JPEG up to 15 MB."].waitForExistence(timeout: 10))
    }

    func testSurvivorOpensClinicianSummaryAndPreviewsPDF() {
        launch()
        let open = app.buttons["openClinicianSummary"]
        scrollUntilHittable(open)
        shot("10-today-clinician-summary-card")
        open.tap()
        XCTAssertTrue(app.navigationBars["Clinician summary"].waitForExistence(timeout: 10), "Summary screen did not open")
        XCTAssertTrue(element(containing: "symptom entries").waitForExistence(timeout: 10), "At-a-glance counts missing")
        let share = app.buttons["shareClinicianSummary"]
        scrollUntilHittable(share)
        XCTAssertTrue(share.exists, "Save or share PDF button missing")
        shot("11-clinician-summary")
        let preview = app.buttons["previewClinicianSummary"]
        scrollUntilHittable(preview)
        preview.tap()
        XCTAssertTrue(app.otherElements["filePreviewPDF"].waitForExistence(timeout: 15), "PDF preview did not render")
        shot("12-clinician-summary-pdf")
    }

    func testTappedFeelingReminderOpensRatingAndSavesHalfStep() {
        // Simulates tapping a reminder: the app opens on the rating screen.
        app.launchArguments += ["-STEADY_UITEST_FEELING"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Feeling check-in"].waitForExistence(timeout: 20), "Rating screen did not open")
        let slider = app.sliders["feelingSlider"]
        XCTAssertEqual(slider.value as? String, "3 of 5")
        app.buttons["Raise by half"].tap()
        XCTAssertEqual(slider.value as? String, "3.5 of 5")
        shot("13-feeling-rating")
        app.buttons["saveFeeling"].tap()
        XCTAssertTrue(app.navigationBars["Feeling check-in"].waitForNonExistence(timeout: 10))
        let settings = app.buttons["openDemoSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        chooseDemoRole("Survivor")
        let open = app.buttons["openFeelingCheckIns"]
        scrollUntilHittable(open)
        open.tap()
        XCTAssertTrue(element(containing: "3.5 of 5").waitForExistence(timeout: 10), "Saved answer missing")
        XCTAssertTrue(app.switches["feelingRemindersToggle"].exists)
        shot("14-feeling-check-ins")
    }

    func testControlTabTogglesCaregiverPermission() {
        launch()
        openTab("Control")
        XCTAssertTrue(app.staticTexts["The survivor stays in control"].waitForExistence(timeout: 10))
        setGrant(role: "caregiver", action: "read", kind: "symptoms")
        let toggle = app.switches["grant-caregiver-read-symptoms"]
        XCTAssertEqual(toggle.value as? String, "1", "Caregiver read Symptoms should now be on")
        shot("05-control-caregiver-read-granted")
        // The caregiver can now read symptom history in the Journal.
        switchRole("Caregiver")
        openTab("Journal")
        chooseEntryType("Symptoms")
        XCTAssertTrue(element(containing: "Noise felt tiring").waitForExistence(timeout: 10), "Granted history should be readable")
        XCTAssertFalse(element(containing: "History is private").exists)
        shot("06-caregiver-reads-granted-history")
    }

    func testCaregiverObservationPrivateHistoryAndCheckIn() {
        launch()
        switchRole("Caregiver")
        shot("07-today-caregiver")
        addEntry(title: "Rested after noise", body: "Fictional caregiver observation")
        openTab("Journal")
        XCTAssertTrue(element(containing: "Rested after noise").waitForExistence(timeout: 10), "Observation missing")
        // Symptom history is private to the caregiver by default.
        chooseEntryType("Symptoms")
        XCTAssertTrue(element(containing: "History is private").waitForExistence(timeout: 10), "Private state not shown")
        XCTAssertFalse(element(containing: "Noise felt tiring").exists, "Symptom history leaked to caregiver")
        shot("08-caregiver-history-private")
        // Suggest a check-in and a break; each button animates to a "sent" state, with no alert.
        openTab("Today")
        let suggest = app.buttons["suggestCheckIn"]
        scrollUntilHittable(suggest)
        suggest.tap()
        XCTAssertTrue(app.buttons["Check-in sent"].waitForExistence(timeout: 5), "Check-in button did not show it was sent")
        shot("09a-caregiver-checkin-sent")
        XCTAssertFalse(app.alerts.firstMatch.exists, "No alert should cover the screen")
        let breakButton = app.buttons["suggestBreak"]
        scrollUntilHittable(breakButton)
        breakButton.tap()
        XCTAssertTrue(app.buttons["Break suggested"].waitForExistence(timeout: 5), "Break button did not show it was sent")
        shot("09-caregiver-suggested")
        // The sent state resets so the caregiver can send again.
        XCTAssertTrue(app.buttons["Suggest taking a break"].waitForExistence(timeout: 6), "Break button did not reset")
        switchRole("Survivor")
        // The later break prompt replaces the check-in on this single-device demo.
        let card = app.otherElements["checkInCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 10), "Survivor should see the prompt card")
        XCTAssertTrue(element(containing: "Time for a break?").exists, "Break prompt should use the break card")
        shot("10-survivor-checkin-card")
        let dismiss = app.buttons["dismissCheckIn"]
        scrollUntilHittable(dismiss)
        dismiss.tap()
        XCTAssertTrue(waitForDisappearance(card), "Check-in card should be dismissed")
    }

    func testClinicianNoteAndAttachmentUploadOnlyWhenGranted() {
        launch()
        switchRole("Clinician")
        addEntry(title: "Review noise triggers", body: "Fictional clinician note")
        openTab("Journal")
        XCTAssertTrue(element(containing: "Review noise triggers").waitForExistence(timeout: 10), "Note missing")
        openTab("Files")
        XCTAssertTrue(app.buttons["previewFile"].waitForExistence(timeout: 10), "Clinician may read shared files by default")
        XCTAssertFalse(app.buttons["importFile"].exists, "Upload must be hidden until granted")
        shot("11-clinician-files-no-upload")
        // Survivor grants add on Files for the clinician.
        switchRole("Survivor")
        openTab("Control")
        setGrant(role: "clinician", action: "add", kind: "attachments")
        shot("12-control-clinician-upload-granted")
        switchRole("Clinician")
        openTab("Files")
        XCTAssertTrue(app.buttons["importFile"].waitForExistence(timeout: 10), "Upload should appear once granted")
        shot("13-clinician-files-upload-available")
    }

    func testResetDemoRestoresSeeds() {
        launch()
        addEntry(title: "Temporary entry", body: "Fictional, to be reset")
        openTab("Journal")
        XCTAssertTrue(element(containing: "Temporary entry").waitForExistence(timeout: 10))
        openTab("Control")
        let reset = app.buttons["resetDemo"]
        scrollUntilHittable(reset)
        reset.tap()
        let dialog = app.sheets["Reset all demo data on this device?"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 10), "Reset confirmation sheet missing")
        // SwiftUI may expose nested button wrappers for this one sheet action.
        // firstMatch is safe only inside the specific confirmation sheet.
        let confirm = dialog.buttons["confirmResetDemo"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()
        XCTAssertTrue(waitForDisappearance(dialog), "Reset confirmation did not close")
        openTab("Journal")
        XCTAssertTrue(element(containing: "Noise felt tiring").waitForExistence(timeout: 10), "Seed entry not restored")
        XCTAssertFalse(element(containing: "Temporary entry").exists, "Added entry survived reset")
        shot("14-after-reset")
    }

    func testTodayAtAccessibilityExtraLargeDynamicType() {
        launch(extraArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        XCTAssertTrue(app.buttons["primaryAddButton"].isHittable || app.buttons["primaryAddButton"].exists)
        XCTAssertTrue(app.staticTexts["Today"].exists || app.navigationBars["Today"].exists)
        shot("15-today-accessibility-xl")
    }

    // MARK: Accessibility audit

    func testEditorAndControlTextGrowWithDynamicType() {
        launch()
        app.buttons["primaryAddButton"].tap()
        let explanation = app.staticTexts["intensityExplanation"].firstMatch
        scrollFullyIntoView(explanation)
        let normalExplanationHeight = explanation.frame.height
        app.buttons["Cancel"].tap()
        openTab("Control")
        let header = app.staticTexts["sharingRoleHeader-clinician"].firstMatch
        scrollFullyIntoView(header)
        let normalHeaderHeight = header.frame.height
        let resetDescription = app.staticTexts["resetDemoDescription"]
        let resetButton = app.buttons["resetDemo"]
        scrollFullyIntoView(resetDescription)
        let normalResetDescriptionHeight = resetDescription.frame.height
        scrollFullyIntoView(resetButton)
        let normalResetButtonHeight = resetButton.frame.height

        launch(extraArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        scrollFullyIntoView(app.buttons["primaryAddButton"])
        app.buttons["primaryAddButton"].tap()
        scrollFullyIntoView(explanation)
        XCTAssertGreaterThan(explanation.frame.height, normalExplanationHeight, "Intensity explanation must grow at accessibility text sizes")
        shot("editor-explanation-accessibility-xl")
        let increaseIntensity = app.steppers["intensityStepper"].buttons.element(boundBy: 1)
        scrollFullyIntoView(increaseIntensity)
        increaseIntensity.tap()
        app.buttons["Cancel"].tap()
        openTab("Control")
        scrollFullyIntoView(header)
        XCTAssertGreaterThan(header.frame.height, normalHeaderHeight, "Role header must grow at accessibility text sizes")
        shot("sharing-header-accessibility-xl")
        scrollFullyIntoView(resetDescription)
        XCTAssertGreaterThan(resetDescription.frame.height, normalResetDescriptionHeight, "Reset instructions must grow at accessibility text sizes")
        scrollFullyIntoView(resetButton)
        XCTAssertGreaterThan(resetButton.frame.height, normalResetButtonHeight, "Reset action must grow at accessibility text sizes")
        shot("reset-accessibility-xl")
    }

    private var auditIssues: [String] = []
    private var contrastRechecks: [String: XCUIElement] = [:]
    private var verifiedContrast: Set<String> = []

    private func contrastKey(_ element: XCUIElement) -> String {
        "\(element.elementType.rawValue)|\(element.identifier)|\(element.label)|enabled=\(element.isEnabled)|selected=\(element.isSelected)"
    }

    private func readingViewport() -> CGRect {
        var area = app.windows.firstMatch.frame
        // The account navigation bar can remain behind the full-screen demo.
        // Use the last presented bar; container isHittable is not a visibility test.
        if let navigation = app.navigationBars.allElementsBoundByIndex.last(where: { !$0.frame.isEmpty && $0.frame.intersects(area) }) {
            let top = navigation.frame.maxY
            area.size.height -= max(0, top - area.minY)
            area.origin.y = max(area.minY, top)
        }
        let tabs = app.tabBars.firstMatch
        if tabs.exists && tabs.buttons.firstMatch.exists && tabs.buttons.firstMatch.isHittable {
            area.size.height = min(area.maxY, tabs.frame.minY) - area.minY
        }
        return area
    }

    private func fullyVisible(_ element: XCUIElement) -> Bool {
        // Visibility is geometric. A disabled but visible control must still
        // pass contrast, even though it cannot be tapped.
        let readableArea = readingViewport().insetBy(dx: 0, dy: 24)
        return element.exists && !element.frame.isEmpty && readableArea.contains(element.frame)
    }

    /// Runs the system accessibility audit on the current screen. Every issue is printed with the
    /// stable marker A11Y_ISSUE (screen, type, compact description, element) so it appears in CI logs.
    /// Issues are collected, not failed one by one, so a single run reports everything on every screen.
    /// Only narrow system-owned Dynamic Type findings are filtered (each logged as A11Y_FILTERED); otherwise the handler logs, records the issue and returns true so the run continues; the test fails once at the end.
    @available(iOS 17.0, *)
    private func auditCurrentScreen(_ name: String) throws {
        var count = 0
        let candidates = Set(contrastRechecks.filter { fullyVisible($0.value) && contrastKey($0.value) == $0.key }.map { $0.key })
        var contrastFailures: Set<String> = []
        shot("audit-\(name)")
        print("A11Y_AUDIT_SCREEN begin \(name)")
        let recordIssue: (XCUIAccessibilityAuditIssue) -> Bool = { issue in
            let element = issue.element.map { String(describing: $0).replacingOccurrences(of: "\n", with: " ") } ?? "none"
            // Narrow filter for Dynamic Type findings on controls owned by the system, which UIKit caps and the app cannot scale:
            // the navigation-bar toolbar buttons (Cancel, Done, Save/saveEntry) and the Stepper's internal "N of 5" label.
            // Only the .dynamicType audit type is filtered, and only for these identifiers/labels. Contrast, clipping and hit-area issues are never filtered.
            if issue.auditType == .dynamicType, let reason = self.systemOwnedDynamicTypeReason(issue.element) {
                print("A11Y_FILTERED screen=\(name) type=dynamicType reason=\(reason) element=\(element)")
                return true
            }
            count += 1
            let frame = issue.element.map { String(describing: $0.frame) } ?? "none"
            let line = "A11Y_ISSUE screen=\(name) type=\(issue.auditType.rawValue) compact=\(issue.compactDescription) detail=\(issue.detailedDescription) element=\(element) frame=\(frame)"
            print(line)
            if issue.auditType == .contrast, let target = issue.element {
                let key = self.contrastKey(target)
                contrastFailures.insert(key)
                // The audit also visits text outside the readable scroll viewport.
                // Do not dismiss it: require a clean full audit of the exact same
                // identified element while fully visible, or fail at the end.
                if !target.label.isEmpty || !target.identifier.isEmpty {
                    let query = self.app.descendants(matching: target.elementType)
                    let identified = target.identifier.isEmpty ? query : query.matching(identifier: target.identifier)
                    let liveElement = identified.matching(NSPredicate(format: "label == %@", target.label)).firstMatch
                    if !self.fullyVisible(liveElement) {
                        self.contrastRechecks[key] = liveElement
                        print("A11Y_RECHECK_REQUIRED screen=\(name) key=\(key) frame=\(liveElement.frame) viewport=\(self.readingViewport())")
                        return true
                    }
                }
            }
            self.auditIssues.append(line)
            return true
        }
        do {
            // Dynamic Type probes can change the scroll offset during an audit.
            // Measure contrast against the original viewport before those probes run.
            try app.performAccessibilityAudit(for: .contrast, recordIssue)
            for key in candidates.subtracting(contrastFailures) {
                verifiedContrast.insert(key)
                print("A11Y_RECHECK_PASS screen=\(name) key=\(key)")
            }
            try app.performAccessibilityAudit(for: .all.subtracting(.contrast), recordIssue)
        } catch {
            let line = "A11Y_ISSUE screen=\(name) audit-error=\(error.localizedDescription)"
            print(line)
            auditIssues.append(line)
            count += 1
        }
        print("A11Y_AUDIT_SCREEN end \(name) issues=\(count)")
    }

    private func systemOwnedDynamicTypeReason(_ element: XCUIElement?) -> String? {
        guard let element else { return nil }
        let id = element.identifier, label = element.label
        if id == "saveEntry" || ["Cancel", "Done", "Save"].contains(label) { return "navigation-bar toolbar button is system-owned UIKit and capped" }
        if id == "intensityStepper" || label.hasSuffix(" of 5") && element.elementType == .stepper { return "Stepper internal label is system-owned" }
        return nil
    }

    /// Separate from the functional flows so a failing audit is distinguishable and CI reports it on its own.
    func testAccessibilityAudit() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("performAccessibilityAudit needs iOS 17 or later") }
        // Each native audit changes text sizes internally. Fresh launches prevent
        // one scene's font/layout probes from contaminating a later scene.
        try auditScene("today-survivor") { }
        try auditScene("today-survivor-summary") { scrollFullyIntoView(app.buttons["openClinicianSummary"]) }
        try auditScene("today-survivor-sharing") {
            scrollFullyIntoView(app.staticTexts["demoSharingExplanation"])
        }
        try auditScene("today-survivor-primary") { scrollFullyIntoView(app.buttons["primaryAddButton"]) }
        try auditScene("editor-sheet", after: {
            let cancel = self.app.buttons["Cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
            XCTAssertTrue(self.app.buttons["primaryAddButton"].waitForExistence(timeout: 10), "Editor did not close")
        }) {
            app.buttons["primaryAddButton"].tap()
            XCTAssertTrue(app.textFields["entryTitle"].waitForExistence(timeout: 10), "Editor did not open")
        }
        try auditScene("journal") {
            openTab("Journal")
            XCTAssertTrue(element(containing: "Noise felt tiring").waitForExistence(timeout: 10), "Journal seed entry missing")
        }
        try auditScene("files") {
            openTab("Files")
            XCTAssertTrue(app.buttons["previewFile"].waitForExistence(timeout: 10), "Sample MRI row missing")
        }
        try auditScene("file-preview", after: {
            self.app.navigationBars["File preview"].buttons["Done"].tap()
            XCTAssertTrue(self.app.navigationBars["File preview"].waitForNonExistence(timeout: 10), "Preview sheet did not close")
        }) {
            openTab("Files")
            app.buttons["previewFile"].tap()
            XCTAssertTrue(app.navigationBars["File preview"].waitForExistence(timeout: 15), "Preview sheet did not appear")
            XCTAssertTrue(app.images["filePreviewImage"].waitForExistence(timeout: 10), "Preview image did not render")
        }
        try auditScene("control") {
            openTab("Control")
            XCTAssertTrue(app.staticTexts["The survivor stays in control"].waitForExistence(timeout: 10))
        }
        try auditScene("control-reset") {
            openTab("Control")
            scrollFullyIntoView(app.buttons["resetDemo"])
        }
        try auditScene("control-permissions") {
            openTab("Control")
            scrollFullyIntoView(app.buttons["disclosure-caregiver-observations"])
        }
        try auditScene("control-clinician-permissions") {
            openTab("Control")
            scrollFullyIntoView(app.buttons["disclosure-clinician-notes"])
        }
        try auditScene("control-about") {
            openTab("Control")
            scrollFullyIntoView(app.staticTexts["demoDataPrivacy"])
        }
        try auditScene("today-caregiver") {
            switchRole("Caregiver")
            XCTAssertTrue(app.buttons["suggestCheckIn"].waitForExistence(timeout: 10), "Caregiver Today did not appear")
        }
        try auditScene("today-caregiver-break") {
            switchRole("Caregiver")
            scrollFullyIntoView(app.buttons["suggestBreak"])
        }
        try auditScene("today-caregiver-primary") {
            switchRole("Caregiver")
            scrollFullyIntoView(app.buttons["primaryAddButton"])
        }

        let unresolved = Set(contrastRechecks.keys).subtracting(verifiedContrast)
        for key in unresolved {
            auditIssues.append("Contrast finding never passed a fully visible re-audit: \(key)")
        }
        print("A11Y_RECHECK_TOTAL verified=\(verifiedContrast.count) unresolved=\(unresolved.count)")
        print("A11Y_AUDIT_TOTAL issues=\(auditIssues.count)")
        if !auditIssues.isEmpty {
            XCTFail("Accessibility audit found \(auditIssues.count) issue(s):\n" + auditIssues.joined(separator: "\n"))
        }
    }

    @available(iOS 17.0, *)
    private func auditScene(_ name: String, after: (() -> Void)? = nil, prepare: () -> Void) throws {
        app.terminate()
        launch()
        prepare()
        try auditCurrentScreen(name)
        after?()
    }

    /// Audit controls fully inside the readable viewport as well as the initial screen.
    /// Content behind a translucent system bar is not a foreground/background color pair.
    private func scrollFullyIntoView(_ element: XCUIElement) {
        for _ in 0..<8 {
            if fullyVisible(element) && element.isHittable { return }
            let viewport = readingViewport()
            let limit = viewport.height * 0.45
            // List creates some rows lazily. Advance by part of a viewport until
            // the target exists and then bring it toward the middle.
            let distance = element.exists ? element.frame.midY - viewport.midY : limit
            let offset = min(limit, max(-limit, distance))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX, dy: viewport.midY))
            let end = start.withOffset(CGVector(dx: 0, dy: -offset))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTFail("Control did not become fully visible: \(element)")
    }

    private func waitForDisappearance(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
