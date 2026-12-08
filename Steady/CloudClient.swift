import Foundation
import SwiftUI
import Security
import SteadyCore

struct BackendConfig {
    let url: URL
    let key: String
    var isHostedDemo: Bool { url.host == "sipqoeqvwkaljqifddxd.supabase.co" }

    static func load() -> BackendConfig? {
        for name in ["Backend.local", "Backend.demo"] {
            if let config = load(resource: name) { return config }
        }
        return nil
    }

    private static func load(resource: String) -> BackendConfig? {
        guard let file = Bundle.main.url(forResource: resource, withExtension: "plist", subdirectory: "SteadyResources"),
              let data = try? Data(contentsOf: file),
              let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
              let value = dictionary["SUPABASE_URL"], let url = URL(string: value), url.scheme == "https", url.host != nil,
              let key = dictionary["SUPABASE_PUBLISHABLE_KEY"], key.hasPrefix("sb_publishable_") else { return nil }
        return BackendConfig(url: url, key: key)
    }
}

enum DemoAccount {
    private static let suffix = "@steady-demo.example"

    static func email(for username: String) throws -> String {
        let normalized = username.lowercased()
        guard normalized.range(of: #"^[a-z0-9][a-z0-9_-]{2,31}\z"#, options: .regularExpression) != nil else {
            throw DemoError.invalid("Use 3–32 letters, numbers, hyphens or underscores. Start with a letter or number.")
        }
        return normalized + suffix
    }

    static func username(for email: String) -> String {
        email.hasSuffix(suffix) ? String(email.dropLast(suffix.count)) : email
    }
}
struct CloudUser: Codable {
    struct Metadata: Codable {
        let steady_role: String?

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            steady_role = try? values.decode(String.self, forKey: .steady_role)
        }
    }

    let id: UUID
    let email: String?
    var user_metadata: Metadata? = nil

    // Profile information for onboarding. Authorization comes from the circle.
    var profileRole: DemoRole? { user_metadata?.steady_role.flatMap(DemoRole.compatibleRole) }
}
struct CloudSession: Codable {
    let access_token: String; let refresh_token: String; let expires_at: TimeInterval; var user: CloudUser
}
struct CloudCircle: Codable, Identifiable, Hashable { let id: UUID; let name: String; let owner_id: UUID }
struct CloudPermission: Codable, Identifiable {
    let kind: String; var can_read: Bool; var can_add: Bool; var can_edit: Bool; var can_delete: Bool
    var id: String { kind }
    func allows(_ action: DemoAction) -> Bool {
        switch action { case .read: return can_read; case .add: return can_add; case .edit: return can_read && can_edit; case .delete: return can_read && can_delete }
    }
}
struct CloudRecord: Codable, Identifiable, Equatable {
    let id: UUID; let circle_id: UUID; let kind: String; let author_id: UUID
    let title: String; let body: String; let severity: Int?; let file_path: String?; let file_name: String?
    let created_at: String; let updated_at: String
}
struct CloudCheckIn: Codable, Identifiable, Equatable {
    let id: UUID; let body: String; let created_at: String
    /// "general" or "symptom_break". Optional so older rows and test fixtures still decode.
    var category: String? = nil
    var sentAt: Date? { CloudDate.parse(created_at) }
}

/// Local presentation state only. Keep the original check-in on the server.
struct TodayPromptState: Codable {
    private enum Disposition: Codable {
        case resolved
        case snoozed(until: Date)
    }

    static let breakSnooze: TimeInterval = 15 * 60
    private var dispositions: [UUID: Disposition] = [:]

    mutating func resolve(_ id: UUID) { dispositions[id] = .resolved }
    mutating func snooze(_ id: UUID, now: Date) {
        dispositions[id] = .snoozed(until: now.addingTimeInterval(Self.breakSnooze))
    }

    func visible(_ prompts: [CloudCheckIn], now: Date, calendar: Calendar) -> [CloudCheckIn] {
        var seen = Set<UUID>()
        return prompts.filter { prompt in
            guard seen.insert(prompt.id).inserted, let sent = prompt.sentAt, sent <= now else { return false }
            switch dispositions[prompt.id] {
            case .some(.resolved): return false
            case .some(.snoozed(let due)): return due <= now && calendar.isDate(due, inSameDayAs: now)
            case .none: return calendar.isDate(sent, inSameDayAs: now)
            }
        }
    }
}

/// PostgREST timestamps look like 2026-12-01T23:16:00.123456+00:00 (up to 6 fraction digits).
enum CloudDate {
    static func parse(_ text: String) -> Date? {
        let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: trimmed)
    }
}
struct CircleRosterEntry: Decodable, Identifiable {
    let role: String
    let display_name: String?
    let details: String?
    let is_you: Bool
    var id: String { "\(role)|\(display_name ?? "")|\(details ?? "")|\(is_you)" }
}
struct CloudMember: Decodable, Identifiable {
    let user_id: UUID
    let role: String
    let shares_survivor_profile: Bool?
    // Set when the person joined with a care-team code: e.g. "Dr. Lee" and "Neurologist".
    var display_name: String? = nil
    var details: String? = nil
    var id: UUID { user_id }
}
struct CloudInvitation: Codable, Identifiable {
    // Code invitations have no email; they carry the name and detail the survivor typed.
    let id: UUID; let recipient_email: String?; let recipient_user_id: UUID?
    let role: String; let expires_at: String; let accepted_at: String?; let revoked_at: String?
    var recipient_name: String? = nil
    var recipient_details: String? = nil
    var is_code: Bool? = nil
}

/// Care-team invite codes look like "K7QF-29MD": 8 symbols with no 0/O or 1/I/L look-alikes.
enum InviteCode {
    static let alphabet = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
    static func normalized(_ text: String) -> String {
        text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }
    /// True for a short care-team code; anything else is treated as an older long email-invitation code.
    static func isShortCode(_ text: String) -> Bool {
        let code = normalized(text)
        return code.count == 8 && code.allSatisfy(alphabet.contains)
    }
}
struct RoleGrant: Codable, Identifiable {
    let role: String; let kind: String; var can_read: Bool; var can_add: Bool; var can_edit: Bool; var can_delete: Bool
    var id: String { role + kind }
    subscript(_ action: DemoAction) -> Bool {
        get { switch action { case .read: return can_read; case .add: return can_add; case .edit: return can_edit; case .delete: return can_delete } }
        set { switch action { case .read: can_read = newValue; case .add: can_add = newValue; case .edit: can_edit = newValue; case .delete: can_delete = newValue } }
    }
}

private enum SessionKeychain {
    static let service: String = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-STEADY_UITEST") {
            return "Steady.UITest.AccountSession.v1"
        }
        #endif
        return "Steady.AccountSession.v1"
    }()
    static func query(_ account: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] }
    static func load(_ account: String) throws -> CloudSession? {
        guard let data = try read(account) else { return nil }
        return try JSONDecoder().decode(CloudSession.self, from: data)
    }
    static func checkAvailability(_ account: String) throws {
        _ = try read(account)
    }
    private static func read(_ account: String) throws -> Data? {
        var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?; let result = SecItemCopyMatching(q as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        if result == errSecMissingEntitlement {
            throw DemoError.invalid("This build cannot access Keychain. Run Steady from Xcode or use the Mac launch script.")
        }
        guard result == errSecSuccess, let data = value as? Data else { throw DemoError.invalid("Could not open the saved account session.") }
        return data
    }
    static func save(_ session: CloudSession, _ account: String) throws {
        let data = try JSONEncoder().encode(session)
        let result = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if result == errSecSuccess { return }
        guard result == errSecItemNotFound else { throw DemoError.invalid("Could not update the account session in Keychain.") }
        var q = query(account); q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw DemoError.invalid("Could not save the account session in Keychain.") }
    }
    static func remove(_ account: String) throws {
        let result = SecItemDelete(query(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw DemoError.invalid("Could not remove the saved session from Keychain.") }
    }
}

// REST client with no service-role key and no persistent record cache. The database
// and private storage enforce authorization on every request across devices.
@MainActor final class CloudClient: ObservableObject {
    @Published private(set) var session: CloudSession?
    @Published private(set) var circles: [CloudCircle] = []
    @Published private(set) var role: String?
    @Published private(set) var permissions: [CloudPermission] = []
    @Published private(set) var records: [CloudRecord] = []
    @Published private(set) var sharedSurvivorProfile: SharedSurvivorProfile?
    @Published private(set) var checkIns: [CloudCheckIn] = []
    @Published private(set) var members: [CloudMember] = []
    @Published private(set) var invitations: [CloudInvitation] = []
    @Published private(set) var roster: [CircleRosterEntry] = []
    @Published private(set) var grants: [RoleGrant] = []
    @Published private(set) var circleID: UUID?
    @Published var message: String?
    let config: BackendConfig?
    private let network: URLSession
    private let preferences: UserDefaults
    private var refreshTask: Task<CloudSession, Error>?
    private var pushUpload: Task<Void, Error>?
    private var signingOut = false
    private var generation = UUID()
    private var sessionEpoch = UUID()
    private var temporaryFiles: [URL] = []
    init(config: BackendConfig? = BackendConfig.load(), network: URLSession? = nil,
         initialSession: CloudSession? = nil, preferences: UserDefaults = .standard) {
        self.config = config
        self.preferences = preferences
        let configuration = URLSessionConfiguration.ephemeral; configuration.urlCache = nil; configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.network = network ?? URLSession(configuration: configuration)
        if let initialSession { session = initialSession }
        else if let config {
            do { session = try SessionKeychain.load(config.url.absoluteString) }
            catch { message = error.localizedDescription }
        }
    }
    private func clearCircleData() {
        role = nil; permissions = []; records = []; checkIns = []; members = []; invitations = []; grants = []; roster = []
        sharedSurvivorProfile = nil
    }
    func clearVisibleData() {
        generation = UUID(); clearCircleData()
        for url in temporaryFiles { try? FileManager.default.removeItem(at: url) }; temporaryFiles = []
    }
    private func token() async throws -> String {
        guard let session else { throw DemoError.invalid("Sign in first.") }
        if session.expires_at > Date().timeIntervalSince1970 + 60 { return session.access_token }
        let expected = sessionEpoch
        if let refreshTask {
            let refreshed = try await refreshTask.value
            guard sessionEpoch == expected else { throw CancellationError() }
            return refreshed.access_token
        }
        let task = Task { () throws -> CloudSession in
            let data = try await request("auth/v1/token?grant_type=refresh_token", method: "POST", body: ["refresh_token": session.refresh_token], authenticated: false)
            return try JSONDecoder().decode(CloudSession.self, from: data)
        }
        refreshTask = task
        defer { if sessionEpoch == expected { refreshTask = nil } }
        let updated = try await task.value
        guard sessionEpoch == expected, let config else { throw CancellationError() }
        try SessionKeychain.save(updated, config.url.absoluteString); self.session = updated
        return updated.access_token
    }
    private func request(_ path: String, method: String = "GET", body: Any? = nil, authenticated: Bool = true,
                         bytes: Data? = nil, mime: String = "application/json", representation: Bool = false,
                         conflictResolution: String? = nil) async throws -> Data {
        guard let config, let url = URL(string: path, relativeTo: config.url.appendingPathComponent("/")) else { throw DemoError.invalid("Configure a new backend first.") }
        let expected = sessionEpoch
        var request = URLRequest(url: url); request.httpMethod = method; request.timeoutInterval = 30
        request.setValue(config.key, forHTTPHeaderField: "apikey")
        if authenticated {
            let credential = try await token()
            guard sessionEpoch == expected else { throw CancellationError() }
            request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(mime, forHTTPHeaderField: "Content-Type")
        let returnPreference = representation ? "return=representation" : "return=minimal"
        request.setValue(conflictResolution.map { "resolution=\($0)," + returnPreference } ?? returnPreference, forHTTPHeaderField: "Prefer")
        request.httpBody = try body.map { try JSONSerialization.data(withJSONObject: $0) } ?? bytes
        let (data, response) = try await network.data(for: request)
        guard !authenticated || sessionEpoch == expected else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            let details = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if path == "rest/v1/rpc/invite_member", config.isHostedDemo,
               (details?["message"] as? String)?.contains("demo_invites_require_existing_account") == true {
                throw DemoError.invalid("That demo username was not found. Ask the recipient to sign up, then check their username.")
            }
            if ["create_invite_code", "accept_invite_code", "set_member_details"].contains(where: { path.hasSuffix("rpc/" + $0) }),
               (details?["code"] as? String) == "PGRST202" {
                throw DemoError.invalid("Care-team codes need a server update. Apply the latest Supabase migration, then try again.")
            }
            throw DemoError.invalid((details?["message"] as? String) ?? (details?["msg"] as? String) ?? (details?["error_description"] as? String) ?? "The backend request failed. Refresh access or sign in again.")
        }
        return data
    }
    private func rpc(_ name: String, _ body: [String: Any]) async throws -> Data { try await request("rest/v1/rpc/" + name, method: "POST", body: body) }
    func signIn(email: String, password: String) async throws {
        let address = config?.isHostedDemo == true ? try DemoAccount.email(for: email) : email
        try await authenticate(email: address, password: password, newRole: nil)
    }
    func signUp(email: String, password: String, role: DemoRole) async throws {
        guard session == nil else { throw DemoError.invalid("Sign out before switching accounts.") }
        guard let config else { throw DemoError.invalid("Configure a new backend first.") }
        // Check Keychain before a signup can create an account on the server.
        try SessionKeychain.checkAvailability(config.url.absoluteString)
        if config.isHostedDemo {
            let expected = sessionEpoch
            let address = try DemoAccount.email(for: email)
            _ = try await request("functions/v1/demo-signup", method: "POST", body: [
                "username": DemoAccount.username(for: address), "password": password, "role": role.rawValue
            ], authenticated: false)
            guard sessionEpoch == expected else { throw CancellationError() }
            try await authenticate(email: address, password: password, newRole: nil)
        } else {
            try await authenticate(email: email, password: password, newRole: role)
        }
    }
    private func authenticate(email: String, password: String, newRole: DemoRole?) async throws {
        guard session == nil else { throw DemoError.invalid("Sign out before switching accounts.") }
        sessionEpoch = UUID()
        let expected = sessionEpoch
        clearVisibleData(); circles = []; circleID = nil
        var body: [String: Any] = ["email": email, "password": password]
        if let newRole { body["data"] = ["steady_role": newRole.rawValue] }
        let data = try await request(newRole == nil ? "auth/v1/token?grant_type=password" : "auth/v1/signup",
                                     method: "POST", body: body, authenticated: false)
        guard sessionEpoch == expected, let config else { throw CancellationError() }
        let value: CloudSession
        do {
            value = try JSONDecoder().decode(CloudSession.self, from: data)
        } catch {
            guard newRole != nil, (try? JSONDecoder().decode(CloudUser.self, from: data)) != nil else { throw error }
            message = "Confirm your email, then sign in with the same address."
            return
        }
        try SessionKeychain.save(value, config.url.absoluteString)
        session = value
        try await loadCircles()
    }
    func saveProfileRole(_ role: DemoRole) async throws {
        let expected = sessionEpoch
        let data = try await request("auth/v1/user", method: "PUT", body: ["data": ["steady_role": role.rawValue]])
        let user = try JSONDecoder().decode(CloudUser.self, from: data)
        guard sessionEpoch == expected, var current = session, current.user.id == user.id, let config else {
            throw CancellationError()
        }
        current.user = user
        try SessionKeychain.save(current, config.url.absoluteString)
        session = current
    }
    func loadSurvivorProfile() async throws -> SurvivorProfile? {
        guard let owner = session?.user.id else { throw CancellationError() }
        let expected = sessionEpoch
        let data = try await request("rest/v1/survivor_profiles?user_id=eq.\(owner.uuidString)&select=display_name,injury_date,injury_description,injury_notes,symptoms")
        guard sessionEpoch == expected else { throw CancellationError() }
        return try JSONDecoder().decode([SurvivorProfile].self, from: data).first
    }
    func saveSurvivorProfile(_ profile: SurvivorProfile) async throws {
        guard let owner = session?.user.id else { throw CancellationError() }
        let expected = sessionEpoch
        let symptoms = try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile.symptoms))
        let body: [String: Any] = [
            "user_id": owner.uuidString,
            "display_name": profile.display_name,
            "injury_date": profile.injury_date as Any? ?? NSNull(),
            "injury_description": profile.injury_description,
            "injury_notes": profile.injury_notes,
            "symptoms": symptoms
        ]
        _ = try await request("rest/v1/survivor_profiles?on_conflict=user_id", method: "POST", body: body, conflictResolution: "merge-duplicates")
        guard sessionEpoch == expected else { throw CancellationError() }
    }
    func loadActivities() async throws -> [ActivityEntry] {
        let path = try ownActivityPath()
        let expected = sessionEpoch
        var activities: [ActivityEntry] = []
        var seen = Set<UUID>()
        let pageSize = 200
        var offset = 0
        while true {
            let data = try await request(path + "&order=started_at.desc,id.desc&limit=\(pageSize)&offset=\(offset)")
            guard sessionEpoch == expected else { throw CancellationError() }
            let page = try decodeActivities(data)
            activities.append(contentsOf: page.filter { seen.insert($0.id).inserted })
            if page.count < pageSize { return activities }
            offset += page.count
        }
    }
    private func decodeActivities(_ data: Data) throws -> [ActivityEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { value in
            let container = try value.singleValueContainer()
            let text = try container.decode(String.self)
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: text) { return date }
            format.formatOptions = [.withInternetDateTime]
            if let date = format.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid activity start time")
        }
        return try decoder.decode([ActivityEntry].self, from: data)
    }
    func saveActivity(_ entry: ActivityEntry, editing: Bool) async throws {
        try entry.validate()
        let path = try ownActivityPath(id: entry.id)
        let expected = sessionEpoch
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(entry)
        guard var values = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DemoError.missing }
        if editing {
            values.removeValue(forKey: "id")
            let result = try await request(path, method: "PATCH", body: values, representation: true)
            guard sessionEpoch == expected else { throw CancellationError() }
            guard try !decodeActivities(result).isEmpty else { throw DemoError.missing }
        } else {
            values["user_id"] = session?.user.id.uuidString
            _ = try await request("rest/v1/activity_logs?on_conflict=id", method: "POST", body: values, conflictResolution: "ignore-duplicates")
            guard sessionEpoch == expected else { throw CancellationError() }
            let result = try await request(path)
            guard sessionEpoch == expected else { throw CancellationError() }
            guard let saved = try decodeActivities(result).first else { throw DemoError.missing }
            guard saved.activity == entry.activity, saved.durationMinutes == entry.durationMinutes,
                  saved.fatigue == entry.fatigue, saved.symptoms == entry.symptoms,
                  abs(saved.startedAt.timeIntervalSince(entry.startedAt)) < 1 else {
                throw DemoError.invalid("This activity is already saved. Open it from your activity log to make changes.")
            }
        }
    }
    func deleteActivity(_ id: UUID) async throws {
        let path = try ownActivityPath(id: id)
        let expected = sessionEpoch
        _ = try await request(path, method: "DELETE")
        guard sessionEpoch == expected else { throw CancellationError() }
    }
    private func ownActivityPath(id: UUID? = nil) throws -> String {
        guard let user = session?.user.id else { throw CancellationError() }
        let path = "rest/v1/activity_logs?user_id=eq.\(user.uuidString)"
        return id.map { path + "&id=eq.\($0.uuidString)" } ?? path
    }
    func signOut() async {
        guard !signingOut else { return }
        signingOut = true
        defer { signingOut = false }
        do {
            _ = await pushUpload?.result
            if let user = session?.user.id {
                let key = pushTokenKey(for: user)
                for token in UserDefaults.standard.stringArray(forKey: key) ?? [] {
                    _ = try await request("rest/v1/device_tokens?user_id=eq.\(user.uuidString)&token=eq.\(token)", method: "DELETE")
                }
                UserDefaults.standard.removeObject(forKey: key)
            }
            if let config { try SessionKeychain.remove(config.url.absoluteString) }
        }
        catch { message = error.localizedDescription; return }
        sessionEpoch = UUID()
        let credential = session?.access_token
        clearVisibleData(); refreshTask?.cancel(); refreshTask = nil; session = nil; circles = []; circleID = nil
        message = nil
        if let credential, let config, let url = URL(string: "auth/v1/logout?scope=local", relativeTo: config.url.appendingPathComponent("/")) {
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue(config.key, forHTTPHeaderField: "apikey")
            request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
            _ = try? await network.data(for: request)
        }
    }
    private var circleSelectionKey: String? {
        guard let config, let user = session?.user.id else { return nil }
        return "steady.selectedCircle.\(config.url.absoluteString).\(user.uuidString)"
    }

    func selectCircle(_ id: UUID) {
        guard circles.contains(where: { $0.id == id }) else { return }
        setSelectedCircle(id)
    }

    private func setSelectedCircle(_ id: UUID?) {
        if circleID != id {
            clearVisibleData()
            circleID = id
        }
        if let key = circleSelectionKey { preferences.set(id?.uuidString, forKey: key) }
    }

    func loadCircles(selecting preferredCircle: UUID? = nil) async throws {
        let expected = sessionEpoch
        do {
            let data = try await request("rest/v1/circles?select=id,name,owner_id&order=created_at.asc,id.asc")
            guard sessionEpoch == expected, let user = session?.user.id else { throw CancellationError() }
            circles = try JSONDecoder().decode([CloudCircle].self, from: data)
            let saved = circleSelectionKey.flatMap { preferences.string(forKey: $0) }.flatMap(UUID.init(uuidString:))
            let selection = [preferredCircle, circleID, saved]
                .compactMap { $0 }
                .first { id in circles.contains(where: { $0.id == id }) }
            let owned = circles.first { $0.owner_id == user }?.id
            setSelectedCircle(selection ?? owned ?? circles.first?.id)
            try await refresh()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if sessionEpoch == expected { clearVisibleData(); circles = []; circleID = nil }
            // Keep the last selection in preferences so a successful retry can restore it.
            throw error
        }
    }

    private func loadRecords(circle id: UUID, generation expected: UUID) async throws -> [CloudRecord] {
        let pageSize = 200
        // A stable cursor keeps tied timestamps and concurrent inserts from shifting the next page.
        let path = "rest/v1/records?circle_id=eq.\(id.uuidString)&order=created_at.desc,id.desc&limit=\(pageSize)"
        var records: [CloudRecord] = []
        var nextPage = path
        while true {
            let data = try await request(nextPage)
            guard generation == expected, circleID == id else { throw CancellationError() }
            let page = try JSONDecoder().decode([CloudRecord].self, from: data)
            records.append(contentsOf: page)
            guard page.count == pageSize, let last = page.last else { return records }
            guard let timestamp = last.created_at.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                throw DemoError.invalid("Couldn’t read the date of an older journal entry.")
            }
            let older = "&or=(created_at.lt.\(timestamp),and(created_at.eq.\(timestamp),id.lt.\(last.id.uuidString)))"
            let next = path + older
            guard next != nextPage else { throw DemoError.invalid("Couldn’t load the next page of journal entries.") }
            nextPage = next
        }
    }

    func refresh() async throws {
        guard let id = circleID else { clearVisibleData(); return }
        generation = UUID(); let expected = generation
        do {
            let roleData = try await rpc("my_role", ["c": id.uuidString])
            let assigned = try JSONDecoder().decode(String?.self, from: roleData)
            let permissionData = try await rpc("my_permissions", ["c": id.uuidString])
            let newPermissions = try JSONDecoder().decode([CloudPermission].self, from: permissionData)
            let newRecords = try await loadRecords(circle: id, generation: expected)
            let checkData = try await request("rest/v1/check_ins?circle_id=eq.\(id.uuidString)&order=created_at.desc&limit=25")
            let newCheckIns = try JSONDecoder().decode([CloudCheckIn].self, from: checkData)
            var newSharedProfile: SharedSurvivorProfile?
            if let assigned, assigned != DemoRole.survivor.rawValue, let user = session?.user.id {
                let membership = try await request("rest/v1/circle_members?circle_id=eq.\(id.uuidString)&user_id=eq.\(user.uuidString)")
                if try JSONDecoder().decode([CloudMember].self, from: membership).first?.shares_survivor_profile == true {
                    let data = try await rpc("shared_survivor_profile", ["c": id.uuidString])
                    newSharedProfile = try JSONDecoder().decode([SharedSurvivorProfile].self, from: data).first
                }
            }
            // Older servers without the roster function just show no list.
            let newRoster: [CircleRosterEntry]
            do { newRoster = try JSONDecoder().decode([CircleRosterEntry].self, from: try await rpc("circle_roster", ["c": id.uuidString])) }
            catch is CancellationError { throw CancellationError() }
            catch { newRoster = [] }
            guard expected == generation, circleID == id else { return }
            roster = newRoster
            role = assigned; permissions = newPermissions; checkIns = newCheckIns
            var seen = Set<UUID>()
            let uniqueRecords = newRecords.filter { seen.insert($0.id).inserted }
            if records != uniqueRecords { records = uniqueRecords }
            sharedSurvivorProfile = newSharedProfile
            if assigned != "survivor" { grants = []; members = []; invitations = [] }
            if assigned == "survivor" {
                let grantData = try await request("rest/v1/circle_permissions?circle_id=eq.\(id.uuidString)&order=role,kind")
                let memberData = try await request("rest/v1/circle_members?circle_id=eq.\(id.uuidString)")
                let baseColumns = "id,recipient_email,recipient_user_id,role,expires_at,accepted_at,revoked_at"
                let inviteQuery = "&circle_id=eq.\(id.uuidString)&order=accepted_at.desc.nullslast"
                // Ask for the care-team columns; a server without that migration yet gets the old query.
                let inviteData: Data
                do {
                    inviteData = try await request("rest/v1/circle_invitations?select=\(baseColumns),recipient_name,recipient_details,is_code" + inviteQuery)
                } catch is CancellationError { throw CancellationError() }
                catch { inviteData = try await request("rest/v1/circle_invitations?select=\(baseColumns)" + inviteQuery) }
                guard expected == generation, circleID == id else { return }
                grants = try JSONDecoder().decode([RoleGrant].self, from: grantData)
                members = try JSONDecoder().decode([CloudMember].self, from: memberData)
                invitations = try JSONDecoder().decode([CloudInvitation].self, from: inviteData)
            }
        } catch { if expected == generation { clearVisibleData() }; throw error }
    }
    func can(_ kind: RecordKind, _ action: DemoAction) -> Bool { permissions.first { $0.kind == kind.rawValue }?.allows(action) == true }
    func createCircle() async throws {
        let data = try await rpc("create_circle", ["n": "My Steady circle"])
        try await loadCircles(selecting: JSONDecoder().decode(UUID.self, from: data))
    }
    func invite(email: String, role: String) async throws -> String {
        guard let id = circleID else { throw DemoError.missing }
        let address = config?.isHostedDemo == true ? try DemoAccount.email(for: email) : email
        let data = try await rpc("invite_member", ["c": id.uuidString, "email": address, "r": role])
        return try JSONDecoder().decode(String.self, from: data)
    }
    /// Returns a short code such as "K7QF-29MD" for a caregiver or clinician.
    func createInviteCode(role: String, name: String, details: String) async throws -> String {
        guard let id = circleID else { throw DemoError.missing }
        let data = try await rpc("create_invite_code", ["c": id.uuidString, "r": role, "name": name, "details": details])
        return try JSONDecoder().decode(String.self, from: data)
    }
    func acceptInviteCode(_ code: String) async throws {
        let data = try await rpc("accept_invite_code", ["code": InviteCode.normalized(code)])
        // The server answers null (not an error) for a wrong, used or expired code, so the guess is counted.
        guard let circle = try JSONDecoder().decode(UUID?.self, from: data) else {
            throw DemoError.invalid("That code is wrong, used or expired. Check it with your survivor.")
        }
        try await loadCircles(selecting: circle)
    }
    func setMemberDetails(_ member: UUID, name: String, details: String) async throws {
        guard let circle = circleID else { throw DemoError.missing }
        _ = try await rpc("set_member_details", ["c": circle.uuidString, "member": member.uuidString, "name": name, "details": details])
        try await refresh()
    }
    func accept(_ token: String) async throws {
        let data = try await rpc("accept_invite", ["token": token])
        try await loadCircles(selecting: JSONDecoder().decode(UUID.self, from: data))
    }
    func revoke(_ id: UUID) async throws { _ = try await rpc("revoke_invite", ["i": id.uuidString]); try await refresh() }
    func removeMember(_ id: UUID) async throws {
        guard let circle = circleID else { throw DemoError.missing }
        _ = try await request("rest/v1/circle_members?circle_id=eq.\(circle.uuidString)&user_id=eq.\(id.uuidString)", method: "DELETE"); try await refresh()
    }
    func setProfileSharing(for member: UUID, enabled: Bool) async throws {
        guard let circle = circleID else { throw DemoError.missing }
        let expected = sessionEpoch
        let data = try await request("rest/v1/circle_members?circle_id=eq.\(circle.uuidString)&user_id=eq.\(member.uuidString)",
                                     method: "PATCH", body: ["shares_survivor_profile": enabled], representation: true)
        guard sessionEpoch == expected, circleID == circle else { return }
        guard try JSONDecoder().decode([CloudMember].self, from: data).first?.shares_survivor_profile == enabled else {
            throw DemoError.invalid("Couldn’t update profile sharing. Refresh shared data and try again.")
        }
        try await refresh()
    }
    func setGrant(_ grant: RoleGrant, action: DemoAction, value: Bool) async throws {
        guard let id = circleID else { throw DemoError.missing }
        _ = try await request("rest/v1/circle_permissions?circle_id=eq.\(id.uuidString)&role=eq.\(grant.role)&kind=eq.\(grant.kind)", method: "PATCH", body: ["can_" + action.rawValue: value]); try await refresh()
    }
    func save(kind: RecordKind, existing: CloudRecord?, title: String, body: String, severity: Int?) async throws {
        guard let id = circleID, let session else { throw DemoError.missing }
        let expected = sessionEpoch
        var values: [String: Any] = ["title": title, "body": body, "severity": severity.map { $0 as Any } ?? NSNull()]
        if let existing {
            let result = try await request("rest/v1/records?id=eq.\(existing.id.uuidString)&circle_id=eq.\(id.uuidString)", method: "PATCH", body: values, representation: true)
            guard try !JSONDecoder().decode([CloudRecord].self, from: result).isEmpty else { throw DemoError.denied }
        } else {
            values["circle_id"] = id.uuidString; values["author_id"] = session.user.id.uuidString; values["kind"] = kind.rawValue
            // Minimal response is essential for add-without-read: RETURNING would require SELECT.
            _ = try await request("rest/v1/records", method: "POST", body: values)
        }
        guard sessionEpoch == expected else { throw CancellationError() }
        // The write has succeeded; a failed refresh must not invite a duplicate save.
        do { try await refresh() }
        catch is CancellationError { }
        catch {
            if sessionEpoch == expected && circleID == id {
                message = "Entry saved. Shared information couldn’t be refreshed."
            }
        }
        guard sessionEpoch == expected else { throw CancellationError() }
    }
    func delete(_ record: CloudRecord) async throws {
        if let path = record.file_path {
            _ = try await request("storage/v1/object/steady-fictional", method: "DELETE", body: ["prefixes": [path]])
        }
        let result = try await request("rest/v1/records?id=eq.\(record.id.uuidString)", method: "DELETE", representation: true)
        guard try !JSONDecoder().decode([CloudRecord].self, from: result).isEmpty else { throw DemoError.denied }
        try await refresh()
    }
    func checkIn() async throws {
        guard let id = circleID, let session else { throw DemoError.missing }
        _ = try await request("rest/v1/check_ins", method: "POST", body: ["circle_id": id.uuidString, "sender_id": session.user.id.uuidString, "category": "general", "body": "Your caregiver is thinking of you. How are you doing? You can log how you feel or take a quiet break."])
        try await refresh() // The send button animates success; no alert.
    }
    private func pushTokenKey(for user: UUID) -> String {
        "steady.apns.\(config?.url.absoluteString ?? "").\(user.uuidString)"
    }

    func registerDeviceToken(_ hexToken: String) async throws {
        guard !signingOut, let user = session?.user, user.profileRole == .survivor else { return }
        guard !hexToken.isEmpty, hexToken.allSatisfy(\.isHexDigit) else { return }
        #if STEADY_APNS_PRODUCTION
        let environment = "production"
        #else
        let environment = "sandbox"
        #endif

        let previous = pushUpload
        let upload = Task {
            _ = await previous?.result
            guard !signingOut, session?.user.id == user.id else { return }
            // Remember attempted registrations so sign-out also removes a token
            // when the server committed the upload but the response was lost.
            let key = pushTokenKey(for: user.id)
            let tokens = Set(UserDefaults.standard.stringArray(forKey: key) ?? []).union([hexToken])
            UserDefaults.standard.set(Array(tokens), forKey: key)
            _ = try await request("rest/v1/device_tokens?on_conflict=user_id,token", method: "POST",
                                  body: ["user_id": user.id.uuidString, "token": hexToken, "platform": "ios",
                                         "environment": environment, "updated_at": Date().formatted(.iso8601)],
                                  conflictResolution: "merge-duplicates")
        }
        pushUpload = upload
        try await upload.value
    }

    func requestSymptomBreak() async throws {
        guard let id = circleID, let session else { throw DemoError.missing }
        _ = try await request("rest/v1/check_ins", method: "POST", body: ["circle_id": id.uuidString, "sender_id": session.user.id.uuidString, "category": "symptom_break", "body": "A caregiver noticed a possible symptom and suggests taking a break."])
        try await refresh() // The send button animates success; no alert.
    }
    func upload(_ source: URL, displayName: String? = nil) async throws {
        guard let id = circleID, let session, can(.attachments, .add) else { throw DemoError.denied }
        let accessing = source.startAccessingSecurityScopedResource(); defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let ext = source.pathExtension.lowercased()
        guard ["png", "jpg", "jpeg", "pdf"].contains(ext) else { throw DemoError.invalid("Choose a PNG, JPEG or PDF.") }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size <= 15 * 1024 * 1024 else { throw DemoError.invalid("Choose a file below 15 MB.") }
        let data = try Data(contentsOf: source)
        let mime = ext == "pdf" ? "application/pdf" : ext == "png" ? "image/png" : "image/jpeg"
        let path = id.uuidString.lowercased() + "/" + UUID().uuidString.lowercased() + "." + ext
        _ = try await request("storage/v1/object/steady-fictional/" + path, method: "POST", bytes: data, mime: mime)
        let filename = displayName ?? source.lastPathComponent
        let title = String((filename as NSString).deletingPathExtension.prefix(100))
        do {
            _ = try await request("rest/v1/records", method: "POST", body: ["circle_id": id.uuidString, "kind": "attachments", "author_id": session.user.id.uuidString,
                "title": title, "body": "", "file_path": path, "file_name": filename])
        } catch {
            // Add-only users may not delete an orphan; report it rather than claiming cleanup.
            throw DemoError.invalid("The file uploaded but its entry could not be saved. The survivor must remove orphan path \(path) using Storage administration. \(error.localizedDescription)")
        }
        try await refresh()
    }
    func preview(_ record: CloudRecord) async throws -> URL {
        guard let path = record.file_path else { throw DemoError.missing }
        let expected = generation
        let data = try await request("storage/v1/object/authenticated/steady-fictional/" + path)
        guard generation == expected else { throw CancellationError() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + (path as NSString).pathExtension)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen]); temporaryFiles.append(url); return url
    }
}
