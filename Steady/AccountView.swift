import SwiftUI
import SteadyCore
import UniformTypeIdentifiers

struct AccountView: View {
    let openDemo: () -> Void
    @StateObject private var client = CloudClient()
    @ObservedObject private var push = PushRegistrar.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var email = ""
    @State private var password = ""
    @State private var creating = false
    @State private var profileRole: DemoRole?
    @State private var busy = false
    @State private var sharedRefreshError = false
    @State private var sharedLastChecked: Date?
    @State private var newSharedRecordIDs: Set<UUID> = []
    @State private var addingCareTeamMember = false
    @State private var ownProfile: SurvivorProfile?
    @State private var promptState = TodayPromptState()
    @State private var promptEditor: PromptEditor?
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @State private var tabs = TabHistory<WorkspaceTab>(.today, home: .today)
    @State private var kind: RecordKind = .symptoms
    @State private var editor = false
    @State private var editing: CloudRecord?
    @State private var preview: FilePreview?
    @State private var importing = false
    @State private var deleting: CloudRecord?
    @State private var inviteEmail = ""
    @State private var inviteRole: DemoRole = .caregiver
    @State private var invitationToken = ""
    @State private var acceptToken = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var codeRole: DemoRole = .caregiver
    @State private var codeName = ""
    @State private var codeDetail = ""
    @State private var codeDetailOther = ""
    @State private var createdCode = ""
    @State private var createdCodeFor = ""
    @State private var createdCodeRole: DemoRole = .caregiver
    @State private var joiningAnotherCircle = false
    @State private var profileEditor: ProfileEditor?
    @State private var setupErrorFor: UUID?
    @State private var setupRetry = UUID()
    private var hostedDemo: Bool { client.config?.isHostedDemo == true }
    private var accountRole: DemoRole? { client.session?.user.profileRole }
    private struct PromptEditor: Identifiable {
        let id: UUID
        let userID: UUID
        let circleID: UUID
    }

    private struct ProfileEditor: Identifiable {
        let id: UUID
        let profile: SurvivorProfile?
    }
    private struct SetupCheck: Equatable {
        let userID: UUID?
        let role: DemoRole?
        let retry: UUID
    }
    private enum WorkspaceTab: Hashable { case home, today, journal, files, circle }

    var body: some View {
        Group {
            if client.config != nil, client.session != nil, let accountRole {
                workspaceTabs(accountRole)
            } else {
                NavigationStack {
                    Form {
                        if client.config == nil { setupSection }
                        else if client.session == nil { signInSection }
                        else { accountSection }
                        if client.session == nil {
                            Section {
                                Button("Demo settings", action: openDemo)
                                    .disabled(busy)
                                    .accessibilityIdentifier("openDemoSettings")
                            }
                        } else {
                            signOutSection
                        }
                    }
                    .navigationTitle("Steady").navigationBarTitleDisplayMode(.inline)
                }
            }
        }
                .sheet(isPresented: $editor) { CloudEditor(client: client, kind: kind, existing: nil) }
                .sheet(item: $promptEditor) { prompt in
                    CloudEditor(client: client, kind: .symptoms, existing: nil) {
                        guard client.session?.user.id == prompt.userID, client.circleID == prompt.circleID else { return }
                        updatePromptState { $0.resolve(prompt.id) }
                    }
                }
                .sheet(item: $editing) { CloudEditor(client: client, kind: RecordKind(rawValue: $0.kind) ?? .notes, existing: $0) }
                .sheet(item: $preview) { item in
                    FilePreviewView(url: item.url, title: "File preview") { preview = nil }
                }
                .sheet(isPresented: $joiningAnotherCircle) {
                    NavigationStack {
                        Form { joinSection }
                            .navigationTitle("Join a circle")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Cancel") { joiningAnotherCircle = false }
                                }
                            }
                    }
                }
                .sheet(item: $profileEditor) { editor in
                    SurvivorProfileView(profile: editor.profile) { profile in
                        guard client.session?.user.id == editor.id else { throw CancellationError() }
                        try await client.saveSurvivorProfile(profile)
                        ownProfile = profile
                    }
                }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.png,.jpeg,.pdf], allowsMultipleSelection: false) { result in
                    Task { await perform { if let file = try result.get().first { try await client.upload(file) } } }
                }
                .confirmationDialog("Delete this shared entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                    Button("Delete shared entry", role: .destructive) {
                        guard let record = deleting else { return }; deleting = nil
                        Task { await perform { try await client.delete(record) } }
                    }
                }
                .onChange(of: scenePhase) { _, value in
                    if value != .active { preview = nil; client.clearVisibleData() }
                    else if client.session != nil {
                        Task { await refreshSharedWorkspace() }
                        if accountRole == .survivor {
                            Task { await push.requestAuthorizationAndRegister() }
                        }
                    }
                }
                .onChange(of: client.can(.attachments, .read)) { _, allowed in if !allowed { preview = nil } }
                .onChange(of: client.circleID) { _, _ in
                    editing = nil; editor = false; promptEditor = nil; preview = nil; invitationToken = ""; inviteEmail = ""; createdCode = ""
                    addingCareTeamMember = false
                    codeName = ""; codeDetail = ""; codeDetailOther = ""
                    newSharedRecordIDs = []
                }
                .onChange(of: accountRole, initial: true) { _, role in
                    kind = role?.initialJournalKind ?? .symptoms
                    resetWorkspaceTabs(for: role)
                }
                .onChange(of: push.registration) { _, registration in
                    guard accountRole == .survivor, let registration,
                          let userID = client.session?.user.id else { return }
                    Task {
                        guard client.session?.user.id == userID else { return }
                        do { try await client.registerDeviceToken(registration.token) }
                        catch is CancellationError { }
                        catch { PushRegistrar.logger.error("Could not upload the APNs device token") }
                    }
                }
        .id(client.session?.user.id)
        .onChange(of: client.session?.user.id, initial: true) { _, userID in
            editing = nil; editor = false; promptEditor = nil; preview = nil; deleting = nil; importing = false
            promptState = userID.map(loadPromptState) ?? TodayPromptState()
            joiningAnotherCircle = false; acceptToken = ""; inviteEmail = ""; invitationToken = ""; createdCode = ""
            inviteRole = .caregiver
            profileRole = nil
            ownProfile = nil
            sharedRefreshError = false; sharedLastChecked = nil; newSharedRecordIDs = []
            addingCareTeamMember = false
            codeName = ""; codeDetail = ""; codeDetailOther = ""
            resetWorkspaceTabs(for: accountRole)
            if profileEditor?.id != userID { profileEditor = nil }
            if setupErrorFor != userID { setupErrorFor = nil }
        }
        .task(id: client.session?.user.id) {
            if accountRole == .survivor { await push.requestAuthorizationAndRegister() }
        }
        .task(id: SetupCheck(userID: client.session?.user.id, role: client.session?.user.profileRole, retry: setupRetry)) {
            guard client.session?.user.profileRole == .survivor, let id = client.session?.user.id else { return }
            do {
                let profile = try await client.loadSurvivorProfile()
                guard !Task.isCancelled, client.session?.user.id == id else { return }
                setupErrorFor = nil
                ownProfile = profile
                if profile == nil && profileEditor == nil { profileEditor = ProfileEditor(id: id, profile: nil) }
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, client.session?.user.id == id else { return }
                setupErrorFor = id
            }
        }
        .task {
            if client.session != nil {
                await refreshSharedWorkspace()
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                if scenePhase == .active, client.session != nil, !busy {
                    await refreshSharedWorkspace()
                }
            }
        }
        .onDisappear { preview = nil; client.clearVisibleData() }
        .alert("Account update", isPresented: Binding(get: { client.message != nil }, set: { if !$0 { client.message = nil } })) { Button("OK") { client.message = nil } } message: { Text(client.message ?? "") }
    }
    // MARK: Signed-in tabs

    private func workspaceTabs(_ accountRole: DemoRole) -> some View {
        TabView(selection: Binding(get: { tabs.current }, set: { tabs.select($0) })) {
            if accountRole == .survivor {
                survivorHome
                    .tabItem { Label("Home", systemImage: "house") }.tag(WorkspaceTab.home)
            }
            todayTab(accountRole)
                .tabItem { Label("Today", systemImage: "sun.max") }.tag(WorkspaceTab.today)
            workspaceTab("Journal") {
                if sharedRefreshError {
                    Section {
                        Text("Couldn’t refresh shared information. Try again when you’re connected.")
                        Button("Retry refresh") { Task { await refreshSharedWorkspace() } }.disabled(busy)
                    }
                }
                if client.circleID != nil { recordsSection(journalKind, files: false) }
                else if !sharedRefreshError {
                    if busy && sharedLastChecked == nil {
                        Section { ProgressView("Loading shared journal") }
                    } else {
                        noCircleSection
                    }
                }
                if let sharedLastChecked, !sharedRefreshError {
                    Section {
                        Text("Last checked: \(sharedLastChecked.formatted(date: .omitted, time: .shortened))")
                            .font(.footnote).foregroundStyle(Palette.secondaryText)
                    }
                }
            }
                .tabItem { Label("Journal", systemImage: "book.closed") }.tag(WorkspaceTab.journal)
            workspaceTab("Files") {
                if client.circleID != nil { recordsSection(.attachments, files: true) } else { noCircleSection }
            }
                .tabItem { Label("Files", systemImage: "folder") }.tag(WorkspaceTab.files)
            workspaceTab("Care circle") { circleTab(accountRole) }
                .tabItem { Label("Circle", systemImage: "person.3") }.tag(WorkspaceTab.circle)
        }
    }

    private func resetWorkspaceTabs(for role: DemoRole?) {
        let landing: WorkspaceTab = role == .survivor ? .home : .today
        tabs.reset(landing, home: landing)
    }

    private var survivorHome: some View {
        NavigationStack {
            accountMenu(ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(welcomeTitle).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                        Text("Steady is a place to notice how you feel and find support at your own pace.")
                            .foregroundStyle(Palette.secondaryText)
                    }
                    if setupErrorFor == client.session?.user.id, setupErrorFor != nil {
                        Card {
                            Text("Couldn’t check your survivor setup.")
                            Button("Retry setup") { setupErrorFor = nil; setupRetry = UUID() }
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        homeAction(now: context.date)
                    }
                    recoverySummary
                    Card {
                        Text("Find support").font(.headline).accessibilityAddTraits(.isHeader)
                        Button("My Circle") { tabs.select(.circle) }.frame(minHeight: 44)
                        Button("Survivor profile", action: openSurvivorProfile).frame(minHeight: 44).disabled(busy)
                    }
                }
                .frame(maxWidth: 580)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .modifier(ReadingScrollSurface())
            .background(Palette.background)
            .navigationTitle("Home").navigationBarTitleDisplayMode(.inline)
            .tabBackButton(tabs.canGoBack) { tabs.goBack() }
            .refreshable { await refreshSharedWorkspace() })
        }
    }

    private func homeAction(now: Date) -> some View {
        Card {
            Text("One thing for now").font(.headline).accessibilityAddTraits(.isHeader)
            if !visiblePrompts(now: now).isEmpty {
                Text("There’s a caregiver prompt ready for you.")
                Button("See today’s prompt") { tabs.select(.today) }.buttonStyle(PrimaryButtonStyle())
            } else if client.can(.symptoms, .add) {
                Text("A short note can help you remember what you noticed.")
                Button("Log how I feel") { kind = .symptoms; editor = true }
                    .buttonStyle(PrimaryButtonStyle()).disabled(busy)
            } else {
                Text("See your check-ins, reminders and activities for today.")
                Button("Open Today") { tabs.select(.today) }.buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private var welcomeTitle: String {
        let name = ownProfile?.display_name.split(whereSeparator: \.isWhitespace).first
        return name.map { "Welcome, \($0)" } ?? "Welcome to Steady"
    }

    private var recoverySummary: some View {
        let authored = client.records.filter {
            $0.kind == RecordKind.symptoms.rawValue && $0.author_id == client.session?.user.id
        }
        let recent = Array(authored.prefix(3))
        return Card {
            Text("Your recovery journal").font(.headline).accessibilityAddTraits(.isHeader)
            if sharedRefreshError {
                Text("Your latest entries couldn’t be checked.").foregroundStyle(Palette.secondaryText)
            } else if busy && sharedLastChecked == nil && recent.isEmpty {
                ProgressView("Checking for recent entries")
            } else if recent.isEmpty {
                Text("There are no recent symptom entries to show. As you add notes, you may start to notice patterns over time.")
                    .foregroundStyle(Palette.secondaryText)
            } else {
                ForEach(recent) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title).font(.subheadline.weight(.semibold))
                        if let date = CloudDate.parse(entry.created_at) {
                            Text(date.formatted(date: .abbreviated, time: .omitted))
                                .font(.footnote).foregroundStyle(Palette.secondaryText)
                        }
                        if let severity = entry.severity, (1...5).contains(severity) {
                            Text("Reported intensity: \(severity) of 5")
                                .font(.footnote).foregroundStyle(Palette.secondaryText)
                        }
                    }.accessibilityElement(children: .combine)
                }
                Text("These are your own observations. Every day can look a little different.")
                    .font(.footnote).foregroundStyle(Palette.secondaryText)
                Button("Open symptom history") { kind = .symptoms; tabs.select(.journal) }.frame(minHeight: 44)
            }
        }.privacySensitive()
    }

    private func openSurvivorProfile() {
        Task {
            await perform {
                guard let id = client.session?.user.id else { return }
                let profile = try await client.loadSurvivorProfile()
                guard client.session?.user.id == id else { return }
                setupErrorFor = nil
                ownProfile = profile
                profileEditor = ProfileEditor(id: id, profile: profile)
            }
        }
    }

    private func workspaceTab<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            accountMenu(Form { content() }
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .tabBackButton(tabs.canGoBack) { tabs.goBack() }
                .refreshable { await refreshSharedWorkspace() })
        }
    }

    private func accountMenu<V: View>(_ view: V) -> some View {
        view
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("Account", systemImage: "person.crop.circle") {
                            Text(accountLabel(client.session?.user.email ?? "Signed in"))
                            Button("Sign out", role: .destructive) {
                                email = ""; password = ""; creating = false
                                Task { await client.signOut() }
                            }
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("accountMenu")
                    }
                }
    }

    /// The Journal tab never shows files; those have their own tab.
    private var journalKind: RecordKind { kind == .attachments ? .symptoms : kind }

    @ViewBuilder private var controlTab: some View {
        if client.circleID == nil {
            noCircleSection
        } else if client.role == "survivor" {
            invitationsSection
            membersSection
            accessSection
        } else {
            Section { Text("Only the survivor who owns this circle can change sharing.").foregroundStyle(Palette.secondaryText) }
        }
    }

    /// Same cards as the demo Today screen, backed by the signed-in account.
    private func todayTab(_ role: DemoRole) -> some View {
        NavigationStack {
            accountMenu(ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(role == .survivor ? "Today at your pace" : "A little awareness. At your pace.")
                        .font(.largeTitle.bold())
                        .minimumScaleFactor(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    Text(role == .survivor ? "Check-ins, reminders and activities for your day." : "Notice how you feel and leave a useful note for your circle.")
                        .foregroundStyle(Palette.secondaryText)
                    if let setupErrorFor, setupErrorFor == client.session?.user.id {
                        Card {
                            Text("Couldn’t check your survivor setup. Try again when you’re connected.")
                            Button("Retry setup") { self.setupErrorFor = nil; setupRetry = UUID() }
                        }
                    }
                    // Prompts go at the top so the survivor notices them when they slide in.
                    if client.role == "caregiver" {
                        todayCheckIns
                    } else if role == .survivor {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            survivorPrompts(now: context.date)
                        }
                    }
                    roleCard(role)
                    if role == .survivor {
                        Card {
                            Label("How are you feeling?", systemImage: "face.smiling").font(.headline)
                            Text("Get 3 gentle reminders a day to rate how you feel, from 1 (extremely overwhelmed) to 5 (perfectly fine).")
                            NavigationLink { FeelingCheckInsView() } label: {
                                Text("Feeling check-ins").frame(maxWidth: .infinity)
                            }.buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("openFeelingCheckIns")
                        }
                    }
                    if role != .survivor { circleCard(role) }
                    if client.circleID != nil, let profile = client.sharedSurvivorProfile {
                        Card { SharedSurvivorProfileView(profile: profile) }
                    }
                    if role != .survivor {
                        Card {
                            Label("You decide what is shared", systemImage: "hand.raised").font(.headline)
                            Text("The survivor controls history access and contributions separately. A caregiver can add observations without seeing symptom history.")
                        }
                    }
                }
                .padding(20)
                .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.8), value: client.checkIns.map(\.id))
            }
            .modifier(ReadingScrollSurface())
            .background(Palette.background)
            .navigationTitle("Today").navigationBarTitleDisplayMode(.inline)
            .tabBackButton(tabs.canGoBack) { tabs.goBack() }
            .refreshable { await refreshSharedWorkspace() })
        }
    }

    private func roleCard(_ role: DemoRole) -> some View {
        Card {
            Label("\(role.title) view", systemImage: role.contribution.symbol).font(.headline)
            Text(todayDescription(role))
            if client.circleID != nil, client.can(role.contribution, .add) {
                Button(todayAddTitle(role)) { kind = role.contribution; editor = true }
                    .buttonStyle(PrimaryButtonStyle()).disabled(busy).accessibilityIdentifier("primaryAddButton")
            }
            if role == .survivor {
                if let userID = client.session?.user.id {
                    NavigationLink("Activity log") {
                        ActivityLogView(load: client.loadActivities, save: client.saveActivity, remove: client.deleteActivity)
                            .id(userID)
                    }
                }

                if let day = ownProfile?.injury_date.flatMap({ SurvivorProfile.dateFormat.date(from: $0) }) {
                    Text("Injury date: \(day.formatted(date: .long, time: .omitted))")
                        .foregroundStyle(Palette.secondaryText)
                        .accessibilityIdentifier("savedInjuryDate")
                }
            }
        }
    }

    @ViewBuilder private var todayCheckIns: some View {
        if client.role == "caregiver" {
            Card {
                Label("Check in with your survivor", systemImage: "bell").font(.headline)
                Text("They see it the next time their Steady app refreshes. This is support, not a diagnosis.")
                CheckInSendButton(kind: .checkIn) { await sendPrompt { try await client.checkIn() } }
                Divider()
                Text("Noticed a possible symptom? Send a supportive prompt to consider taking a break. This is not a diagnosis and does not predict overload.").font(.subheadline)
                CheckInSendButton(kind: .takeBreak) { await sendPrompt { try await client.requestSymptomBreak() } }
                ForEach(client.checkIns) { checkIn in
                    let kind = CheckInKind(category: checkIn.category)
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.sentTitle).font(.subheadline.weight(.semibold))
                            Text(checkIn.sentAt.map { "Sent \($0.formatted(.relative(presentation: .named)))" } ?? "Sent")
                                .font(.caption).foregroundStyle(Palette.secondaryText)
                        }
                    } icon: { Image(systemName: kind.symbol).foregroundStyle(kind.tint) }
                    .transition(.checkInArrival(reduceMotion: reduceMotion))
                    .accessibilityIdentifier("sentCheckIn")
                }
            }
        }
    }

    private func visiblePrompts(now: Date) -> [CloudCheckIn] {
        guard client.role == "survivor" else { return [] }
        var localCalendar = calendar
        localCalendar.timeZone = timeZone
        return promptState.visible(client.checkIns, now: now, calendar: localCalendar)
    }

    @ViewBuilder private func survivorPrompts(now: Date) -> some View {
        let prompts = visiblePrompts(now: now)
        if prompts.isEmpty {
            Card {
                Text("Caregiver prompts").font(.headline).accessibilityAddTraits(.isHeader)
                Text(sharedRefreshError ? "Couldn’t check for new prompts." : "No caregiver prompts for today.")
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        ForEach(prompts) { prompt in
            let type = CheckInKind(category: prompt.category)
            CheckInArrivalCard(kind: type, message: prompt.body, sentAt: prompt.sentAt, busy: busy,
                               primaryAction: type == .takeBreak || client.can(.symptoms, .add) ? {
                                   if type == .takeBreak {
                                       updatePromptState { $0.resolve(prompt.id) }
                                   } else if let user = client.session?.user.id, let circle = client.circleID {
                                       promptEditor = PromptEditor(id: prompt.id, userID: user, circleID: circle)
                                   }
                               } : nil,
                               snoozeMinutes: Int(TodayPromptState.breakSnooze / 60),
                               snoozeAction: type == .takeBreak ? {
                                   updatePromptState { $0.snooze(prompt.id, now: .now) }
                               } : nil,
                               onDismiss: { updatePromptState { $0.resolve(prompt.id) } })
                .privacySensitive()
                .transition(.checkInArrival(reduceMotion: reduceMotion))
        }
    }

    private func promptStateKey(_ user: UUID) -> String { "steady.todayPrompts.\(user.uuidString)" }

    private func loadPromptState(_ user: UUID) -> TodayPromptState {
        guard let data = UserDefaults.standard.data(forKey: promptStateKey(user)) else { return TodayPromptState() }
        return (try? JSONDecoder().decode(TodayPromptState.self, from: data)) ?? TodayPromptState()
    }

    private func updatePromptState(_ update: (inout TodayPromptState) -> Void) {
        guard let user = client.session?.user.id else { return }
        var next = promptState
        update(&next)
        guard let data = try? JSONEncoder().encode(next) else { return }
        UserDefaults.standard.set(data, forKey: promptStateKey(user))
        promptState = next
    }

    private func circleCard(_ role: DemoRole) -> some View {
        Card {
            Label("Your circle", systemImage: "person.3").font(.headline)
            if client.circles.isEmpty {
                Text(role == .survivor ? "Create your circle so your care team can join." : "Ask your survivor for a code, then join their circle.")
            } else {
                Picker("Circle", selection: Binding(get: { client.circleID }, set: { value in
                    preview = nil; invitationToken = ""; client.clearVisibleData(); client.circleID = value
                    Task { await perform { try await client.refresh() } }
                })) {
                    ForEach(client.circles) { Text($0.name).tag(Optional($0.id)) }
                }.pickerStyle(.menu)
                if let circleRole = client.role {
                    Text("Your role: \(circleRole.capitalized)").foregroundStyle(Palette.secondaryText)
                }
            }
            if client.session?.user.profileRole == .survivor,
               !client.circles.contains(where: { $0.owner_id == client.session?.user.id }) {
                Button("Create my circle") { Task { await perform { try await client.createCircle() } } }
                    .buttonStyle(PrimaryButtonStyle()).disabled(busy)
            }
            if role != .survivor {
                Button(client.circles.isEmpty ? "Join a circle" : "Join another circle") { joiningAnotherCircle = true }
                    .buttonStyle(PrimaryButtonStyle()).disabled(busy)
            }
        }
    }

    private func todayDescription(_ role: DemoRole) -> String {
        switch role {
        case .survivor: return "A quick note is enough. You can rate an experience from 1 (mild) to 5 (intense) and describe what was happening."
        case .caregiver: return "Describe what you noticed in your own words."
        case .clinician: return "Review shared information and leave a note."
        }
    }

    private func todayAddTitle(_ role: DemoRole) -> String {
        switch role {
        case .survivor: return "Log a symptom"
        case .caregiver: return "Add an observation"
        case .clinician: return "Add a clinician note"
        }
    }

    @ViewBuilder private func circleTab(_ accountRole: DemoRole) -> some View {
        if accountRole == .survivor {
            Section { circleCard(accountRole) }
        }
        if client.circleID == nil {
            if accountRole != .survivor { noCircleSection }
        } else {
            Section(secondary: "Who is in this circle") {
                if client.roster.isEmpty {
                    Text("No one to show yet. Pull down to refresh.").foregroundStyle(Palette.secondaryText)
                }
                ForEach(CircleRosterView.sorted(client.roster)) { CircleRosterRow(person: $0) }
            }.accessibilityIdentifier("circleRoster")
            if accountRole == .survivor, client.role == "survivor" {
                careTeamSection
                Section {
                    NavigationLink("Sharing and access") {
                        Form { controlTab }
                            .navigationTitle("Control").navigationBarTitleDisplayMode(.inline)
                            .refreshable { await refreshSharedWorkspace() }
                    }
                }
            }
        }
    }

    private var noCircleSection: some View {
        Section {
            if accountRole == .survivor {
                Text("Create or select a circle to see shared information.").foregroundStyle(Palette.secondaryText)
                Button("Go to My Circle") { tabs.select(.circle) }
            } else {
                Text("Join a circle on the Today tab first.").foregroundStyle(Palette.secondaryText)
                Button("Go to Today") { tabs.select(.today) }
            }
        }
    }

    private var signOutSection: some View {
        Section {
            Button("Sign out", role: .destructive) {
                email = ""; password = ""; creating = false
                Task { await client.signOut() }
            }.disabled(busy)
        }
    }
    private var setupSection: some View {
        Section(secondary: "Backend setup is pending") {
            Text("This build is missing its backend settings. Download the latest Steady project or follow backend/README.md to configure a test backend.")
        }
    }
    private var signInSection: some View {
        Section(creating ? "Create an account" : "Sign in") {
            Picker("Account action", selection: $creating) {
                Text("Sign in").tag(false)
                Text("Sign up").tag(true)
            }.pickerStyle(.segmented).disabled(busy)
            if creating {
                profileRolePicker("I’m signing up as")
                if let profileRole { Text(profileDescription(profileRole)).font(.footnote).foregroundStyle(Palette.secondaryText) }
            }
            TextField(hostedDemo ? "Demo username" : "Email", text: $email).textContentType(.username)
                .keyboardType(hostedDemo ? .asciiCapable : .emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
            SecureField(hostedDemo ? "Demo password" : "Password", text: $password).textContentType(creating ? .newPassword : .password).disabled(busy)
            if hostedDemo && creating {
                Text("Choose a demo username and a password of at least 10 characters. Keep your password for later sign-in. Demo accounts have no email recovery.")
                    .font(.footnote).foregroundStyle(Palette.secondaryText)
            }
            Button(busy ? "Working…" : creating ? "Create account" : "Sign in") {
                Task {
                    await perform {
                        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
                        if creating, let profileRole {
                            try await client.signUp(email: address, password: password, role: profileRole)
                            creating = false
                        } else {
                            try await client.signIn(email: address, password: password)
                        }
                        password = ""
                    }
                }
            }.disabled(busy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || (creating && profileRole == nil))
        }
    }
    private func profileRolePicker(_ label: String) -> some View {
        Picker(label, selection: $profileRole) {
            Text("Choose a role").tag(DemoRole?.none)
            ForEach(DemoRole.allCases) { Text($0.title).tag(Optional($0)) }
        }.disabled(busy)
    }
    private func profileDescription(_ role: DemoRole) -> String {
        switch role {
        case .survivor: return "Create your own circle and choose what to share."
        case .caregiver: return "Accept a survivor’s invitation to share observations and suggest check-ins."
        case .clinician: return "Accept a survivor’s invitation to review shared records and contribute notes."
        }
    }
    private var accountSection: some View {
        Section(secondary: "Account") {
            Text(accountLabel(client.session?.user.email ?? "Signed in"))
            if accountRole == nil {
                Text("Choose your role to finish setting up this account.").font(.footnote)
                profileRolePicker("Account role")
                Button("Save account role") {
                    Task { await perform { if let profileRole { try await client.saveProfileRole(profileRole) } } }
                }.disabled(busy || profileRole == nil)
            }
        }
    }
    private var joinSection: some View {
        Section(secondary: "Join a survivor’s circle") {
            Text("Enter the code your survivor gave you, like K7QF-29MD. It adds them as a person in your care.")
                .font(.footnote).foregroundStyle(Palette.secondaryText)
            TextField("Code", text: $acceptToken, axis: .vertical)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().privacySensitive()
                .accessibilityIdentifier("joinCode")
            Button("Join circle") {
                Task {
                    await perform {
                        let code = acceptToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        if InviteCode.isShortCode(code) { try await client.acceptInviteCode(code) }
                        else { try await client.accept(code) } // older long email-invitation codes
                        acceptToken = ""
                        joiningAnotherCircle = false
                    }
                }
            }.disabled(busy || acceptToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
    private func recordsSection(_ kind: RecordKind, files: Bool) -> some View {
        Section(secondary: files ? "Shared files" : "Shared journal") {
            if !files {
                Picker("Type", selection: Binding(get: { journalKind }, set: { self.kind = $0 })) {
                    ForEach(RecordKind.allCases.filter { $0 != .attachments }) { Text($0.title).tag($0) }
                }
            }
            if client.can(kind, .add) {
                Button(addTitle(kind)) { if kind == .attachments { importing = true } else { self.kind = kind; editor = true } }.disabled(busy)
                if kind == .attachments {
                    Button("Upload sample MRI illustration") {
                        guard let url = Bundle.main.url(forResource: "Fictional-brain-MRI", withExtension: "png", subdirectory: "SteadyResources") else { return }
                        Task { await perform { try await client.upload(url, displayName: "Sample-brain-MRI.png") } }
                    }.disabled(busy)
                }
            } else if kind == .attachments, accountRole == .clinician {
                Text("Ask the survivor to grant Files → Add to upload a file.").font(.caption).foregroundStyle(Palette.secondaryText)
            }
            if !client.can(kind, .read) {
                Label("History is private", systemImage: "lock.shield")
                Text(client.can(kind, .add) ? "You can add an entry without reading this history." : "The survivor has not granted access to this history.")
            } else {
                let entries = client.records.filter { $0.kind == kind.rawValue }
                if entries.isEmpty { Text("No shared entries yet.").foregroundStyle(Palette.secondaryText) }
                ForEach(entries) { record in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(record.title).font(.headline)
                        if !files && newSharedRecordIDs.contains(record.id) {
                            Text("Newly available").font(.caption).foregroundStyle(Palette.secondaryText)
                        }
                        if let severity = record.severity { Text("Self-reported intensity \(severity) of 5").font(.subheadline) }
                        Text(record.body)
                        Text(Self.shortDate(record.created_at)).font(.caption).foregroundStyle(Palette.secondaryText)
                        if record.file_path != nil {
                            Button("Preview file") { Task { await perform { preview = FilePreview(url: try await client.preview(record)) } } }.disabled(busy)
                        }
                        HStack {
                            if client.can(kind, .edit) { Button("Edit") { editing = record } }
                            if client.can(kind, .delete) { Button("Delete", role: .destructive) { deleting = record } }
                        }.buttonStyle(.borderless)
                    }.padding(.vertical, 8)
                }
                Text("Showing up to 200 most recent shared records. This demo does not paginate older records.").font(.caption).foregroundStyle(Palette.secondaryText)
            }
        }
    }
    private func addTitle(_ kind: RecordKind) -> String {
        switch kind {
        case .attachments: return "Import a file"
        case .notes where accountRole == .clinician: return "Add a clinician note"
        default: return "Add entry"
        }
    }
    private var accessSection: some View {
        let grouped = Dictionary(grouping: client.grants, by: \.role)
        let roles = grouped.keys.sorted(by: >)
        return Section(secondary: "What each role can access") {
            Text("Each setting applies to everyone with that role. Editing and deleting also require read access.")
                .font(.footnote).foregroundStyle(Palette.secondaryText)
            ForEach(roles, id: \.self) { role in
                DisclosureGroup(role.capitalized) {
                    ForEach(grouped[role] ?? []) { grant in
                        DisclosureGroup(RecordKind(rawValue: grant.kind)?.title ?? grant.kind) {
                            ForEach(DemoAction.allCases) { action in
                                Toggle(action.rawValue.capitalized, isOn: Binding(
                                    get: { grant[action] },
                                    set: { value in
                                        Task { await perform { try await client.setGrant(grant, action: action, value: value) } }
                                    }
                                ))
                                .disabled(busy)
                                .accessibilityLabel("\(grant.role) \(action.rawValue) \(grant.kind)")
                            }
                        }
                    }
                }
            }
        }
    }

    private var careTeamSection: some View {
        Section {
            DisclosureGroup("Add to your care team", isExpanded: $addingCareTeamMember) {
                Picker("They are my", selection: $codeRole) {
                    ForEach(DemoRole.allCases.filter { $0 != .survivor }) { Text($0.title).tag($0) }
                }.accessibilityIdentifier("careTeamRole")
                TextField(codeRole == .caregiver ? "Their name" : "Their name, e.g. Dr. Lee", text: $codeName)
                    .textInputAutocapitalization(.words).accessibilityIdentifier("careTeamName")
                Picker(CareTeamDetail.label(for: codeRole), selection: $codeDetail) {
                    Text("Choose one").tag("")
                    ForEach(CareTeamDetail.options(for: codeRole), id: \.self) { Text($0).tag($0) }
                }.accessibilityIdentifier("careTeamDetail")
                if codeDetail == CareTeamDetail.other {
                    TextField(codeRole == .caregiver ? "Relationship" : "Kind of doctor", text: $codeDetailOther)
                        .accessibilityIdentifier("careTeamDetailOther")
                }
                Button("Create code") {
                    Task {
                        await perform {
                            createdCode = try await client.createInviteCode(role: codeRole.rawValue, name: codeName.trimmingCharacters(in: .whitespacesAndNewlines),
                                                                             details: careTeamDetailText)
                            createdCodeFor = "\(codeName.trimmingCharacters(in: .whitespacesAndNewlines)) · \(careTeamDetailText.isEmpty ? codeRole.title : careTeamDetailText)"
                            createdCodeRole = codeRole
                            codeName = ""; codeDetail = ""; codeDetailOther = ""
                            try await client.refresh()
                        }
                    }
                }.disabled(busy || codeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || careTeamDetailText.count > 80)
                    .accessibilityIdentifier("createCareTeamCode")
                if !createdCode.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Code for \(createdCodeFor)").font(.subheadline)
                        Text(createdCode).font(.system(.largeTitle, design: .monospaced).weight(.bold))
                            .textSelection(.enabled).privacySensitive().accessibilityIdentifier("careTeamCode")
                        Text("They sign in as a \(createdCodeRole.title.lowercased()), tap Join a circle, and enter this code. It works once and ends in 3 days.")
                            .font(.footnote).foregroundStyle(Palette.secondaryText)
                        ShareLink("Share code", item: "Join my Steady care team with this code: \(createdCode)")
                    }.padding(.vertical, 4)
                }
                ForEach(client.invitations.filter { $0.is_code == true && $0.revoked_at == nil && $0.accepted_at == nil }) { invitation in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(invitation.recipient_name ?? "Someone") · \(invitation.recipient_details ?? invitation.role.capitalized)").font(.subheadline)
                        Text("Waiting to join as \(invitation.role) · ends \(Self.shortDate(invitation.expires_at))").font(.caption).foregroundStyle(Palette.secondaryText)
                        Button("Cancel code", role: .destructive) { Task { await perform { try await client.revoke(invitation.id) } } }.disabled(busy)
                    }
                }
                Text("Share the code only with the intended person. You can remove someone later in Sharing and access.")
                    .font(.footnote).foregroundStyle(Palette.secondaryText)
            }
        }
        .onChange(of: codeRole) { _, _ in codeDetail = ""; codeDetailOther = "" }
    }
    private var careTeamDetailText: String {
        (codeDetail == CareTeamDetail.other ? codeDetailOther : codeDetail).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Server timestamps are ISO 8601; show just the day.
    static func shortDate(_ iso: String) -> String {
        let parser = ISO8601DateFormatter(); parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        guard let date = parser.date(from: iso) ?? plain.date(from: iso) else { return iso }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
    private var invitationsSection: some View {
        Section(secondary: "Invite by email instead") {
            TextField(hostedDemo ? "Recipient’s demo username" : "Recipient account email", text: $inviteEmail)
                .keyboardType(hostedDemo ? .asciiCapable : .emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
            Picker("Role in your circle", selection: $inviteRole) {
                ForEach(DemoRole.allCases.filter { $0 != .survivor }) { role in
                    Text(role.title).tag(role)
                }
            }
            if hostedDemo {
                Text("Ask the recipient to create a demo account first, then enter their username here.")
                    .font(.footnote).foregroundStyle(Palette.secondaryText)
            }
            Text("Review the role’s permissions below before sharing the code.").font(.footnote).foregroundStyle(Palette.secondaryText)
            Button("Create invitation code") {
                Task {
                    await perform {
                        invitationToken = try await client.invite(email: inviteEmail.trimmingCharacters(in: .whitespacesAndNewlines), role: inviteRole.rawValue)
                        inviteEmail = ""
                        try await client.refresh()
                    }
                }
            }.disabled(busy || inviteEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !invitationToken.isEmpty {
                Text("Share this code privately with the person you invited. They can use it once within seven days.").font(.footnote)
                Text(invitationToken).font(.caption.monospaced()).textSelection(.enabled).privacySensitive()
                ShareLink("Share invitation code", item: invitationToken)
            }
            ForEach(client.invitations.filter { $0.is_code != true && $0.revoked_at == nil && $0.accepted_at == nil }) { invitation in
                VStack(alignment: .leading) {
                    Text("\(accountLabel(invitation.recipient_email ?? "")) · \(invitation.role)").font(.subheadline)
                    Text("Expires: \(invitation.expires_at)").font(.caption)
                    Button("Revoke invitation", role: .destructive) { Task { await perform { try await client.revoke(invitation.id) } } }.disabled(busy)
                }
            }
        }
    }
    private var membersSection: some View {
        Section {
            if client.members.isEmpty { Text("No one has joined your circle yet.").foregroundStyle(Palette.secondaryText) }
            ForEach(client.members) { member in
                let email = client.invitations.first {
                    $0.recipient_user_id == member.user_id && $0.accepted_at != nil && $0.recipient_email != nil
                }?.recipient_email
                let address = member.display_name ?? email.map(accountLabel) ?? member.user_id.uuidString
                VStack(alignment: .leading, spacing: 10) {
                    Text(member.details.map { "\(member.role.capitalized) · \($0)" } ?? member.role.capitalized)
                    Text(address).font(.subheadline)
                    if let sharing = member.shares_survivor_profile {
                        Toggle("Share injury details and ranked symptoms", isOn: Binding(get: { sharing }, set: { enabled in
                            Task { await perform { try await client.setProfileSharing(for: member.id, enabled: enabled) } }
                        }))
                        .disabled(busy)
                        .accessibilityHint("Applies to \(address)")
                    }
                    Button("Remove access", role: .destructive) { Task { await perform { try await client.removeMember(member.user_id) } } }.disabled(busy)
                }
            }
        } header: {
            Text("People with access")
        } footer: {
            if client.members.contains(where: { $0.shares_survivor_profile != nil }) {
                Text("Each switch gives that person read-only access to your current injury date, description, notes, and symptom order. You can turn it off at any time.")
            }
        }
    }
    /// Like perform, but tells the send button whether the prompt was saved.
    private func sendPrompt(_ operation: () async throws -> Void) async -> Bool {
        guard !busy else { return false }; busy = true; defer { busy = false }
        do { try await operation(); return true }
        catch is CancellationError { return false }
        catch let error as URLError where error.code == .cancelled { return false }
        catch { client.message = error.localizedDescription; return false }
    }
    private func refreshSharedWorkspace() async {
        guard !busy, let userID = client.session?.user.id else { return }
        let circle = client.circleID
        let previous = Set(client.records.map(\.id))
        let comparing = circle != nil && sharedLastChecked != nil && !sharedRefreshError && client.role != nil
        busy = true
        defer { busy = false }
        do {
            try await client.loadCircles()
            guard client.session?.user.id == userID else { return }
            let latest = Set(client.records.map(\.id))
            newSharedRecordIDs.formIntersection(latest)
            if comparing && client.circleID == circle {
                newSharedRecordIDs.formUnion(latest.subtracting(previous))
            }
            sharedRefreshError = false
            sharedLastChecked = .now
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            guard client.session?.user.id == userID else { return }
            sharedRefreshError = true
        }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do { try await operation() }
        catch is CancellationError { }
        catch let error as URLError where error.code == .cancelled { }
        catch { client.message = error.localizedDescription }
    }
    private func accountLabel(_ address: String) -> String {
        hostedDemo ? DemoAccount.username(for: address) : address
    }
}

/// Choices for "Relationship" (caregivers) and "Kind of doctor" (clinicians, including physicians).
enum CareTeamDetail {
    static let other = "Other"
    static func label(for role: DemoRole) -> String { role == .caregiver ? "Relationship" : "Kind of doctor" }
    static func options(for role: DemoRole) -> [String] {
        switch role {
        case .caregiver:
            return ["Spouse or partner", "Parent", "Child", "Sibling", "Other relative", "Friend", "Paid caregiver", other]
        case .clinician:
            return ["Neurologist", "Primary care doctor", "Physiatrist (rehab doctor)", "Neuropsychologist", "Psychiatrist",
                    "Neurosurgeon", "Physical therapist", "Occupational therapist", "Speech therapist", "Nurse", other]
        case .survivor:
            return []
        }
    }
}

struct CloudEditor: View {
    @ObservedObject var client: CloudClient
    @Environment(\.dismiss) private var dismiss
    let kind: RecordKind
    let existing: CloudRecord?
    var onSaved: () -> Void
    @State private var title: String
    @State private var note: String
    @State private var severity: Int
    @State private var saving = false
    @State private var error: String?
    init(client: CloudClient, kind: RecordKind, existing: CloudRecord?, onSaved: @escaping () -> Void = {}) {
        self.client = client; self.kind = kind; self.existing = existing; self.onSaved = onSaved
        _title = State(initialValue: existing?.title ?? ""); _note = State(initialValue: existing?.body ?? "")
        _severity = State(initialValue: existing?.severity ?? 2)
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Short title", text: $title)
                TextField("What did you notice?", text: $note, axis: .vertical).lineLimit(4...10)
                if kind == .symptoms { Stepper("Intensity \(severity) of 5", value: $severity, in: 1...5) }
                if let error { Text(error).foregroundStyle(.red) }
            }.navigationTitle(existing == nil ? "Add shared entry" : "Edit shared entry").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(saving ? "Saving…" : "Save") {
                            saving = true
                            Task {
                                defer { saving = false }
                                do {
                                    try await client.save(kind: kind, existing: existing, title: title, body: note, severity: kind == .symptoms ? severity : nil)
                                    onSaved()
                                    dismiss()
                                } catch is CancellationError {
                                    dismiss()
                                } catch {
                                    self.error = error.localizedDescription
                                }
                            }
                        }.disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 100 || note.count > 3000)
                    }
                }.interactiveDismissDisabled(saving)
        }
    }
}

/// Everyone in the circle sees the same list: role, name and details. No emails.
enum CircleRosterView {
    private static let order = ["survivor": 0, "caregiver": 1, "clinician": 2]
    static func sorted(_ roster: [CircleRosterEntry]) -> [CircleRosterEntry] {
        roster.sorted { (order[$0.role] ?? 9) < (order[$1.role] ?? 9) }
    }
}

struct CircleRosterRow: View {
    let person: CircleRosterEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Palette.primaryFill)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name + (person.is_you ? " (you)" : "")).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(Palette.secondaryText)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var name: String {
        if person.role == "survivor" { return person.display_name ?? "Survivor" }
        return person.display_name ?? person.role.capitalized
    }
    private var subtitle: String {
        let role = person.role.capitalized
        guard let details = person.details, !details.isEmpty else { return role }
        return "\(role) · \(details)"
    }
    private var icon: String {
        switch person.role {
        case "survivor": "heart.circle"
        case "caregiver": "person.2.circle"
        default: "stethoscope.circle"
        }
    }
}
