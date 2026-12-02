#if os(macOS)
import SwiftUI

/// Rozvrh: one day or the whole week in the list column, the selected lesson in the detail column.
struct MacTimetableView: View {
    @State private var store = TimetableStore()
    @State private var mode: TimetableMode = SavedMode.load("timetable", default: .day)
    @State private var weekOffset = TimetableLogic.todayWeekOffset
    @State private var selectedWeekday = TimetableLogic.todayWeekday
    @State private var liveHourHeight: CGFloat?
    @State private var reloadToken = 0
    /// A `TimetableLogic.lessonRowID`.
    @State private var selection: String?

    private var days: [Day] { store.weeks[weekOffset]?.days ?? [] }

    private var currentDay: Day? {
        days.first { $0.dayOfWeek == selectedWeekday } ?? days.first
    }

    private var activeTimetable: TimetableResponse? {
        mode == .permanent ? store.permanent.value : store.weeks[weekOffset]
    }

    private var isShowingToday: Bool {
        mode == .permanent || (weekOffset == TimetableLogic.todayWeekOffset
            && (mode == .week || selectedWeekday == TimetableLogic.todayWeekday))
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
        .macScreen(
            title: "Rozvrh",
            subtitle: mode == .permanent ? "Stálý rozvrh" : TimetableLogic.weekRangeText(for: weekOffset)
        ) {
            if !isShowingToday {
                Button("Dnes", systemImage: "arrow.uturn.backward") { goToToday() }
                    .buttonStyle(.glass)
                    .controlSize(.regular)
            }
        }
        .toolbar {
            // Week arrows on the left, the day switcher centred in the column, the view menu on the right.
            if mode != .permanent {
                ToolbarItemGroup {
                    Button("Předchozí týden", systemImage: "chevron.left") { changeWeek(by: -1) }
                        .disabled(weekOffset <= TimetableLogic.weekRange.lowerBound)
                    Button("Další týden", systemImage: "chevron.right") { changeWeek(by: 1) }
                        .disabled(weekOffset >= TimetableLogic.weekRange.upperBound)
                }
                ToolbarSpacer(.flexible)
                if mode != .week, !days.isEmpty {
                    ToolbarItem {
                        Picker("Den", selection: $selectedWeekday) {
                            ForEach(days) { day in
                                Text(String(day.weekdayName.prefix(2)))
                                    .accessibilityLabel(day.weekdayName)
                                    .tag(day.dayOfWeek)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                ToolbarSpacer(.flexible)
            } else {
                ToolbarSpacer(.flexible)
            }
            ToolbarItem {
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
        }
        .onChange(of: mode) {
            SavedMode.save("timetable", mode)
            selection = nil
        }
        .onChange(of: weekOffset) {
            selection = nil
            ensureValidWeekday()
        }
        .onChange(of: store.weekVersions[weekOffset]) { ensureValidWeekday() }
        .macDetail(
            selection: $selection,
            reloadTrigger: [store.weekVersions[weekOffset] ?? 0, store.permanent.version]
        ) { id in
            activeTimetable
                .flatMap { TimetableLogic.lesson(rowID: id, in: $0) }
                .map { LessonDetailView(lesson: $0) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .focusedSceneValue(\.timetableCommands, TimetableCommands(
            previousWeek: (mode != .permanent && weekOffset > TimetableLogic.weekRange.lowerBound) ? { changeWeek(by: -1) } : nil,
            nextWeek: (mode != .permanent && weekOffset < TimetableLogic.weekRange.upperBound) ? { changeWeek(by: 1) } : nil,
            today: isShowingToday ? nil : { goToToday() }
        ))
        .task(id: "\(weekOffset)|\(reloadToken)") { await store.loadWeek(weekOffset) }
        .task(id: mode) {
            if mode == .permanent && store.permanent.value == nil {
                await store.permanent.load()
            }
        }
        // ⌘R (any token but the initial 0) also refetches the permanent timetable while it's shown.
        .task(id: reloadToken) {
            if reloadToken > 0 && mode == .permanent {
                await store.permanent.load()
            }
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        if mode == .permanent {
            let timetable = store.permanent.value
            let permanentDays = timetable?.days ?? []

            if timetable == nil && store.permanent.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if timetable == nil && store.permanent.loadFailed {
                ContentUnavailableView {
                    Label("Stálý rozvrh se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") {
                        Task { await store.permanent.load() }
                    }
                }
            } else if permanentDays.isEmpty {
                ContentUnavailableView("Žádný stálý rozvrh", systemImage: "tablecells")
            } else {
                lessonList(permanentDays, timetable: timetable, now: now)
            }
        } else if store.isLoadingFirstTime(week: weekOffset) {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if days.isEmpty && store.failedWeeks.contains(weekOffset) {
            ContentUnavailableView {
                Label("Rozvrh se nepodařilo načíst", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Zkusit znovu") {
                    Task { await store.retryWeek(weekOffset) }
                }
            }
        } else if days.isEmpty {
            ContentUnavailableView("Žádný rozvrh", systemImage: "calendar")
        } else if mode == .calendar {
            calendarContent(timetable: store.weeks[weekOffset], now: now)
        } else {
            lessonList(mode == .week ? days : currentDay.map { [$0] } ?? [], timetable: store.weeks[weekOffset], now: now)
        }
    }

    private func lessonList(_ days: [Day], timetable: TimetableResponse?, now: Date) -> some View {
        List(selection: $selection) {
            ForEach(days) { daySection($0, timetable: timetable, now: now) }
        }
        .macList()
    }

    @ViewBuilder
    private func calendarContent(timetable: TimetableResponse?, now: Date) -> some View {
        if let day = currentDay {
            let selectedLesson = timetable.flatMap { timetable in
                selection.flatMap { TimetableLogic.lesson(rowID: $0, in: timetable) }
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    dayHeader(day)
                        .padding(.horizontal, 16)

                    TimetableCalendarDayView(
                        day: day,
                        timetable: timetable,
                        now: now,
                        selectedAtomID: selectedLesson?.day.id == day.id ? selectedLesson?.atom.id : nil,
                        absences: store.absences[weekOffset],
                        liveHourHeight: $liveHourHeight
                    ) { event, blockView in
                        Button {
                            selection = event.id
                        } label: {
                            blockView
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 12)
                }
                .padding(.vertical, 12)
            }
        } else {
            ContentUnavailableView("Žádný rozvrh", systemImage: "calendar")
        }
    }

    // MARK: Rows

    private func daySection(_ day: Day, timetable: TimetableResponse?, now: Date) -> some View {
        let lessons = TimetableLogic.lessons(in: day)
        let items = TimetableLogic.lessonItems(from: lessons, in: day)
        let statuses = TimetableLogic.statuses(for: lessons, in: day, timetable: timetable, now: now)
        let absences = store.absences[weekOffset]

        return Section {
            if items.isEmpty {
                Text("Volno")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(items) { item in
                let status = statuses[item.index] ?? .none
                let absence = absences?.kind(of: item.atom, on: day)
                LessonRow(atom: item.atom, timetable: timetable, status: status, absence: absence)
                    .padding(.vertical, 4)
                    .tag(item.id)
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LessonRow.background(isSelected: false, isActive: status.isActive, absence: absence) ?? .clear)
                            .padding(.horizontal, 6)
                    )
            }
        } header: {
            dayHeader(day)
        } footer: {
            if TimetableLogic.isToday(day), !lessons.isEmpty, !statuses.isEmpty, statuses.values.allSatisfy({ $0 == .past }) {
                Text("Vyučování pro dnešek skončilo.")
            }
        }
        .id(day.id)
    }

    private func dayHeader(_ day: Day) -> some View {
        let isToday = TimetableLogic.isToday(day)

        return HStack(spacing: 8) {
            Text(day.weekdayName)
                .font(.headline)
                .foregroundStyle(isToday ? Color.orange : .primary)
            if let date = day.shortDateText {
                Text(date)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if isToday {
                TodayBadge(tint: .orange)
            }
            Spacer()
            if day.atoms.contains(where: { $0.change != nil }) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Změna rozvrhu")
            }
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }

    // MARK: Actions

    private func changeWeek(by delta: Int) {
        let target = weekOffset + delta
        guard TimetableLogic.weekRange.contains(target) else { return }
        withAnimation { weekOffset = target }
    }

    private func goToToday() {
        withAnimation {
            weekOffset = TimetableLogic.todayWeekOffset
            selectedWeekday = TimetableLogic.todayWeekday
        }
    }

    private func ensureValidWeekday() {
        selectedWeekday = TimetableLogic.weekday(selectedWeekday, in: days)
    }
}
#endif
