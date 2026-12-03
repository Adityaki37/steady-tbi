import SwiftUI
import SteadyCore

struct ActivityLogView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var entries: [ActivityEntry] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var editor: Editor?
    @State private var deleting: ActivityEntry?
    @State private var removing = false
    @State private var refreshID = UUID()

    var privacyNote = "Your activity log is private to you."
    let load: () async throws -> [ActivityEntry]
    let save: (ActivityEntry, Bool) async throws -> Void
    let remove: (UUID) async throws -> Void

    private struct Editor: Identifiable {
        let id = UUID()
        var entry: ActivityEntry?
    }

    var body: some View {
        List {
            Section {
                Button { editor = Editor() } label: { Label("Log activity", systemImage: "plus.circle") }
            } footer: {
                Text(privacyNote)
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            } else if !loaded {
                ProgressView("Loading activities")
            } else if entries.isEmpty {
                ContentUnavailableView("No activities logged", systemImage: "clock")
                Section(secondary: "Example entry") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Folded laundry").font(.headline).foregroundStyle(.primary)
                        Text("2:00 PM – 2:15 PM")
                        Text("15 min · Fatigue 2 of 5")
                        Text("Noticed a mild headache afterward.")
                    }
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
            let planned = entries.filter { $0.isPlanned() }.sorted { $0.startedAt < $1.startedAt }
            let past = entries.filter { !$0.isPlanned() }
            if !planned.isEmpty {
                Section {
                    ForEach(planned) { row($0) }
                } header: { SectionHeader("Coming up") } footer: {
                    Text("You'll get a reminder to rate how you feel when each one ends.")
                }
            }
            if !past.isEmpty {
                Section(secondary: "Past activities") { ForEach(past) { row($0) } }
            }
        }
        .disabled(removing)
        .privacySensitive()
        .navigationTitle("Activity log")
        .task(id: scenePhase) {
            if scenePhase == .active { await refresh() }
            else if scenePhase == .background {
                refreshID = UUID()
                entries = []
                loaded = false
                error = nil
                deleting = nil
            }
        }
        .refreshable { await refresh() }
        .sheet(item: $editor) { selection in
            ActivityEditor(entry: selection.entry, id: selection.id) { entry in
                try await save(entry, selection.entry != nil)
                await ActivityReminders.schedule(entry)
                await refresh()
            }
        }
        .confirmationDialog("Delete this activity?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Delete activity", role: .destructive) {
                guard let entry = deleting else { return }
                deleting = nil
                removing = true
                Task {
                    defer { removing = false }
                    do { try await remove(entry.id); ActivityReminders.cancel(entry.id); await refresh() }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func row(_ entry: ActivityEntry) -> some View {
        Button { editor = Editor(entry: entry) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.activity).font(.headline).foregroundStyle(.primary)
                Text(ActivityTimes.range(entry.startedAt, entry.endedAt))
                if entry.isPlanned() {
                    Text("Planned · rate fatigue after it ends")
                } else {
                    Text("\(entry.durationMinutes) min · Fatigue \(entry.fatigue) of 5")
                    Text(entry.symptoms.isEmpty ? "No symptoms recorded" : entry.symptoms)
                }
            }.foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
        }.accessibilityHint("Opens this activity for editing")
        .swipeActions(allowsFullSwipe: false) {
            Button("Delete", role: .destructive) { deleting = entry }
        }
    }

    private func refresh() async {
        guard scenePhase == .active else { return }
        let id = UUID()
        refreshID = id
        do {
            let updated = try await load()
            guard id == refreshID, !Task.isCancelled else { return }
            entries = updated
            loaded = true
            error = nil
        } catch {
            guard id == refreshID, !Task.isCancelled, !(error is CancellationError) else { return }
            entries = []
            self.error = error.localizedDescription
        }
    }
}

private struct ActivityEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var activity: String
    @State private var startedAt: Date
    @State private var endedAt: Date
    @State private var fatigue: Int?
    @State private var symptoms: String
    @State private var error: String?
    @State private var saving = false
    @FocusState private var focus: Field?

    private enum Field { case activity, symptoms }
    private var planned: Bool { endedAt > Date() }
    private let id: UUID
    private let editing: Bool
    private let save: (ActivityEntry) async throws -> Void

    init(entry: ActivityEntry?, id: UUID, save: @escaping (ActivityEntry) async throws -> Void) {
        self.id = entry?.id ?? id
        editing = entry != nil
        self.save = save
        _activity = State(initialValue: entry?.activity ?? "")
        // A new entry defaults to the half hour that just ended.
        let now = Date()
        _startedAt = State(initialValue: entry?.startedAt ?? now.addingTimeInterval(-30 * 60))
        _endedAt = State(initialValue: entry?.endedAt ?? now)
        _fatigue = State(initialValue: entry?.fatigue)
        _symptoms = State(initialValue: entry?.symptoms ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Activity name", text: $activity).focused($focus, equals: .activity)
                        .accessibilityIdentifier("activityName")
                    DatePicker("Start", selection: $startedAt, displayedComponents: [.date, .hourAndMinute])
                        .accessibilityIdentifier("activityStart")
                        .onChange(of: startedAt) { old, new in
                            // Keep the same length when the start moves.
                            endedAt = endedAt.addingTimeInterval(new.timeIntervalSince(old))
                        }
                    DatePicker("End", selection: $endedAt, in: startedAt.addingTimeInterval(60)...,
                               displayedComponents: [.date, .hourAndMinute])
                        .accessibilityIdentifier("activityEnd")
                } header: { SectionHeader("Activity") } footer: {
                    if planned {
                        Text("This is in the future. You'll get a reminder to rate how you feel when it ends.")
                            .accessibilityIdentifier("plannedActivityNote")
                    }
                }
                if !planned {
                Section {
                    Picker("Cognitive fatigue", selection: $fatigue) {
                        Text("Choose a rating").tag(Int?.none)
                        Text("0 · None").tag(Optional(0))
                        ForEach(1...4, id: \.self) { Text("\($0)").tag(Optional($0)) }
                        Text("5 · Very fatigued").tag(Optional(5))
                    }
                    .accessibilityIdentifier("activityFatigue")
                } footer: {
                    Text("How mentally fatigued did you feel by the end of the activity?")
                }
                Section(secondary: "Symptoms noticed") {
                    TextField("Symptoms (optional)", text: $symptoms, axis: .vertical)
                        .lineLimit(2...5)
                        .focused($focus, equals: .symptoms)
                        .accessibilityIdentifier("activitySymptoms")
                }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .privacySensitive()
            .disabled(saving)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(editing ? "Edit activity" : "Log activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save", action: submit).disabled(saving).accessibilityIdentifier("saveActivity")
                }
            }
        }.interactiveDismissDisabled(saving)
    }

    private func submit() {
        // Planned activities have no fatigue yet; 0 is stored until the survivor edits it afterward.
        let rating: Int
        if planned { rating = fatigue ?? 0 }
        else if let fatigue { rating = fatigue }
        else { error = "Choose a cognitive fatigue rating."; return }
        let entry = ActivityEntry(id: id, activity: activity, startedAt: startedAt, endedAt: endedAt,
                                  fatigue: rating, symptoms: planned ? "" : symptoms)
        do { try entry.validate() } catch { self.error = error.localizedDescription; return }
        focus = nil
        error = nil
        saving = true
        Task {
            defer { saving = false }
            do { try await save(entry); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

enum ActivityTimes {
    /// "Dec 3, 2026, 2:00 PM – 2:15 PM", with the end date shown only when it is a different day.
    static func range(_ start: Date, _ end: Date) -> String {
        let first = start.formatted(date: .abbreviated, time: .shortened)
        let last = Calendar.current.isDate(start, inSameDayAs: end)
            ? end.formatted(date: .omitted, time: .shortened)
            : end.formatted(date: .abbreviated, time: .shortened)
        return "\(first) – \(last)"
    }
}