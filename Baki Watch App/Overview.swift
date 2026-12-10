import SwiftUI
import WatchKit

@available(watchOS 27.0, *)
private extension ReorderDifference where CollectionID == ReorderableSingleCollectionIdentifier {
    func apply<C>(to collection: inout C)
        where C: RangeReplaceableCollection,
              C.Element: Identifiable,
              C.Element.ID == ItemID
    {
        let moving = Set(sources)
        guard !moving.isEmpty else { return }
        if case .before(let id) = destination.position, moving.contains(id) {
            return
        }

        var moved: [C.Element] = []
        moved.reserveCapacity(moving.count)
        collection.removeAll { element in
            guard moving.contains(element.id) else { return false }
            moved.append(element)
            return true
        }

        switch destination.position {
        case .before(let id):
            let index = collection.firstIndex { $0.id == id } ?? collection.endIndex
            collection.insert(contentsOf: moved, at: index)
        case .end:
            collection.append(contentsOf: moved)
        }
    }
}

enum OverviewTile: String, CaseIterable, Identifiable {
    case marks
    case timetable
    case messages
    case homeworks

    var id: Self { self }

    var title: String {
        switch self {
        case .marks: return "Známky"
        case .timetable: return "Rozvrh"
        case .messages: return "Komens"
        case .homeworks: return "Úkoly"
        }
    }

    var systemImage: String {
        switch self {
        case .marks: return "list.number"
        case .timetable: return "calendar"
        case .messages: return "envelope"
        case .homeworks: return "checklist"
        }
    }

    var tint: Color {
        switch self {
        case .marks: return .blue
        case .timetable: return .orange
        case .messages: return .red
        case .homeworks: return .green
        }
    }

    static let defaultOrder: [OverviewTile] = [.marks, .timetable, .messages, .homeworks]
    static let storageKey = "watch.overview.tiles.v1"

    static func loadActiveTiles() -> [OverviewTile] {
        guard let stored = UserDefaults.standard.string(forKey: storageKey) else {
            return defaultOrder
        }
        if stored.isEmpty {
            return []
        }
        var seen = Set<OverviewTile>()
        var result: [OverviewTile] = []
        for token in stored.split(separator: ",") {
            if let tile = OverviewTile(rawValue: String(token)), seen.insert(tile).inserted {
                result.append(tile)
            }
        }
        return result
    }

    static func saveActiveTiles(_ tiles: [OverviewTile]) {
        let encoded = tiles.map(\.rawValue).joined(separator: ",")
        UserDefaults.standard.set(encoded, forKey: storageKey)
    }
}

private let overviewCardHeight: CGFloat = 82

extension View {
    /// The fixed-height tinted card every Overview tile is drawn in.
    func overviewCard(tint: Color) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: overviewCardHeight)
            .background(tint.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct CarouselPageIndicator: View {
    let count: Int
    let selectedIndex: Int

    var body: some View {
        if count > 1 {
            let selectedIndex = min(selectedIndex, count - 1)
            HStack(spacing: 3) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule()
                        .fill(i == selectedIndex ? Color.primary.opacity(0.75) : Color.primary.opacity(0.18))
                        .frame(width: i == selectedIndex ? 10 : 3, height: 2)
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: selectedIndex)
            .padding(.top, 1)
        }
    }
}

/// A page-style TabView that shows a static copy of one page until `isSettled`.
/// watchOS page TabViews don't land on a non-first selection during their first layout,
/// so callers keep the pager hidden until it has moved to the wanted page.
struct SettlingPager<ID: Hashable, Page: View>: View {
    let ids: [ID]
    @Binding var selection: ID
    let isSettled: Bool
    /// The page shown while not settled; nil shows nothing over the hidden pager.
    let placeholder: ID?
    @ViewBuilder let page: (ID) -> Page

    var body: some View {
        ZStack {
            TabView(selection: $selection) {
                ForEach(ids, id: \.self) { id in
                    page(id).tag(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .opacity(isSettled ? 1 : 0)

            if !isSettled, let placeholder {
                page(placeholder)
            }
        }
    }
}

/// Horizontally paged Overview cards with a page indicator below.
struct OverviewCarousel<Item: Identifiable, Card: View>: View {
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card
    @State private var selectedIndex = 0

    var body: some View {
        VStack(spacing: 4) {
            TabView(selection: $selectedIndex) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    card(item).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: overviewCardHeight)
            .onChange(of: items.map(\.id)) {
                selectedIndex = min(selectedIndex, max(0, items.count - 1))
            }

            CarouselPageIndicator(count: items.count, selectedIndex: selectedIndex)
        }
    }
}

/// Wraps an Overview card in a plain-styled link to its detail screen.
private func cardLink<Destination: View, Card: View>(
    @ViewBuilder to destination: () -> Destination,
    @ViewBuilder card: () -> Card
) -> some View {
    NavigationLink(destination: destination, label: card)
        .buttonStyle(.plain)
}

struct OverviewMarkCardView: View {
    let item: SubjectMark

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.subject.displayName)
                    .font(.caption2)
                    .bold()
                    .foregroundStyle(.blue)
                    .lineLimit(1)

                Text(item.mark.caption?.nonBlank ?? "Známka")
                    .font(.headline)
                    .bold()
                    .lineLimit(1)

                if let weight = item.mark.weight {
                    Text("Váha \(weight)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let calc = item.mark.distinctCalculatedText {
                    Text("Vypočteno: \(calc)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Text(item.mark.displayText)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.blue)
                .padding(.trailing, 2)
        }
        .overviewCard(tint: .blue)
    }
}

struct OverviewTimetableCardView: View {
    let lesson: Lesson

    private func statusInfo(at now: Date) -> (text: String, color: Color) {
        if lesson.atom.isCancelled {
            return ("Odpadá", .secondary)
        }
        switch lesson.status(at: now) {
        case .ongoing:
            return ("Probíhá", .green)
        case .finished:
            return ("Proběhla", .secondary)
        case .upcoming:
            if Calendar.current.isDateInToday(lesson.start) {
                return ("Následuje", .orange)
            } else if Calendar.current.isDateInTomorrow(lesson.start) {
                return ("Zítra", .blue)
            } else {
                return (BakiDate.weekdayName(for: lesson.start), .blue)
            }
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let status = statusInfo(at: context.date)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(status.text)
                        .font(.caption2)
                        .bold()
                        .foregroundStyle(status.color)
                        .lineLimit(1)

                    if !lesson.hour.caption.isEmpty {
                        Text("• \(lesson.hour.caption). hod")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if let room = lesson.room?.displayName {
                        Text(room)
                            .font(.caption2)
                            .bold()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.25))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                    }
                }

                Text(lesson.subject?.displayName ?? (lesson.atom.isCancelled ? "Odpadá" : "Hodina"))
                    .font(.headline)
                    .bold()
                    .strikethrough(lesson.atom.isCancelled)
                    .foregroundStyle(lesson.atom.isCancelled ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                HStack {
                    if let timeRange = lesson.hour.timeRange {
                        Text(timeRange)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if let change = lesson.atom.change {
                        ChangeLabel(change: change, iconSize: 8, spacing: 2)
                    }
                }
            }
            .overviewCard(tint: .orange)
        }
    }
}

struct TimetableCarouselView: View {
    let lessons: [Lesson]
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedIndex: Int = 0
    @State private var targetIndex: Int
    @State private var isSettled: Bool
    @State private var settledKey: [String] = []

    init(lessons: [Lesson]) {
        self.lessons = lessons
        let initial = Lesson.focusIndex(in: lessons)
        _targetIndex = State(initialValue: initial)
        _isSettled = State(initialValue: initial == 0)
    }

    var body: some View {
        let lessonKeys = lessons.map(\.id)
        VStack(spacing: 4) {
            SettlingPager(
                ids: Array(lessons.indices),
                selection: $selectedIndex,
                isSettled: isSettled,
                placeholder: lessons.indices.contains(targetIndex) ? targetIndex : nil
            ) { index in
                let lesson = lessons[index]
                cardLink {
                    LessonDetailView(lesson: lesson)
                } card: {
                    OverviewTimetableCardView(lesson: lesson)
                }
            }
            .frame(height: overviewCardHeight)

            CarouselPageIndicator(count: lessons.count, selectedIndex: isSettled ? selectedIndex : targetIndex)
        }
        .task(id: lessonKeys) {
            guard settledKey != lessonKeys else { return }

            let target = Lesson.focusIndex(in: lessons)
            targetIndex = target
            if target == 0 {
                selectedIndex = 0
                isSettled = true
                settledKey = lessonKeys
                return
            }

            // Show the pager only once it has actually moved to the target page.
            isSettled = false
            selectedIndex = 0
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            selectedIndex = target
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            isSettled = true
            settledKey = lessonKeys
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                let target = Lesson.focusIndex(in: lessons)
                targetIndex = target
                selectedIndex = target
                isSettled = true
            }
        }
    }
}

struct OverviewMessageCardView: View {
    let message: KomensMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(message.senderName ?? "Zpráva")
                    .font(.caption2)
                    .bold()
                    .foregroundStyle(.red)
                    .lineLimit(1)

                Spacer()

                if let dateStr = message.effectiveDateString {
                    Text(BakiDate.formatCzechDate(dateStr))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Text(message.title?.nonBlank ?? "Zpráva")
                .font(.headline)
                .bold()
                .lineLimit(1)

            if let text = message.text {
                let preview = cleanHTML(String(text.prefix(400))).replacingOccurrences(of: "\n", with: " ")
                if !preview.isEmpty {
                    Text(preview)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .overviewCard(tint: .red)
    }
}

struct OverviewHomeworkCardView: View {
    let homework: Homework

    private func dueInfo() -> (text: String, color: Color)? {
        guard let due = homework.dueDate else { return nil }
        let info = DueText.describe(due, isPending: !homework.isDone && !homework.isClosed)
        let color: Color = info.color == .purple ? .secondary : info.color
        return (info.text, color)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("Úkol")
                    .font(.caption2)
                    .bold()
                    .foregroundStyle(.green)
                    .lineLimit(1)

                Spacer()

                if let due = dueInfo() {
                    Text(due.text)
                        .font(.caption2)
                        .bold()
                        .foregroundStyle(due.color)
                        .lineLimit(1)
                }
            }

            Text(homework.subjectName)
                .font(.headline)
                .bold()
                .lineLimit(1)

            let preview = homework.contentText.replacingOccurrences(of: "\n", with: " ")
            Text(preview.isEmpty ? "Bez textu" : preview)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .overviewCard(tint: .green)
    }
}

struct OverviewHomeworkDoneCardView: View {
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("Úkoly")
                    .font(.caption2)
                    .bold()
                    .foregroundStyle(.green)
                    .lineLimit(1)

                Text("Vše hotovo")
                    .font(.headline)
                    .bold()
                    .lineLimit(1)

                Text("Žádné nesplněné úkoly")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
        }
        .overviewCard(tint: .green)
    }
}

private struct CarouselIndicatorSkeleton: View {
    var body: some View {
        HStack(spacing: 3) {
            Capsule()
                .fill(Color.primary.opacity(0.25))
                .frame(width: 10, height: 2)
            ForEach(0..<2, id: \.self) { _ in
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 3, height: 2)
            }
        }
        .padding(.top, 1)
        .skeletonPulse()
    }
}

struct MarksCarouselSkeleton: View {
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Matematika")
                        .font(.caption2)
                        .bold()

                    Text("Čtvrtletní práce")
                        .font(.headline)
                        .bold()

                    Text("Váha 10")
                        .font(.caption2)
                }

                Spacer(minLength: 4)

                Text("1")
                    .font(.system(size: 34, weight: .bold))
                    .padding(.trailing, 2)
            }
            .overviewCard(tint: .blue)
            .skeletonPulse()

            CarouselIndicatorSkeleton()
        }
    }
}

struct TimetableCarouselSkeleton: View {
    var body: some View {
        VStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("Další")
                        .font(.caption2)
                        .bold()

                    Text("• 2. hod")
                        .font(.caption2)

                    Spacer()

                    Text("U12")
                        .font(.caption2)
                        .bold()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .clipShape(Capsule())
                }

                Text("Matematika")
                    .font(.headline)
                    .bold()

                Text("08:55 – 09:40")
                    .font(.caption2)
            }
            .overviewCard(tint: .orange)
            .skeletonPulse()

            CarouselIndicatorSkeleton()
        }
    }
}

struct MessagesCarouselSkeleton: View {
    var body: some View {
        VStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Mgr. Jan Novák")
                        .font(.caption2)
                        .bold()
                    Spacer()
                    Text("12. 10.")
                        .font(.caption2)
                }

                Text("Informace k výuce")
                    .font(.headline)
                    .bold()

                Text("Text zprávy z Komens")
                    .font(.caption2)
            }
            .overviewCard(tint: .red)
            .skeletonPulse()

            CarouselIndicatorSkeleton()
        }
    }
}

struct HomeworksCarouselSkeleton: View {
    var body: some View {
        VStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Úkol")
                        .font(.caption2)
                        .bold()
                    Spacer()
                    Text("Zítra")
                        .font(.caption2)
                }

                Text("Matematika")
                    .font(.headline)
                    .bold()

                Text("Pracovní list str. 12")
                    .font(.caption2)
            }
            .overviewCard(tint: .green)
            .skeletonPulse()

            CarouselIndicatorSkeleton()
        }
    }
}

struct OverviewSkeleton: View {
    var tiles: [OverviewTile] = OverviewTile.loadActiveTiles()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(tiles) { tile in
                    switch tile {
                    case .marks: MarksCarouselSkeleton()
                    case .timetable: TimetableCarouselSkeleton()
                    case .messages: MessagesCarouselSkeleton()
                    case .homeworks: HomeworksCarouselSkeleton()
                    }
                }

                NavigationLink("Menu") {}
                    .skeletonPulse()
            }
            .padding(.top, 55)
        }
        .bakiHeader("Baki", blurred: true)
        .allowsHitTesting(false)
    }
}

private struct OverviewTileJiggleModifier: ViewModifier {
    let active: Bool
    let seed: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilted = false

    private var rotationAngle: Double {
        guard active, !reduceMotion else { return 0 }
        let magnitude = 1.25
        let baseDirection = seed.isMultiple(of: 2) ? 1.0 : -1.0
        return (tilted ? magnitude : -magnitude) * baseDirection
    }

    private var duration: Double {
        0.13 + Double(seed % 3) * 0.015
    }

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(rotationAngle))
            .animation(
                active && !reduceMotion
                    ? .easeInOut(duration: duration).repeatForever(autoreverses: true)
                    : .default,
                value: tilted
            )
            .onAppear {
                updateJiggleState()
            }
            .onChange(of: active) {
                updateJiggleState()
            }
            .onChange(of: reduceMotion) {
                updateJiggleState()
            }
    }

    private func updateJiggleState() {
        tilted = active && !reduceMotion
    }
}

private struct OverviewEmptyEditTileCard: View {
    let tile: OverviewTile

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tile.title)
                .font(.caption2)
                .bold()
                .foregroundStyle(tile.tint)
                .lineLimit(1)

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: tile.systemImage)
                    .foregroundStyle(tile.tint)
                Text("Žádná data")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .overviewCard(tint: tile.tint)
    }
}

private struct EditableOverviewWidgetCard<Content: View>: View {
    let tile: OverviewTile
    let isJiggling: Bool
    let seed: Int
    let onRemove: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .allowsHitTesting(false)
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topLeading) {
                Button(action: onRemove) {
                    Image(systemName: "minus.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                        .font(.system(size: 20))
                }
                .buttonStyle(.plain)
                .offset(x: -5, y: -5)
                .accessibilityLabel("Odebrat \(tile.title)")
            }
            .modifier(OverviewTileJiggleModifier(active: isJiggling, seed: seed))
    }
}

private struct AddableOverviewTileRow: View {
    let tile: OverviewTile
    let onAdd: () -> Void

    var body: some View {
        Button(action: onAdd) {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.green)

                Image(systemName: tile.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tile.tint)
                    .frame(width: 16)

                Text(tile.title)
                    .font(.footnote.bold())
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Přidat \(tile.title)")
    }
}

struct Overview: View {
    @Environment(\.scenePhase) private var scenePhase

    /// "Baki", or the open account's name once there are several accounts.
    private let headerTitle: String = {
        guard AccountStore.accounts.count > 1, let account = AccountStore.activeAccount else { return "Baki" }
        return account.title
    }()

    @State private var subjects: [SubjectMarks]
    @State private var timetable: TimetableResponse?
    @State private var receivedMessages: [KomensMessage]
    @State private var noticeMessages: [KomensMessage]
    @State private var homeworkStore: HomeworkStore

    @State private var latestMarks: [SubjectMark]
    @State private var latestMessages: [KomensMessage]
    @State private var displayedDayLessons: [Lesson]

    @State private var activeTiles: [OverviewTile] = OverviewTile.loadActiveTiles()
    @State private var isEditing = false
    @State private var draggingTile: OverviewTile?
    @State private var dragOffset: CGFloat = 0
    @State private var dragOriginOffset: CGFloat = 0

    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var lastLoadedAt: Date?
    @State private var showsSkeleton = false
    @State private var loadFailed = false

    init() {
        let cachedSubjects = BakiClient.shared.cachedMarks()?.subjects ?? []
        let cachedTimetable = BakiClient.shared.cachedTimetable(for: BakiDate.timetableAnchorDate())
            ?? CredentialStorage.cachedTimetable
        let cachedReceived = BakiClient.shared.cachedMessages(type: .received) ?? []
        let cachedNotices = BakiClient.shared.cachedMessages(type: .noticeboard) ?? []

        _subjects = State(initialValue: cachedSubjects)
        _timetable = State(initialValue: cachedTimetable)
        _receivedMessages = State(initialValue: cachedReceived)
        _noticeMessages = State(initialValue: cachedNotices)
        _homeworkStore = State(initialValue: HomeworkStore())

        _latestMarks = State(initialValue: Self.makeLatestMarks(from: cachedSubjects))
        _latestMessages = State(initialValue: Self.makeLatestMessages(cachedReceived + cachedNotices))
        _displayedDayLessons = State(initialValue: Self.lessons(from: cachedTimetable))
    }

    private var availableTiles: [OverviewTile] {
        OverviewTile.allCases.filter { !activeTiles.contains($0) }
    }

    private enum LoadResult {
        case marks(MarksResponse?)
        case timetable(TimetableResponse?)
        case messages(received: [KomensMessage]?, notices: [KomensMessage]?)
        case homeworks(succeeded: Bool)
    }

    private var hasAnyData: Bool {
        timetable != nil || !subjects.isEmpty || !receivedMessages.isEmpty || !noticeMessages.isEmpty || homeworkStore.hasResult
    }

    private var pendingHomeworks: [Homework] {
        Array(
            homeworkStore.homeworks
                .filter { !$0.isDone && !$0.isClosed }
                .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
                .prefix(5)
        )
    }

    private static func makeLatestMarks(from subjects: [SubjectMarks]) -> [SubjectMark] {
        Array(SubjectMark.recent(from: subjects).prefix(5))
    }

    private static func makeLatestMessages(_ messages: [KomensMessage]) -> [KomensMessage] {
        var seen = Set<String>()
        let unique = messages.filter { seen.insert($0.id).inserted }
        let dated = unique.map { ($0, $0.parsedDate ?? .distantPast) }
        return dated.sorted { a, b in
            if a.1 != b.1 {
                return a.1 > b.1
            }
            return (a.0.effectiveDateString ?? "") > (b.0.effectiveDateString ?? "")
        }
        .prefix(5)
        .map(\.0)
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

    private func rebuildLessons() {
        displayedDayLessons = Self.lessons(from: timetable)
    }

    @ViewBuilder
    private func tileView(for tile: OverviewTile) -> some View {
        switch tile {
        case .marks:
            if !latestMarks.isEmpty {
                OverviewCarousel(items: latestMarks) { item in
                    cardLink {
                        MarkDetailView(item: item)
                    } card: {
                        OverviewMarkCardView(item: item)
                    }
                }
            } else if isLoading && subjects.isEmpty {
                MarksCarouselSkeleton()
            }
        case .timetable:
            if !displayedDayLessons.isEmpty {
                TimetableCarouselView(lessons: displayedDayLessons)
            } else if isLoading && timetable == nil {
                TimetableCarouselSkeleton()
            }
        case .messages:
            if !latestMessages.isEmpty {
                OverviewCarousel(items: latestMessages) { message in
                    cardLink {
                        MessageDetailView(message: message)
                    } card: {
                        OverviewMessageCardView(message: message)
                    }
                }
            } else if isLoading && receivedMessages.isEmpty && noticeMessages.isEmpty {
                MessagesCarouselSkeleton()
            }
        case .homeworks:
            if !pendingHomeworks.isEmpty {
                OverviewCarousel(items: pendingHomeworks) { homework in
                    cardLink {
                        HomeworkDetailView(store: homeworkStore, homeworkID: homework.id)
                    } card: {
                        OverviewHomeworkCardView(homework: homework)
                    }
                }
            } else if homeworkStore.hasResult {
                NavigationLink(value: WatchScreen.homework) {
                    OverviewHomeworkDoneCardView()
                }
                .buttonStyle(.plain)
            } else if isLoading {
                HomeworksCarouselSkeleton()
            }
        }
    }

    private func enterEditMode() {
        WKInterfaceDevice.current().play(.click)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            isEditing = true
        }
    }

    private func exitEditMode() {
        WKInterfaceDevice.current().play(.success)
        draggingTile = nil
        dragOffset = 0
        dragOriginOffset = 0
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            isEditing = false
        }
    }

    private func removeTile(_ tile: OverviewTile) {
        WKInterfaceDevice.current().play(.click)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
            activeTiles.removeAll { $0 == tile }
        }
    }

    private func addTile(_ tile: OverviewTile) {
        guard !activeTiles.contains(tile) else { return }
        WKInterfaceDevice.current().play(.click)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
            activeTiles.append(tile)
        }
    }

    @ViewBuilder
    private func editTileCardContent(for tile: OverviewTile) -> some View {
        switch tile {
        case .marks:
            if let first = latestMarks.first {
                OverviewMarkCardView(item: first)
            } else {
                OverviewEmptyEditTileCard(tile: .marks)
            }
        case .timetable:
            if !displayedDayLessons.isEmpty {
                OverviewTimetableCardView(lesson: displayedDayLessons[Lesson.focusIndex(in: displayedDayLessons)])
            } else {
                OverviewEmptyEditTileCard(tile: .timetable)
            }
        case .messages:
            if let first = latestMessages.first {
                OverviewMessageCardView(message: first)
            } else {
                OverviewEmptyEditTileCard(tile: .messages)
            }
        case .homeworks:
            if let first = pendingHomeworks.first {
                OverviewHomeworkCardView(homework: first)
            } else if homeworkStore.hasResult {
                OverviewHomeworkDoneCardView()
            } else {
                OverviewEmptyEditTileCard(tile: .homeworks)
            }
        }
    }

    @ViewBuilder
    private var editableTilesSection: some View {
        if activeTiles.isEmpty {
            Text("Žádné dlaždice")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
        } else if #available(watchOS 27.0, *) {
            VStack(spacing: 12) {
                ForEach(activeTiles) { tile in
                    EditableOverviewWidgetCard(
                        tile: tile,
                        isJiggling: true,
                        seed: OverviewTile.allCases.firstIndex(of: tile) ?? 0,
                        onRemove: { removeTile(tile) }
                    ) {
                        editTileCardContent(for: tile)
                    }
                }
                .reorderable()
            }
            .reorderContainer(for: OverviewTile.self) { difference in
                WKInterfaceDevice.current().play(.click)
                difference.apply(to: &activeTiles)
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
        } else {
            VStack(spacing: 12) {
                ForEach(activeTiles) { tile in
                    let isDragged = draggingTile == tile
                    EditableOverviewWidgetCard(
                        tile: tile,
                        isJiggling: !isDragged,
                        seed: OverviewTile.allCases.firstIndex(of: tile) ?? 0,
                        onRemove: { removeTile(tile) }
                    ) {
                        editTileCardContent(for: tile)
                    }
                    .scaleEffect(isDragged ? 1.04 : 1.0)
                    .shadow(color: .black.opacity(isDragged ? 0.45 : 0), radius: 8, y: 4)
                    .offset(y: isDragged ? dragOffset : 0)
                    .zIndex(isDragged ? 10 : 0)
                    .gesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .named("overviewReorderStack"))
                            .onChanged { value in
                                if draggingTile != tile {
                                    draggingTile = tile
                                    dragOriginOffset = 0
                                    WKInterfaceDevice.current().play(.click)
                                }

                                let stride: CGFloat = 94
                                let displayed = value.translation.height - dragOriginOffset
                                if let index = activeTiles.firstIndex(of: tile) {
                                    if displayed > stride * 0.55, index + 1 < activeTiles.count {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                            activeTiles.swapAt(index, index + 1)
                                        }
                                        dragOriginOffset += stride
                                        WKInterfaceDevice.current().play(.click)
                                    } else if displayed < -stride * 0.55, index - 1 >= 0 {
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                            activeTiles.swapAt(index, index - 1)
                                        }
                                        dragOriginOffset -= stride
                                        WKInterfaceDevice.current().play(.click)
                                    }
                                }
                                dragOffset = value.translation.height - dragOriginOffset
                            }
                            .onEnded { _ in
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    draggingTile = nil
                                    dragOffset = 0
                                    dragOriginOffset = 0
                                }
                            }
                    )
                }
            }
            .coordinateSpace(name: "overviewReorderStack")
            .padding(.horizontal, 6)
            .padding(.top, 4)
        }
    }

    var body: some View {
        Group {
            if showsSkeleton || (isLoading && !hasAnyData && !isEditing) {
                OverviewSkeleton(tiles: activeTiles)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        if isEditing {
                            editableTilesSection

                            if !availableTiles.isEmpty {
                                Text("Přidat")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 4)

                                ForEach(availableTiles) { tile in
                                    AddableOverviewTileRow(tile: tile) {
                                        addTile(tile)
                                    }
                                }
                            }

                            Button("Hotovo") {
                                exitEditMode()
                            }
                            .padding(.top, 4)

                            if activeTiles != OverviewTile.defaultOrder {
                                Button("Výchozí") {
                                    WKInterfaceDevice.current().play(.click)
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                        activeTiles = OverviewTile.defaultOrder
                                    }
                                }
                                .buttonStyle(.plain)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            }
                        } else {
                            if activeTiles.isEmpty {
                                Text("Žádné dlaždice")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 12)
                            } else {
                                ForEach(activeTiles) { tile in
                                    tileView(for: tile)
                                        .simultaneousGesture(
                                            LongPressGesture(minimumDuration: 0.5)
                                                .onEnded { _ in enterEditMode() }
                                        )
                                }
                            }

                            if loadFailed && !isLoading {
                                Text("Data se nepodařilo načíst")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            NavigationLink("Menu", value: WatchScreen.menu)
                                .tint(.blue)

                            HStack(spacing: 14) {
                                Button {
                                    showsSkeleton = true
                                    Task { await loadData() }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.clockwise")
                                        Text("Obnovit")
                                    }
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(isLoading)

                                Button {
                                    enterEditMode()
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "slider.horizontal.3")
                                        Text("Upravit")
                                    }
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 10)
                        }
                    }
                    .padding(.top, 55)
                }
                .scrollDisabled(draggingTile != nil)
                .bakiHeader(isEditing ? "Upravit" : headerTitle, blurred: true)
            }
        }
        .onChange(of: activeTiles) {
            OverviewTile.saveActiveTiles(activeTiles)
        }
        .navigationBarBackButtonHidden(true)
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

    private func loadData() async {
        isLoading = true
        defer { isLoading = false }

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
                    latestMarks = Self.makeLatestMarks(from: subjects)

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
                    latestMessages = Self.makeLatestMessages(receivedMessages + noticeMessages)

                case .homeworks(let succeeded):
                    anySucceeded = anySucceeded || succeeded
                }
            }
        }

        guard !Task.isCancelled else { return }
        showsSkeleton = false
        loadFailed = !anySucceeded
        if anySucceeded {
            lastLoadedAt = Date()
        }
    }
}
