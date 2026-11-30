#if os(macOS)
import SwiftUI

/// Rozvrh: one day or the whole week in the list column, the selected lesson in the detail column.
struct MacTimetableView: View {
    private enum Mode: String, CaseIterable, Identifiable {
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

    @Environment(MacDetailModel.self) private var detail
    @State private var mode: Mode = SavedMode.load("timetable", default: .day)
    @State private var weekOffset = TimetableLogic.todayWeekOffset
    @State private var selectedWeekday = TimetableLogic.todayWeekday
    @State private var weeks: [Int: TimetableResponse] = TimetableLogic.initialWeeks()
    @State private var loadedWeeks: Set<Int> = []
    @State private var failedWeeks: Set<Int> = []
    @State private var reloadToken = 0
    @State private var selection: String?

    private var days: [Day] { weeks[weekOffset]?.days ?? [] }

    private var currentDay: Day? {
        days.first { $0.dayOfWeek == selectedWeekday } ?? days.first
    }

    private var isShowingToday: Bool {
        weekOffset == TimetableLogic.todayWeekOffset
            && (mode == .week || selectedWeekday == TimetableLogic.todayWeekday)
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
        .macScreen(title: "Rozvrh") {
            MacScreenHeader(title: "Rozvrh", subtitle: TimetableLogic.weekRangeText(for: weekOffset)) {
                if !isShowingToday {
                    Button("Dnes", systemImage: "arrow.uturn.backward") { goToToday() }
                        .buttonStyle(.glass)
                        .controlSize(.regular)
                }
            }
        }
        .toolbar {
            // Week arrows on the left, the day switcher centred in the column, the view menu on the right.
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
                            Text(String(dayName(day).prefix(2)))
                                .accessibilityLabel(dayName(day))
                                .tag(day.dayOfWeek)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            ToolbarSpacer(.flexible)
            ToolbarItem {
                Menu {
                    Picker("Zobrazení", selection: $mode) {
                        ForEach(Mode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                } label: {
                    Label("Zobrazení", systemImage: mode.systemImage)
                }
            }
        }
        .onChange(of: mode) { SavedMode.save("timetable", mode) }
        .onChange(of: selection) { showSelectedLesson() }
        .onChange(of: weekOffset) {
            selection = nil
            detail.reset()
            ensureValidWeekday()
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .focusedSceneValue(\.timetableCommands, TimetableCommands(
            previousWeek: weekOffset > TimetableLogic.weekRange.lowerBound ? { changeWeek(by: -1) } : nil,
            nextWeek: weekOffset < TimetableLogic.weekRange.upperBound ? { changeWeek(by: 1) } : nil,
            today: isShowingToday ? nil : { goToToday() }
        ))
        .task(id: "\(weekOffset)|\(reloadToken)") {
            await load(offset: weekOffset)
            for neighbour in [weekOffset + 1, weekOffset - 1]
            where TimetableLogic.weekRange.contains(neighbour) && weeks[neighbour] == nil {
                await load(offset: neighbour)
            }
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let timetable = weeks[weekOffset]

        if timetable == nil && !loadedWeeks.contains(weekOffset) {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if days.isEmpty && failedWeeks.contains(weekOffset) {
            ContentUnavailableView {
                Label("Rozvrh se nepodařilo načíst", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Zkusit znovu") {
                    failedWeeks.remove(weekOffset)
                    loadedWeeks.remove(weekOffset)
                    reloadToken &+= 1
                }
            }
        } else if days.isEmpty {
            ContentUnavailableView("Žádný rozvrh", systemImage: "calendar")
        } else if mode == .calendar {
            calendarContent(timetable: timetable, now: now)
        } else {
            List(selection: $selection) {
                switch mode {
                case .day:
                    if let day = currentDay {
                        daySection(day, timetable: timetable, now: now)
                    }
                case .week:
                    ForEach(days) { daySection($0, timetable: timetable, now: now) }
                case .calendar:
                    EmptyView()
                }
            }
            .macList()
        }
    }

    @ViewBuilder
    private func calendarContent(timetable: TimetableResponse?, now: Date) -> some View {
        if let day = currentDay {
            let selectedAtomID: String? = {
                guard let selection, selection.hasPrefix(day.date + "|"),
                      let index = Int(selection.dropFirst(day.date.count + 1)) else { return nil }
                let lessons = TimetableLogic.lessons(in: day)
                return lessons.indices.contains(index) ? lessons[index].id : nil
            }()

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    dayHeader(day)
                        .padding(.horizontal, 16)

                    TimetableCalendarDayView(
                        day: day,
                        timetable: timetable,
                        now: now,
                        selectedAtomID: selectedAtomID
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

        return Section {
            if items.isEmpty {
                Text("Volno")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
                    .id("\(day.date)|empty")
            }
            ForEach(items) { item in
                let status = statuses[item.index] ?? .none
                LessonRow(
                    atom: item.atom,
                    subject: timetable?.subject(id: item.atom.subjectId),
                    room: timetable?.room(id: item.atom.roomId),
                    hour: timetable?.hour(id: item.atom.hourId),
                    status: status
                )
                .padding(.vertical, 4)
                .tag(item.id)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isActive(status) ? Color.green.opacity(0.15) : Color.clear)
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
        let date = BakiDate.parse(day.date)
        let hasChanges = day.atoms.contains { $0.change != nil }

        return HStack(spacing: 8) {
            Text(dayName(day))
                .font(.headline)
                .foregroundStyle(isToday ? Color.orange : .primary)
            if let date {
                Text(TimetableLogic.shortDateFormatter.string(from: date))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if isToday {
                Text("Dnes")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
            }
            Spacer()
            if hasChanges {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Změna rozvrhu")
            }
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }

    private func isActive(_ status: LessonStatus) -> Bool {
        if case .active = status { return true }
        return false
    }

    private func dayName(_ day: Day) -> String {
        BakiDate.weekdayName(dayOfWeek: day.dayOfWeek, date: BakiDate.parse(day.date))
    }

    // MARK: Actions

    private func showSelectedLesson() {
        guard let selection,
              let timetable = weeks[weekOffset],
              let day = days.first(where: { selection.hasPrefix($0.date + "|") }),
              let index = Int(selection.dropFirst(day.date.count + 1)) else {
            detail.reset()
            return
        }

        let lessons = TimetableLogic.lessons(in: day)
        guard lessons.indices.contains(index) else {
            detail.reset()
            return
        }
        let atom = lessons[index]

        detail.show(
            id: selection,
            content: AnyView(MacLessonDetail(
                atom: atom,
                day: day,
                subject: timetable.subject(id: atom.subjectId),
                teacher: timetable.teacher(id: atom.teacherId),
                room: timetable.room(id: atom.roomId),
                hour: timetable.hour(id: atom.hourId)
            ))
        )
    }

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
        if !days.isEmpty && !days.contains(where: { $0.dayOfWeek == selectedWeekday }) {
            selectedWeekday = days[0].dayOfWeek
        }
    }

    private func load(offset: Int) async {
        let updatesCache = offset == TimetableLogic.todayWeekOffset
        let date = offset == 0 ? nil : TimetableLogic.weekInterval(for: offset)?.start
        do {
            let response = try await BakiClient.shared.fetchTimetable(date: date, updatesCache: updatesCache)
            guard !Task.isCancelled else { return }
            weeks[offset] = response
            failedWeeks.remove(offset)
            loadedWeeks.insert(offset)
            if offset == weekOffset {
                ensureValidWeekday()
                if selection != nil {
                    showSelectedLesson()
                }
            }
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
}

/// Detail column for a single lesson.
struct MacLessonDetail: View {
    let atom: Atom
    let day: Day
    let subject: Subject?
    let teacher: Teacher?
    let room: Room?
    let hour: Hour?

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
        MacDetailForm {
            Section {
                MacHero(title: subjectName, subtitle: timeRange) {
                    MacTile(tint: tint) {
                        VStack(spacing: 0) {
                            Text(hour.map { $0.caption.isEmpty ? "–" : $0.caption } ?? "–")
                                .font(.system(size: 42, weight: .bold, design: .rounded).monospacedDigit())
                            Text("hodina")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }

            if let change = atom.change {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(atom.isCancelled ? "Hodina odpadá" : (change.typeName ?? "Změna rozvrhu"))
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
        }
        .navigationTitle(subjectName)
    }
}
#endif
