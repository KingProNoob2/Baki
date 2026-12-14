import SwiftUI

extension Day {
    var isToday: Bool {
        BakiDate.parse(date).map(Calendar.current.isDateInToday) ?? false
    }

    /// Why a day has no lessons: its own description, else its type, else "Volno".
    var dayOffText: String {
        if let description = dayDescription?.nonBlank {
            return description
        }
        switch dayType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "" {
        case "holiday": return "Prázdniny"
        case "celebration": return "Svátek"
        case "directorday": return "Ředitelské volno"
        case "weekend": return "Víkend"
        default: return "Volno"
        }
    }
}

/// The timetable in two modes, switched from the toolbar. Day shows one day at a time and swipes
/// between the days of a week; week is the whole week as pages, one day under the other. The
/// current week opens at today either way, and other weeks are behind the rows that end either mode.
struct TimetableScreen: View {
    private enum Mode: String {
        case day = "Den"
        case week = "Týden"

        var systemImage: String {
            switch self {
            case .day: return "calendar.day.timeline.left"
            case .week: return "calendar"
            }
        }

        var other: Mode { self == .day ? .week : .day }
    }

    private static let weekRange = -10...10

    /// The day pager ignores the bottom safe area (so its pages run to the edge), which leaves
    /// their lists no room to scroll the last row up past the display's rounded corner.
    private static let bottomScrollMargin: CGFloat = 28

    @AppStorage("savedMode_timetable") private var storedMode: String = Mode.day.rawValue
    @State private var weekOffset = Self.todayWeekOffset
    @State private var weeks: [Int: TimetableResponse] = Self.initialWeeks()
    @State private var loadedWeeks: Set<Int> = []
    @State private var failedWeeks: Set<Int> = []
    /// Week mode: the current week normally starts at today; this shows its days that are already over.
    @State private var showsEarlierDays = false

    /// Day mode: the day on screen.
    @State private var selectedDayID = ""
    /// Day mode: the day the pager is moving to, shown as a still page until it gets there.
    @State private var targetDayID = ""
    @State private var pagerSettled = false
    /// The days the pager last settled on, so fresh data for the same week leaves the page alone.
    @State private var settledDayIDs: [String] = []

    private var mode: Mode {
        Mode(rawValue: storedMode) ?? .day
    }

    private var isCurrentWeek: Bool {
        weekOffset == Self.todayWeekOffset
    }

    var body: some View {
        let timetable = weeks[weekOffset]

        Group {
            if timetable == nil && !loadedWeeks.contains(weekOffset) {
                TimetableSkeleton()
            } else if failedWeeks.contains(weekOffset) {
                WatchErrorView(message: "Rozvrh se nepodařilo načíst") {
                    let offset = weekOffset
                    failedWeeks.remove(offset)
                    loadedWeeks.remove(offset)
                    Task { await loadTimetable(offset: offset) }
                }
            } else if mode == .day {
                dayPager(timetable)
                    // Another week gets a new pager, which then moves to that week's day.
                    .id(weekOffset)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                TimelineView(.everyMinute) { context in
                    weekList(timetable, now: context.date)
                }
                // Another week (or the earlier days) gets new pages, which start at the first.
                .id("\(weekOffset)-\(showsEarlierDays)")
            }
        }
        .sectionScreen(.timetable)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    switchMode()
                } label: {
                    Image(systemName: mode.other.systemImage)
                }
                .accessibilityLabel(mode == .day ? "Zobrazit celý týden" : "Zobrazit po dnech")
            }
        }
        .task(id: weekOffset) {
            await loadTimetable(offset: weekOffset)
        }
        .refreshable {
            await loadTimetable(offset: weekOffset)
        }
    }

    private func switchMode() {
        showsEarlierDays = false
        // The pager is built again when day mode comes back, so it has to settle again.
        settledDayIDs = []
        pagerSettled = false
        withAnimation {
            storedMode = mode.other.rawValue
        }
    }

    private func show(week offset: Int) {
        showsEarlierDays = false
        // The new week's pager starts hidden behind a still page of the day it will move to.
        settledDayIDs = []
        targetDayID = ""
        pagerSettled = false
        weekOffset = offset
    }

    // MARK: Day mode

    /// The system's own sideways pager with a list per day: a swipe changes the day, and the
    /// Digital Crown and an up-and-down drag scroll the day on screen.
    @ViewBuilder
    private func dayPager(_ timetable: TimetableResponse?) -> some View {
        let days = timetable?.days ?? []
        let ids = days.map(\.id)

        if days.isEmpty {
            List {
                noTimetableRow
                weekNavigation(hidesEarlierDays: false)
            }
        } else {
            SettlingPager(
                ids: ids,
                selection: $selectedDayID,
                isSettled: pagerSettled,
                placeholder: ids.contains(targetDayID) ? targetDayID : Self.preferredDay(in: days, weekOffset: weekOffset)?.id
            ) { id in
                if let index = ids.firstIndex(of: id) {
                    dayPage(days[index], isFirst: index == 0, isLast: index == days.count - 1, timetable: timetable)
                }
            }
            .task(id: ids) {
                await settle(on: days)
            }
        }
    }

    private func dayPage(_ day: Day, isFirst: Bool, isLast: Bool, timetable: TimetableResponse?) -> some View {
        let lessons = timetable?.lessons(in: day) ?? []

        return TimelineView(.everyMinute) { context in
            List {
                Section {
                    if lessons.isEmpty {
                        dayOffRow(day)
                    } else {
                        ForEach(lessons) { lesson in
                            lessonRow(lesson, now: context.date)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .opacity(isFirst ? 0 : 1)
                        Text(dayTitle(for: day, short: true))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.right")
                            .opacity(isLast ? 0 : 1)
                    }
                    .imageScale(.small)
                    .frame(maxWidth: .infinity)
                    .textCase(nil)
                    .accessibilityElement(children: .combine)
                }

                weekNavigation(hidesEarlierDays: false)
            }
            .contentMargins(.bottom, Self.bottomScrollMargin, for: .scrollContent)
            // On the page itself too, so the large title follows this day's list as it scrolls.
            .sectionScreen(.timetable)
        }
    }

    /// The day a week opens on: today in the current week (else its next day), the first day of any other.
    private static func preferredDay(in days: [Day], weekOffset: Int) -> Day? {
        guard weekOffset == todayWeekOffset else { return days.first }
        if let today = days.first(where: \.isToday) {
            return today
        }
        let startOfToday = Calendar.current.startOfDay(for: Date())
        return days.first { (BakiDate.parse($0.date) ?? .distantPast) >= startOfToday } ?? days.first
    }

    /// Moves the pager to the week's preferred day, and shows it only once it is there.
    private func settle(on days: [Day]) async {
        let ids = days.map(\.id)
        guard let first = ids.first, settledDayIDs != ids else { return }

        let target = Self.preferredDay(in: days, weekOffset: weekOffset)?.id ?? first
        targetDayID = target
        if target == first {
            selectedDayID = first
            pagerSettled = true
            settledDayIDs = ids
            return
        }

        pagerSettled = false
        selectedDayID = first
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled else { return }
        selectedDayID = target
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled else { return }
        pagerSettled = true
        settledDayIDs = ids
    }

    // MARK: Week mode

    /// A page per day, one under the other: the Digital Crown scrolls through a day and on into
    /// the next. The rows to other weeks end the last day.
    @ViewBuilder
    private func weekList(_ timetable: TimetableResponse?, now: Date) -> some View {
        let allDays = timetable?.days ?? []
        let days = visibleDays(allDays)

        if days.isEmpty {
            List {
                if !isCurrentWeek {
                    weekLabel
                }
                noTimetableRow
                weekNavigation(hidesEarlierDays: false)
            }
        } else {
            TabView {
                ForEach(days) { day in
                    let lessons = timetable?.lessons(in: day) ?? []

                    List {
                        if day.id == days.first?.id, !isCurrentWeek {
                            weekLabel
                        }

                        Section {
                            if lessons.isEmpty {
                                dayOffRow(day)
                            } else {
                                ForEach(lessons) { lesson in
                                    lessonRow(lesson, now: now)
                                }
                            }
                        } header: {
                            ListHeader(dayTitle(for: day, short: false))
                        }

                        if day.id == days.last?.id {
                            weekNavigation(hidesEarlierDays: days.count < allDays.count)
                        }
                    }
                    .sectionScreen(.timetable)
                }
            }
            .tabViewStyle(.verticalPage)
        }
    }

    /// Which week this is, at the top of every week but the current one.
    private var weekLabel: some View {
        VStack(spacing: 1) {
            Text(Self.weekTitle(for: weekOffset))
                .font(.headline)
            if let range = Self.weekRangeText(for: weekOffset) {
                Text(range)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
    }

    /// The current week from today on (all of it once the earlier days were asked for, or when
    /// nothing of it is left); every day of any other week.
    private func visibleDays(_ days: [Day]) -> [Day] {
        guard isCurrentWeek, !showsEarlierDays else { return days }
        let startOfToday = Calendar.current.startOfDay(for: Date())
        let remaining = days.filter { (BakiDate.parse($0.date) ?? .distantPast) >= startOfToday }
        return remaining.isEmpty ? days : remaining
    }

    // MARK: Shared rows

    /// The rows that end either mode: this week's earlier days (week mode), the neighbouring weeks,
    /// and the way back to today.
    private func weekNavigation(hidesEarlierDays: Bool) -> some View {
        Section {
            if hidesEarlierDays {
                weekButton("Dřívější dny", systemImage: "arrow.up") {
                    showsEarlierDays = true
                }
            }
            if weekOffset < Self.weekRange.upperBound {
                weekButton("Další týden", systemImage: "chevron.right") {
                    show(week: weekOffset + 1)
                }
            }
            if weekOffset > Self.weekRange.lowerBound {
                weekButton("Předchozí týden", systemImage: "chevron.left") {
                    show(week: weekOffset - 1)
                }
            }
            if !isCurrentWeek {
                weekButton("Zpět na dnešek", systemImage: "arrow.uturn.backward") {
                    show(week: Self.todayWeekOffset)
                }
            }
        }
    }

    private func weekButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote)
        }
    }

    private var noTimetableRow: some View {
        Text("Žádný rozvrh")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
    }

    private func dayOffRow(_ day: Day) -> some View {
        Text(day.dayOffText)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .listRowBackground(Color.clear)
    }

    /// "Dnes · pondělí 14. 12.", "Zítra · úterý 15. 12.", "Středa 16. 12."; the short form, for the
    /// day pager's narrower heading, leaves the weekday out next to Dnes and Zítra.
    private func dayTitle(for day: Day, short: Bool) -> String {
        let date = BakiDate.parse(day.date)
        let name = BakiDate.weekdayName(dayOfWeek: day.dayOfWeek, date: date)
        guard let date else { return name }
        let shortDate = Self.shortDateFormatter.string(from: date)
        let relative: String? = Calendar.current.isDateInToday(date)
            ? "Dnes"
            : (Calendar.current.isDateInTomorrow(date) ? "Zítra" : nil)
        guard let relative else { return "\(name) \(shortDate)" }
        return short ? "\(relative) · \(shortDate)" : "\(relative) · \(name.lowercased()) \(shortDate)"
    }

    private func lessonRow(_ lesson: Lesson, now: Date) -> some View {
        let atom = lesson.atom
        let status = lesson.status(at: now)
        let isCurrent = !atom.isCancelled && status == .ongoing
        let isOver = status == .finished || atom.isCancelled

        let hourColor: Color = isCurrent
            ? BakiStatus.now
            : (atom.change != nil ? BakiStatus.changed : (isOver ? .secondary : .primary))
        let timeAndRoom = [lesson.hour.timeRange, lesson.room?.displayName]
            .compactMap { $0 }
            .joined(separator: " · ")

        return NavigationLink {
            LessonDetailView(lesson: lesson)
        } label: {
            BakiRow(
                lesson.subject?.displayName ?? (atom.isCancelled ? "Odpadá" : "Hodina"),
                subtitle: atom.change?.displayDescription ?? timeAndRoom,
                subtitleColor: atom.change != nil ? BakiStatus.changed : nil,
                dimmed: isOver,
                struck: atom.isCancelled,
                leading: {
                    ValueText(text: lesson.hour.caption.isEmpty ? "–" : "\(lesson.hour.caption).", color: hourColor)
                        .frame(minWidth: 24, alignment: .leading)
                },
                trailing: {
                    if isCurrent {
                        StatusChip(text: "Teď", color: BakiStatus.now)
                    }
                }
            )
        }
        .tintedRow(isCurrent ? BakiStatus.now : nil)
    }

    // MARK: Loading

    private func loadTimetable(offset: Int) async {
        let updatesCache = offset == Self.todayWeekOffset
        let date = offset == 0 ? nil : Self.weekInterval(for: offset)?.start
        do {
            let response = try await BakiClient.shared.fetchTimetable(date: date, updatesCache: updatesCache)
            guard !Task.isCancelled else { return }
            weeks[offset] = response
            failedWeeks.remove(offset)
            loadedWeeks.insert(offset)
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            if weeks[offset] == nil {
                failedWeeks.insert(offset)
            }
            loadedWeeks.insert(offset)
        }
    }

    /// The week the timetable opens on: this week, or next week on weekends.
    private static var todayWeekOffset: Int {
        BakiDate.mondayFirstCalendar.isDate(BakiDate.timetableAnchorDate(), equalTo: Date(), toGranularity: .weekOfYear) ? 0 : 1
    }

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "cs_CZ")
        formatter.dateFormat = "d. M."
        return formatter
    }()

    private static func weekInterval(for offset: Int) -> DateInterval? {
        let calendar = BakiDate.mondayFirstCalendar
        guard let shifted = calendar.date(byAdding: .weekOfYear, value: offset, to: Date()) else { return nil }
        return calendar.dateInterval(of: .weekOfYear, for: shifted)
    }

    private static func initialWeeks() -> [Int: TimetableResponse] {
        var result: [Int: TimetableResponse] = [:]
        // The shared copy is decoded at most once instead of once per week without its own cache.
        var shared: TimetableResponse??
        for offset in weekRange {
            guard let week = weekInterval(for: offset) else { continue }
            if let cached = BakiClient.shared.cachedTimetableWeek(for: week.start) {
                result[offset] = cached
                continue
            }
            if shared == nil { shared = .some(CredentialStorage.cachedTimetable) }
            if let fallback = BakiClient.shared.sharedTimetable(ifCovering: week.start, shared: shared ?? nil) {
                result[offset] = fallback
            }
        }
        return result
    }

    private static func weekTitle(for offset: Int) -> String {
        switch offset {
        case 0: return "Tento týden"
        case 1: return "Příští týden"
        case -1: return "Minulý týden"
        case 2...4: return "Za \(offset) týdny"
        case 5...: return "Za \(offset) týdnů"
        default: return "Před \(-offset) týdny"
        }
    }

    private static func weekRangeText(for offset: Int) -> String? {
        guard let start = weekInterval(for: offset)?.start,
              let friday = BakiDate.mondayFirstCalendar.date(byAdding: .day, value: 4, to: start) else { return nil }
        return "\(shortDateFormatter.string(from: start)) – \(shortDateFormatter.string(from: friday))"
    }
}

struct TimetableSkeleton: View {
    var body: some View {
        List {
            Section {
                ForEach(1...4, id: \.self) { index in
                    BakiRow(
                        "Matematika",
                        subtitle: "08:55 – 09:40 · 214",
                        leading: { ValueText(text: "\(index).").frame(minWidth: 24, alignment: .leading) }
                    )
                }
            } header: {
                ListHeader("Dnes · pondělí 19. 10.")
            }
        }
        .skeletonPulse()
        .allowsHitTesting(false)
    }
}

struct LessonDetailView: View {
    let lesson: Lesson

    private var tint: Color { WatchSection.timetable.tint }

    private var dayLine: String {
        let day = lesson.day
        let date = BakiDate.parse(day.date)
        let title = BakiDate.weekdayName(dayOfWeek: day.dayOfWeek, date: date)
        guard date != nil else { return title }
        return "\(title), \(BakiDate.formatCzechDate(day.date))"
    }

    var body: some View {
        let atom = lesson.atom
        let hour = lesson.hour

        DetailScroll {
            SubjectTitleHeader(
                title: lesson.subject?.fullName.nonBlank ?? "Hodina",
                abbrev: lesson.subject?.distinctAbbrev,
                tint: tint
            )

            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(hour.caption.isEmpty ? "Hodina" : "\(hour.caption). hodina")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let timeRange = hour.timeRange {
                        Text(timeRange)
                            .font(.headline)
                    }
                    if let room = lesson.room?.displayName {
                        StatusChip(text: room)
                    }
                }

                Spacer(minLength: 4)

                if !hour.caption.isEmpty {
                    ValueText(text: "\(hour.caption).", style: .title, color: tint)
                }
            }
            .heroCard(tint: tint)

            if let change = atom.change {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(BakiStatus.changed)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(atom.isCancelled ? "Hodina odpadá" : change.displayTypeName)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(BakiStatus.changed)

                        Text(change.displayDescription)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .heroCard(tint: BakiStatus.changed)
            }

            VStack(alignment: .leading, spacing: 8) {
                InfoRow(icon: "calendar", title: "Den", subtitle: dayLine)

                if let teacher = lesson.teacher?.displayName.nonBlank {
                    InfoRow(icon: "person", title: "Vyučující", subtitle: teacher)
                }
            }

            if let theme = atom.theme?.nonBlank {
                DetailTextSection(icon: "text.book.closed", title: "Téma", text: theme)
            }

            if let notice = atom.notice?.nonBlank {
                DetailTextSection(icon: "info.circle", title: "Poznámka", text: notice)
            }
        }
        .sectionBackground(.timetable)
    }
}
