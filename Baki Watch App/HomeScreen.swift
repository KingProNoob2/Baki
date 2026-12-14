import SwiftUI

/// The app's first screen, which is also its menu: the current or next lesson, then one row per
/// section with its newest item and a count of what is new.
struct HomeScreen: View {
    @Environment(\.scenePhase) private var scenePhase

    /// "Baki", or the nickname of the open account.
    private let title: String = HomeScreen.accountTitle
    /// The open account's colour, on the accounts button: which account this is, at a glance.
    @State private var accountTint: Color = AccountStore.activeAccount?.tint ?? BakiPalette.blue

    @State private var subjects: [SubjectMarks]
    @State private var timetable: TimetableResponse?
    @State private var receivedMessages: [KomensMessage]
    @State private var noticeMessages: [KomensMessage]
    @State private var homeworkStore: HomeworkStore

    @State private var newestMark: SubjectMark?
    @State private var newMarkCount: Int
    @State private var newestMessage: KomensMessage?
    @State private var lessons: [Lesson]
    @State private var todayNote: String?

    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var lastLoadedAt: Date?
    /// When the last load ended, whether or not it got anything.
    @State private var lastAttemptAt: Date?
    @State private var loadFailed = false

    init() {
        let cachedSubjects = BakiClient.shared.cachedMarks()?.subjects ?? []
        let cachedTimetable = BakiClient.shared.cachedTimetable(for: BakiDate.timetableAnchorDate())
            ?? CredentialStorage.cachedTimetable
        let cachedReceived = BakiClient.shared.cachedMessages(type: .received) ?? []
        let cachedNotices = BakiClient.shared.cachedMessages(type: .noticeboard) ?? []
        let cachedLessons = Self.lessons(from: cachedTimetable)

        _subjects = State(initialValue: cachedSubjects)
        _timetable = State(initialValue: cachedTimetable)
        _receivedMessages = State(initialValue: cachedReceived)
        _noticeMessages = State(initialValue: cachedNotices)
        _homeworkStore = State(initialValue: HomeworkStore())

        _newestMark = State(initialValue: SubjectMark.recent(from: cachedSubjects).first)
        _newMarkCount = State(initialValue: Self.newMarkCount(in: cachedSubjects))
        _newestMessage = State(initialValue: Self.newestMessage(in: cachedReceived + cachedNotices))
        _lessons = State(initialValue: cachedLessons)
        _todayNote = State(initialValue: Self.todayNote(in: cachedTimetable))
    }

    /// A full name doesn't fit beside the clock, and two logins of one person share it anyway; the
    /// account's colour says which one is open. A nickname is short and picked by the user.
    static var accountTitle: String {
        AccountStore.activeAccount?.nickname?.nonBlank ?? "Baki"
    }

    /// Homework still to hand in, nearest deadline first.
    private var pendingHomeworks: [Homework] {
        homeworkStore.homeworks
            .filter { !$0.isDone && !$0.isClosed }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }

    /// Notices can't be marked as read, so only received messages are counted.
    private var unreadCount: Int {
        receivedMessages.filter(\.isUnread).count
    }

    // MARK: Row summaries

    private var marksSummary: String? {
        if let newestMark {
            return "\(newestMark.subject.displayName) · \(newestMark.mark.displayText)"
        }
        return isLoading ? nil : "Žádné známky"
    }

    private var messagesSummary: String? {
        if let newestMessage {
            let title = newestMessage.title?.nonBlank
            return [newestMessage.senderName, title].compactMap { $0 }.joined(separator: ": ").nonBlank ?? "Zpráva"
        }
        return isLoading ? nil : "Žádné zprávy"
    }

    private var homeworkSummary: String? {
        if let next = pendingHomeworks.first {
            guard let due = next.dueDate else { return next.subjectName }
            return "\(next.subjectName) · \(DueText.describe(due, isPending: true).text)"
        }
        return homeworkStore.hasResult ? "Vše hotovo" : (isLoading ? nil : "Nenačteno")
    }

    var body: some View {
        // One list whether or not there is data yet, so the loading task and the refresh below
        // belong to a view that stays; rows without data show as placeholders.
        List {
            NavigationLink(value: WatchScreen.timetable) {
                LessonCard(lessons: lessons, todayNote: todayNote, isLoading: isLoading && timetable == nil)
            }
            .greyRow()

            sectionRow(.marks, summary: marksSummary, count: newMarkCount, countLabel: "nových známek")
            sectionRow(.messages, summary: messagesSummary, count: unreadCount, countLabel: "nepřečtených zpráv")
            sectionRow(.homeworks, summary: homeworkSummary, count: pendingHomeworks.count, countLabel: "úkolů k odevzdání")

            if loadFailed && !isLoading {
                Label("Data se nepodařilo načíst", systemImage: "wifi.exclamationmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
        }
        .refreshable {
            await loadData()
        }
        .screenTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .onReceive(NotificationCenter.default.publisher(for: .bakiAccountsChanged)) { _ in
            accountTint = AccountStore.activeAccount?.tint ?? BakiPalette.blue
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: WatchScreen.accounts) {
                    Image(systemName: "person.crop.circle.fill")
                        .foregroundStyle(accountTint)
                }
                .accessibilityLabel("Účty")
            }
        }
        .onAppear {
            // Coming back from a section: a message was read or a homework ticked off there.
            let isStale = lastAttemptAt.map { Date().timeIntervalSince($0) > 10 } ?? false
            if hasLoaded, !isLoading, isStale {
                Task { await loadData() }
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                rebuildLessons()
                let isStale = lastLoadedAt.map {
                    !Calendar.current.isDateInToday($0) || Date().timeIntervalSince($0) > 15 * 60
                } ?? false
                if hasLoaded, !isLoading, isStale {
                    Task { await loadData() }
                }
            }
        }
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await loadData()
        }
    }

    private func sectionRow(_ section: WatchSection, summary: String?, count: Int, countLabel: String) -> some View {
        NavigationLink(value: section.screen) {
            BakiRow(
                section.title,
                subtitle: summary ?? "Načítání",
                leading: { SectionIcon(section: section) },
                trailing: { CountBadge(count: count, label: countLabel) }
            )
            .redacted(reason: summary == nil ? .placeholder : [])
        }
    }

    // MARK: Data

    private static func newMarkCount(in subjects: [SubjectMarks]) -> Int {
        subjects.reduce(0) { $0 + $1.marks.filter { $0.isNew == true }.count }
    }

    private static func newestMessage(in messages: [KomensMessage]) -> KomensMessage? {
        messages.max { a, b in
            let (aDate, bDate) = (a.parsedDate ?? .distantPast, b.parsedDate ?? .distantPast)
            if aDate != bDate { return aDate < bDate }
            return (a.effectiveDateString ?? "") < (b.effectiveDateString ?? "")
        }
    }

    /// Today's lessons while some are still ahead, else the next day with lessons,
    /// else today's (finished) lessons, else the last day with lessons.
    private static func lessons(from timetable: TimetableResponse?) -> [Lesson] {
        guard let timetable else { return [] }
        let now = Date()
        let calendar = Calendar.current

        let sortedDays = timetable.days
            .compactMap { day in BakiDate.parse(day.date).map { (day: day, date: $0) } }
            .sorted { $0.date < $1.date }

        let todayLessons = sortedDays
            .first { calendar.isDateInToday($0.date) }
            .map { timetable.lessons(in: $0.day) } ?? []
        if todayLessons.contains(where: { $0.end > now }) {
            return todayLessons
        }

        let laterDays = sortedDays.filter { $0.date > now && !calendar.isDateInToday($0.date) }
        if let next = laterDays.lazy.map({ timetable.lessons(in: $0.day) }).first(where: { !$0.isEmpty }) {
            return next
        }

        if !todayLessons.isEmpty {
            return todayLessons
        }

        return sortedDays.reversed().lazy.map { timetable.lessons(in: $0.day) }.first { !$0.isEmpty } ?? []
    }

    /// Why today has no lessons ("Prázdniny"), when it is a day of the timetable without any.
    private static func todayNote(in timetable: TimetableResponse?) -> String? {
        guard let timetable,
              let today = timetable.days.first(where: \.isToday),
              timetable.lessons(in: today).isEmpty else { return nil }
        return today.dayOffText
    }

    private func rebuildLessons() {
        lessons = Self.lessons(from: timetable)
        todayNote = Self.todayNote(in: timetable)
    }

    private enum LoadResult {
        case marks(MarksResponse?)
        case timetable(TimetableResponse?)
        case messages(received: [KomensMessage]?, notices: [KomensMessage]?)
        case homeworks(succeeded: Bool)
    }

    private func loadData() async {
        isLoading = true
        defer {
            isLoading = false
            lastAttemptAt = Date()
        }

        await BakiClient.shared.ensureFreshSession()
        guard !Task.isCancelled else { return }

        var anySucceeded = false
        let timetableDate = BakiDate.timetableAnchorDate()
        let homeworkStore = homeworkStore

        await withTaskGroup(of: LoadResult.self) { group in
            group.addTask { .marks(try? await BakiClient.shared.fetchMarks()) }
            group.addTask { .timetable(try? await BakiClient.shared.fetchTimetable(date: timetableDate)) }
            group.addTask {
                async let received = try? BakiClient.shared.fetchMessages(type: .received)
                async let notices = try? BakiClient.shared.fetchMessages(type: .noticeboard)
                return await .messages(received: received, notices: notices)
            }
            group.addTask { .homeworks(succeeded: await homeworkStore.load()) }

            for await result in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                switch result {
                case .marks(let marks):
                    guard let marks else { break }
                    anySucceeded = true
                    subjects = marks.subjects
                    newestMark = SubjectMark.recent(from: subjects).first
                    newMarkCount = Self.newMarkCount(in: subjects)

                case .timetable(let fetched):
                    if let fetched {
                        anySucceeded = true
                        timetable = fetched
                    }
                    rebuildLessons()

                case .messages(let received, let notices):
                    guard received != nil || notices != nil else { break }
                    anySucceeded = true
                    if let received { receivedMessages = received }
                    if let notices { noticeMessages = notices }
                    newestMessage = Self.newestMessage(in: receivedMessages + noticeMessages)

                case .homeworks(let succeeded):
                    anySucceeded = anySucceeded || succeeded
                }
            }
        }

        guard !Task.isCancelled else { return }
        loadFailed = !anySucceeded
        if anySucceeded {
            lastLoadedAt = Date()
        }
    }
}

/// The card that leads home: the lesson that is on or comes next, how far through it is, and the
/// lesson after it.
private struct LessonCard: View {
    let lessons: [Lesson]
    /// Why today has no lessons, shown when the card is about another day.
    let todayNote: String?
    /// The first timetable is still on its way, so an empty card is a placeholder, not an answer.
    let isLoading: Bool

    var body: some View {
        if lessons.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(WatchSection.timetable.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(isLoading ? "Načítání rozvrhu" : (todayNote ?? "Žádný rozvrh"))
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .redacted(reason: isLoading ? .placeholder : [])
        } else {
            TimelineView(.everyMinute) { context in
                content(at: context.date)
            }
        }
    }

    private func statusInfo(for lesson: Lesson, at now: Date) -> (text: String, color: Color) {
        if lesson.atom.isCancelled {
            return ("Odpadá", BakiStatus.changed)
        }
        switch lesson.status(at: now) {
        case .ongoing:
            return ("Probíhá", BakiStatus.now)
        case .finished:
            return ("Proběhla", .secondary)
        case .upcoming:
            if Calendar.current.isDateInToday(lesson.start) {
                return ("Následuje", .primary)
            } else if Calendar.current.isDateInTomorrow(lesson.start) {
                return ("Zítra", .primary)
            } else {
                return (BakiDate.weekdayName(for: lesson.start), .primary)
            }
        }
    }

    @ViewBuilder
    private func content(at now: Date) -> some View {
        let index = Lesson.focusIndex(in: lessons, at: now)
        let lesson = lessons[index]
        let next = lessons.dropFirst(index + 1).first { !$0.atom.isCancelled }
        let status = statusInfo(for: lesson, at: now)
        let isOngoing = !lesson.atom.isCancelled && lesson.status(at: now) == .ongoing

        VStack(alignment: .leading, spacing: 3) {
            if let todayNote {
                Text("Dnes: \(todayNote)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 4) {
                Text(status.text)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(status.color)
                    .lineLimit(1)

                if !lesson.hour.caption.isEmpty {
                    Text("· \(lesson.hour.caption). hod")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                if let room = lesson.room?.displayName {
                    StatusChip(text: room)
                }
            }

            Text(lesson.subject?.fullName.nonBlank ?? (lesson.atom.isCancelled ? "Odpadá" : "Hodina"))
                .font(.headline)
                .strikethrough(lesson.atom.isCancelled)
                .foregroundStyle(lesson.atom.isCancelled ? .secondary : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            if isOngoing {
                let length = lesson.end.timeIntervalSince(lesson.start)
                let elapsed = now.timeIntervalSince(lesson.start)
                let minutesLeft = max(1, Int((lesson.end.timeIntervalSince(now) / 60).rounded(.up)))
                HStack(spacing: 6) {
                    ProgressView(value: min(max(elapsed / max(length, 1), 0), 1))
                        .tint(BakiStatus.now)
                    Text("\(minutesLeft) min")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Zbývá \(minutesLeft) minut")
            } else if let timeRange = lesson.hour.timeRange {
                Text(timeRange)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let change = lesson.atom.change {
                ChangeLabel(change: change)
            }

            if let next {
                Text(nextLine(for: next))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private func nextLine(for lesson: Lesson) -> String {
        let name = lesson.subject?.displayName ?? "hodina"
        guard let room = lesson.room?.displayName else { return "Potom \(name)" }
        return "Potom \(name) · \(room)"
    }
}

/// Home's shape in placeholder rows, shown while an account opens.
struct HomeSkeleton: View {
    var title: String = HomeScreen.accountTitle

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 3) {
                Text("Následuje · 2. hod")
                    .font(.caption2.weight(.bold))
                Text("Matematika")
                    .font(.headline)
                Text("08:55 – 09:40")
                    .font(.caption2)
                Text("Potom Fyzika · 215")
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .greyRow()

            ForEach([WatchSection.marks, .messages, .homeworks]) { section in
                BakiRow(section.title, subtitle: "Načítání dat", leading: { SectionIcon(section: section) })
            }
        }
        .skeletonPulse()
        .allowsHitTesting(false)
        .screenTitle(title)
        .navigationBarTitleDisplayMode(.large)
    }
}
