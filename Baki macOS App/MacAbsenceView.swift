#if os(macOS)
import SwiftUI

/// Absence: absence by day, by subject or as missed lessons in the list column; the totals (or the
/// selected lesson) in the detail column.
struct MacAbsenceView: View {
    private static let summaryID = "summary"

    @State private var store = AbsenceStore()
    @State private var mode: AbsenceMode = SavedMode.load("absence", default: .days)
    @State private var reloadToken = 0
    /// `summaryID`, or the row ID of a lesson in the Rozvrh mode.
    @State private var selection: String?

    private var activeMode: AbsenceMode { store.activeMode(for: mode) }

    private var subtitle: String? {
        guard store.response != nil else { return nil }
        let totals = store.totals
        return totals.isEmpty ? "Žádná absence" : totals.map { "\($0.1) \($0.0.shortTitle)" }.joined(separator: " · ")
    }

    var body: some View {
        Group {
            if store.response == nil {
                if store.absence.loadFailed && !store.absence.isLoading {
                    LoadFailedView(title: "Absenci se nepodařilo načíst") { reloadToken &+= 1 }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                list
            }
        }
        .macScreen(title: "Absence", subtitle: subtitle)
        .toolbar {
            if !store.days.isEmpty || !store.subjects.isEmpty {
                ToolbarItem {
                    Picker("Zobrazení", selection: $mode) {
                        ForEach(store.availableModes) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .onChange(of: mode) { SavedMode.save("absence", mode) }
        // After every load the totals show, unless a lesson of the Rozvrh mode is still selected.
        .macDetail(selection: $selection, reloadTrigger: store.absence.version, selectAfterReload: Self.summaryID) { id in
            if id == Self.summaryID {
                return AnyView(summaryPanel)
            }
            guard activeMode == .timetable else { return nil }
            return store.timetableEntries
                .lazy
                .flatMap(\.lessons.listedLessons)
                .first { $0.id == id }
                .map { AnyView(LessonDetailView(lesson: $0.lesson)) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) {
            await store.absence.load()
            // ⌘R (any token but the initial 0) also refetches the shown weeks.
            if reloadToken > 0 && activeMode == .timetable {
                await store.loadTimetables(force: true)
            }
        }
        .task(id: activeMode == .timetable ? store.timetableDaysKey : nil) {
            guard activeMode == .timetable else { return }
            await store.loadTimetables(force: false)
        }
    }

    private var list: some View {
        List {
            switch activeMode {
            case .days:
                if store.days.isEmpty {
                    Text("Žádné zameškané hodiny")
                        .foregroundStyle(.secondary)
                } else {
                    Section("Podle dnů") {
                        ForEach(store.days) { AbsenceDayRow(day: $0) }
                    }
                }
            case .subjects:
                AbsenceSubjectsSection(subjects: store.subjects, threshold: store.threshold)
            case .timetable:
                timetableSections
            }
        }
        .macList()
    }

    @ViewBuilder
    private var timetableSections: some View {
        let entries = store.timetableEntries
        if entries.isEmpty {
            Text("Žádné omluvené hodiny ani školní akce")
                .foregroundStyle(.secondary)
        } else {
            ForEach(entries) { entry in
                AbsenceTimetableSection(entry: entry) { week in
                    Task { await store.retryWeek(week) }
                } lesson: { item in
                    Button {
                        selection = item.id
                    } label: {
                        LessonRow(atom: item.lesson.atom, timetable: item.lesson.timetable)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(selection == item.id ? Color.accentColor.opacity(0.14) : nil)
                }
            }
        }
    }

    /// Totals per kind, shown in the detail column once the data has loaded.
    private var summaryPanel: some View {
        let totals = store.totals
        return MacDetailForm {
            Section {
                MacHero(title: totals.isEmpty ? "Žádná absence" : "Souhrn absence") {
                    MacTile(tint: totals.isEmpty ? .green : .pink) {
                        Image(systemName: totals.isEmpty ? "checkmark.seal" : "person.badge.clock")
                            .font(.system(size: 40, weight: .semibold))
                    }
                }
            }

            if !totals.isEmpty {
                Section("Celkem") {
                    ForEach(totals, id: \.0) { kind, total in
                        LabeledContent {
                            Text("\(total)")
                                .font(.title3.weight(.semibold).monospacedDigit())
                        } label: {
                            Label(kind.title, systemImage: kind.systemImage)
                                .foregroundStyle(kind.color)
                        }
                    }
                }
            }
        }
        .navigationTitle("Absence")
    }
}
#endif
