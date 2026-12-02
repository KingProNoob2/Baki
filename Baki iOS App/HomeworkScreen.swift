import SwiftUI

/// The student's homework, shared by the iOS and Mac screens and their detail views: it starts from
/// the cache, refreshes from the server and marks tasks done.
@Observable
final class HomeworkStore {
    private(set) var homeworks: [Homework] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var loadFailed = false
    /// Bumped after every successful load.
    private(set) var version = 0
    /// Set when marking a task done or not done failed; the screen shows an alert.
    var toggleFailed = false
    private(set) var togglingIDs: Set<String> = []

    init() {
        if let cached = BakiClient.shared.cachedHomeworks() {
            homeworks = cached
            hasLoaded = true
        }
    }

    private var today: Date { Calendar.current.startOfDay(for: Date()) }

    var pending: [Homework] {
        homeworks
            .filter { !$0.isDone && !$0.isClosed }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    var overdue: [Homework] {
        pending.filter { ($0.dueDate ?? .distantFuture) < today }
    }

    var upcoming: [Homework] {
        pending.filter { ($0.dueDate ?? .distantFuture) >= today }
    }

    var finished: [Homework] {
        homeworks
            .filter { $0.isDone || $0.isClosed }
            .sorted { ($0.dueDate ?? .distantPast) > ($1.dueDate ?? .distantPast) }
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await BakiClient.shared.fetchHomeworks()
            guard !Task.isCancelled else { return }
            homeworks = fetched
            loadFailed = false
            hasLoaded = true
            version += 1
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            if homeworks.isEmpty { loadFailed = true }
            hasLoaded = true
        }
    }

    func homework(id: String) -> Homework? {
        homeworks.first { $0.id == id }
    }

    func toggleDone(_ homework: Homework) async {
        guard !homework.isClosed,
              !togglingIDs.contains(homework.id),
              let index = homeworks.firstIndex(where: { $0.id == homework.id }) else { return }
        togglingIDs.insert(homework.id)
        defer { togglingIDs.remove(homework.id) }
        let newValue = !homework.isDone
        withAnimation { homeworks[index].done = newValue }
        do {
            try await BakiClient.shared.setHomeworkDone(homework, done: newValue)
        } catch {
            if let index = homeworks.firstIndex(where: { $0.id == homework.id }) {
                withAnimation { homeworks[index].done = !newValue }
            }
            toggleFailed = true
        }
    }
}

/// View modes of the Úkoly screen. The raw values are persisted by `SavedMode`.
enum HomeworkMode: String, CaseIterable, Identifiable {
    case current = "Aktuální"
    case all = "Vše"

    var id: Self { self }

    var systemImage: String {
        switch self {
        case .current: return "checklist.unchecked"
        case .all: return "checklist"
        }
    }
}

/// The homework list's sections: overdue and upcoming tasks, plus finished ones in the Vše mode.
struct HomeworkSections<Row: View>: View {
    let store: HomeworkStore
    let mode: HomeworkMode
    @ViewBuilder let row: (Homework) -> Row

    var body: some View {
        if mode == .current && store.pending.isEmpty {
            ContentUnavailableView(
                "Vše hotovo",
                systemImage: "checkmark.circle",
                description: Text("Nemáte žádné úkoly k odevzdání.")
            )
            #if os(macOS)
            .listRowSeparator(.hidden)
            #else
            .listRowBackground(Color.clear)
            #endif
        }

        if !store.overdue.isEmpty {
            Section("Po termínu") {
                ForEach(store.overdue, content: row)
            }
        }

        if !store.upcoming.isEmpty {
            Section("K odevzdání") {
                ForEach(store.upcoming, content: row)
            }
        }

        if mode == .all && !store.finished.isEmpty {
            Section("Hotové") {
                ForEach(store.finished, content: row)
            }
        }
    }
}

/// A task with its done checkbox, subject, text and due date.
struct HomeworkRow: View {
    let homework: Homework
    /// Disables the checkbox while the change is being saved.
    var isToggling = false
    let toggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: toggle) {
                Image(systemName: homework.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(homework.isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .disabled(homework.isClosed || isToggling)
            .accessibilityLabel(homework.isDone ? "Označit jako nehotové" : "Označit jako hotové")

            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                HStack(spacing: 6) {
                    Text(homework.subjectName)
                        .font(.headline)
                        .lineLimit(1)
                    if homework.attachments?.isEmpty == false {
                        Image(systemName: "paperclip")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Obsahuje přílohu")
                    }
                }

                let text = homework.contentText
                if !text.isEmpty {
                    Text(text.replacingOccurrences(of: "\n", with: " "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                DueLabel(homework: homework)
            }
        }
        .bakiListRow()
        .opacity(homework.isDone || homework.isClosed ? 0.6 : 1)
    }
}

#if os(iOS)
struct HomeworkScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var store = HomeworkStore()
    @State private var mode: HomeworkMode = SavedMode.load("homework", default: .current)
    @State private var selectedHomeworkID: String?

    /// The selected task while it exists, else the first one listed.
    private var resolvedSelectedHomeworkID: String? {
        if let selectedHomeworkID, store.homework(id: selectedHomeworkID) != nil {
            return selectedHomeworkID
        }
        if mode == .current {
            return store.pending.first?.id
        }
        return store.pending.first?.id ?? store.finished.first?.id
    }

    var body: some View {
        Group {
            if !store.hasLoaded && store.homeworks.isEmpty {
                ProgressView()
            } else if store.homeworks.isEmpty && store.loadFailed {
                LoadFailedView(title: "Úkoly se nepodařilo načíst") { await store.load() }
            } else if store.homeworks.isEmpty {
                ContentUnavailableView("Žádné úkoly", systemImage: "checklist")
            } else {
                DuoAdaptiveSplit(primaryRatio: 0.45) {
                    list
                } secondary: {
                    detailPane
                }
            }
        }
        .navigationTitle("Úkoly")
        .duoPrefersTabBarCompression()
        .onChange(of: mode) { SavedMode.save("homework", mode) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Zobrazení", selection: $mode) {
                        ForEach(HomeworkMode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                } label: {
                    Label("Zobrazení", systemImage: mode.systemImage)
                }
            }
        }
        .alert("Úkol se nepodařilo změnit", isPresented: $store.toggleFailed) {
            Button("OK", role: .cancel) {}
        }
        .task {
            guard !store.hasLoaded else { return }
            await store.load()
        }
        .refreshable {
            await store.load()
        }
    }

    private var list: some View {
        GroupedList {
            HomeworkSections(store: store, mode: mode) { homework in
                row(homework)
            }
        }
        .groupedList()
    }

    @ViewBuilder
    private var detailPane: some View {
        if let id = resolvedSelectedHomeworkID {
            HomeworkDetailView(store: store, homeworkID: id, isEmbeddedInSplit: true)
        } else {
            ContentUnavailableView(
                "Vyberte úkol",
                systemImage: "checklist",
                description: Text("Klepnutím na úkol zobrazíte jeho zadání a podrobnosti.")
            )
        }
    }

    private func row(_ homework: Homework) -> some View {
        SplitSelectableRow(
            isSplit: duoSplit.isActive,
            isSelected: resolvedSelectedHomeworkID == homework.id,
            select: { selectedHomeworkID = homework.id }
        ) {
            HomeworkDetailView(store: store, homeworkID: homework.id)
        } label: {
            HomeworkRow(homework: homework) {
                Task { await store.toggleDone(homework) }
            }
        }
        .swipeActions(edge: .leading) {
            if !homework.isClosed {
                Button {
                    Task { await store.toggleDone(homework) }
                } label: {
                    if homework.isDone {
                        Label("Nehotovo", systemImage: "arrow.uturn.backward")
                    } else {
                        Label("Hotovo", systemImage: "checkmark")
                    }
                }
                .tint(homework.isDone ? .gray : .green)
            }
        }
    }
}
#endif

struct DueLabel: View {
    let homework: Homework

    var body: some View {
        if let due = homework.dueDate {
            let info = Self.describe(due, isPending: !homework.isDone && !homework.isClosed)
            // Plain HStack: a Label inside a List row gets the wide list icon column and
            // would also pull the row separator in to its text.
            HStack(spacing: 4) {
                Image(systemName: "calendar")
                Text(info.text)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(info.color)
            .accessibilityElement(children: .combine)
        }
    }

    static func describe(_ due: Date, isPending: Bool) -> (text: String, color: Color) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let day = calendar.startOfDay(for: due)
        let days = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        let date = due.formatted(.dateTime.day().month(.defaultDigits).locale(Locale(identifier: "cs_CZ")))

        guard isPending else { return ("Do \(date)", .secondary) }
        switch days {
        case ..<0: return ("Po termínu · \(date)", .red)
        case 0: return ("Dnes", .orange)
        case 1: return ("Zítra", .orange)
        case 2...6:
            let weekday = due.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "cs_CZ")))
            return (weekday.capitalizedFirst, .secondary)
        default: return ("Do \(date)", .secondary)
        }
    }
}

/// A task's text, details, attachments and done button. It reads the task from the store, so it
/// follows changes such as marking it done.
struct HomeworkDetailView: View {
    let store: HomeworkStore
    let homeworkID: String
    var isEmbeddedInSplit: Bool = false

    var body: some View {
        if let homework = store.homework(id: homeworkID) {
            content(homework)
        } else {
            ContentUnavailableView("Úkol nenalezen", systemImage: "checklist")
        }
    }

    @ViewBuilder
    private func content(_ homework: Homework) -> some View {
        #if os(macOS)
        MacDetailForm {
            Section {
                MacHero(title: homework.subjectName) {
                    MacTile(tint: homework.isDone ? .green : .blue) {
                        Image(systemName: homework.isDone ? "checkmark" : "checklist")
                            .font(.system(size: 40, weight: .semibold))
                    }
                }
                DueLabel(homework: homework)
                    .frame(maxWidth: .infinity)
                    .macPlainRow()
            }

            sections(homework)
        }
        .navigationTitle(homework.subjectName)
        #else
        GroupedList {
            if isEmbeddedInSplit {
                Section {
                    Text(homework.subjectName)
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
            }

            sections(homework)
        }
        .groupedList()
        .duoDetailNavigationTitle(homework.subjectName, isEmbeddedInSplit: isEmbeddedInSplit, inline: false)
        #endif
    }

    @ViewBuilder
    private func sections(_ homework: Homework) -> some View {
        let text = homework.contentText

        Section("Zadání") {
            if text.isEmpty {
                Text("Bez textu")
                    .foregroundStyle(.secondary)
            } else {
                Text(text.linkified())
                    .textSelection(.enabled)
            }
        }

        if let notice = homework.notice?.nonEmptyTrimmed {
            Section("Poznámka") {
                Text(notice)
                    .textSelection(.enabled)
            }
        }

        Section("Podrobnosti") {
            if let start = homework.dateStart {
                detailRow("Zadáno", systemImage: "calendar.badge.plus", value: BakiDate.formatCzechDate(start))
            }
            if let end = homework.dateEnd {
                detailRow("Odevzdat do", systemImage: "calendar.badge.clock", value: BakiDate.formatCzechDate(end))
            }
            if let teacher = homework.teacher?.name, !teacher.isEmpty {
                detailRow("Vyučující", systemImage: "person", value: teacher)
            }
            if let hour = homework.hour, hour > 0 {
                detailRow("Hodina", systemImage: "clock", value: "\(hour).")
            }
            if let group = homework.group?.name, !group.isEmpty, group != homework.subjectName {
                detailRow("Skupina", systemImage: "person.3", value: group)
            }
            if homework.electronic == true {
                Label("Odevzdává se elektronicky", systemImage: "icloud.and.arrow.up")
            }
        }

        if let attachments = homework.attachments, !attachments.isEmpty {
            Section {
                AttachmentsSection(attachments: attachments)
                    #if os(iOS)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    #endif
            }
        }

        Section {
            if homework.isClosed {
                Label("Úkol byl uzavřen vyučujícím", systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    Task { await store.toggleDone(homework) }
                } label: {
                    Label(
                        homework.isDone ? "Označit jako nehotové" : "Označit jako hotové",
                        systemImage: homework.isDone ? "arrow.uturn.backward.circle" : "checkmark.circle"
                    )
                }
                #if os(macOS)
                .buttonStyle(.glass)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .macPlainRow()
                #endif
            }
        }
    }

    private func detailRow(_ title: String, systemImage: String, value: String) -> some View {
        LabeledContent {
            Text(value)
        } label: {
            Label(title, systemImage: systemImage)
        }
    }
}
