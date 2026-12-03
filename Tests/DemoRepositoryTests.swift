import XCTest
@testable import SteadyCore

private final class MemoryPersistence: DemoPersistence {
    var data: Data?
    var fail = false
    func load() throws -> Data? { data }
    func save(_ data: Data) throws {
        if fail { throw DemoError.invalid("Simulated disk failure") }
        self.data = data
    }
}

final class DemoRepositoryTests: XCTestCase {
    func testPhysicianDecodesAsClinicianAndEncodesCanonicalRole() throws {
        XCTAssertEqual(DemoRole.allCases, [.survivor, .clinician, .caregiver])
        XCTAssertEqual(try JSONDecoder().decode(DemoRole.self, from: Data("\"physician\"".utf8)), .clinician)
        XCTAssertEqual(String(data: try JSONEncoder().encode(DemoRole.clinician), encoding: .utf8), "\"clinician\"")
        XCTAssertThrowsError(try JSONDecoder().decode(DemoRole.self, from: Data("\"unknown\"".utf8)))
    }

    @MainActor func testLegacyPhysicianSaveMergesRestrictionsInEitherOrder() async throws {
        for physicianFirst in [true, false] {
            let memory = MemoryPersistence()
            _ = try DemoRepository(persistence: memory)
            var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(memory.data)) as? [String: Any])
            var permissions = try XCTUnwrap(saved["permissions"] as? [Any])
            let clinicianIndex = try XCTUnwrap(permissions.indices.first { (permissions[$0] as? String) == "clinician" })
            var clinical = try XCTUnwrap(permissions[clinicianIndex + 1] as? [Any])
            var physician = clinical
            let symptomsIndex = try XCTUnwrap(physician.indices.first { (physician[$0] as? String) == "symptoms" })
            physician[symptomsIndex + 1] = ["read": false, "add": false, "edit": false, "delete": false]
            let notesIndex = try XCTUnwrap(clinical.indices.first { (clinical[$0] as? String) == "notes" })
            clinical[notesIndex + 1] = ["read": true, "add": false, "edit": true, "delete": true]
            permissions[clinicianIndex + 1] = clinical
            if physicianFirst { permissions.insert(contentsOf: ["physician", physician], at: 0) }
            else { permissions.append(contentsOf: ["physician", physician]) }
            saved["permissions"] = permissions
            var records = try XCTUnwrap(saved["records"] as? [[String: Any]])
            let noteIndex = try XCTUnwrap(records.indices.first { records[$0]["kind"] as? String == "notes" })
            records[noteIndex]["author"] = "physician"
            saved["records"] = records
            memory.data = try JSONSerialization.data(withJSONObject: saved)
            let repository = try DemoRepository(persistence: memory)
            XCTAssertFalse(repository.can(.clinician, .symptoms, .read))
            XCTAssertFalse(repository.can(.clinician, .notes, .add))
            XCTAssertEqual(try repository.records(.clinician, .notes).first?.author, .clinician)
            // A normal save rewrites only canonical roles; reopening retains grants.
            try repository.setGrant(actor: .survivor, target: .caregiver, kind: .symptoms, action: .read, value: false)
            XCTAssertFalse(String(data: try XCTUnwrap(memory.data), encoding: .utf8)!.contains("physician"))
            XCTAssertFalse(try DemoRepository(persistence: memory).can(.clinician, .symptoms, .read))
        }
    }

    @MainActor func testPrivateActivityPersistenceAndRetry() async throws {
        let memory = MemoryPersistence()
        let original = try DemoRepository(persistence: memory)
        let repository = try DemoRepository(persistence: memory)
        XCTAssertTrue(try repository.activityEntries(.survivor).isEmpty)
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let entry = ActivityEntry(activity: "Reading", startedAt: start, durationMinutes: 25, fatigue: 3, symptoms: "Headache")
        XCTAssertThrowsError(try repository.saveActivity(.caregiver, entry, editing: false))
        XCTAssertThrowsError(try repository.activityEntries(.clinician))
        try repository.saveActivity(.survivor, entry, editing: false)
        try repository.saveActivity(.survivor, entry, editing: false)
        let reopened = try DemoRepository(persistence: memory)
        XCTAssertEqual(try reopened.activityEntries(.survivor), [entry])
        XCTAssertEqual(try reopened.records(.survivor, .symptoms), try original.records(.survivor, .symptoms))
        let updated = ActivityEntry(id: entry.id, activity: "Reading", startedAt: start, durationMinutes: 30, fatigue: 0, symptoms: "")
        memory.fail = true
        XCTAssertThrowsError(try reopened.saveActivity(.survivor, updated, editing: true))
        XCTAssertEqual(try reopened.activityEntries(.survivor), [entry])
        memory.fail = false
        try reopened.saveActivity(.survivor, updated, editing: true)
        XCTAssertEqual(try reopened.activityEntries(.survivor), [updated])
        try reopened.deleteActivity(.survivor, entry.id)
        XCTAssertThrowsError(try reopened.saveActivity(.survivor, updated, editing: true))
        XCTAssertTrue(try DemoRepository(persistence: memory).activityEntries(.survivor).isEmpty)
    }

    @MainActor func testEveryPermissionCombination() async throws {
        var combinations = 0
        for role in [DemoRole.caregiver, .clinician] {
            for kind in RecordKind.allCases {
                for bits in 0..<16 {
                    let repository = try DemoRepository(persistence: MemoryPersistence())
                    for (index, action) in DemoAction.allCases.enumerated() {
                        try repository.setGrant(actor: .survivor, target: role, kind: kind, action: action, value: bits & (1 << index) != 0)
                    }
                    let read = bits & 1 != 0, add = bits & 2 != 0
                    let edit = read && bits & 4 != 0, delete = read && bits & 8 != 0
                    XCTAssertEqual(repository.can(role, kind, .read), read)
                    XCTAssertEqual(repository.can(role, kind, .add), add)
                    XCTAssertEqual(repository.can(role, kind, .edit), edit)
                    XCTAssertEqual(repository.can(role, kind, .delete), delete)
                    let seed = try XCTUnwrap(repository.records(.survivor, kind).first)
                    if read { XCTAssertFalse(try repository.records(role, kind).isEmpty) }
                    else {
                        XCTAssertThrowsError(try repository.records(role, kind))
                        XCTAssertThrowsError(try repository.record(role, kind, seed.id))
                    }
                    let file = kind == .attachments ? DemoAttachment(filename: "fictional.png", displayName: "fictional.png", isBundledSample: false) : nil
                    if add { try repository.add(role, kind, title: "Fictional contribution", body: "Made up.", attachment: file) }
                    else { XCTAssertThrowsError(try repository.add(role, kind, title: "Denied", body: "", attachment: file)) }
                    if edit { try repository.edit(role, kind, seed.id, title: "Fictional update", body: "Edited.") }
                    else { XCTAssertThrowsError(try repository.edit(role, kind, seed.id, title: "Denied", body: "")) }
                    if delete { try repository.delete(role, kind, seed.id) }
                    else { XCTAssertThrowsError(try repository.delete(role, kind, seed.id)) }
                    combinations += 1
                }
            }
        }
        XCTAssertEqual(combinations, 128)
    }

    @MainActor func testCaregiverContributesWithNoHistoryRead() async throws {
        let repository = try DemoRepository(persistence: MemoryPersistence())
        for kind in RecordKind.allCases { try repository.setGrant(actor: .survivor, target: .caregiver, kind: kind, action: .read, value: false) }
        try repository.add(.caregiver, .observations, title: "Fictional observation", body: "Alex asked for quiet.")
        for kind in RecordKind.allCases { XCTAssertThrowsError(try repository.records(.caregiver, kind)) }
        XCTAssertEqual(try repository.records(.survivor, .observations).count, 2)
        XCTAssertThrowsError(try repository.add(.caregiver, .notes, title: "Denied", body: ""))
    }

    @MainActor func testOnlySurvivorControlsPermissionsAndReset() async throws {
        let memory = MemoryPersistence()
        let repository = try DemoRepository(persistence: memory)
        for role in [DemoRole.caregiver, .clinician] {
            XCTAssertThrowsError(try repository.grants(role))
            XCTAssertThrowsError(try repository.setGrant(actor: role, target: .caregiver, kind: .symptoms, action: .read, value: true))
            XCTAssertThrowsError(try repository.reset(role))
            XCTAssertThrowsError(try DemoRepository.explicitlyResetSavedData(memory, actor: role))
        }
        XCTAssertThrowsError(try repository.setGrant(actor: .survivor, target: .survivor, kind: .symptoms, action: .read, value: false))
        var copy = try repository.records(.survivor, .symptoms); copy[0].title = "Changed copy"
        XCTAssertNotEqual(try repository.records(.survivor, .symptoms)[0].title, "Changed copy")
    }

    @MainActor func testDiskPersistenceAndReset() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SteadyTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = DiskPersistence(url: folder.appendingPathComponent("state.json"))
        let repository = try DemoRepository(persistence: disk)
        try repository.add(.survivor, .symptoms, title: "Fictional test", body: "", severity: 4)
        try repository.setGrant(actor: .survivor, target: .caregiver, kind: .symptoms, action: .read, value: true)
        try repository.requestCheckIn(.caregiver)
        let reopened = try DemoRepository(persistence: disk)
        XCTAssertEqual(try reopened.records(.caregiver, .symptoms).count, 3)
        XCTAssertNotNil(try reopened.checkIn(.survivor))
        try reopened.dismissCheckIn(.survivor)
        XCTAssertNil(try reopened.checkIn(.survivor))
        try reopened.reset(.survivor)
        let reset = try DemoRepository(persistence: disk)
        XCTAssertEqual(try reset.records(.survivor, .symptoms).count, 2)
        XCTAssertFalse(reset.can(.caregiver, .symptoms, .read))
        XCTAssertNil(try reset.checkIn(.survivor))
    }

    @MainActor func testDiskFailureRollsBack() async throws {
        let memory = MemoryPersistence(); let repository = try DemoRepository(persistence: memory)
        memory.fail = true
        XCTAssertThrowsError(try repository.add(.survivor, .symptoms, title: "Will fail", body: ""))
        XCTAssertEqual(try repository.records(.survivor, .symptoms).count, 2)
        XCTAssertThrowsError(try repository.setGrant(actor: .survivor, target: .caregiver, kind: .symptoms, action: .read, value: true))
        XCTAssertFalse(repository.can(.caregiver, .symptoms, .read))
        memory.fail = false
        try repository.add(.survivor, .symptoms, title: "Recovery", body: "")
        XCTAssertEqual(try repository.records(.survivor, .symptoms).count, 3)
    }

    @MainActor func testValidationAndCorruptDataRecovery() async throws {
        let memory = MemoryPersistence(); let repository = try DemoRepository(persistence: memory)
        XCTAssertThrowsError(try repository.add(.survivor, .symptoms, title: "", body: ""))
        XCTAssertThrowsError(try repository.add(.survivor, .symptoms, title: "Invalid", body: "", severity: 6))
        XCTAssertThrowsError(try repository.add(.survivor, .notes, title: "Invalid", body: "", severity: 2))
        XCTAssertThrowsError(try repository.add(.survivor, .attachments, title: "Bad path", body: "", attachment: DemoAttachment(filename: "../secret.png", displayName: "secret", isBundledSample: false)))
        memory.data = Data("{bad".utf8)
        XCTAssertThrowsError(try DemoRepository(persistence: memory))
        XCTAssertEqual(memory.data, Data("{bad".utf8), "Corrupt data must not be replaced silently")
        try DemoRepository.explicitlyResetSavedData(memory, actor: .survivor)
        XCTAssertEqual(try DemoRepository(persistence: memory).records(.survivor, .symptoms).count, 2)
    }

    @MainActor func testClinicianSummaryIsSurvivorOnlyAndFiltersByPeriod() async throws {
        let seedDay = Date(timeIntervalSince1970: 1793113200)
        var clock = seedDay.addingTimeInterval(20 * 86_400)
        let repository = try DemoRepository(persistence: MemoryPersistence(), now: { clock })
        for role in [DemoRole.caregiver, .clinician] {
            XCTAssertThrowsError(try repository.clinicianSummary(role, period: .all))
        }
        try repository.add(.survivor, .symptoms, title: "Fictional headache", body: "After reading.", severity: 5)
        try repository.saveActivity(.survivor, ActivityEntry(activity: "Grocery trip", startedAt: clock.addingTimeInterval(-7200),
                                                             durationMinutes: 90, fatigue: 4, symptoms: "Dizzy"), editing: false)
        // Entered in advance with start and end times: kept in the log, left out of the report until it ends.
        let planned = ActivityEntry(activity: "Fictional appointment", startedAt: clock.addingTimeInterval(86_400),
                                    endedAt: clock.addingTimeInterval(86_400 + 45 * 60), fatigue: 0, symptoms: "")
        XCTAssertEqual(planned.durationMinutes, 45)
        XCTAssertEqual(planned.endedAt, clock.addingTimeInterval(86_400 + 45 * 60))
        XCTAssertTrue(planned.isPlanned(now: clock))
        try repository.saveActivity(.survivor, planned, editing: false)
        XCTAssertEqual(try repository.activityEntries(.survivor).count, 2)
        XCTAssertThrowsError(try ActivityEntry(activity: "Backwards", startedAt: clock, endedAt: clock.addingTimeInterval(-60),
                                               fatigue: 0, symptoms: "").validate())

        let week = try repository.clinicianSummary(.survivor, period: .week)
        XCTAssertEqual(week.symptoms.map(\.title), ["Fictional headache"], "Seeded entries are older than 7 days")
        XCTAssertEqual(week.activities.count, 1)
        XCTAssertEqual(week.highestIntensity, 5)
        XCTAssertEqual(week.totalActivityMinutes, 90)
        XCTAssertEqual(week.mostTiringActivities.map(\.activity), ["Grocery trip"])
        XCTAssertTrue(week.observations.isEmpty && week.notes.isEmpty && week.files.isEmpty)

        let month = try repository.clinicianSummary(.survivor, period: .month)
        XCTAssertEqual(month.symptoms.count, 3)
        XCTAssertEqual(try XCTUnwrap(month.averageIntensity), 10.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(month.observations.count, 1)
        XCTAssertEqual(month.notes.count, 1)
        XCTAssertEqual(month.files.count, 1)
        let text = month.sections.flatMap { [$0.title] + $0.lines }.joined(separator: "\n")
        XCTAssertTrue(text.contains("not a diagnosis"))
        XCTAssertTrue(text.contains("Sample-brain-MRI.png"))
        XCTAssertTrue(text.contains("symptoms: Dizzy"))

        clock = seedDay.addingTimeInterval(400 * 86_400)
        let later = try repository.clinicianSummary(.survivor, period: .quarter)
        XCTAssertTrue(later.isEmpty)
        XCTAssertTrue(later.sections.contains { $0.lines == ["None in this period."] })
        XCTAssertFalse(try repository.clinicianSummary(.survivor, period: .all).isEmpty)
    }

    @MainActor func testFeelingChecksAreSurvivorOnlyHalfStepsAndPersist() async throws {
        let memory = MemoryPersistence()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var clock = start
        let repository = try DemoRepository(persistence: memory, now: { clock })
        XCTAssertEqual(FeelingCheck.allowedRatings, [1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5])
        for role in [DemoRole.caregiver, .clinician] {
            XCTAssertThrowsError(try repository.saveFeeling(role, rating: 3))
            XCTAssertThrowsError(try repository.feelingChecks(role))
        }
        for bad in [0.5, 1.25, 5.5, 3.3] { XCTAssertThrowsError(try repository.saveFeeling(.survivor, rating: bad)) }
        try repository.saveFeeling(.survivor, rating: 1.5)
        clock = start.addingTimeInterval(3600)
        try repository.saveFeeling(.survivor, rating: 4.5)
        let reopened = try DemoRepository(persistence: memory)
        XCTAssertEqual(try reopened.feelingChecks(.survivor).map(\.rating), [4.5, 1.5], "Newest first")
        XCTAssertEqual(FeelingCheck.format(4.5), "4.5")
        XCTAssertEqual(FeelingCheck.format(2), "2")
        try reopened.reset(.survivor)
        XCTAssertTrue(try reopened.feelingChecks(.survivor).isEmpty)
    }

    func testFeelingScheduleIsThreeRandomTimesPerDayInWakingHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 6)))
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<50 {
            let times = FeelingSchedule.times(days: 7, from: morning, calendar: calendar, using: &generator)
            XCTAssertEqual(times.count, 21)
            XCTAssertEqual(times, times.sorted())
            let byDay = Dictionary(grouping: times) { calendar.startOfDay(for: $0) }
            XCTAssertEqual(byDay.count, 7)
            XCTAssertTrue(byDay.values.allSatisfy { $0.count == 3 })
            for time in times {
                let hour = calendar.component(.hour, from: time)
                XCTAssertTrue((9..<21).contains(hour), "Outside 9 AM-9 PM: \(time)")
            }
            for (a, b) in zip(times, times.dropFirst()) {
                XCTAssertGreaterThanOrEqual(b.timeIntervalSince(a), 60 * 60, "Reminders closer than an hour")
            }
        }
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 22)))
        let later = FeelingSchedule.times(days: 2, from: evening, calendar: calendar, using: &generator)
        XCTAssertEqual(later.count, 3, "Today's times have passed, so only tomorrow is scheduled")
        XCTAssertTrue(later.allSatisfy { $0 > evening })
    }

    @MainActor func testCheckInRoleRestrictions() async throws {
        let repository = try DemoRepository(persistence: MemoryPersistence())
        XCTAssertThrowsError(try repository.requestCheckIn(.survivor))
        XCTAssertThrowsError(try repository.requestCheckIn(.clinician))
        XCTAssertThrowsError(try repository.checkIn(.caregiver))
        XCTAssertThrowsError(try repository.dismissCheckIn(.clinician))
        try repository.requestCheckIn(.caregiver)
        let general = try XCTUnwrap(try repository.checkIn(.survivor))
        XCTAssertFalse(general.lowercased().contains("possible symptom"))
        // The symptom-break variant stays caregiver-only and carries the calm,
        // non-diagnostic wording mirrored by the account mode and the local notification.
        XCTAssertThrowsError(try repository.requestCheckIn(.survivor, symptomBreak: true))
        XCTAssertThrowsError(try repository.requestCheckIn(.clinician, symptomBreak: true))
        try repository.requestCheckIn(.caregiver, symptomBreak: true)
        let breakMessage = try XCTUnwrap(try repository.checkIn(.survivor))
        XCTAssertTrue(breakMessage.lowercased().contains("possible symptom"))
        XCTAssertTrue(breakMessage.lowercased().contains("break"))
        XCTAssertTrue(breakMessage.lowercased().contains("not a diagnosis"))
    }
}
