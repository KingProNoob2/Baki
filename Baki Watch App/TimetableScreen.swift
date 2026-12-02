import SwiftUI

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
    }

    private static let weekRange = -10...10

    /// The screen ignores the bottom safe area (so the week pager runs to the edge), which leaves the
    /// lists no room to scroll their last row up past the display's rounded corner.
    private static let bottomScrollMargin: CGFloat = 28

    @AppStorage("savedMode_timetable") private var storedMode: String = Mode.day.rawValue
    @State private var weekOffset = Self.todayWeekOffset
    @State private var weeks: [Int: TimetableResponse] = Self.initialWeeks()
    @State private var loadedWeeks: Set<Int> = []
    @State private var failedWeeks: Set<Int> = []
    @State private var expandedDays: Set<String> = []
    @State private var pagerSettled = false

    private var mode: Mode {
        Mode(rawValue: storedMode) ?? .day
    }

    var body: some View {
        Group {
            if mode == .day {
                currentDayView
                    .ignoresSafeArea(edges: .top)
            } else {
                SettlingPager(
                    ids: Array(Self.weekRange),
                    selection: $weekOffset,
                    isSettled: pagerSettled,
                    placeholder: weekOffset
                ) { offset in
                    weekPage(offset: offset)
                }
                .task {
                    guard !pagerSettled else { return }
                    try? await Task.sleep(for: .milliseconds(150))
                    pagerSettled = true
                }
                .task(id: weekOffset) {
                    await loadTimetable(offset: weekOffset)
                    for neighbour in [weekOffset + 1, weekOffset - 1]
                    where Self.weekRange.contains(neighbour) && weeks[neighbour] == nil {
                        await loadTimetable(offset: neighbour)
                    }
                }
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .bakiHeader("Rozvrh")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    withAnimation {
                        storedMode = (mode == .day ? Mode.week : Mode.day).rawValue
                    }
                } label: {
                    Image(systemName: mode == .day ? Mode.week.systemImage : Mode.day.systemImage)
                }
                .accessibilityLabel(mode == .day ? "Zobrazit týdenní rozvrh" : "Zobrazit dnešní rozvrh")
            }
        }
        .task(id: mode) {
            if mode == .day && !loadedWeeks.contains(Self.todayWeekOffset) {
                await loadTimetable(offset: Self.todayWeekOffset)
            }
        }
        .refreshable {
            let targetOffset = mode == .day ? Self.todayWeekOffset : weekOffset
            await loadTimetable(offset: targetOffset)
        }
    }

    private func loadErrorView(offset: Int) -> some View {
        WatchErrorView(message: "Rozvrh se nepodařilo načíst") {
            failedWeeks.remove(offset)
            loadedWeeks.remove(offset)
            Task { await loadTimetable(offset: offset) }
        }
    }

    // MARK: Day mode

    @ViewBuilder
    private var currentDayView: some View {
        let offset = Self.todayWeekOffset
        let timetable = weeks[offset]

        if timetable == nil && !loadedWeeks.contains(offset) {
            DayTimetableSkeleton()
        } else if failedWeeks.contains(offset) {
            loadErrorView(offset: offset)
        } else {
            let day = currentDay(in: timetable)
            let isToday = day.map(isDayToday) ?? false
            let lessons = day.flatMap { timetable?.lessons(in: $0) } ?? []

            TimelineView(.everyMinute) { context in
                List {
                    Section {
                        if !lessons.isEmpty {
                            ForEach(lessons) { lesson in
                                dayLessonRow(lesson, now: context.date)
                            }
                        } else {
                            Text(localizedDayOffText(for: day))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .listRowBackground(Color.clear)
                        }
                    } header: {
                        dayHeader(for: day, isToday: isToday, lessonCount: lessons.count)
                            .padding(.bottom, 4)
                    }
                }
                .padding(.top, 55)
                .contentMargins(.bottom, Self.bottomScrollMargin, for: .scrollContent)
            }
        }
    }

    /// Today, else the first upcoming day, else the first day of the week.
    private func currentDay(in timetable: TimetableResponse?) -> Day? {
        guard let days = timetable?.days, !days.isEmpty else { return nil }
        if let today = days.first(where: isDayToday) {
            return today
        }
        let startOfToday = Calendar.current.startOfDay(for: Date())
        if let upcoming = days.first(where: { day in
            guard let date = BakiDate.parse(day.date) else { return false }
            return date >= startOfToday
        }) {
            return upcoming
        }
        return days.first
    }

    @ViewBuilder
    private func dayHeader(for day: Day?, isToday: Bool, lessonCount: Int) -> some View {
        VStack(spacing: 1) {
            if let day {
                let name = dayName(for: day)
                let shortDate = BakiDate.parse(day.date).map { Self.shortDateFormatter.string(from: $0) }
                let countText = lessonCount > 0 ? Self.lessonCountText(lessonCount) : "Volno"

                Text(isToday ? "Dnes" : name)
                    .font(.headline)
                    .foregroundStyle(isToday ? .orange : .primary)

                let subtitleParts = isToday
                    ? ([name, shortDate, countText].compactMap { $0 })
                    : ([shortDate, countText].compactMap { $0 })
                Text(subtitleParts.joined(separator: " • "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("Dnes")
                    .font(.headline)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func localizedDayOffText(for day: Day?) -> String {
        guard let day else { return "Žádný rozvrh" }
        if let description = day.dayDescription?.nonBlank {
            return description
        }
        let dayType = day.dayType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch dayType {
        case "holiday": return "Prázdniny"
        case "celebration": return "Svátek"
        case "directorday": return "Ředitelské volno"
        case "weekend": return "Víkend"
        default: return "Volno"
        }
    }

    private func dayLessonRow(_ lesson: Lesson, now: Date) -> some View {
        let atom = lesson.atom
        let status = lesson.status(at: now)
        let isCurrent = !atom.isCancelled && status == .ongoing
        let isPast = status == .finished

        let indicatorColor: Color = isCurrent
            ? .green
            : (atom.change != nil ? .orange : .gray.opacity(isPast ? 0.35 : 0.7))
        let fillColor: Color = isCurrent
            ? Color.green.opacity(0.18)
            : (atom.change != nil ? Color.orange.opacity(0.14) : Color.gray.opacity(isPast ? 0.08 : 0.14))
        let hourColor: Color = isCurrent
            ? .green
            : (atom.change != nil ? .orange : (atom.isCancelled || isPast ? .secondary : .primary))

        return NavigationLink {
            LessonDetailView(lesson: lesson)
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        if let subject = lesson.subject {
                            Text(subject.displayName)
                                .bold()
                                .strikethrough(atom.isCancelled)
                                .foregroundStyle(atom.isCancelled || isPast ? .secondary : .primary)
                        } else if atom.isCancelled {
                            Text("Odpadá")
                                .bold()
                                .foregroundStyle(.secondary)
                        }

                        if let room = lesson.room {
                            Text(room.displayName)
                                .foregroundStyle(.secondary)
                        }

                        if isCurrent {
                            Text("Teď")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.25), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }

                    if let change = atom.change {
                        ChangeLabel(change: change)
                    } else if let theme = atom.theme?.nonBlank {
                        Text(theme)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 4)

                if !lesson.hour.caption.isEmpty {
                    Text("\(lesson.hour.caption).")
                        .bold()
                        .font(.system(size: 24))
                        .foregroundStyle(hourColor)
                }
            }
        }
        .listRowBackground(
            HStack(spacing: 4) {
                Capsule()
                    .fill(indicatorColor)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(fillColor)
            }
        )
    }

    // MARK: Week mode

    @ViewBuilder
    private func weekPage(offset: Int) -> some View {
        let timetable = weeks[offset]
        let days = timetable?.days ?? []

        Group {
            if timetable == nil && !loadedWeeks.contains(offset) {
                TimetableSkeleton()
            } else if failedWeeks.contains(offset) {
                loadErrorView(offset: offset)
            } else {
                List {
                    Section {
                        if days.isEmpty {
                            Text("Žádný rozvrh")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .listRowBackground(Color.clear)
                        }

                        ForEach(days) { day in
                            let lessons = timetable?.lessons(in: day) ?? []
                            dayRow(day, lessons: lessons)

                            if expandedDays.contains(day.id) {
                                ForEach(lessons) { lesson in
                                    weekLessonRow(lesson)
                                }
                            }
                        }
                    } header: {
                        weekHeader(offset: offset)
                            .padding(.bottom, 4)
                    }
                }
                .padding(.top, 55)
                .contentMargins(.bottom, Self.bottomScrollMargin, for: .scrollContent)
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    private func weekHeader(offset: Int) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(offset > Self.weekRange.lowerBound ? 1 : 0)
                Text(Self.weekTitle(for: offset))
                    .font(.headline)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(offset < Self.weekRange.upperBound ? 1 : 0)
            }
            .accessibilityElement(children: .combine)
            if let range = Self.weekRangeText(for: offset) {
                Text(range)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
    }

    private func dayRow(_ day: Day, lessons: [Lesson]) -> some View {
        let date = BakiDate.parse(day.date)
        let isToday = isDayToday(day)
        let isExpanded = expandedDays.contains(day.id)
        let hasChanges = lessons.contains { $0.atom.change != nil }

        return Button {
            withAnimation(.easeInOut(duration: 0.25)) {
                if isExpanded {
                    expandedDays.remove(day.id)
                } else {
                    expandedDays.insert(day.id)
                }
            }
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(dayName(for: day))
                            .font(.headline)
                            .foregroundStyle(isToday ? .orange : .primary)
                        if hasChanges {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                                .accessibilityLabel("Změna rozvrhu")
                        }
                    }

                    HStack {
                        if let date {
                            Text(Self.shortDateFormatter.string(from: date))
                        }
                        Spacer(minLength: 0)
                        Text(lessons.isEmpty ? "Volno" : Self.lessonCountText(lessons.count))
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                if !lessons.isEmpty {
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isToday ? Color.orange : Color.gray)
                    .opacity(isExpanded ? 0.4 : 0.22)
                    .animation(.easeInOut(duration: 0.25), value: isExpanded)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(lessons.isEmpty)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityHint(isExpanded ? "Skryje hodiny" : "Zobrazí hodiny")
    }

    private func weekLessonRow(_ lesson: Lesson) -> some View {
        NavigationLink {
            LessonDetailView(lesson: lesson)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        if let subject = lesson.subject {
                            Text(subject.displayName)
                                .bold()
                        }
                        if let room = lesson.room {
                            Text(room.displayName)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let change = lesson.atom.change {
                        ChangeLabel(change: change)
                    } else if let theme = lesson.atom.theme?.nonBlank {
                        Text(theme)
                            .font(.caption2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer()

                if !lesson.hour.caption.isEmpty {
                    Text("\(lesson.hour.caption).")
                        .bold()
                        .font(.system(size: 25))
                }
            }
        }
        .padding(.leading, 12)
        .listRowBackground(
            HStack(spacing: 4) {
                Capsule()
                    .fill(lesson.atom.change != nil ? Color.orange : Color.gray)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.gray.opacity(0.1))
            }
            .padding(.leading, 6)
        )
    }

    private func isDayToday(_ day: Day) -> Bool {
        BakiDate.parse(day.date).map(Calendar.current.isDateInToday) ?? false
    }

    private func dayName(for day: Day) -> String {
        BakiDate.weekdayName(dayOfWeek: day.dayOfWeek, date: BakiDate.parse(day.date))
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

    private static func lessonCountText(_ count: Int) -> String {
        switch count {
        case 1: return "1 hodina"
        case 2...4: return "\(count) hodiny"
        default: return "\(count) hodin"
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
                ForEach(["Pondělí", "Úterý", "Středa", "Čtvrtek", "Pátek"], id: \.self) { day in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(day)
                                .font(.headline)
                            HStack {
                                Text("19. 10.")
                                Spacer(minLength: 0)
                                Text("6 hodin")
                            }
                            .font(.caption2)
                        }
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.semibold))
                    }
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.gray.opacity(0.2))
                    )
                }
            } header: {
                VStack(spacing: 1) {
                    Text("Tento týden")
                        .font(.headline)
                    Text("19. 10. – 23. 10.")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 4)
            }
        }
        .padding(.top, 55)
        .skeletonPulse()
    }
}

private struct DayTimetableSkeleton: View {
    var body: some View {
        List {
            Section {
                ForEach(1...4, id: \.self) { index in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("Matematika")
                                    .bold()
                                Text("504")
                            }
                        }
                        Spacer()
                        Text("\(index).")
                            .bold()
                            .font(.system(size: 24))
                    }
                    .listRowBackground(
                        HStack(spacing: 4) {
                            Capsule()
                                .fill(Color.gray.opacity(0.4))
                                .frame(width: 3)
                                .padding(.vertical, 6)
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.gray.opacity(0.14))
                        }
                    )
                }
            } header: {
                VStack(spacing: 1) {
                    Text("Dnes")
                        .font(.headline)
                    Text("Pondělí • 19. 10. • 6 hodin")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 4)
            }
        }
        .padding(.top, 55)
        .skeletonPulse()
    }
}

struct LessonDetailView: View {
    let lesson: Lesson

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
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SubjectTitleHeader(
                    title: lesson.subject?.fullName.nonBlank ?? "Hodina",
                    abbrev: lesson.subject?.distinctAbbrev,
                    tint: .orange
                )

                HStack {
                    VStack(alignment: .leading, spacing: 4) {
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
                        Text("Hodina")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }

                    Spacer(minLength: 4)

                    if !hour.caption.isEmpty {
                        Text("\(hour.caption).")
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(.trailing, 2)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                if let change = atom.change {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(atom.isCancelled ? "Hodina odpadá" : change.displayTypeName)
                                .font(.caption)
                                .bold()
                                .foregroundStyle(.orange)

                            Text(change.displayDescription)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    InfoRow(
                        icon: "calendar",
                        iconColor: .orange,
                        title: "Den",
                        subtitle: dayLine
                    )

                    InfoRow(
                        icon: "clock.fill",
                        iconColor: .blue,
                        title: "\(hour.caption). hodina",
                        subtitle: hour.timeRange
                    )

                    if let room = lesson.room?.displayName {
                        InfoRow(
                            icon: "mappin.and.ellipse",
                            iconColor: .red,
                            title: "Místnost",
                            subtitle: room
                        )
                    }

                    if let teacher = lesson.teacher?.displayName.nonBlank {
                        InfoRow(
                            icon: "person.fill",
                            iconColor: .green,
                            title: "Vyučující",
                            subtitle: teacher
                        )
                    }
                }

                if let theme = atom.theme?.nonBlank {
                    DetailTextSection(icon: "text.book.closed.fill", title: "Téma", text: theme)
                }

                if let notice = atom.notice?.nonBlank {
                    DetailTextSection(icon: "info.circle.fill", title: "Poznámka", text: notice)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
    }
}
