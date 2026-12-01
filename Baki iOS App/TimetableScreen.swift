import SwiftUI

enum LessonStatus: Equatable {
    case none
    case past
    case active(progress: Double, minutesLeft: Int)
    case next(minutesUntil: Int)
}

struct TimetableLessonItem: Identifiable {
    let id: String
    let index: Int
    let atom: Atom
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

    static var todayWeekday: Int {
        let weekday = (Calendar.current.component(.weekday, from: Date()) + 5) % 7 + 1
        return weekday >= 6 ? 1 : weekday
    }

    static var todayWeekOffset: Int {
        let weekday = (Calendar.current.component(.weekday, from: Date()) + 5) % 7 + 1
        return weekday >= 6 ? 1 : 0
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
                   cached.days.contains(where: { BakiDate.parse($0.date).map(week.contains) == true }) {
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

    static func lessonRowID(day: Day, index: Int) -> String {
        "\(day.date)|\(index)"
    }

    static func lessonItems(from lessons: [Atom], in day: Day) -> [TimetableLessonItem] {
        lessons.enumerated().map { index, atom in
            TimetableLessonItem(id: lessonRowID(day: day, index: index), index: index, atom: atom)
        }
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

#if os(iOS)
struct TimetableScreen: View {
    fileprivate enum Mode: String, CaseIterable, Identifiable {
        case day = "Den"
        case week = "Týden"
        case calendar = "Kalendář"

        var id: Self { self }

        var systemImage: String {
            switch self {
            case .day: return "calendar.day.timeline.left"
            case .week: return "calendar"
            case .calendar: return "calendar.badge.clock"
            }
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.allowsDuoSplit) private var allowsDuoSplit

    @State private var mode: Mode = SavedMode.load("timetable", default: .day)
    @State private var weekOffset = TimetableLogic.todayWeekOffset
    @State private var selectedWeekday = TimetableLogic.todayWeekday
    @State private var dayScrollPosition = ScrollPosition(id: TimetableLogic.todayWeekday)
    @State private var dayHeights: [Int: CGFloat] = [:]
    @State private var calendarScrollPosition = ScrollPosition(id: TimetableLogic.todayWeekday)
    @AppStorage("timetable.calendarHourHeight") private var calendarStoredHourHeight: Double = TimetableCalendarLayout.defaultHourHeight
    @State private var calendarLiveHourHeight: CGFloat?
    @State private var calendarViewportHeight: CGFloat = 0
    @State private var scrollContainerSize: CGSize = .zero

    private var calendarHourHeight: CGFloat {
        TimetableCalendarLayout.clampedHourHeight(calendarLiveHourHeight ?? CGFloat(calendarStoredHourHeight))
    }
    @State private var expandedViewportHeight: CGFloat = 0
    @State private var weeks: [Int: TimetableResponse] = TimetableLogic.initialWeeks()
    @State private var weekVersions: [Int: Int] = [:]
    @State private var loadedWeeks: Set<Int> = []
    @State private var failedWeeks: Set<Int> = []
    /// Mirrors !isShowingToday but changes inside withAnimation, so only the toolbar animates.
    @State private var showsTodayButton = false
    @State private var selectedLesson: SelectedLesson?

    private struct SelectedLesson: Equatable {
        let day: Day
        let atom: Atom
        let timetable: TimetableResponse?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.day.id == rhs.day.id && lhs.atom.id == rhs.atom.id
        }
    }

    nonisolated private struct DayPageGeometry: Equatable, Sendable {
        let weekOffset: Int
        let height: CGFloat
    }

    nonisolated private struct ScrollViewportGeometry: Equatable, Sendable {
        let containerWidth: CGFloat
        let containerHeight: CGFloat
        let safeHeight: CGFloat
    }

    private var usesDuoSplit: Bool {
        allowsDuoSplit && DuoEnvironment.isSplitAvailable(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass
        )
    }

    private var isShowingToday: Bool {
        weekOffset == TimetableLogic.todayWeekOffset && (mode == .week || selectedWeekday == TimetableLogic.todayWeekday)
    }

    /// The day shown in day/calendar mode, nil in week mode or before the week has loaded.
    private var selectedDay: Day? {
        guard mode != .week, let days = weeks[weekOffset]?.days, !days.isEmpty else { return nil }
        return days.first { $0.dayOfWeek == selectedWeekday } ?? days[0]
    }

    private func dayMenuTitle(for day: Day) -> String {
        guard let date = BakiDate.parse(day.date) else { return dayName(for: day) }
        return "\(dayName(for: day)) \(TimetableLogic.shortDateFormatter.string(from: date))"
    }

    /// Floating glass button showing the selected day; opens a system glass menu to pick another.
    @ViewBuilder
    private var dayMenuButton: some View {
        if let selected = selectedDay, let days = weeks[weekOffset]?.days {
            let dayNumber = BakiDate.parse(selected.date).map { Calendar.current.component(.day, from: $0) }

            Menu {
                Picker("Den", selection: Binding(
                    get: { selected.dayOfWeek },
                    set: { weekday in withAnimation { selectedWeekday = weekday } }
                )) {
                    ForEach(days) { day in
                        Text(dayMenuTitle(for: day)).tag(day.dayOfWeek)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                VStack(spacing: 0) {
                    Text(String(dayName(for: selected).prefix(2)))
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
            .accessibilityValue(dayName(for: selected))
        }
    }

    var body: some View {
        DuoAdaptiveSplit(primaryRatio: 0.48) {
            primaryPane
                .duoFloatingOverlay(isVisible: selectedDay != nil) {
                    dayMenuButton
                }
        } primary: {
            primaryPane
                .duoFloatingOverlay(isVisible: selectedDay != nil) {
                    dayMenuButton
                }
        } secondary: {
            detailPane
        }
        .navigationTitle("Rozvrh")
        .duoPrefersTabBarCompression()
        .onChange(of: mode) { SavedMode.save("timetable", mode) }
        .onAppear { showsTodayButton = !isShowingToday }
        .onChange(of: isShowingToday) { _, showing in
            withAnimation { showsTodayButton = !showing }
        }
        .modifier(TimetableToolbarModifier(
            showsTodayButton: showsTodayButton,
            weekOffset: weekOffset,
            mode: $mode,
            goToToday: goToToday,
            changeWeek: changeWeek
        ))
        .task(id: weekOffset) {
            await loadTimetable(offset: weekOffset)
            for neighbour in [weekOffset + 1, weekOffset - 1]
            where TimetableLogic.weekRange.contains(neighbour) && weeks[neighbour] == nil {
                await loadTimetable(offset: neighbour)
            }
        }
    }

    private var primaryPane: some View {
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let lesson = resolvedSelectedLesson {
            LessonDetailView(
                atom: lesson.atom,
                day: lesson.day,
                subject: lesson.timetable?.subject(id: lesson.atom.subjectId),
                teacher: lesson.timetable?.teacher(id: lesson.atom.teacherId),
                room: lesson.timetable?.room(id: lesson.atom.roomId),
                hour: lesson.timetable?.hour(id: lesson.atom.hourId),
                isEmbeddedInSplit: true
            )
        } else {
            ContentUnavailableView(
                "Vyberte hodinu",
                systemImage: "calendar",
                description: Text("Klepnutím na hodinu zobrazíte její podrobnosti.")
            )
        }
    }

    private var resolvedSelectedLesson: SelectedLesson? {
        if let selectedLesson,
           let currentTimetable = weeks[weekOffset],
           let currentDay = currentTimetable.days.first(where: { $0.id == selectedLesson.day.id }),
           let currentAtom = TimetableLogic.lessons(in: currentDay).first(where: { $0.id == selectedLesson.atom.id }) {
            return SelectedLesson(day: currentDay, atom: currentAtom, timetable: currentTimetable)
        }
        guard usesDuoSplit,
              let timetable = weeks[weekOffset],
              let day = selectedDay ?? timetable.days.first(where: { TimetableLogic.isToday($0) }) ?? timetable.days.first else {
            return nil
        }
        let lessons = TimetableLogic.lessons(in: day)
        guard !lessons.isEmpty else { return nil }
        let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: Date())
        let preferredIndex = lessons.indices.first {
            if case .active = statuses[$0] { return true }
            return false
        } ?? lessons.indices.first {
            if case .next = statuses[$0] { return true }
            return false
        } ?? 0
        return SelectedLesson(day: day, atom: lessons[preferredIndex], timetable: timetable)
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let timetable = weeks[weekOffset]
        let days = timetable?.days ?? []

        if timetable == nil && !loadedWeeks.contains(weekOffset) {
            TimetableSkeleton()
        } else if days.isEmpty && failedWeeks.contains(weekOffset) {
            ContentUnavailableView {
                Label("Rozvrh se nepodařilo načíst", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Zkusit znovu") {
                    failedWeeks.remove(weekOffset)
                    loadedWeeks.remove(weekOffset)
                    Task { await loadTimetable(offset: weekOffset) }
                }
            }
        } else if days.isEmpty {
            ContentUnavailableView("Žádný rozvrh", systemImage: "calendar")
                .refreshable { await loadTimetable(offset: weekOffset) }
        } else {
            switch mode {
            case .day:
                dayList(days: days, timetable: timetable, now: now)
            case .week:
                weekList(days: days, timetable: timetable, now: now)
            case .calendar:
                calendarView(days: days, timetable: timetable, now: now)
            }
        }
    }

    @ViewBuilder
    private func dayList(days: [Day], timetable: TimetableResponse?, now: Date) -> some View {
        let activeWeekday = days.contains { $0.dayOfWeek == selectedWeekday } ? selectedWeekday : days[0].dayOfWeek
        let currentWeekOffset = weekOffset
        let version = weekVersions[weekOffset] ?? 0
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
                        let resolved = usesDuoSplit ? resolvedSelectedLesson : nil
                        EquatableDayPage(
                            dayID: day.id,
                            weekOffset: weekOffset,
                            version: version,
                            minuteBucket: minuteBucket,
                            usesDuoSplit: usesDuoSplit,
                            selectedLessonID: resolved?.day.id == day.id ? resolved?.atom.id : nil
                        ) {
                            dayCardColumn(day, timetable: timetable, now: now)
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
            .scrollPosition($dayScrollPosition)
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
        .refreshable { await loadTimetable(offset: weekOffset) }
        .onAppear {
            dayScrollPosition.scrollTo(id: activeWeekday)
        }
        .onChange(of: dayScrollPosition.viewID(type: Int.self)) { _, newValue in
            if let newValue, newValue != selectedWeekday {
                selectedWeekday = newValue
            }
        }
        .onChange(of: selectedWeekday) { _, newValue in
            let target = days.contains { $0.dayOfWeek == newValue } ? newValue : days[0].dayOfWeek
            if dayScrollPosition.viewID(type: Int.self) != target {
                withAnimation {
                    dayScrollPosition.scrollTo(id: target)
                }
            }
        }
        .onChange(of: weekOffset) { _, newOffset in
            let nextDays = weeks[newOffset]?.days ?? days
            let target = nextDays.contains { $0.dayOfWeek == selectedWeekday }
                ? selectedWeekday
                : (nextDays.first?.dayOfWeek ?? selectedWeekday)
            dayScrollPosition.scrollTo(id: target)
        }
    }

    private func dayCardColumn(_ day: Day, timetable: TimetableResponse?, now: Date) -> some View {
        let lessons = TimetableLogic.lessons(in: day)
        let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: now)

        return VStack(alignment: .leading, spacing: 8) {
            dayHeader(day)
                .padding(.horizontal, 16)

            VStack(spacing: 0) {
                if lessons.isEmpty {
                    Text("Volno")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                } else {
                    let items = TimetableLogic.lessonItems(from: lessons, in: day)
                    ForEach(items) { item in
                        dayCardLessonRow(
                            for: item.atom,
                            in: day,
                            timetable: timetable,
                            status: statuses[item.index] ?? .none
                        )
                        if item.index < items.count - 1 {
                            Divider()
                                .padding(.leading, 16)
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
                    .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func dayCardLessonRow(for atom: Atom, in day: Day, timetable: TimetableResponse?, status: LessonStatus) -> some View {
        let subject = timetable?.subject(id: atom.subjectId)
        let room = timetable?.room(id: atom.roomId)
        let hour = timetable?.hour(id: atom.hourId)
        let isActive: Bool = {
            if case .active = status { return true }
            return false
        }()

        if usesDuoSplit {
            let candidate = SelectedLesson(day: day, atom: atom, timetable: timetable)
            let isSelected = resolvedSelectedLesson == candidate

            Button {
                selectedLesson = candidate
            } label: {
                LessonRow(atom: atom, subject: subject, room: room, hour: hour, status: status)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                isSelected
                    ? Color.accentColor.opacity(0.14)
                    : (isActive ? Color.green.opacity(0.18) : Color.clear)
            )
        } else {
            NavigationLink {
                LessonDetailView(
                    atom: atom,
                    day: day,
                    subject: subject,
                    teacher: timetable?.teacher(id: atom.teacherId),
                    room: room,
                    hour: hour
                )
            } label: {
                HStack(spacing: 8) {
                    LessonRow(atom: atom, subject: subject, room: room, hour: hour, status: status)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(isActive ? Color.green.opacity(0.18) : Color.clear)
        }
    }

    private func goToToday() {
        withAnimation {
            weekOffset = TimetableLogic.todayWeekOffset
            selectedWeekday = TimetableLogic.todayWeekday
        }
    }

    private func weekList(days: [Day], timetable: TimetableResponse?, now: Date) -> some View {
        return ScrollViewReader { proxy in
            GroupedList {
                ForEach(days) { day in
                    let lessons = TimetableLogic.lessons(in: day)
                    let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: now)
                    Section {
                        if lessons.isEmpty {
                            Text("Volno")
                                .foregroundStyle(.secondary)
                                .id("\(day.date)|empty")
                        }
                        ForEach(TimetableLogic.lessonItems(from: lessons, in: day)) { item in
                            lessonLink(for: item.atom, in: day, timetable: timetable, status: statuses[item.index] ?? .none)
                        }
                    } header: {
                        dayHeader(day)
                    }
                    .id(day.id)
                }
            }
            .groupedList()
            .refreshable { await loadTimetable(offset: weekOffset) }
            .onAppear {
                if let today = days.first(where: { TimetableLogic.isToday($0) }) {
                    proxy.scrollTo(today.id, anchor: .top)
                }
            }
        }
    }

    private func changeWeek(by delta: Int) {
        let target = weekOffset + delta
        guard TimetableLogic.weekRange.contains(target) else { return }
        withAnimation { weekOffset = target }
    }

    private func dayHeader(_ day: Day) -> some View {
        let isToday = TimetableLogic.isToday(day)
        let date = BakiDate.parse(day.date)

        return HStack(spacing: 6) {
            Text(dayName(for: day))
                .font(.headline)
                .foregroundStyle(.primary)
            if let date {
                Text(TimetableLogic.shortDateFormatter.string(from: date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if isToday {
                Text("Dnes")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.18), in: Capsule())
            }
            Spacer()
        }
        .textCase(nil)
    }

    @ViewBuilder
    private func lessonLink(for atom: Atom, in day: Day, timetable: TimetableResponse?, status: LessonStatus) -> some View {
        let subject = timetable?.subject(id: atom.subjectId)
        let room = timetable?.room(id: atom.roomId)
        let hour = timetable?.hour(id: atom.hourId)
        let isActive: Bool = {
            if case .active = status { return true }
            return false
        }()

        if usesDuoSplit {
            let candidate = SelectedLesson(day: day, atom: atom, timetable: timetable)
            let isSelected = resolvedSelectedLesson == candidate

            Button {
                selectedLesson = candidate
            } label: {
                LessonRow(atom: atom, subject: subject, room: room, hour: hour, status: status)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(
                isSelected
                    ? Color.accentColor.opacity(0.14)
                    : (isActive ? Color.green.opacity(0.18) : nil)
            )
        } else {
            NavigationLink {
                LessonDetailView(
                    atom: atom,
                    day: day,
                    subject: subject,
                    teacher: timetable?.teacher(id: atom.teacherId),
                    room: room,
                    hour: hour
                )
            } label: {
                LessonRow(atom: atom, subject: subject, room: room, hour: hour, status: status)
            }
            .listRowBackground(isActive ? Color.green.opacity(0.18) : nil)
        }
    }

    private func calendarView(days: [Day], timetable: TimetableResponse?, now: Date) -> some View {
        let activeDay = days.first { $0.dayOfWeek == selectedWeekday } ?? days[0]
        let activeWeekday = activeDay.dayOfWeek
        let version = weekVersions[weekOffset] ?? 0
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
                        let resolved = usesDuoSplit ? resolvedSelectedLesson : nil
                        EquatableDayPage(
                            dayID: day.id,
                            weekOffset: weekOffset,
                            version: version,
                            minuteBucket: minuteBucket,
                            usesDuoSplit: usesDuoSplit,
                            selectedLessonID: resolved?.day.id == day.id ? resolved?.atom.id : nil,
                            hourHeight: calendarHourHeight
                        ) {
                            calendarDayColumn(day, timetable: timetable, now: now)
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
            .scrollPosition($calendarScrollPosition)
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
        .refreshable { await loadTimetable(offset: weekOffset) }
        .onAppear {
            calendarScrollPosition.scrollTo(id: activeWeekday)
        }
        .onChange(of: calendarScrollPosition.viewID(type: Int.self)) { _, newValue in
            if let newValue, newValue != selectedWeekday {
                selectedWeekday = newValue
            }
        }
        .onChange(of: selectedWeekday) { _, newValue in
            let target = days.contains { $0.dayOfWeek == newValue } ? newValue : days[0].dayOfWeek
            if calendarScrollPosition.viewID(type: Int.self) != target {
                withAnimation {
                    calendarScrollPosition.scrollTo(id: target)
                }
            }
        }
        .onChange(of: weekOffset) { _, newOffset in
            let nextDays = weeks[newOffset]?.days ?? days
            let target = nextDays.contains { $0.dayOfWeek == selectedWeekday }
                ? selectedWeekday
                : (nextDays.first?.dayOfWeek ?? selectedWeekday)
            calendarScrollPosition.scrollTo(id: target)
        }
    }

    private func calendarDayColumn(_ day: Day, timetable: TimetableResponse?, now: Date) -> some View {
        let isToday = TimetableLogic.isToday(day)
        let parsedDate = BakiDate.parse(day.date)
        let resolvedSelection = usesDuoSplit ? resolvedSelectedLesson : nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(dayName(for: day).uppercased())
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(isToday ? .orange : .blue)
                if let parsedDate {
                    Text(TimetableLogic.shortDateFormatter.string(from: parsedDate))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if isToday {
                    Text("Dnes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                }
                Spacer()
            }
            .padding(.horizontal, 16)

            TimetableCalendarDayView(
                day: day,
                timetable: timetable,
                now: now,
                selectedAtomID: resolvedSelection?.day.id == day.id ? resolvedSelection?.atom.id : nil,
                liveHourHeightBinding: $calendarLiveHourHeight
            ) { event, blockView in
                if usesDuoSplit {
                    Button {
                        selectedLesson = SelectedLesson(day: day, atom: event.atom, timetable: timetable)
                    } label: {
                        blockView
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        LessonDetailView(
                            atom: event.atom,
                            day: day,
                            subject: timetable?.subject(id: event.atom.subjectId),
                            teacher: timetable?.teacher(id: event.atom.teacherId),
                            room: timetable?.room(id: event.atom.roomId),
                            hour: timetable?.hour(id: event.atom.hourId)
                        )
                    } label: {
                        blockView
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
        }
    }

    private func loadTimetable(offset: Int) async {
        let updatesCache = offset == TimetableLogic.todayWeekOffset
        let date = offset == 0 ? nil : TimetableLogic.weekInterval(for: offset)?.start
        do {
            let response = try await BakiClient.shared.fetchTimetable(date: date, updatesCache: updatesCache)
            guard !Task.isCancelled else { return }
            weeks[offset] = response
            weekVersions[offset, default: 0] += 1
            failedWeeks.remove(offset)
            loadedWeeks.insert(offset)
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if weeks[offset] == nil {
                failedWeeks.insert(offset)
            }
            loadedWeeks.insert(offset)
        }
    }

    private func dayName(for day: Day) -> String {
        BakiDate.weekdayName(dayOfWeek: day.dayOfWeek, date: BakiDate.parse(day.date))
    }
}
#endif

struct LessonRow: View {
    let atom: Atom
    let subject: Subject?
    let room: Room?
    let hour: Hour?
    var status: LessonStatus = .none

    private var tint: Color {
        if atom.isCancelled { return .gray }
        if case .active = status { return .green }
        if atom.change != nil { return .orange }
        return .blue
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(hour.map { $0.caption.isEmpty ? "–" : $0.caption } ?? "–")
                .font(.headline.monospacedDigit())
                .foregroundStyle(isActive ? Color.white : tint)
                .frame(width: 36, height: 36)
                .background(
                    isActive ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(tint.opacity(0.18)),
                    in: .rect(cornerRadius: 10, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(subject?.displayName ?? (atom.isCancelled ? "Odpadá" : "Hodina"))
                        .font(.headline)
                        .strikethrough(atom.isCancelled)
                        .foregroundStyle(atom.isCancelled ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    statusLabel
                }

                let details = [room?.displayName, timeRange].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let change = atom.change {
                    Text(change.displayDescription)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if case .active(let progress, _) = status {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(.green)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 2)
        .opacity(status == .past ? 0.5 : 1)
    }

    private var isActive: Bool {
        if case .active = status { return true }
        return false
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
            EmptyView()
        }
    }

    private var timeRange: String? {
        guard let hour, !hour.beginTime.isEmpty, !hour.endTime.isEmpty else { return nil }
        return "\(hour.beginTime) – \(hour.endTime)"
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

    static func clampedHourHeight(_ value: CGFloat) -> CGFloat {
        min(maxHourHeight, max(minHourHeight, value))
    }

    static func timelineHeight(for day: Day, timetable: TimetableResponse?, hourHeight: CGFloat) -> CGFloat? {
        let events = events(for: day, timetable: timetable)
        guard !events.isEmpty else { return nil }
        let bounds = bounds(for: events)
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

        var hourMarks: [Int] {
            (0...24).filter { hour in
                let minute = hour * 60
                return minute >= startMinutes && minute <= endMinutes
            }
        }

        var halfHourMarks: [Int] {
            (0..<24).filter { hour in
                let minute = hour * 60 + 30
                return minute >= startMinutes && minute <= endMinutes
            }
        }
    }

    static func bounds(for events: [TimetableCalendarEvent]) -> Bounds {
        guard let earliest = events.map(\.startMinutes).min(),
              let latest = events.map(\.endMinutes).max() else {
            return Bounds(startMinutes: 7 * 60, endMinutes: 16 * 60)
        }
        return Bounds(startMinutes: earliest, endMinutes: max(latest, earliest + 15))
    }

    static func tint(for atom: Atom, subject: Subject?, status: LessonStatus) -> Color {
        if atom.isCancelled { return .gray }
        if atom.change != nil { return .orange }
        if case .active = status { return .green }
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

    private var isActive: Bool {
        if case .active = status { return true }
        return false
    }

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
            if isSelected || isActive {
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
    var liveHourHeightBinding: Binding<CGFloat?>? = nil
    @ViewBuilder let blockWrapper: (TimetableCalendarEvent, TimetableCalendarBlockView) -> BlockWrapper

    @AppStorage("timetable.calendarHourHeight") private var storedHourHeight: Double = TimetableCalendarLayout.defaultHourHeight
    @State private var pinchStartHourHeight: CGFloat?
    @State private var localLiveHourHeight: CGFloat?
    @State private var suppressBlockTaps = false
    @State private var tapCooldownTask: Task<Void, Never>?

    private let gutterWidth: CGFloat = 36
    private var verticalInset: CGFloat { TimetableCalendarLayout.verticalInset }

    private var activeLiveHourHeight: CGFloat? {
        liveHourHeightBinding?.wrappedValue ?? localLiveHourHeight
    }

    private func setLiveHourHeight(_ value: CGFloat?) {
        if let liveHourHeightBinding {
            liveHourHeightBinding.wrappedValue = value
        } else {
            localLiveHourHeight = value
        }
    }

    private var hourHeight: CGFloat {
        TimetableCalendarLayout.clampedHourHeight(activeLiveHourHeight ?? CGFloat(storedHourHeight))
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
                setLiveHourHeight(TimetableCalendarLayout.clampedHourHeight(base * value.magnification))
            }
            .onEnded { _ in
                storedHourHeight = Double(TimetableCalendarLayout.clampedHourHeight(activeLiveHourHeight ?? hourHeight))
                setLiveHourHeight(nil)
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
        let lessons = TimetableLogic.lessons(in: day)
        let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: now)
        let events = TimetableCalendarLayout.events(for: day, timetable: timetable)

        if events.isEmpty {
            Text("Volno")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: 16, style: .continuous))
        } else {
            let bounds = TimetableCalendarLayout.bounds(for: events)
            let startMinutes = bounds.startMinutes
            let endMinutes = bounds.endMinutes
            let timelineHeight = CGFloat(endMinutes - startMinutes) / 60 * hourHeight
            let hourMarks = bounds.hourMarks
            let halfHourMarks = bounds.halfHourMarks
            let yForMinute: (Int) -> CGFloat = { minute in
                CGFloat(minute - startMinutes) / 60 * hourHeight
            }

            let nowComponents = Calendar.current.dateComponents([.hour, .minute], from: now)
            let nowMinutes = (nowComponents.hour ?? 0) * 60 + (nowComponents.minute ?? 0)
            let showNowLine = TimetableLogic.isToday(day) && nowMinutes >= startMinutes && nowMinutes <= endMinutes
            let nowY = yForMinute(nowMinutes)
            let nowText = String(format: "%d:%02d", nowComponents.hour ?? 0, nowComponents.minute ?? 0)
            let showHalfHours = hourHeight >= 136

            HStack(alignment: .top, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Color.clear

                    ForEach(hourMarks, id: \.self) { hour in
                        let y = yForMinute(hour * 60)
                        let tooCloseToNow = showNowLine && abs(y - nowY) < 14
                        if !tooCloseToNow {
                            Text("\(hour):00")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(width: gutterWidth, height: 14, alignment: .trailing)
                                .offset(y: verticalInset + y - 7)
                        }
                    }

                    if showHalfHours {
                        ForEach(halfHourMarks, id: \.self) { hour in
                            let y = yForMinute(hour * 60 + 30)
                            let tooCloseToNow = showNowLine && abs(y - nowY) < 14
                            if !tooCloseToNow {
                                Text("\(hour):30")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary.opacity(0.75))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(width: gutterWidth, height: 14, alignment: .trailing)
                                    .offset(y: verticalInset + y - 7)
                            }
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

                        ForEach(hourMarks, id: \.self) { hour in
                            let y = verticalInset + yForMinute(hour * 60)
                            Rectangle()
                                .fill(Color.primary.opacity(0.25))
                                .frame(width: trackWidth, height: 0.75)
                                .offset(y: y - 0.375)
                        }
                        .zIndex(0)

                        if showHalfHours {
                            ForEach(halfHourMarks, id: \.self) { hour in
                                let y = verticalInset + yForMinute(hour * 60 + 30)
                                Rectangle()
                                    .fill(Color.primary.opacity(0.13))
                                    .frame(width: trackWidth, height: 0.5)
                                    .offset(y: y - 0.25)
                            }
                            .zIndex(0)
                        }

                        ForEach(events) { event in
                            let y = verticalInset + yForMinute(event.startMinutes)
                            let height = max(22, CGFloat(event.endMinutes - event.startMinutes) / 60 * hourHeight)
                            let colCount = CGFloat(max(1, event.columnCount))
                            let gap: CGFloat = 1.5
                            let colWidth = max(24, (trackWidth - gap * (colCount - 1)) / colCount)
                            let x = CGFloat(event.column) * (colWidth + gap)

                            let subject = timetable?.subject(id: event.atom.subjectId)
                            let teacher = timetable?.teacher(id: event.atom.teacherId)
                            let room = timetable?.room(id: event.atom.roomId)
                            let status = statuses[event.index] ?? .none
                            let tint = TimetableCalendarLayout.tint(for: event.atom, subject: subject, status: status)

                            let blockView = TimetableCalendarBlockView(
                                event: event,
                                subject: subject,
                                teacher: teacher,
                                room: room,
                                status: status,
                                tint: tint,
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
}

#if os(iOS)
struct TimetableSkeleton: View {
    var body: some View {
        GroupedList {
            ForEach(["Pondělí", "Úterý", "Středa"], id: \.self) { day in
                Section {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.gray.opacity(0.2))
                                .frame(width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Matematika")
                                    .font(.headline)
                                Text("U12 · 08:00 – 08:45")
                                    .font(.subheadline)
                            }
                        }
                        .padding(.vertical, 2)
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

struct LessonDetailView: View {
    let atom: Atom
    let day: Day
    let subject: Subject?
    let teacher: Teacher?
    let room: Room?
    let hour: Hour?
    var isEmbeddedInSplit: Bool = false

    private var subjectName: String {
        let name = subject?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let abbrev = subject?.abbrev.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return name }
        if !abbrev.isEmpty { return abbrev }
        return "Hodina"
    }

    private var dayLine: String {
        let date = BakiDate.parse(day.date)
        let title = BakiDate.weekdayName(dayOfWeek: day.dayOfWeek, date: date)
        guard date != nil else { return title }
        return "\(title), \(BakiDate.formatCzechDate(day.date))"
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
        GroupedList {
            Section {
                VStack(spacing: 12) {
                    VStack(spacing: 0) {
                        Text(hour.map { $0.caption.isEmpty ? "–" : $0.caption } ?? "–")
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

            if let theme = atom.theme?.trimmingCharacters(in: .whitespacesAndNewlines), !theme.isEmpty {
                Section("Téma") {
                    Text(theme)
                        .textSelection(.enabled)
                }
            }

            if let notice = atom.notice?.trimmingCharacters(in: .whitespacesAndNewlines), !notice.isEmpty {
                Section("Poznámka") {
                    Text(notice)
                        .textSelection(.enabled)
                }
            }
        }
        .groupedList()
        .duoDetailNavigationTitle(subjectName, isEmbeddedInSplit: isEmbeddedInSplit)
    }
}

@ToolbarContentBuilder
private func standardTimetableToolbar(
    showsTodayButton: Bool,
    weekOffset: Int,
    mode: Binding<TimetableScreen.Mode>,
    goToToday: @escaping () -> Void,
    changeWeek: @escaping (Int) -> Void
) -> some ToolbarContent {
    if showsTodayButton {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Dnes") { goToToday() }
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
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
    ToolbarSpacer(.fixed, placement: .topBarTrailing)
    ToolbarItem(placement: .topBarTrailing) {
        Menu {
            Picker("Zobrazení", selection: mode) {
                ForEach(TimetableScreen.Mode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                }
            }
        } label: {
            Label("Zobrazení", systemImage: mode.wrappedValue.systemImage)
        }
    }
}

private struct TimetableToolbarModifier: ViewModifier {
    let showsTodayButton: Bool
    let weekOffset: Int
    @Binding var mode: TimetableScreen.Mode
    let goToToday: () -> Void
    let changeWeek: (Int) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            TimetableToolbar27_1(
                showsTodayButton: showsTodayButton,
                weekOffset: weekOffset,
                mode: $mode,
                goToToday: goToToday,
                changeWeek: changeWeek,
                content: content
            )
        } else {
            content.toolbar {
                standardTimetableToolbar(
                    showsTodayButton: showsTodayButton,
                    weekOffset: weekOffset,
                    mode: $mode,
                    goToToday: goToToday,
                    changeWeek: changeWeek
                )
            }
        }
    }
}

@available(iOS 27.1, *)
private struct TimetableToolbar27_1<BaseContent: View>: View {
    let showsTodayButton: Bool
    let weekOffset: Int
    @Binding var mode: TimetableScreen.Mode
    let goToToday: () -> Void
    let changeWeek: (Int) -> Void
    let content: BaseContent

    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    var body: some View {
        if toolbarVerticalEdge != nil {
            content.toolbar {
                if showsTodayButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Dnes", systemImage: "arrow.uturn.backward") {
                            goToToday()
                        }
                    }
                    .visibilityPriority(.low)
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
                .visibilityPriority(.high)
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Zobrazení", selection: $mode) {
                            ForEach(TimetableScreen.Mode.allCases) { mode in
                                Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                            }
                        }
                    } label: {
                        Label("Zobrazení", systemImage: mode.systemImage)
                    }
                }
                .visibilityPriority(.high)
            }
        } else {
            content.toolbar {
                standardTimetableToolbar(
                    showsTodayButton: showsTodayButton,
                    weekOffset: weekOffset,
                    mode: $mode,
                    goToToday: goToToday,
                    changeWeek: changeWeek
                )
            }
        }
    }
}

/// Prevents all 5 day cards from re-evaluating their bodies when unrelated state
/// (such as `selectedWeekday` or toolbar `showsTodayButton`) changes mid-swipe.
private struct EquatableDayPage<Content: View>: View, Equatable {
    let dayID: String
    let weekOffset: Int
    let version: Int
    let minuteBucket: Int
    let usesDuoSplit: Bool
    let selectedLessonID: String?
    var hourHeight: CGFloat = 0
    let content: () -> Content

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dayID == rhs.dayID
            && lhs.weekOffset == rhs.weekOffset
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
