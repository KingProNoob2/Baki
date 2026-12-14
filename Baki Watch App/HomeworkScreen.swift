import SwiftUI

@Observable
final class HomeworkStore {
    var homeworks: [Homework] = []
    /// A load finished (or the cache was read), successfully or not.
    var hasLoaded = false
    /// The last load failed and there is nothing to show.
    var loadFailed = false
    var togglingIDs: Set<String> = []

    /// `homeworks` is a real answer, so an empty list means "nothing to do".
    var hasResult: Bool { hasLoaded && !loadFailed }

    init() {
        if let cached = BakiClient.shared.cachedHomeworks() {
            self.homeworks = cached
            self.hasLoaded = true
        }
    }

    /// Loads homeworks due within ±60 days. Returns whether it succeeded.
    @discardableResult
    func load() async -> Bool {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let from = calendar.date(byAdding: .day, value: -60, to: today) ?? today
        let to = calendar.date(byAdding: .day, value: 60, to: today) ?? today
        do {
            let fetched = try await BakiClient.shared.fetchHomeworks(from: from, to: to)
            guard !Task.isCancelled else { return false }
            homeworks = fetched
            loadFailed = false
            hasLoaded = true
            return true
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return false }
            if homeworks.isEmpty { loadFailed = true }
            hasLoaded = true
            return false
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
        }
    }
}

/// Two pages, one under the other: homework still to hand in (overdue first, then by deadline),
/// then what is finished.
struct HomeworkScreen: View {
    @State private var store = HomeworkStore()

    private var today: Date { Calendar.current.startOfDay(for: Date()) }

    private var pending: [Homework] {
        store.homeworks
            .filter { !$0.isDone && !$0.isClosed }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    private var overdue: [Homework] {
        pending.filter { ($0.dueDate ?? .distantFuture) < today }
    }

    private var upcoming: [Homework] {
        pending.filter { ($0.dueDate ?? .distantFuture) >= today }
    }

    /// Done or closed, newest deadline first.
    private var finished: [Homework] {
        store.homeworks
            .filter { $0.isDone || $0.isClosed }
            .sorted { ($0.dueDate ?? .distantPast) > ($1.dueDate ?? .distantPast) }
    }

    var body: some View {
        Group {
            if !store.hasLoaded && store.homeworks.isEmpty {
                SkeletonList(rows: 3)
            } else if store.homeworks.isEmpty && store.loadFailed {
                WatchErrorView(message: "Úkoly se nepodařilo načíst") {
                    Task { await store.load() }
                }
            } else if store.homeworks.isEmpty {
                StateView(systemImage: WatchSection.homeworks.systemImage, message: "Žádné úkoly")
            } else {
                // Two pages, one under the other: the Digital Crown scrolls through what is
                // still to do and on into what is finished.
                TabView {
                    List {
                        if pending.isEmpty {
                            Label("Vše hotovo", systemImage: "checkmark.circle.fill")
                                .font(.headline)
                                .foregroundStyle(BakiStatus.now)
                                .frame(maxWidth: .infinity)
                                .listRowBackground(Color.clear)
                        }

                        if !overdue.isEmpty {
                            Section {
                                ForEach(overdue) { homework in
                                    HomeworkLink(store: store, homework: homework)
                                }
                            } header: {
                                ListHeader("Po termínu")
                            }
                        }

                        if !upcoming.isEmpty {
                            Section {
                                ForEach(upcoming) { homework in
                                    HomeworkLink(store: store, homework: homework)
                                }
                            } header: {
                                ListHeader("K odevzdání")
                            }
                        }
                    }
                    .sectionScreen(.homeworks)

                    if !finished.isEmpty {
                        List {
                            Section {
                                ForEach(finished) { homework in
                                    HomeworkLink(store: store, homework: homework)
                                }
                            } header: {
                                ListHeader("Hotové")
                            }
                        }
                        .sectionScreen(.homeworks)
                    }
                }
                .tabViewStyle(.verticalPage)
            }
        }
        .sectionScreen(.homeworks)
        .task {
            await store.load()
        }
        .refreshable {
            await store.load()
        }
    }
}

/// A homework row that opens its detail; swiping it right ticks it off or back.
private struct HomeworkLink: View {
    let store: HomeworkStore
    let homework: Homework

    var body: some View {
        NavigationLink {
            HomeworkDetailView(store: store, homeworkID: homework.id)
        } label: {
            HomeworkRow(homework: homework)
        }
        .swipeActions(edge: .leading) {
            if !homework.isClosed {
                Button {
                    Task { await store.toggleDone(homework) }
                } label: {
                    Image(systemName: homework.isDone ? "arrow.uturn.backward" : "checkmark")
                }
                .tint(homework.isDone ? .gray : BakiStatus.now)
                .disabled(store.togglingIDs.contains(homework.id))
            }
        }
    }
}

private struct HomeworkRow: View {
    let homework: Homework

    private var stateSymbol: String {
        if homework.isDone { return "checkmark.circle.fill" }
        return homework.isClosed ? "lock.circle" : "circle"
    }

    private var stateLabel: String {
        if homework.isDone { return "Hotovo" }
        return homework.isClosed ? "Uzavřeno" : "Nehotovo"
    }

    var body: some View {
        let due = homework.dueDate.map { DueText.describe($0, isPending: !homework.isDone && !homework.isClosed) }

        BakiRow(
            homework.subjectName,
            subtitle: due?.text,
            detail: homework.contentText.replacingOccurrences(of: "\n", with: " "),
            subtitleColor: due?.color,
            dimmed: homework.isDone || homework.isClosed,
            leading: {
                Image(systemName: stateSymbol)
                    .foregroundStyle(homework.isDone ? BakiStatus.now : Color.secondary)
                    .accessibilityLabel(stateLabel)
            }
        )
    }
}

struct DueText: View {
    let homework: Homework

    var body: some View {
        if let due = homework.dueDate {
            let info = Self.describe(due, isPending: !homework.isDone && !homework.isClosed)
            Text(info.text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(info.color)
        }
    }

    /// The deadline in words, and its status colour: red once overdue, orange for today and tomorrow.
    static func describe(_ due: Date, isPending: Bool) -> (text: String, color: Color) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: due)).day ?? 0
        let date = due.formatted(.dateTime.day().month(.defaultDigits).locale(Locale(identifier: "cs_CZ")))

        guard isPending else { return ("Do \(date)", .secondary) }
        switch days {
        case ..<0: return ("Po termínu · \(date)", BakiStatus.attention)
        case 0: return ("Dnes", BakiStatus.changed)
        case 1: return ("Zítra", BakiStatus.changed)
        case 2...6:
            let weekday = due.formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "cs_CZ")))
            return (weekday.prefix(1).uppercased() + weekday.dropFirst(), .secondary)
        default: return ("Do \(date)", .secondary)
        }
    }
}

struct HomeworkDetailView: View {
    let store: HomeworkStore
    let homeworkID: String

    private var tint: Color { WatchSection.homeworks.tint }

    var body: some View {
        if let homework = store.homework(id: homeworkID) {
            content(homework)
        } else {
            StateView(systemImage: WatchSection.homeworks.systemImage, message: "Úkol nenalezen")
        }
    }

    private func content(_ homework: Homework) -> some View {
        let text = homework.contentText

        return DetailScroll {
            Text(homework.subjectName)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                DueText(homework: homework)
                Text(text.isEmpty ? "Bez textu" : text)
                    .font(.body)
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .heroCard(tint: tint)

            if homework.isClosed {
                Label("Uzavřeno", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    Task { await store.toggleDone(homework) }
                } label: {
                    Label(
                        homework.isDone ? "Nehotovo" : "Hotovo",
                        systemImage: homework.isDone ? "arrow.uturn.backward" : "checkmark"
                    )
                }
                .tint(homework.isDone ? .gray : BakiStatus.now)
                .disabled(store.togglingIDs.contains(homework.id))
            }

            VStack(alignment: .leading, spacing: 8) {
                if let start = homework.dateStart {
                    InfoRow(icon: "calendar.badge.plus", title: "Zadáno", subtitle: BakiDate.formatCzechDate(start))
                }
                if let end = homework.dateEnd {
                    InfoRow(icon: "calendar.badge.clock", title: "Odevzdat do", subtitle: BakiDate.formatCzechDate(end))
                }
                if let teacher = homework.teacher?.name, !teacher.isEmpty {
                    InfoRow(icon: "person", title: "Vyučující", subtitle: teacher)
                }
                if let count = homework.attachments?.count, count > 0 {
                    InfoRow(icon: "paperclip", title: "Přílohy", subtitle: "\(count) – otevřete na iPhonu")
                }
            }

            if let notice = homework.notice?.nonBlank {
                DetailTextSection(icon: "info.circle", title: "Poznámka", text: notice)
            }
        }
        .sectionBackground(.homeworks)
    }
}
