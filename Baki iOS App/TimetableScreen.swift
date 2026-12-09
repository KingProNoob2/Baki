import SwiftUI

enum LessonStatus: Equatable {
    case none
    case past
    case active(progress: Double, minutesLeft: Int)
    case next(minutesUntil: Int)

    var isActive: Bool {
        if case .active = self { return true }
        return false
    }

    var isNext: Bool {
        if case .next = self { return true }
        return false
    }
}

/// View modes of the Rozvrh screen. The raw values are persisted by `SavedMode`.
enum TimetableMode: String, CaseIterable, Identifiable {
    case day = "Den"
    case week = "Týden"
    case calendar = "Kalendář"
    case permanent = "Stálý"

    var id: Self { self }

    var systemImage: String {
        switch self {
        case .day: return "calendar.day.timeline.left"
        case .week: return "calendar"
        case .calendar: return "calendar.badge.clock"
        case .permanent: return "tablecells"
        }
    }
}

struct TimetableLessonItem: Identifiable {
    let id: String
    let index: Int
    let atom: Atom
}

/// Identifies a lesson picked in a list.
struct LessonSelection: Hashable {
    let dayID: String
    let atomID: String
}

/// A lesson with the day and timetable it belongs to: everything its row and detail need.
struct SelectedLesson {
    let day: Day
    let atom: Atom
    let timetable: TimetableResponse?

    var id: LessonSelection { LessonSelection(dayID: day.id, atomID: atom.id) }
}

extension Day {
    /// "Pondělí", from the date when there is one.
    var weekdayName: String {
        BakiDate.weekdayName(dayOfWeek: dayOfWeek, date: BakiDate.parse(date))
    }

    /// "15. 1.", or nil when the day has no date.
    var shortDateText: String? {
        BakiDate.parse(date).map { TimetableLogic.shortDateFormatter.string(from: $0) }
    }
}

enum TimetableLogic {
    static let weekRange = -10...10

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }()

    static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "cs_CZ")
        formatter.dateFormat = "d. M."
        return formatter
    }()

    /// Today's weekday, Monday = 1 … Sunday = 7.
    private static var currentWeekday: Int {
        (Calendar.current.component(.weekday, from: Date()) + 5) % 7 + 1
    }

    /// The weekday the timetable opens on: today, or next Monday at the weekend.
    static var todayWeekday: Int { currentWeekday >= 6 ? 1 : currentWeekday }

    /// The week the timetable opens on: this one, or next week at the weekend.
    static var todayWeekOffset: Int { currentWeekday >= 6 ? 1 : 0 }

    /// Where `date` is in the timetable: its week offset from this week and its weekday (Monday = 1).
    static func position(of date: Date) -> (weekOffset: Int, weekday: Int)? {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: Date())?.start,
              let dateWeek = calendar.dateInterval(of: .weekOfYear, for: date)?.start,
              let offset = calendar.dateComponents([.weekOfYear], from: thisWeek, to: dateWeek).weekOfYear,
              weekRange.contains(offset) else { return nil }
        return (offset, (calendar.component(.weekday, from: date) + 5) % 7 + 1)
    }

    static func weekInterval(for offset: Int) -> DateInterval? {
        guard let shifted = calendar.date(byAdding: .weekOfYear, value: offset, to: Date()) else { return nil }
        return calendar.dateInterval(of: .weekOfYear, for: shifted)
    }

    @MainActor
    static func initialWeeks() -> [Int: TimetableResponse] {
        var result: [Int: TimetableResponse] = [:]
        for offset in weekRange {
            guard let week = weekInterval(for: offset),
                  let cached = BakiClient.shared.cachedTimetable(for: week.start) else { continue }
            result[offset] = cached
        }
        if result.isEmpty, let cached = CredentialStorage.cachedTimetable {
            for offset in [0, 1] {
                if let week = weekInterval(for: offset),
                   cached.days.contains(where: { guard let d = BakiDate.parse($0.date) else { return false }; return d >= week.start && d < week.end }) {
                    return [offset: cached]
                }
            }
        }
        return result
    }

    static func weekRangeText(for offset: Int) -> String? {
        guard let start = weekInterval(for: offset)?.start,
              let friday = calendar.date(byAdding: .day, value: 4, to: start) else { return nil }
        return "\(shortDateFormatter.string(from: start)) – \(shortDateFormatter.string(from: friday))"
    }

    /// `weekday` if `days` has it, else the first day's weekday.
    static func weekday(_ weekday: Int, in days: [Day]) -> Int {
        days.contains { $0.dayOfWeek == weekday } ? weekday : (days.first?.dayOfWeek ?? weekday)
    }

    static func lessonRowID(day: Day, index: Int) -> String {
        "\(day.id)|\(index)"
    }

    static func lessonItems(from lessons: [Atom], in day: Day) -> [TimetableLessonItem] {
        lessons.enumerated().map { index, atom in
            TimetableLessonItem(id: lessonRowID(day: day, index: index), index: index, atom: atom)
        }
    }

    /// The lesson a `lessonRowID` points to.
    static func lesson(rowID: String, in timetable: TimetableResponse) -> SelectedLesson? {
        guard let separator = rowID.lastIndex(of: "|"),
              let index = Int(rowID[rowID.index(after: separator)...]),
              let day = timetable.days.first(where: { $0.id == rowID[..<separator] }) else { return nil }
        let lessons = lessons(in: day)
        guard lessons.indices.contains(index) else { return nil }
        return SelectedLesson(day: day, atom: lessons[index], timetable: timetable)
    }

    /// The selected lesson, if the timetable still has it.
    static func lesson(_ selection: LessonSelection, in timetable: TimetableResponse) -> SelectedLesson? {
        guard let day = timetable.days.first(where: { $0.id == selection.dayID }),
              let atom = lessons(in: day).first(where: { $0.id == selection.atomID }) else { return nil }
        return SelectedLesson(day: day, atom: atom, timetable: timetable)
    }

    static func lessons(in day: Day) -> [Atom] {
        day.atoms.filter { $0.subjectId != nil || $0.change != nil }
    }

    static func statuses(for lessons: [Atom], in day: Day, timetable: TimetableResponse?, now: Date) -> [Int: LessonStatus] {
        guard let date = BakiDate.parse(day.date), Calendar.current.isDateInToday(date) else { return [:] }

        var result: [Int: LessonStatus] = [:]
        var foundNext = false
        for (index, atom) in lessons.enumerated() {
            guard let hour = timetable?.hour(id: atom.hourId), let dates = hour.dates(on: date) else { continue }
            if dates.end <= now {
                result[index] = .past
            } else if dates.start <= now && !atom.isCancelled {
                let total = dates.end.timeIntervalSince(dates.start)
                let progress = total > 0 ? now.timeIntervalSince(dates.start) / total : 0
                let minutesLeft = Int(ceil(dates.end.timeIntervalSince(now) / 60))
                result[index] = .active(progress: progress, minutesLeft: minutesLeft)
            } else if !foundNext && !atom.isCancelled && dates.start > now {
                foundNext = true
                result[index] = .next(minutesUntil: Int(ceil(dates.start.timeIntervalSince(now) / 60)))
            }
        }
        return result
    }

    static func isToday(_ day: Day) -> Bool {
        BakiDate.parse(day.date).map(Calendar.current.isDateInToday) ?? false
    }
}

/// The weekly timetables around today and the permanent timetable, shared by the iOS and Mac
/// screens: they start from the cache and refresh from the server.
@Observable
final class TimetableStore {
    private(set) var weeks: [Int: TimetableResponse] = TimetableLogic.initialWeeks()
    /// Which lessons the student missed (excused, unexcused, school event…), for weeks that have started.
    private(set) var absences: [Int: LessonAbsences] = TimetableStore.cachedAbsences()
    /// Bumped every time a week or its absences are fetched, so views showing it refresh.
    private(set) var weekVersions: [Int: Int] = [:]
    /// Weeks whose fetch failed with no cached copy to show.
    private(set) var failedWeeks: Set<Int> = []

    let permanent: RemoteStore<TimetableResponse?> = RemoteStore(
        cached: BakiClient.shared.cachedPermanentTimetable(),
        placeholder: nil,
        prepare: { $0 }
    ) {
        try await BakiClient.shared.fetchPermanentTimetable()
    }

    /// True until a week without a cached copy has finished its first fetch.
    func isLoadingFirstTime(week offset: Int) -> Bool {
        weeks[offset] == nil && !failedWeeks.contains(offset)
    }

    /// Fetches a week, then its neighbours that aren't loaded yet, so swiping to them is instant.
    func loadWeek(_ offset: Int) async {
        await fetchWeek(offset)
        for neighbour in [offset + 1, offset - 1]
        where TimetableLogic.weekRange.contains(neighbour) && weeks[neighbour] == nil {
            await fetchWeek(neighbour)
        }
    }

    func fetchWeek(_ offset: Int) async {
        // Only the current week becomes the widget's timetable.
        let updatesCache = offset == TimetableLogic.todayWeekOffset
        let date = offset == 0 ? nil : TimetableLogic.weekInterval(for: offset)?.start
        do {
            let response = try await BakiClient.shared.fetchTimetable(date: date, updatesCache: updatesCache)
            guard !Task.isCancelled else { return }
            weeks[offset] = response
            weekVersions[offset, default: 0] += 1
            failedWeeks.remove(offset)
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            if weeks[offset] == nil {
                failedWeeks.insert(offset)
            }
        }
        await fetchAbsences(offset)
    }

    /// Absences only exist for lessons that have already happened, so future weeks are skipped.
    private static func absenceWeekStart(_ offset: Int) -> Date? {
        guard let start = TimetableLogic.weekInterval(for: offset)?.start, start <= Date() else { return nil }
        return start
    }

    private static func cachedAbsences() -> [Int: LessonAbsences] {
        guard let studentId = BakiClient.shared.cachedUser()?.studentIdForTimetable else { return [:] }
        var result: [Int: LessonAbsences] = [:]
        for offset in TimetableLogic.weekRange {
            guard let start = absenceWeekStart(offset),
                  let cached = BakiClient.shared.cachedStudentTimetableAbsence(studentId: studentId, weekStart: start) else { continue }
            result[offset] = LessonAbsences(cached)
        }
        return result
    }

    /// Failures are ignored: the timetable is still usable without the absence marks.
    private func fetchAbsences(_ offset: Int) async {
        guard let start = Self.absenceWeekStart(offset),
              let studentId = await BakiClient.shared.resolveStudentIdForTimetable(),
              let response = try? await BakiClient.shared.fetchStudentTimetableAbsence(
                  studentId: studentId,
                  from: start,
                  to: AbsenceTimetableLogic.weekEndDate(for: start)
              ),
              !Task.isCancelled else { return }
        let lookup = LessonAbsences(response)
        if absences[offset] != lookup {
            absences[offset] = lookup
            weekVersions[offset, default: 0] += 1
        }
    }

    /// Shows the week as loading again and refetches it.
    func retryWeek(_ offset: Int) async {
        failedWeeks.remove(offset)
        await fetchWeek(offset)
    }
}

#if os(iOS)
struct TimetableScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var store = TimetableStore()
    @State private var mode: TimetableMode = SavedMode.load("timetable", default: .day)
    @State private var weekOffset = TimetableLogic.todayWeekOffset
    @State private var selectedWeekday = TimetableLogic.todayWeekday
    /// Position of the day pager or the calendar pager (never both on screen).
    @State private var pagerPosition = ScrollPosition(id: TimetableLogic.todayWeekday)
    @State private var dayHeights: [Int: CGFloat] = [:]
    @AppStorage(TimetableCalendarLayout.hourHeightKey) private var calendarStoredHourHeight = TimetableCalendarLayout.defaultHourHeight
    @State private var calendarLiveHourHeight: CGFloat?
    @State private var calendarViewportHeight: CGFloat = 0
    @State private var scrollContainerSize: CGSize = .zero
    @State private var expandedViewportHeight: CGFloat = 0
    /// Mirrors !isShowingToday but changes inside withAnimation, so only the toolbar animates.
    @State private var showsTodayButton = false
    @State private var selectedLesson: LessonSelection?

    nonisolated private struct DayPageGeometry: Equatable, Sendable {
        let weekOffset: Int
        let height: CGFloat
    }

    nonisolated private struct ScrollViewportGeometry: Equatable, Sendable {
        let containerWidth: CGFloat
        let containerHeight: CGFloat
        let safeHeight: CGFloat
    }

    private var calendarHourHeight: CGFloat {
        TimetableCalendarLayout.hourHeight(live: calendarLiveHourHeight, stored: calendarStoredHourHeight)
    }

    private var isShowingToday: Bool {
        mode == .permanent || (weekOffset == TimetableLogic.todayWeekOffset && (mode == .week || selectedWeekday == TimetableLogic.todayWeekday))
    }

    private var activeTimetable: TimetableResponse? {
        mode == .permanent ? store.permanent.value : store.weeks[weekOffset]
    }

    /// The day shown in day/calendar mode, nil in week/permanent mode or before the week has loaded.
    private var selectedDay: Day? {
        guard mode == .day || mode == .calendar, let days = store.weeks[weekOffset]?.days, !days.isEmpty else { return nil }
        return days.first { $0.dayOfWeek == selectedWeekday } ?? days[0]
    }

    /// In a Duo split a tapped lesson is selected for the detail pane; otherwise it is pushed.
    private var selectLesson: ((LessonSelection) -> Void)? {
        duoSplit.isActive ? { selectedLesson = $0 } : nil
    }

    /// The lesson in the Duo detail pane: the one the user picked, else the running, next or first
    /// lesson of the shown day.
    private func resolvedLesson(now: Date) -> SelectedLesson? {
        guard let timetable = activeTimetable else { return nil }
        if let selectedLesson, let lesson = TimetableLogic.lesson(selectedLesson, in: timetable) {
            return lesson
        }
        guard duoSplit.isActive,
              let day = selectedDay ?? timetable.days.first(where: { TimetableLogic.isToday($0) }) ?? timetable.days.first else {
            return nil
        }
        let lessons = TimetableLogic.lessons(in: day)
        guard !lessons.isEmpty else { return nil }
        let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: now)
        let index = lessons.indices.first { statuses[$0]?.isActive == true }
            ?? lessons.indices.first { statuses[$0]?.isNext == true }
            ?? 0
        return SelectedLesson(day: day, atom: lessons[index], timetable: timetable)
    }

    /// Floating glass button showing the selected day; opens a system glass menu to pick another.
    @ViewBuilder
    private var dayMenuButton: some View {
        if let selected = selectedDay, let days = store.weeks[weekOffset]?.days {
            let dayNumber = BakiDate.parse(selected.date).map { Calendar.current.component(.day, from: $0) }

            Menu {
                Picker("Den", selection: Binding(
                    get: { selected.dayOfWeek },
                    set: { weekday in withAnimation { selectedWeekday = weekday } }
                )) {
                    ForEach(days) { day in
                        Text([day.weekdayName, day.shortDateText].compactMap { $0 }.joined(separator: " "))
                            .tag(day.dayOfWeek)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                VStack(spacing: 0) {
                    Text(String(selected.weekdayName.prefix(2)))
                        .font(.caption2.weight(.semibold))
                    Text(dayNumber.map(String.init) ?? "")
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
                .frame(width: 56, height: 56)
                .foregroundStyle(.primary)
            }
            // Keep Monday at the top even though the menu opens upwards.
            .menuOrder(.fixed)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Vybrat den")
            .accessibilityValue(selected.weekdayName)
        }
    }

    var body: some View {
        DuoAdaptiveSplit(primaryRatio: 0.48) {
            TimelineView(.everyMinute) { context in
                content(now: context.date)
            }
            .duoFloatingOverlay(isVisible: selectedDay != nil) {
                dayMenuButton
            }
        } secondary: {
            TimelineView(.everyMinute) { context in
                detailPane(now: context.date)
            }
        }
        .navigationTitle("Rozvrh")
        .duoPrefersTabBarCompression()
        .onChange(of: mode) { SavedMode.save("timetable", mode) }
        .onAppear { showsTodayButton = !isShowingToday }
        .onChange(of: isShowingToday) { _, showing in
            withAnimation { showsTodayButton = !showing }
        }
        .modifier(TimetableToolbar(
            showsTodayButton: showsTodayButton,
            weekOffset: weekOffset,
            mode: $mode,
            goToToday: goToToday,
            changeWeek: changeWeek
        ))
        .onChange(of: NotificationService.shared.pendingTarget, initial: true) {
            guard let day = NotificationService.shared.takePendingItem(for: .timetable)?.day else { return }
            showNotifiedDay(day)
        }
        .task(id: weekOffset) { await store.loadWeek(weekOffset) }
        .task(id: mode) {
            if mode == .permanent && store.permanent.value == nil {
                await store.permanent.load()
            }
        }
    }

    @ViewBuilder
    private func detailPane(now: Date) -> some View {
        if let lesson = resolvedLesson(now: now) {
            LessonDetailView(lesson: lesson, isEmbeddedInSplit: true)
        } else {
            ContentUnavailableView(
                "Vyberte hodinu",
                systemImage: "calendar",
                description: Text("Klepnutím na hodinu zobrazíte její podrobnosti.")
            )
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        // Resolved once per minute tick and passed down, so rows don't each resolve it.
        let selectedID = duoSplit.isActive ? resolvedLesson(now: now)?.id : nil

        if mode == .permanent {
            let timetable = store.permanent.value
            loadingStates(
                of: timetable,
                showsSkeleton: timetable == nil && store.permanent.isLoading,
                failed: timetable == nil && store.permanent.loadFailed,
                failureTitle: "Stálý rozvrh se nepodařilo načíst",
                emptyTitle: "Žádný stálý rozvrh",
                emptyImage: "tablecells",
                reload: { await store.permanent.load() }
            ) { days in
                lessonList(days: days, timetable: timetable, now: nil, selectedID: selectedID) {
                    await store.permanent.load()
                }
            }
        } else {
            let timetable = store.weeks[weekOffset]
            loadingStates(
                of: timetable,
                showsSkeleton: store.isLoadingFirstTime(week: weekOffset),
                failed: store.failedWeeks.contains(weekOffset),
                failureTitle: "Rozvrh se nepodařilo načíst",
                emptyTitle: "Žádný rozvrh",
                emptyImage: "calendar",
                reload: { await store.retryWeek(weekOffset) }
            ) { days in
                if mode == .week {
                    lessonList(days: days, timetable: timetable, now: now, selectedID: selectedID, absences: store.absences[weekOffset]) {
                        await store.fetchWeek(weekOffset)
                    }
                } else if mode == .calendar {
                    calendarView(days: days, timetable: timetable, now: now, selectedID: selectedID)
                } else {
                    dayList(days: days, timetable: timetable, now: now, selectedID: selectedID)
                }
            }
        }
    }

    /// Skeleton during the first load, an error with a retry button, an empty state, or the days.
    @ViewBuilder
    private func loadingStates<Days: View>(
        of timetable: TimetableResponse?,
        showsSkeleton: Bool,
        failed: Bool,
        failureTitle: LocalizedStringKey,
        emptyTitle: LocalizedStringKey,
        emptyImage: String,
        reload: @escaping () async -> Void,
        @ViewBuilder days content: ([Day]) -> Days
    ) -> some View {
        let days = timetable?.days ?? []

        if showsSkeleton {
            TimetableSkeleton()
        } else if days.isEmpty && failed {
            ContentUnavailableView {
                Label(failureTitle, systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Zkusit znovu") { Task { await reload() } }
            }
        } else if days.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: emptyImage)
                .refreshable { await reload() }
        } else {
            content(days)
        }
    }

    /// Every day as a list section: the week with live lesson states, or the permanent timetable
    /// (`now` nil) with plain day headers.
    private func lessonList(
        days: [Day],
        timetable: TimetableResponse?,
        now: Date?,
        selectedID: LessonSelection?,
        absences: LessonAbsences? = nil,
        refresh: @escaping () async -> Void
    ) -> some View {
        ScrollViewReader { proxy in
            GroupedList {
                ForEach(days) { day in
                    let lessons = TimetableLogic.lessons(in: day)
                    let statuses = now.map { TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: $0) } ?? [:]
                    Section {
                        if lessons.isEmpty {
                            Text("Volno")
                                .foregroundStyle(.secondary)
                                .bakiRow()
                        }
                        ForEach(TimetableLogic.lessonItems(from: lessons, in: day)) { item in
                            let lesson = SelectedLesson(day: day, atom: item.atom, timetable: timetable)
                            let status = statuses[item.index] ?? .none
                            let absence = absences?.kind(of: item.atom, on: day)
                            LessonLink(lesson: lesson, select: selectLesson) {
                                LessonRow(atom: item.atom, timetable: timetable, status: status, absence: absence)
                                    .contentShape(Rectangle())
                            }
                            .listRowBackground(LessonRow.background(isSelected: lesson.id == selectedID, isActive: status.isActive, absence: absence))
                        }
                    } header: {
                        if now == nil {
                            Text(day.weekdayName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .textCase(nil)
                        } else {
                            dayHeader(day)
                        }
                    }
                    .id(day.id)
                }
            }
            .groupedList()
            .refreshable { await refresh() }
            .onAppear {
                if now != nil, let today = days.first(where: { TimetableLogic.isToday($0) }) {
                    proxy.scrollTo(today.id, anchor: .top)
                }
            }
        }
    }

    @ViewBuilder
    private func dayList(days: [Day], timetable: TimetableResponse?, now: Date, selectedID: LessonSelection?) -> some View {
        let activeWeekday = TimetableLogic.weekday(selectedWeekday, in: days)
        let currentWeekOffset = weekOffset
        let version = store.weekVersions[weekOffset] ?? 0
        let minuteBucket = Int(now.timeIntervalSinceReferenceDate / 60)
        // Keep ~8-lesson days clear of the large-title collapse dead zone where collapsing
        // the nav bar expands the viewport past contentSize and snaps scroll offset back.
        let largeTitleDeadZoneBuffer: CGFloat = 80
        let minContentHeight: CGFloat? = {
            guard expandedViewportHeight > 0, let activeHeight = dayHeights[activeWeekday], activeHeight > 0 else {
                return nil
            }
            let totalHeight = activeHeight + 8 + 76
            if totalHeight > expandedViewportHeight - 16 && totalHeight < expandedViewportHeight + largeTitleDeadZoneBuffer {
                return expandedViewportHeight + largeTitleDeadZoneBuffer
            }
            return nil
        }()

        // Top-level vertical ScrollView lets UINavigationController directly drive interactive
        // large-title collapse/expand and Liquid Glass scroll-edge blur, matching MarksScreen.
        ScrollView(.vertical) {
            // Split the standard 16pt inset evenly between the pager's contentMargins (8pt)
            // and each day card's horizontal padding (8pt) so edge margins (Mo/Fri) and gaps
            // between adjacent days are all identically 16pt.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(days, id: \.dayOfWeek) { day in
                        EquatableDayPage(
                            dayID: day.id,
                            version: version,
                            minuteBucket: minuteBucket,
                            usesDuoSplit: duoSplit.isActive,
                            selectedLessonID: selectedID?.dayID == day.id ? selectedID?.atomID : nil
                        ) {
                            dayCardColumn(day, timetable: timetable, now: now, selectedID: selectedID, absences: store.absences[weekOffset])
                                .padding(.horizontal, 8)
                        }
                        .equatable()
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: DayPageGeometry.self) { [currentWeekOffset] proxy in
                            DayPageGeometry(
                                weekOffset: currentWeekOffset,
                                height: proxy.size.width > 100 ? proxy.size.height : 0
                            )
                        } action: { geo in
                            if geo.weekOffset == weekOffset, geo.height > 0,
                               abs((dayHeights[day.dayOfWeek] ?? 0) - geo.height) > 0.5 {
                                dayHeights[day.dayOfWeek] = geo.height
                            }
                        }
                        .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 8, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollPosition($pagerPosition)
            .frame(height: dayHeights[activeWeekday], alignment: .top)
            .duoClipHorizontalPager()
            .padding(.top, 8)
            .padding(.bottom, 76)
            .frame(minHeight: minContentHeight, alignment: .top)
        }
        .background(Color(.systemGroupedBackground))
        .onGeometryChange(for: ScrollViewportGeometry.self) { proxy in
            ScrollViewportGeometry(
                containerWidth: (proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing).rounded(),
                containerHeight: (proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom).rounded(),
                safeHeight: proxy.size.height
            )
        } action: { geo in
            let size = CGSize(width: geo.containerWidth, height: geo.containerHeight)
            guard geo.safeHeight > 0 else { return }
            if size != scrollContainerSize {
                scrollContainerSize = size
                expandedViewportHeight = geo.safeHeight
            } else if geo.safeHeight < expandedViewportHeight - 0.5 {
                expandedViewportHeight = geo.safeHeight
            }
        }
        .refreshable { await store.fetchWeek(weekOffset) }
        .modifier(dayPagerSync(days: days))
    }

    private func dayCardColumn(_ day: Day, timetable: TimetableResponse?, now: Date, selectedID: LessonSelection?, absences: LessonAbsences?) -> some View {
        let lessons = TimetableLogic.lessons(in: day)
        let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: now)
        let items = TimetableLogic.lessonItems(from: lessons, in: day)

        return VStack(alignment: .leading, spacing: 8) {
            dayHeader(day)
                .padding(.horizontal, BakiRowStyle.horizontalInset)

            VStack(spacing: 0) {
                if lessons.isEmpty {
                    Text("Volno")
                        .foregroundStyle(.secondary)
                        .bakiRow()
                        .padding(.horizontal, BakiRowStyle.horizontalInset)
                        .padding(.vertical, BakiRowStyle.listVerticalInset)
                } else {
                    ForEach(items) { item in
                        let lesson = SelectedLesson(day: day, atom: item.atom, timetable: timetable)
                        let status = statuses[item.index] ?? .none
                        let absence = absences?.kind(of: item.atom, on: day)
                        LessonLink(lesson: lesson, select: selectLesson) {
                            HStack(spacing: 8) {
                                LessonRow(atom: item.atom, timetable: timetable, status: status, absence: absence)
                                if !duoSplit.isActive {
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, BakiRowStyle.horizontalInset)
                            .padding(.vertical, BakiRowStyle.listVerticalInset)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(LessonRow.background(isSelected: lesson.id == selectedID, isActive: status.isActive, absence: absence) ?? .clear)

                        if item.index < items.count - 1 {
                            Divider()
                                .padding(.horizontal, BakiRowStyle.horizontalInset)
                        }
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 26, style: .continuous))

            if TimetableLogic.isToday(day), !lessons.isEmpty, !statuses.isEmpty, statuses.values.allSatisfy({ $0 == .past }) {
                Text("Vyučování pro dnešek skončilo.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, BakiRowStyle.horizontalInset)
            }
        }
    }

    private func calendarView(days: [Day], timetable: TimetableResponse?, now: Date, selectedID: LessonSelection?) -> some View {
        let activeDay = days.first { $0.dayOfWeek == selectedWeekday } ?? days[0]
        let version = store.weekVersions[weekOffset] ?? 0
        let minuteBucket = Int(now.timeIntervalSinceReferenceDate / 60)
        let headerAndSpacing: CGFloat = 30
        let activeTimelineHeight = TimetableCalendarLayout.timelineHeight(
            for: activeDay,
            timetable: timetable,
            hourHeight: calendarHourHeight
        )
        let activeContentHeight: CGFloat = activeTimelineHeight.map { headerAndSpacing + $0 } ?? 92
        let minVisibleHeight: CGFloat = calendarViewportHeight > 74 ? calendarViewportHeight - 74 : 0
        let pagerHeight = max(activeContentHeight, minVisibleHeight)

        return ScrollView(.vertical) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(days, id: \.dayOfWeek) { day in
                        EquatableDayPage(
                            dayID: day.id,
                            version: version,
                            minuteBucket: minuteBucket,
                            usesDuoSplit: duoSplit.isActive,
                            selectedLessonID: selectedID?.dayID == day.id ? selectedID?.atomID : nil,
                            hourHeight: calendarHourHeight
                        ) {
                            calendarDayColumn(day, timetable: timetable, now: now, selectedID: selectedID)
                        }
                        .equatable()
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxHeight: pagerHeight, alignment: .top)
                        .clipped()
                        .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollPosition($pagerPosition)
            .frame(height: pagerHeight, alignment: .top)
            .clipped()
            .duoClipHorizontalPager()
            .padding(.top, 8)
            .padding(.bottom, 56)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            guard newHeight > 0 else { return }
            if calendarViewportHeight == 0 || newHeight < calendarViewportHeight - 0.5 || abs(newHeight - calendarViewportHeight) > 120 {
                calendarViewportHeight = newHeight
            }
        }
        .refreshable { await store.fetchWeek(weekOffset) }
        .modifier(dayPagerSync(days: days))
    }

    private func calendarDayColumn(_ day: Day, timetable: TimetableResponse?, now: Date, selectedID: LessonSelection?) -> some View {
        let isToday = TimetableLogic.isToday(day)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(day.weekdayName.uppercased())
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(isToday ? .orange : .blue)
                if let date = day.shortDateText {
                    Text(date)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if isToday {
                    TodayBadge(tint: .orange, backgroundOpacity: 0.16)
                }
                Spacer()
            }
            .padding(.horizontal, 16)

            TimetableCalendarDayView(
                day: day,
                timetable: timetable,
                now: now,
                selectedAtomID: selectedID?.dayID == day.id ? selectedID?.atomID : nil,
                absences: store.absences[weekOffset],
                liveHourHeight: $calendarLiveHourHeight
            ) { event, blockView in
                LessonLink(lesson: SelectedLesson(day: day, atom: event.atom, timetable: timetable), select: selectLesson) {
                    blockView
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
        }
    }

    private func dayHeader(_ day: Day) -> some View {
        HStack(spacing: 6) {
            Text(day.weekdayName)
                .font(.headline)
                .foregroundStyle(.primary)
            if let date = day.shortDateText {
                Text(date)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if TimetableLogic.isToday(day) {
                TodayBadge()
            }
            Spacer()
        }
        .textCase(nil)
    }

    private func dayPagerSync(days: [Day]) -> DayPagerSync {
        DayPagerSync(
            position: $pagerPosition,
            selectedWeekday: $selectedWeekday,
            days: days,
            weekOffset: weekOffset,
            daysOfWeek: { store.weeks[$0]?.days }
        )
    }

    /// Shows the day of a tapped timetable-change notification (`yyyy-MM-dd`). The permanent
    /// timetable has no changes, so it switches to the day view.
    private func showNotifiedDay(_ key: String) {
        guard let date = BakiDate.dayFormatter.date(from: key),
              let position = TimetableLogic.position(of: date) else { return }
        if mode == .permanent { mode = .day }
        selectedLesson = nil
        withAnimation {
            weekOffset = position.weekOffset
            selectedWeekday = position.weekday
        }
    }

    private func goToToday() {
        withAnimation {
            weekOffset = TimetableLogic.todayWeekOffset
            selectedWeekday = TimetableLogic.todayWeekday
        }
    }

    private func changeWeek(by delta: Int) {
        let target = weekOffset + delta
        guard TimetableLogic.weekRange.contains(target) else { return }
        withAnimation { weekOffset = target }
    }
}

/// Keeps a horizontal day pager and the selected weekday in step, in both directions, including
/// when the week changes.
private struct DayPagerSync: ViewModifier {
    @Binding var position: ScrollPosition
    @Binding var selectedWeekday: Int
    let days: [Day]
    let weekOffset: Int
    let daysOfWeek: (Int) -> [Day]?

    func body(content: Content) -> some View {
        content
            .onAppear {
                position.scrollTo(id: TimetableLogic.weekday(selectedWeekday, in: days))
            }
            .onChange(of: position.viewID(type: Int.self)) { _, newValue in
                if let newValue, newValue != selectedWeekday {
                    selectedWeekday = newValue
                }
            }
            .onChange(of: selectedWeekday) { _, newValue in
                let target = TimetableLogic.weekday(newValue, in: days)
                if position.viewID(type: Int.self) != target {
                    withAnimation {
                        position.scrollTo(id: target)
                    }
                }
            }
            .onChange(of: weekOffset) { _, newOffset in
                position.scrollTo(id: TimetableLogic.weekday(selectedWeekday, in: daysOfWeek(newOffset) ?? days))
            }
    }
}

/// Opens a lesson: in a Duo split (`select` set) it selects it for the detail pane, otherwise it
/// pushes `LessonDetailView`.
struct LessonLink<Label: View>: View {
    let lesson: SelectedLesson
    let select: ((LessonSelection) -> Void)?
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let select {
            Button {
                select(lesson.id)
            } label: {
                label()
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                LessonDetailView(lesson: lesson)
            } label: {
                label()
            }
        }
    }
}
#endif

/// The "Dnes" capsule next to today's date.
struct TodayBadge: View {
    /// Text and background color; nil for the neutral secondary style.
    var tint: Color? = nil
    var backgroundOpacity = 0.18

    var body: some View {
        Text("Dnes")
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background((tint ?? .secondary).opacity(backgroundOpacity), in: Capsule())
    }
}

struct LessonRow: View {
    let atom: Atom
    let subject: Subject?
    let room: Room?
    var teacher: Teacher? = nil
    let hour: Hour?
    var status: LessonStatus = .none
    /// The student's absence in this lesson, if any.
    var absence: AbsenceKind? = nil

    private var tint: Color {
        if status.isActive { return .green }
        if let absence { return absence.color }
        if atom.isCancelled { return .gray }
        if atom.change != nil { return .orange }
        return .blue
    }

    /// List row background: the Duo selection, else green for the running lesson, else a light
    /// tint in the absence's color.
    static func background(isSelected: Bool, isActive: Bool, absence: AbsenceKind? = nil) -> Color? {
        if isSelected { return Color.accentColor.opacity(0.14) }
        if isActive { return Color.green.opacity(0.18) }
        return absence?.color.opacity(0.12)
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(hour.map { $0.caption.isEmpty ? "–" : $0.caption } ?? "–")
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(status.isActive ? Color.white : tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 44, height: 44)
                .background(
                    status.isActive ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(tint.opacity(0.18)),
                    in: .rect(cornerRadius: 12, style: .continuous)
                )

            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                HStack(spacing: 6) {
                    Text(subject?.displayName ?? (atom.isCancelled ? "Odpadá" : "Hodina"))
                        .font(.headline)
                        .strikethrough(atom.isCancelled)
                        .foregroundStyle(atom.isCancelled ? .secondary : .primary)
                        .lineLimit(1)
                    if let roomName = room?.displayName {
                        Text(roomName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 4)
                    statusLabel
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let change = atom.change {
                    Text(change.displayDescription)
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                } else if let info = lessonInfo {
                    Text(info)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                } else if let fullName = fullSubjectName {
                    Text(fullName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let teacherName = teacher?.displayName, !teacherName.isEmpty {
                    Text(teacherName)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if atom.change != nil, let info = lessonInfo {
                    Text(info)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if case .active(let progress, _) = status {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(.green)
                        .padding(.top, 2)
                }
            }
        }
        .bakiRow()
        // Absences are what a past lesson is looked up for, so they stay readable.
        .opacity(status == .past ? (absence == nil ? 0.5 : 0.85) : 1)
    }

    private var lessonInfo: String? {
        [atom.theme, atom.notice].firstNonEmpty
    }

    private var fullSubjectName: String? {
        guard let subject, let full = subject.name.nonEmptyTrimmed, full != subject.displayName else { return nil }
        return full
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch status {
        case .active(_, let minutesLeft):
            Text("Probíhá · \(minutesLeft) min")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
        case .next(let minutesUntil):
            Text(minutesUntil < 60 ? "Za \(minutesUntil) min" : "Další")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        case .none, .past:
            if let absence {
                Label(absence.lessonTitle, systemImage: absence.systemImage)
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(absence.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(absence.color.opacity(0.16), in: Capsule())
            }
        }
    }
}

extension LessonRow {
    init(atom: Atom, timetable: TimetableResponse?, status: LessonStatus = .none, absence: AbsenceKind? = nil) {
        self.init(
            atom: atom,
            subject: timetable?.subject(id: atom.subjectId),
            room: timetable?.room(id: atom.roomId),
            teacher: timetable?.teacher(id: atom.teacherId),
            hour: timetable?.hour(id: atom.hourId),
            status: status,
            absence: absence
        )
    }
}

struct TimetableCalendarEvent: Identifiable {
    let id: String
    let index: Int
    let atom: Atom
    let hour: Hour
    let startMinutes: Int
    let endMinutes: Int
    let column: Int
    let columnCount: Int
}

enum TimetableCalendarLayout {
    static let minHourHeight: CGFloat = 44
    static let maxHourHeight: CGFloat = 168
    static let defaultHourHeight: Double = 88
    static let verticalInset: CGFloat = 8
    /// `@AppStorage` key of the calendar's zoom (points per hour).
    static let hourHeightKey = "timetable.calendarHourHeight"

    static func clampedHourHeight(_ value: CGFloat) -> CGFloat {
        min(maxHourHeight, max(minHourHeight, value))
    }

    /// The hour height to draw: the live value while pinching, else the stored zoom.
    static func hourHeight(live: CGFloat?, stored: Double) -> CGFloat {
        clampedHourHeight(live ?? CGFloat(stored))
    }

    static func timelineHeight(for day: Day, timetable: TimetableResponse?, hourHeight: CGFloat) -> CGFloat? {
        guard let bounds = bounds(for: events(for: day, timetable: timetable)) else { return nil }
        return CGFloat(bounds.endMinutes - bounds.startMinutes) / 60 * hourHeight + verticalInset * 2
    }

    private static let subjectPalette: [Color] = [
        .blue, .teal, .indigo, .purple, .mint, .cyan, .green, .brown
    ]

    static func events(for day: Day, timetable: TimetableResponse?) -> [TimetableCalendarEvent] {
        struct RawItem {
            let index: Int
            let atom: Atom
            let hour: Hour
            let start: Int
            let end: Int
        }

        let raw: [RawItem] = TimetableLogic.lessons(in: day).enumerated().compactMap { index, atom in
            guard let hour = timetable?.hour(id: atom.hourId),
                  let range = hour.minuteRange else { return nil }
            return RawItem(index: index, atom: atom, hour: hour, start: range.start, end: range.end)
        }
        .sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end < $1.end }
            return $0.index < $1.index
        }

        var result: [TimetableCalendarEvent] = []
        var cluster: [RawItem] = []
        var clusterMaxEnd = -1

        func flushCluster() {
            guard !cluster.isEmpty else { return }
            var columnEndTimes: [Int] = []
            var assigned: [(item: RawItem, column: Int)] = []
            for item in cluster {
                if let col = columnEndTimes.firstIndex(where: { $0 <= item.start }) {
                    columnEndTimes[col] = item.end
                    assigned.append((item, col))
                } else {
                    let col = columnEndTimes.count
                    columnEndTimes.append(item.end)
                    assigned.append((item, col))
                }
            }
            let totalColumns = max(1, columnEndTimes.count)
            for entry in assigned {
                result.append(TimetableCalendarEvent(
                    id: TimetableLogic.lessonRowID(day: day, index: entry.item.index),
                    index: entry.item.index,
                    atom: entry.item.atom,
                    hour: entry.item.hour,
                    startMinutes: entry.item.start,
                    endMinutes: entry.item.end,
                    column: entry.column,
                    columnCount: totalColumns
                ))
            }
            cluster.removeAll(keepingCapacity: true)
            clusterMaxEnd = -1
        }

        for item in raw {
            if !cluster.isEmpty && item.start >= clusterMaxEnd {
                flushCluster()
            }
            cluster.append(item)
            clusterMaxEnd = max(clusterMaxEnd, item.end)
        }
        flushCluster()
        return result
    }

    struct Bounds {
        let startMinutes: Int
        let endMinutes: Int

        /// Minutes since midnight of the full hours, and with `halfHours` also the half hours,
        /// that fall within the bounds.
        func gridMinutes(halfHours: Bool) -> [Int] {
            stride(from: 0, through: 24 * 60, by: 30).filter { minute in
                (halfHours || minute % 60 == 0) && minute >= startMinutes && minute <= endMinutes
            }
        }
    }

    /// From the first lesson's start to the last lesson's end; nil for a day without lessons.
    static func bounds(for events: [TimetableCalendarEvent]) -> Bounds? {
        guard let earliest = events.map(\.startMinutes).min(),
              let latest = events.map(\.endMinutes).max() else { return nil }
        return Bounds(startMinutes: earliest, endMinutes: max(latest, earliest + 15))
    }

    static func tint(for atom: Atom, subject: Subject?, status: LessonStatus) -> Color {
        if atom.isCancelled { return .gray }
        if atom.change != nil { return .orange }
        if status.isActive { return .green }
        let key = subject?.id.isEmpty == false
            ? (subject?.id ?? "")
            : (subject?.abbrev.isEmpty == false ? (subject?.abbrev ?? "") : atom.id)
        let hash = key.utf8.reduce(UInt(5381)) { ($0 &* 33) ^ UInt($1) }
        return subjectPalette[Int(hash % UInt(subjectPalette.count))]
    }
}

struct TimetableCalendarBlockView: View {
    @Environment(\.colorScheme) private var colorScheme

    let event: TimetableCalendarEvent
    let subject: Subject?
    let teacher: Teacher?
    let room: Room?
    let status: LessonStatus
    let tint: Color
    let blockHeight: CGFloat
    let isSelected: Bool

    private var titleText: String {
        let abbrev = subject?.abbrev.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = subject?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if blockHeight < 52 {
            if !abbrev.isEmpty { return abbrev }
            if !name.isEmpty { return name }
        } else {
            if !name.isEmpty { return name }
            if !abbrev.isEmpty { return abbrev }
        }
        return event.atom.isCancelled ? "Odpadá" : "Hodina"
    }

    private var timeLine: String {
        "\(event.hour.beginTime) – \(event.hour.endTime)"
    }

    private var opaqueCanvasColor: Color {
        #if os(iOS)
        Color(.systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(tint)
                .frame(width: 3.5)

            if blockHeight < 40 {
                HStack(spacing: 6) {
                    Text(titleText)
                        .font(.caption.weight(.semibold))
                        .strikethrough(event.atom.isCancelled)
                        .foregroundStyle(event.atom.isCancelled ? .secondary : .primary)
                        .lineLimit(1)
                    if let roomName = room?.displayName, !roomName.isEmpty {
                        Text(roomName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(event.hour.beginTime)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(tint)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(timeLine)
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(tint)
                            .lineLimit(1)
                        if let roomName = room?.displayName, !roomName.isEmpty {
                            Text("· \(roomName)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        if !event.hour.caption.isEmpty {
                            Text("\(event.hour.caption).")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(titleText)
                        .font(.subheadline.weight(.semibold))
                        .strikethrough(event.atom.isCancelled)
                        .foregroundStyle(event.atom.isCancelled ? .secondary : .primary)
                        .lineLimit(blockHeight >= 70 ? 2 : 1)

                    if blockHeight >= 86 {
                        if let change = event.atom.change, !change.displayDescription.isEmpty {
                            Text(change.displayDescription)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                        if let teacherName = teacher?.displayName, !teacherName.isEmpty {
                            Text(teacherName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if blockHeight >= 96,
                           let theme = event.atom.theme?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !theme.isEmpty {
                            Text(theme)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    } else if blockHeight >= 58 {
                        if let change = event.atom.change, !change.displayDescription.isEmpty {
                            Text(change.displayDescription)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        } else if let teacherName = teacher?.displayName, !teacherName.isEmpty {
                            Text(teacherName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, blockHeight < 48 ? 3 : 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .opacity(status == .past && !isSelected ? 0.65 : 1)
        .background {
            ZStack {
                opaqueCanvasColor
                tint.opacity(
                    (colorScheme == .dark ? (isSelected ? 0.34 : 0.24) : (isSelected ? 0.26 : 0.16))
                    * (status == .past && !isSelected ? 0.65 : 1)
                )
            }
        }
        .clipShape(.rect(cornerRadius: 6, style: .continuous))
        .overlay {
            if isSelected || status.isActive {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : tint, lineWidth: 1.5)
            }
        }
        .contentShape(.rect(cornerRadius: 6, style: .continuous))
    }
}

struct TimetableCalendarDayView<BlockWrapper: View>: View {
    let day: Day
    let timetable: TimetableResponse?
    let now: Date
    var selectedAtomID: String? = nil
    /// Lessons the student missed get the absence's color.
    var absences: LessonAbsences? = nil
    /// The hour height while pinching; the screen owns it so it can size its pager to match.
    @Binding var liveHourHeight: CGFloat?
    @ViewBuilder let blockWrapper: (TimetableCalendarEvent, TimetableCalendarBlockView) -> BlockWrapper

    @AppStorage(TimetableCalendarLayout.hourHeightKey) private var storedHourHeight = TimetableCalendarLayout.defaultHourHeight
    @State private var pinchStartHourHeight: CGFloat?
    @State private var suppressBlockTaps = false
    @State private var tapCooldownTask: Task<Void, Never>?

    private let gutterWidth: CGFloat = 36
    private var verticalInset: CGFloat { TimetableCalendarLayout.verticalInset }

    private var hourHeight: CGFloat {
        TimetableCalendarLayout.hourHeight(live: liveHourHeight, stored: storedHourHeight)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                tapCooldownTask?.cancel()
                tapCooldownTask = nil
                if !suppressBlockTaps {
                    suppressBlockTaps = true
                }
                let base = pinchStartHourHeight ?? hourHeight
                if pinchStartHourHeight == nil {
                    pinchStartHourHeight = base
                }
                liveHourHeight = TimetableCalendarLayout.clampedHourHeight(base * value.magnification)
            }
            .onEnded { _ in
                storedHourHeight = Double(TimetableCalendarLayout.clampedHourHeight(liveHourHeight ?? hourHeight))
                liveHourHeight = nil
                pinchStartHourHeight = nil
                tapCooldownTask?.cancel()
                tapCooldownTask = Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    suppressBlockTaps = false
                }
            }
    }

    var body: some View {
        let events = TimetableCalendarLayout.events(for: day, timetable: timetable)

        if let bounds = TimetableCalendarLayout.bounds(for: events) {
            timeline(events: events, bounds: bounds)
        } else {
            Text("Volno")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 16, style: .continuous))
        }
    }

    private func timeline(events: [TimetableCalendarEvent], bounds: TimetableCalendarLayout.Bounds) -> some View {
        let lessons = TimetableLogic.lessons(in: day)
        let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: now)
        let startMinutes = bounds.startMinutes
        let timelineHeight = CGFloat(bounds.endMinutes - startMinutes) / 60 * hourHeight
        let gridMinutes = bounds.gridMinutes(halfHours: hourHeight >= 136)
        let yForMinute: (Int) -> CGFloat = { minute in
            CGFloat(minute - startMinutes) / 60 * hourHeight
        }

        let nowComponents = Calendar.current.dateComponents([.hour, .minute], from: now)
        let nowMinutes = (nowComponents.hour ?? 0) * 60 + (nowComponents.minute ?? 0)
        let showNowLine = TimetableLogic.isToday(day) && nowMinutes >= startMinutes && nowMinutes <= bounds.endMinutes
        let nowY = yForMinute(nowMinutes)
        let nowText = String(format: "%d:%02d", nowComponents.hour ?? 0, nowComponents.minute ?? 0)

        return HStack(alignment: .top, spacing: 5) {
            // Time gutter: full (and when zoomed in, half) hours, hidden next to the current time.
            ZStack(alignment: .topTrailing) {
                Color.clear

                ForEach(gridMinutes, id: \.self) { minute in
                    let y = yForMinute(minute)
                    let isHalfHour = minute % 60 != 0
                    if !(showNowLine && abs(y - nowY) < 14) {
                        Text("\(minute / 60):\(isHalfHour ? "30" : "00")")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary.opacity(isHalfHour ? 0.75 : 1))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(width: gutterWidth, height: 14, alignment: .trailing)
                            .offset(y: verticalInset + y - 7)
                    }
                }

                if showNowLine {
                    Text(nowText)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.blue)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: gutterWidth, height: 14, alignment: .trailing)
                        .offset(y: verticalInset + nowY - 7)
                }
            }
            .frame(width: gutterWidth, height: timelineHeight + verticalInset * 2, alignment: .topTrailing)

            GeometryReader { proxy in
                let trackWidth = max(0, proxy.size.width)

                ZStack(alignment: .topLeading) {
                    Color.clear

                    ForEach(gridMinutes, id: \.self) { minute in
                        let isHalfHour = minute % 60 != 0
                        let lineHeight: CGFloat = isHalfHour ? 0.5 : 0.75
                        Rectangle()
                            .fill(Color.primary.opacity(isHalfHour ? 0.13 : 0.25))
                            .frame(width: trackWidth, height: lineHeight)
                            .offset(y: verticalInset + yForMinute(minute) - lineHeight / 2)
                    }
                    .zIndex(0)

                    ForEach(events) { event in
                        let y = verticalInset + yForMinute(event.startMinutes)
                        let height = max(22, CGFloat(event.endMinutes - event.startMinutes) / 60 * hourHeight)
                        let colCount = CGFloat(max(1, event.columnCount))
                        let gap: CGFloat = 1.5
                        let colWidth = max(24, (trackWidth - gap * (colCount - 1)) / colCount)
                        let x = CGFloat(event.column) * (colWidth + gap)

                        let subject = timetable?.subject(id: event.atom.subjectId)
                        let status = statuses[event.index] ?? .none

                        let blockView = TimetableCalendarBlockView(
                            event: event,
                            subject: subject,
                            teacher: timetable?.teacher(id: event.atom.teacherId),
                            room: timetable?.room(id: event.atom.roomId),
                            status: status,
                            tint: status.isActive
                                ? TimetableCalendarLayout.tint(for: event.atom, subject: subject, status: status)
                                : absences?.kind(of: event.atom, on: day)?.color
                                    ?? TimetableCalendarLayout.tint(for: event.atom, subject: subject, status: status),
                            blockHeight: height,
                            isSelected: selectedAtomID == event.atom.id
                        )

                        blockWrapper(event, blockView)
                            .allowsHitTesting(!suppressBlockTaps)
                            .frame(width: colWidth, height: height)
                            .offset(x: x, y: y)
                            .zIndex(1)
                    }

                    if showNowLine {
                        HStack(spacing: 0) {
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 8, height: 8)
                                .offset(x: -4)
                            Rectangle()
                                .fill(Color.blue)
                                .frame(height: 1.5)
                        }
                        .frame(width: trackWidth)
                        .offset(y: verticalInset + nowY - 4)
                        .zIndex(10)
                        .allowsHitTesting(false)
                    }
                }
                .frame(width: trackWidth, height: timelineHeight + verticalInset * 2, alignment: .topLeading)
            }
            .zIndex(1)
            .frame(height: timelineHeight + verticalInset * 2)
        }
        .contentShape(Rectangle())
        .highPriorityGesture(magnifyGesture)
        .onDisappear {
            tapCooldownTask?.cancel()
        }
    }
}

/// One lesson: a large lesson-number tile, any change, then its details, theme and note.
struct LessonDetailView: View {
    let atom: Atom
    let day: Day
    let subject: Subject?
    let teacher: Teacher?
    let room: Room?
    let hour: Hour?
    var isEmbeddedInSplit: Bool = false

    init(lesson: SelectedLesson, isEmbeddedInSplit: Bool = false) {
        let timetable = lesson.timetable
        self.atom = lesson.atom
        self.day = lesson.day
        self.subject = timetable?.subject(id: lesson.atom.subjectId)
        self.teacher = timetable?.teacher(id: lesson.atom.teacherId)
        self.room = timetable?.room(id: lesson.atom.roomId)
        self.hour = timetable?.hour(id: lesson.atom.hourId)
        self.isEmbeddedInSplit = isEmbeddedInSplit
    }

    private var subjectName: String {
        subject?.fullName.nonEmptyTrimmed ?? "Hodina"
    }

    private var hourCaption: String {
        hour.map { $0.caption.isEmpty ? "–" : $0.caption } ?? "–"
    }

    private var dayLine: String {
        guard BakiDate.parse(day.date) != nil else { return day.weekdayName }
        return "\(day.weekdayName), \(BakiDate.formatCzechDate(day.date))"
    }

    private var timeRange: String? {
        guard let hour, !hour.beginTime.isEmpty, !hour.endTime.isEmpty else { return nil }
        return "\(hour.beginTime) – \(hour.endTime)"
    }

    private var tint: Color {
        if atom.isCancelled { return .gray }
        return atom.change != nil ? .orange : .blue
    }

    var body: some View {
        #if os(macOS)
        MacDetailForm {
            Section {
                MacHero(title: subjectName, subtitle: timeRange) {
                    MacTile(tint: tint) {
                        VStack(spacing: 0) {
                            Text(hourCaption)
                                .font(.system(size: 42, weight: .bold, design: .rounded).monospacedDigit())
                            Text("hodina")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }

            detailSections
        }
        .navigationTitle(subjectName)
        #else
        GroupedList {
            Section {
                VStack(spacing: 12) {
                    VStack(spacing: 0) {
                        Text(hourCaption)
                            .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        Text("hodina")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 88, height: 88)
                    .background(tint.gradient, in: .rect(cornerRadius: 24, style: .continuous))

                    VStack(spacing: 4) {
                        Text(subjectName)
                            .font(.title3.weight(.semibold))
                            .strikethrough(atom.isCancelled)
                            .multilineTextAlignment(.center)
                        if let timeRange {
                            Text(timeRange)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            detailSections
        }
        .groupedList()
        .duoDetailNavigationTitle(subjectName, isEmbeddedInSplit: isEmbeddedInSplit)
        #endif
    }

    @ViewBuilder
    private var detailSections: some View {
        if let change = atom.change {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(atom.isCancelled ? "Hodina odpadá" : change.displayTypeName)
                            .font(.headline)
                        if !change.displayDescription.isEmpty {
                            Text(change.displayDescription)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }

        Section("Podrobnosti") {
            LabeledContent {
                Text(dayLine)
            } label: {
                Label("Den", systemImage: "calendar")
            }

            if let timeRange {
                LabeledContent {
                    Text(timeRange)
                } label: {
                    Label("Čas", systemImage: "clock")
                }
            }

            if let room = room?.displayName {
                LabeledContent {
                    Text(room)
                } label: {
                    Label("Místnost", systemImage: "mappin.and.ellipse")
                }
            }

            if let teacher = teacher?.name {
                LabeledContent {
                    Text(teacher)
                } label: {
                    Label("Vyučující", systemImage: "person")
                }
            }
        }

        if let theme = atom.theme?.nonEmptyTrimmed {
            Section("Téma") {
                Text(theme)
                    .textSelection(.enabled)
            }
        }

        if let notice = atom.notice?.nonEmptyTrimmed {
            Section("Poznámka") {
                Text(notice)
                    .textSelection(.enabled)
            }
        }
    }
}

#if os(iOS)
struct TimetableSkeleton: View {
    var body: some View {
        GroupedList {
            ForEach(["Pondělí", "Úterý", "Středa"], id: \.self) { day in
                Section {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.gray.opacity(0.2))
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                                HStack(spacing: 6) {
                                    Text("M")
                                        .font(.headline)
                                    Text("U12")
                                        .font(.subheadline)
                                }
                                Text("Lineární rovnice a soustavy")
                                    .font(.subheadline)
                                Text("Mgr. Jan Novák")
                                    .font(.footnote)
                            }
                        }
                        .bakiRow()
                    }
                } header: {
                    Text(day)
                        .font(.headline)
                        .textCase(nil)
                }
            }
        }
        .groupedList()
        .skeletonPulse()
    }
}

/// Week arrows, "Dnes" and the view menu. On iPhone Duo's vertical bar the items get visibility
/// priorities and no spacers, and "Dnes" shows as an icon.
private struct TimetableToolbar: ViewModifier {
    let showsTodayButton: Bool
    let weekOffset: Int
    @Binding var mode: TimetableMode
    let goToToday: () -> Void
    let changeWeek: (Int) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            VerticalBarReader { isVerticalBar in
                content.toolbar { items(isVerticalBar: isVerticalBar) }
            }
        } else {
            content.toolbar { items(isVerticalBar: false) }
        }
    }

    @ToolbarContentBuilder
    private func items(isVerticalBar: Bool) -> some ToolbarContent {
        if mode != .permanent {
            if showsTodayButton {
                ToolbarItem(placement: .topBarTrailing) {
                    if isVerticalBar {
                        Button("Dnes", systemImage: "arrow.uturn.backward", action: goToToday)
                    } else {
                        Button("Dnes", action: goToToday)
                    }
                }
                .verticalBarPriority(high: false, isVerticalBar)
                if !isVerticalBar {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Předchozí týden", systemImage: "chevron.left") {
                    changeWeek(-1)
                }
                .disabled(weekOffset <= TimetableLogic.weekRange.lowerBound)
                Button("Další týden", systemImage: "chevron.right") {
                    changeWeek(1)
                }
                .disabled(weekOffset >= TimetableLogic.weekRange.upperBound)
            }
            .verticalBarPriority(high: true, isVerticalBar)
            if !isVerticalBar {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("Zobrazení", selection: $mode) {
                    ForEach(TimetableMode.allCases) { mode in
                        Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                    }
                }
            } label: {
                Label("Zobrazení", systemImage: mode.systemImage)
            }
        }
        .verticalBarPriority(high: true, isVerticalBar)
    }
}

/// Tells its content whether the toolbar is iPhone Duo's vertical bar.
@available(iOS 27.1, *)
private struct VerticalBarReader<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(toolbarVerticalEdge != nil)
    }
}

private extension ToolbarContent {
    /// High or low visibility priority on iPhone Duo's vertical bar; unchanged elsewhere.
    @ToolbarContentBuilder
    func verticalBarPriority(high: Bool, _ isVerticalBar: Bool) -> some ToolbarContent {
        if #available(iOS 27.1, *) {
            if isVerticalBar {
                if high {
                    visibilityPriority(.high)
                } else {
                    visibilityPriority(.low)
                }
            } else {
                self
            }
        } else {
            self
        }
    }
}

/// Prevents all 5 day cards from re-evaluating their bodies when unrelated state
/// (such as `selectedWeekday` or toolbar `showsTodayButton`) changes mid-swipe.
private struct EquatableDayPage<Content: View>: View, Equatable {
    /// The day's date, so it also tells weeks apart.
    let dayID: String
    let version: Int
    let minuteBucket: Int
    let usesDuoSplit: Bool
    let selectedLessonID: String?
    var hourHeight: CGFloat = 0
    let content: () -> Content

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dayID == rhs.dayID
            && lhs.version == rhs.version
            && lhs.minuteBucket == rhs.minuteBucket
            && lhs.usesDuoSplit == rhs.usesDuoSplit
            && lhs.selectedLessonID == rhs.selectedLessonID
            && abs(lhs.hourHeight - rhs.hourHeight) < 0.5
    }

    var body: some View {
        content()
    }
}
#endif
