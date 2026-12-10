import SwiftUI

enum AbsenceKind: CaseIterable {
    case ok, missed, unsolved, late, soon, school, distanceTeaching

    var title: String {
        switch self {
        case .ok: return "Omluvené"
        case .missed: return "Neomluvené"
        case .unsolved: return "Nevyřízené"
        case .late: return "Pozdní příchody"
        case .soon: return "Brzké odchody"
        case .school: return "Školní akce"
        case .distanceTeaching: return "Distanční výuka"
        }
    }

    var shortTitle: String {
        switch self {
        case .ok: return "omluveno"
        case .missed: return "neomluveno"
        case .unsolved: return "nevyřízeno"
        case .late: return "pozdě"
        case .soon: return "odchod"
        case .school: return "akce"
        case .distanceTeaching: return "distančně"
        }
    }

    var color: Color {
        switch self {
        case .ok: return .green
        case .missed: return .red
        case .unsolved: return .orange
        case .late, .soon: return .yellow
        case .school: return .blue
        case .distanceTeaching: return .purple
        }
    }

    var systemImage: String {
        switch self {
        case .ok: return "checkmark.circle"
        case .missed: return "xmark.circle"
        case .unsolved: return "questionmark.circle"
        case .late: return "clock.badge.exclamationmark"
        case .soon: return "figure.walk.departure"
        case .school: return "building.columns"
        case .distanceTeaching: return "laptopcomputer"
        }
    }

    func count(in day: AbsenceDay) -> Int {
        switch self {
        case .ok: return day.ok
        case .missed: return day.missed
        case .unsolved: return day.unsolved
        case .late: return day.late
        case .soon: return day.soon
        case .school: return day.school
        case .distanceTeaching: return day.distanceTeaching
        }
    }
}

extension AbsenceKind {
    /// The kind of a per-lesson record from `/timetable/student`; nil when the student was present
    /// ("NoAbsent") or the type is unknown.
    init?(absentType: String?) {
        switch absentType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "absentok": self = .ok
        case "absentmiss": self = .missed
        case "absent": self = .unsolved
        case "absentlate": self = .late
        case "absentsoon": self = .soon
        case "absentschool": self = .school
        case "distanceteaching": self = .distanceTeaching
        default: return nil
        }
    }

    /// Label for a single lesson in the timetable, e.g. "Omluveno".
    var lessonTitle: String { shortTitle.capitalizedFirst }
}

/// Attendance of each lesson in one week, keyed by day and hour.
struct LessonAbsences: Equatable, Sendable {
    private var kinds: [String: AbsenceKind] = [:]

    init(_ response: StudentTimetableAbsenceResponse) {
        for day in response.days {
            guard let dayKey = BakiDate.dayString(of: day.date) else { continue }
            for record in day.absences {
                guard let hourId = record.hourId, let kind = AbsenceKind(absentType: record.absentType) else { continue }
                kinds[Self.key(dayKey, hourId)] = kind
            }
        }
    }

    func kind(of atom: Atom, on day: Day) -> AbsenceKind? {
        guard let dayKey = BakiDate.dayString(of: day.date) else { return nil }
        return kinds[Self.key(dayKey, atom.hourId)]
    }

    private static func key(_ day: String, _ hourId: Int) -> String { "\(day)|\(hourId)" }
}

extension AbsenceResponse {
    var nonEmptyDays: [AbsenceDay] {
        (absences ?? [])
            .filter { !$0.isEmpty }
            .sorted { ($0.parsedDate ?? .distantPast) > ($1.parsedDate ?? .distantPast) }
    }

    var sortedSubjects: [SubjectAbsence] {
        (absencesPerSubject ?? []).sorted { $0.percentage > $1.percentage }
    }

    var totals: [(AbsenceKind, Int)] {
        let allDays = absences ?? []
        return AbsenceKind.allCases
            .map { kind in (kind, allDays.reduce(0) { $0 + kind.count(in: $1) }) }
            .filter { $0.1 > 0 }
    }
}

enum AbsenceTimetableLogic {
    struct WeekTarget: Hashable, Sendable {
        let key: String
        let startDate: Date
    }

    static let timetableKinds: [AbsenceKind] = [.ok, .school]

    static func filteredDays(from days: [AbsenceDay]) -> [AbsenceDay] {
        days.filter { $0.ok > 0 || $0.school > 0 }
    }

    static func weekTarget(for date: Date) -> WeekTarget {
        let start = TimetableLogic.calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        return WeekTarget(key: BakiDate.string(from: start), startDate: start)
    }

    static func weekEndDate(for weekStart: Date) -> Date {
        TimetableLogic.calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
    }

    static func uniqueWeeks(for days: [AbsenceDay]) -> [WeekTarget] {
        var seen = Set<String>()
        var result: [WeekTarget] = []
        for day in days {
            guard let date = day.parsedDate else { continue }
            let target = weekTarget(for: date)
            if seen.insert(target.key).inserted {
                result.append(target)
            }
        }
        return result
    }

    static func matchingDay(for absenceDay: AbsenceDay, in timetable: TimetableResponse?) -> Day? {
        guard let timetable, let absenceDate = absenceDay.parsedDate else { return nil }
        return timetable.days.first { day in
            guard let date = BakiDate.parse(day.date) else { return false }
            return Calendar.current.isDate(date, inSameDayAs: absenceDate)
        }
    }

    static func matchingAbsenceDay(for absenceDay: AbsenceDay, in response: StudentTimetableAbsenceResponse?) -> StudentTimetableAbsenceDay? {
        guard let response, let absenceDate = absenceDay.parsedDate else { return nil }
        return response.days.first { day in
            guard let date = day.parsedDate else { return false }
            return Calendar.current.isDate(date, inSameDayAs: absenceDate)
        }
    }

    struct ResolvedLessons {
        let lessons: [Atom]
        let isExact: Bool
    }

    static func resolveLessons(
        for absenceDay: AbsenceDay,
        timetableDay: Day,
        timetable: TimetableResponse,
        studentAbsenceDay: StudentTimetableAbsenceDay? = nil,
        events: [BakiEvent],
        apologies: [KomensMessage],
        subjectAbsences: [SubjectAbsence]
    ) -> ResolvedLessons {
        let allLessons = TimetableLogic.lessons(in: timetableDay)
        let dayDate = absenceDay.parsedDate ?? BakiDate.parse(timetableDay.date)

        func parseHourMinute(_ raw: String?) -> (Int, Int)? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            if raw.contains("T"), let date = BakiDate.parse(raw),
               raw.hasSuffix("Z") || raw.contains("+") || raw.dropFirst(10).contains("-") {
                let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
                if let h = comps.hour, let m = comps.minute { return (h, m) }
            }
            let timePart = raw.split(separator: "T").last.map(String.init) ?? raw
            let parts = timePart.split(separator: ":")
            guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
            return (h, m)
        }

        func overlappingIndices(start: Date, end: Date) -> Set<Int> {
            guard let dayDate else { return [] }
            let effectiveEnd = max(end, start.addingTimeInterval(60))
            var matched = Set<Int>()
            for (index, atom) in allLessons.enumerated() {
                guard let hour = timetable.hour(id: atom.hourId),
                      let dates = hour.dates(on: dayDate) else { continue }
                if dates.start < effectiveEnd && dates.end > start {
                    matched.insert(index)
                }
            }
            return matched
        }

        func narrowBySubject(_ candidates: [Int], subjectId: String?) -> [Int] {
            let trimmed = subjectId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard candidates.count > 1, !trimmed.isEmpty else { return candidates }
            let subMatched = candidates.filter { allLessons[$0].subjectId == trimmed }
            return subMatched.isEmpty ? candidates : subMatched
        }

        if let studentAbsenceDay {
            let records = studentAbsenceDay.absences.filter(\.isOkOrSchool)
            if records.isEmpty {
                return ResolvedLessons(lessons: [], isExact: true)
            }

            var matchedIndices = Set<Int>()
            for record in records {
                if let hourId = record.hourId {
                    let candidates = allLessons.indices.filter { allLessons[$0].hourId == hourId }
                    if !candidates.isEmpty {
                        matchedIndices.formUnion(narrowBySubject(candidates, subjectId: record.subject?.id))
                        continue
                    }
                }
                if let hourIndex = record.hourIndex {
                    let candidates = allLessons.indices.filter { index in
                        let caption = timetable.hour(id: allLessons[index].hourId)?.caption.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        return Int(caption) == hourIndex
                    }
                    if !candidates.isEmpty {
                        matchedIndices.formUnion(narrowBySubject(candidates, subjectId: record.subject?.id))
                        continue
                    }
                }
                let startHM: (Int, Int)?
                if let mins = record.startMinutes, mins >= 0 {
                    startHM = (mins / 60, mins % 60)
                } else {
                    startHM = parseHourMinute(record.start)
                }
                if let startHM {
                    let exactStart = allLessons.indices.filter { index in
                        guard let begin = parseHourMinute(timetable.hour(id: allLessons[index].hourId)?.beginTime) else {
                            return false
                        }
                        return begin == startHM
                    }
                    if !exactStart.isEmpty {
                        matchedIndices.formUnion(narrowBySubject(exactStart, subjectId: record.subject?.id))
                        continue
                    }
                    if let dayDate,
                       let startDate = Calendar.current.date(bySettingHour: startHM.0, minute: startHM.1, second: 0, of: dayDate) {
                        let durationMinutes = max(record.duration ?? record.minutes ?? 45, 1)
                        let endDate = startDate.addingTimeInterval(TimeInterval(durationMinutes * 60))
                        let overlapped = Array(overlappingIndices(start: startDate, end: endDate))
                        if !overlapped.isEmpty {
                            matchedIndices.formUnion(narrowBySubject(overlapped, subjectId: record.subject?.id))
                            continue
                        }
                    }
                }
                if record.hourId == nil && record.hourIndex == nil && startHM == nil,
                   let subjectId = record.subject?.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !subjectId.isEmpty {
                    let subMatches = allLessons.indices.filter { allLessons[$0].subjectId == subjectId }
                    if !subMatches.isEmpty {
                        matchedIndices.formUnion(subMatches)
                    }
                }
            }

            if !matchedIndices.isEmpty {
                let filtered = allLessons.indices.filter { matchedIndices.contains($0) }.map { allLessons[$0] }
                return ResolvedLessons(lessons: filtered, isExact: true)
            }
        }

        let targetCount = absenceDay.ok + absenceDay.school
        guard !allLessons.isEmpty, targetCount > 0, targetCount < allLessons.count else {
            return ResolvedLessons(lessons: allLessons, isExact: true)
        }

        var schoolIndices = Set<Int>()
        if absenceDay.school > 0 {
            if let dayDate {
                for event in events {
                    for time in event.times ?? [] {
                        if time.wholeDay == true,
                           let start = BakiDate.parse(time.startTime),
                           Calendar.current.isDate(start, inSameDayAs: dayDate) {
                            schoolIndices.formUnion(allLessons.indices)
                        } else if let start = BakiDate.parse(time.startTime),
                                  let end = BakiDate.parse(time.endTime) {
                            schoolIndices.formUnion(overlappingIndices(start: start, end: end))
                        }
                    }
                }
            }
            for (index, atom) in allLessons.enumerated() {
                let changeType = (atom.change?.changeType ?? "").lowercased()
                if atom.isCancelled || changeType == "canceled" || changeType == "removed" || changeType == "event" {
                    schoolIndices.insert(index)
                }
            }
        }

        var okIndices = Set<Int>()
        if absenceDay.ok > 0, let dayDate {
            let cal = Calendar.current
            let dayStart = cal.startOfDay(for: dayDate)
            let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            let subDayThreshold = dayEnd.addingTimeInterval(-61)

            for message in apologies {
                guard let from = BakiDate.parse(message.dateFrom),
                      let to = BakiDate.parse(message.dateTo),
                      from < dayEnd,
                      to > dayStart else {
                    continue
                }
                let coversWholeDay = from <= dayStart && to >= subDayThreshold
                guard !coversWholeDay else { continue }
                okIndices.formUnion(overlappingIndices(start: from, end: to))
            }
        }

        if absenceDay.school > 0 && absenceDay.ok == 0 && !schoolIndices.isEmpty {
            let filtered = allLessons.indices.filter { schoolIndices.contains($0) }.map { allLessons[$0] }
            return ResolvedLessons(lessons: filtered, isExact: filtered.count == absenceDay.school)
        } else if absenceDay.ok > 0 && absenceDay.school == 0 && !okIndices.isEmpty {
            let filtered = allLessons.indices.filter { okIndices.contains($0) }.map { allLessons[$0] }
            return ResolvedLessons(lessons: filtered, isExact: filtered.count == absenceDay.ok)
        } else if absenceDay.ok > 0 && absenceDay.school > 0 && !okIndices.isEmpty && !schoolIndices.isEmpty {
            let union = okIndices.union(schoolIndices)
            let filtered = allLessons.indices.filter { union.contains($0) }.map { allLessons[$0] }
            return ResolvedLessons(lessons: filtered, isExact: filtered.count == targetCount)
        }

        if !subjectAbsences.isEmpty {
            var countsByName: [String: (base: Int, school: Int)] = [:]
            for item in subjectAbsences {
                let key = item.subjectName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !key.isEmpty else { continue }
                let existing = countsByName[key] ?? (0, 0)
                countsByName[key] = (existing.base + item.base, existing.school + item.school)
            }

            let narrowed = allLessons.filter { atom in
                guard let subject = timetable.subject(id: atom.subjectId) else { return true }
                let nameKey = subject.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let abbrevKey = subject.abbrev.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let counts = countsByName[nameKey] ?? countsByName[abbrevKey] else { return true }
                return (absenceDay.ok > 0 && counts.base > 0) || (absenceDay.school > 0 && counts.school > 0)
            }

            if !narrowed.isEmpty && narrowed.count >= targetCount && narrowed.count < allLessons.count {
                return ResolvedLessons(lessons: narrowed, isExact: narrowed.count <= targetCount)
            }
        }

        return ResolvedLessons(lessons: allLessons, isExact: false)
    }

    static func earliestDate(in days: [AbsenceDay]) -> Date? {
        days.compactMap(\.parsedDate).min()
    }

    static let allLessonsNote = "Zobrazeny všechny hodiny dne – Bakaláři API neuvádí konkrétní zameškané hodiny."

    @MainActor
    static func cachedTimetables(for days: [AbsenceDay]) -> [String: TimetableResponse] {
        var result: [String: TimetableResponse] = [:]
        for week in uniqueWeeks(for: days) {
            if let cached = BakiClient.shared.cachedTimetable(for: week.startDate),
               let interval = TimetableLogic.calendar.dateInterval(of: .weekOfYear, for: week.startDate),
               cached.days.contains(where: { guard let d = BakiDate.parse($0.date) else { return false }; return d >= interval.start && d < interval.end }) {
                result[week.key] = cached
            }
        }
        return result
    }

    @MainActor
    static func cachedAbsenceDetails(for days: [AbsenceDay], studentId: String?) -> [String: StudentTimetableAbsenceResponse] {
        guard let studentId else { return [:] }
        var result: [String: StudentTimetableAbsenceResponse] = [:]
        for week in uniqueWeeks(for: days) {
            if let cached = BakiClient.shared.cachedStudentTimetableAbsence(studentId: studentId, weekStart: week.startDate) {
                result[week.key] = cached
            }
        }
        return result
    }

    static func fetchTimetables(for weeks: [WeekTarget]) async -> [String: TimetableResponse] {
        await fetchEach(weeks) { week in
            try await BakiClient.shared.fetchTimetable(date: week.startDate, updatesCache: false, recordSnapshot: false)
        }
    }

    static func fetchAbsenceDetails(for weeks: [WeekTarget], studentId: String?) async -> [String: StudentTimetableAbsenceResponse] {
        guard let studentId else { return [:] }
        return await fetchEach(weeks) { week in
            try await BakiClient.shared.fetchStudentTimetableAbsence(
                studentId: studentId,
                from: week.startDate,
                to: weekEndDate(for: week.startDate)
            )
        }
    }

    /// Runs `fetch` for every week, at most four weeks at a time, keyed by week. Failed weeks are left out.
    private static func fetchEach<Value>(
        _ weeks: [WeekTarget],
        fetch: @escaping @Sendable (WeekTarget) async throws -> Value
    ) async -> [String: Value] {
        await withTaskGroup(of: (String, Value?).self) { group in
            var queue = weeks[...]
            for week in queue.prefix(4) {
                group.addTask { (week.key, try? await fetch(week)) }
            }
            queue = queue.dropFirst(4)

            var results: [String: Value] = [:]
            while let (key, value) = await group.next() {
                results[key] = value
                if !Task.isCancelled, let week = queue.popFirst() {
                    group.addTask { (week.key, try? await fetch(week)) }
                }
            }
            return results
        }
    }

    static func headerDateTitle(for absenceDay: AbsenceDay) -> String {
        guard let date = absenceDay.parsedDate else { return absenceDay.date }
        let weekday = BakiDate.weekdayName(dayOfWeek: 0, date: date)
        let shortDate = TimetableLogic.shortDateFormatter.string(from: date)
        return "\(weekday) \(shortDate)"
    }
}

/// View modes of the Absence screen. The raw values are persisted by `SavedMode`.
enum AbsenceMode: String, CaseIterable, Identifiable {
    case days = "Dny"
    case subjects = "Předměty"
    case timetable = "Rozvrh"

    var id: Self { self }

    var systemImage: String {
        switch self {
        case .days: return "calendar"
        case .subjects: return "square.stack"
        case .timetable: return "calendar.day.timeline.left"
        }
    }
}

/// A lesson listed under an absence day in the Rozvrh mode.
struct AbsenceLesson: Identifiable {
    /// The row ID, unique across all days.
    let id: String
    let lesson: SelectedLesson
}

/// What the Rozvrh mode shows for one absence day.
enum AbsenceDayLessons {
    case loadingTimetable
    case timetableFailed(AbsenceTimetableLogic.WeekTarget)
    case loadingAbsenceDetails
    case noLessons
    /// `isExact` is false when the day's missed lessons couldn't be told apart, so all are listed.
    case lessons([AbsenceLesson], isExact: Bool)

    var listedLessons: [AbsenceLesson] {
        if case .lessons(let lessons, _) = self { return lessons }
        return []
    }
}

/// An absence day of the Rozvrh mode with its lessons.
struct AbsenceDayEntry: Identifiable {
    let day: AbsenceDay
    let lessons: AbsenceDayLessons

    var id: String { day.id }
}

/// The absence overview, plus what its Rozvrh mode needs: the timetable and absence details of every
/// week with an excused absence or school event, and the events and apologies used to guess the
/// missed lessons when a week has no details. Shared by the iOS and Mac screens.
@Observable
final class AbsenceStore {
    typealias WeekTarget = AbsenceTimetableLogic.WeekTarget

    let absence: RemoteStore<AbsenceResponse?> = RemoteStore(
        cached: BakiClient.shared.cachedAbsence(),
        placeholder: nil,
        prepare: { $0 }
    ) {
        try await BakiClient.shared.fetchAbsence()
    }

    private(set) var weekTimetables: [String: TimetableResponse] = [:]
    private(set) var weekAbsenceDetails: [String: StudentTimetableAbsenceResponse] = [:]
    private(set) var events: [BakiEvent] = []
    private(set) var apologies: [KomensMessage] = []
    private var loadingTimetableWeeks: Set<String> = []
    private var loadingAbsenceWeeks: Set<String> = []
    /// Weeks whose timetable failed to load, with nothing cached.
    private var failedWeeks: Set<String> = []
    /// Whether events and apologies were fetched for weeks without absence details.
    private var hasFetchedFallback = false

    init() {
        let days = timetableDays
        weekTimetables = AbsenceTimetableLogic.cachedTimetables(for: days)
        weekAbsenceDetails = AbsenceTimetableLogic.cachedAbsenceDetails(
            for: days,
            studentId: BakiClient.shared.cachedUser()?.studentIdForTimetable
        )
        events = BakiClient.shared.cachedEvents(scope: .my, from: AbsenceTimetableLogic.earliestDate(in: days)) ?? []
        apologies = BakiClient.shared.cachedApologyMessages() ?? []
    }

    var response: AbsenceResponse? { absence.value }
    var days: [AbsenceDay] { response?.nonEmptyDays ?? [] }
    /// Days the Rozvrh mode lists: those with excused absence or a school event.
    var timetableDays: [AbsenceDay] { AbsenceTimetableLogic.filteredDays(from: days) }
    var subjects: [SubjectAbsence] { response?.sortedSubjects ?? [] }
    var threshold: Double? { response?.percentageThreshold }
    var totals: [(AbsenceKind, Int)] { response?.totals ?? [] }

    /// The modes worth offering: Předměty only when there are subjects.
    var availableModes: [AbsenceMode] {
        AbsenceMode.allCases.filter { $0 != .subjects || !subjects.isEmpty }
    }

    /// The mode to show for the chosen one, falling back to Dny when there are no subjects.
    func activeMode(for mode: AbsenceMode) -> AbsenceMode {
        mode == .subjects && subjects.isEmpty ? .days : mode
    }

    /// Changes when the Rozvrh mode's days do, so their weeks get loaded.
    var timetableDaysKey: String {
        timetableDays.map(\.id).joined(separator: "|")
    }

    var timetableEntries: [AbsenceDayEntry] {
        timetableDays.map { AbsenceDayEntry(day: $0, lessons: lessons(for: $0)) }
    }

    private func lessons(for absenceDay: AbsenceDay) -> AbsenceDayLessons {
        guard let date = absenceDay.parsedDate else { return .noLessons }
        let week = AbsenceTimetableLogic.weekTarget(for: date)
        guard let timetable = weekTimetables[week.key] else {
            return failedWeeks.contains(week.key) ? .timetableFailed(week) : .loadingTimetable
        }
        let details = weekAbsenceDetails[week.key]
        if details == nil && loadingAbsenceWeeks.contains(week.key) {
            return .loadingAbsenceDetails
        }
        guard let timetableDay = AbsenceTimetableLogic.matchingDay(for: absenceDay, in: timetable) else {
            return .noLessons
        }

        let resolved = AbsenceTimetableLogic.resolveLessons(
            for: absenceDay,
            timetableDay: timetableDay,
            timetable: timetable,
            studentAbsenceDay: AbsenceTimetableLogic.matchingAbsenceDay(for: absenceDay, in: details),
            events: events,
            apologies: apologies,
            subjectAbsences: subjects
        )
        guard !resolved.lessons.isEmpty else { return .noLessons }
        let lessons = TimetableLogic.lessonItems(from: resolved.lessons, in: timetableDay).map { item in
            AbsenceLesson(id: item.id, lesson: SelectedLesson(day: timetableDay, atom: item.atom, timetable: timetable))
        }
        return .lessons(lessons, isExact: resolved.isExact)
    }

    /// Loads the timetable and absence details of every week the Rozvrh mode shows. Without `force`
    /// it first takes what the cache has, then fetches only weeks that are neither loaded nor loading.
    func loadTimetables(force: Bool) async {
        let days = timetableDays
        if !force {
            adoptCachedData(for: days)
        }

        let studentId = await BakiClient.shared.resolveStudentIdForTimetable()
        guard !Task.isCancelled else { return }
        if !force, let studentId {
            for (key, cached) in AbsenceTimetableLogic.cachedAbsenceDetails(for: days, studentId: studentId)
            where weekAbsenceDetails[key] == nil {
                weekAbsenceDetails[key] = cached
            }
        }

        let needsFallback = force || !hasFetchedFallback
        let hasAllDetails = await loadWeeks(AbsenceTimetableLogic.uniqueWeeks(for: days), studentId: studentId, force: force)
        guard !Task.isCancelled, !hasAllDetails, needsFallback else { return }
        await fetchFallback(from: AbsenceTimetableLogic.earliestDate(in: days))
    }

    /// Refetches one week after its timetable failed to load.
    func retryWeek(_ week: WeekTarget) async {
        let studentId = await BakiClient.shared.resolveStudentIdForTimetable()
        guard !Task.isCancelled else { return }
        await loadWeeks([week], studentId: studentId, force: true)
    }

    private func adoptCachedData(for days: [AbsenceDay]) {
        for (key, cached) in AbsenceTimetableLogic.cachedTimetables(for: days) where weekTimetables[key] == nil {
            weekTimetables[key] = cached
        }
        if events.isEmpty,
           let cached = BakiClient.shared.cachedEvents(scope: .my, from: AbsenceTimetableLogic.earliestDate(in: days)) {
            events = cached
        }
        if apologies.isEmpty, let cached = BakiClient.shared.cachedApologyMessages() {
            apologies = cached
        }
    }

    /// Fetches the timetable and absence details of `weeks`; without `force`, only those not loaded
    /// or loading yet. Returns whether every fetched week has its absence details (so no fallback
    /// is needed); always false without a student ID.
    @discardableResult
    private func loadWeeks(_ weeks: [WeekTarget], studentId: String?, force: Bool) async -> Bool {
        let timetableWeeks = weeks.filter {
            force || (weekTimetables[$0.key] == nil && !loadingTimetableWeeks.contains($0.key))
        }
        let absenceWeeks = studentId == nil ? [] : weeks.filter {
            force || (weekAbsenceDetails[$0.key] == nil && !loadingAbsenceWeeks.contains($0.key))
        }
        let timetableKeys = Set(timetableWeeks.map(\.key))
        let absenceKeys = Set(absenceWeeks.map(\.key))

        loadingTimetableWeeks.formUnion(timetableKeys)
        failedWeeks.subtract(timetableKeys)
        loadingAbsenceWeeks.formUnion(absenceKeys)

        async let timetablesTask = AbsenceTimetableLogic.fetchTimetables(for: timetableWeeks)
        async let detailsTask = AbsenceTimetableLogic.fetchAbsenceDetails(for: absenceWeeks, studentId: studentId)
        let (timetables, details) = await (timetablesTask, detailsTask)

        loadingTimetableWeeks.subtract(timetableKeys)
        loadingAbsenceWeeks.subtract(absenceKeys)
        guard !Task.isCancelled else { return true }

        for key in timetableKeys {
            if let timetable = timetables[key] {
                weekTimetables[key] = timetable
                failedWeeks.remove(key)
            } else if weekTimetables[key] == nil {
                failedWeeks.insert(key)
            }
        }
        weekAbsenceDetails.merge(details) { _, fetched in fetched }

        return studentId != nil && absenceKeys.allSatisfy { weekAbsenceDetails[$0] != nil }
    }

    private func fetchFallback(from earliest: Date?) async {
        async let eventsTask = try? BakiClient.shared.fetchEvents(scope: .my, from: earliest)
        async let apologiesTask = BakiClient.shared.fetchApologyMessages()
        let (fetchedEvents, fetchedApologies) = await (eventsTask, apologiesTask)
        guard !Task.isCancelled else { return }
        if let fetchedEvents { events = fetchedEvents }
        apologies = fetchedApologies
        hasFetchedFallback = true
    }
}

// MARK: - Shared views

/// "2 omluveno", "1 akce", … capsules for the kinds of absence a day has.
struct AbsenceKindChips: View {
    let day: AbsenceDay
    var kinds: [AbsenceKind] = AbsenceKind.allCases

    var body: some View {
        let present = kinds.filter { $0.count(in: day) > 0 }
        if !present.isEmpty {
            #if os(macOS)
            chips(present)
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                chips(present)
            }
            #endif
        }
    }

    private func chips(_ kinds: [AbsenceKind]) -> some View {
        HStack(spacing: 6) {
            ForEach(kinds, id: \.self) { kind in
                Text("\(kind.count(in: day)) \(kind.shortTitle)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(kind.color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(kind.color.opacity(0.15), in: Capsule())
            }
        }
    }
}

private enum AbsenceRowMetrics {
    #if os(macOS)
    static let spacing: CGFloat = 8
    #else
    static let spacing: CGFloat = 6
    #endif
}

/// A day with its absence counts (Dny mode).
struct AbsenceDayRow: View {
    let day: AbsenceDay

    var body: some View {
        VStack(alignment: .leading, spacing: AbsenceRowMetrics.spacing) {
            if let date = day.parsedDate {
                Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "cs_CZ"))).capitalizedFirst)
                    .font(.headline)
            } else {
                Text(day.date)
                    .font(.headline)
            }
            AbsenceKindChips(day: day)
        }
        .bakiListRow()
        .accessibilityElement(children: .combine)
    }
}

/// The Předměty mode: absence per subject against the school's limit.
struct AbsenceSubjectsSection: View {
    let subjects: [SubjectAbsence]
    let threshold: Double?

    var body: some View {
        Section {
            ForEach(subjects) { subject in
                row(subject)
            }
        } header: {
            Text("Podle předmětů")
        } footer: {
            if let threshold, threshold > 0 {
                Text("Limit absence je \(threshold.formatted(.percent.precision(.fractionLength(0)))) hodin předmětu.")
            }
        }
    }

    private func row(_ subject: SubjectAbsence) -> some View {
        let overLimit = threshold.map { $0 > 0 && subject.percentage >= $0 } ?? false
        let nearLimit = threshold.map { $0 > 0 && subject.percentage >= $0 * 0.75 } ?? false
        let color: Color = overLimit ? .red : (nearLimit ? .orange : .green)
        let totalLessons = Double(max(subject.lessonsCount, 1))

        return VStack(alignment: .leading, spacing: AbsenceRowMetrics.spacing) {
            HStack {
                Text(subject.subjectName)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(subject.percentage.formatted(.percent.precision(.fractionLength(0))))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(color)
            }

            ProgressView(value: min(Double(max(subject.base, 0)), totalLessons), total: totalLessons)
                .tint(color)

            HStack(spacing: 12) {
                Text("\(subject.base) z \(subject.lessonsCount) hodin")
                if subject.late > 0 {
                    Text("\(subject.late)× pozdě")
                }
                if subject.soon > 0 {
                    Text("\(subject.soon)× odchod")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .bakiListRow()
        .accessibilityElement(children: .combine)
    }
}

/// One day of the Rozvrh mode: the date and its excused and school-event counts as the section
/// header, the missed lessons (or why they aren't shown yet) as rows.
struct AbsenceTimetableSection<LessonContent: View>: View {
    let entry: AbsenceDayEntry
    let retry: (AbsenceTimetableLogic.WeekTarget) -> Void
    @ViewBuilder let lesson: (AbsenceLesson) -> LessonContent

    var body: some View {
        Section {
            switch entry.lessons {
            case .loadingTimetable:
                progressRow("Načítám rozvrh…")
            case .timetableFailed(let week):
                HStack {
                    Text("Rozvrh se nepodařilo načíst")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Zkusit znovu") { retry(week) }
                }
            case .loadingAbsenceDetails:
                progressRow("Načítám absenci…")
            case .noLessons:
                Text("Žádné hodiny")
                    .foregroundStyle(.secondary)
                    .macRowPadding()
            case .lessons(let lessons, _):
                ForEach(lessons) { lesson($0) }
            }
        } header: {
            VStack(alignment: .leading, spacing: 6) {
                Text(AbsenceTimetableLogic.headerDateTitle(for: entry.day))
                    .font(.headline)
                    .foregroundStyle(.primary)
                AbsenceKindChips(day: entry.day, kinds: AbsenceTimetableLogic.timetableKinds)
            }
            .textCase(nil)
            #if os(macOS)
            .padding(.vertical, 2)
            #endif
        } footer: {
            if case .lessons(_, isExact: false) = entry.lessons {
                Text(AbsenceTimetableLogic.allLessonsNote)
            }
        }
    }

    private func progressRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                #if os(macOS)
                .controlSize(.small)
                #endif
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .macRowPadding()
    }
}

private extension View {
    /// The extra vertical padding the Mac's status rows have; nothing on iOS.
    func macRowPadding() -> some View {
        #if os(macOS)
        padding(.vertical, 4)
        #else
        self
        #endif
    }
}

// MARK: - iOS

#if os(iOS)
struct AbsenceScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var store = AbsenceStore()
    @State private var mode: AbsenceMode = SavedMode.load("absence", default: .days)
    @State private var selectedLesson: LessonSelection?

    private var activeMode: AbsenceMode { store.activeMode(for: mode) }

    var body: some View {
        Group {
            if store.response == nil {
                if store.absence.loadFailed && !store.absence.isLoading {
                    LoadFailedView(title: "Absenci se nepodařilo načíst") { await store.absence.load() }
                } else {
                    ProgressView()
                }
            } else if activeMode == .timetable {
                let entries = store.timetableEntries
                let selected = duoSplit.isActive ? resolvedSelection(in: entries) : nil
                DuoAdaptiveSplit(primaryRatio: 0.45) {
                    timetableList(entries, selected: selected)
                } secondary: {
                    timetableDetailPane(selected)
                }
            } else {
                DuoAdaptiveSplit(primaryRatio: 0.42) {
                    GroupedList {
                        summarySection
                        modeSection
                    }
                    .groupedList()
                } primary: {
                    GroupedList { summarySection }
                        .groupedList()
                } secondary: {
                    GroupedList { modeSection }
                        .groupedList()
                }
            }
        }
        .navigationTitle("Absence")
        .onChange(of: mode) { SavedMode.save("absence", mode) }
        .toolbar {
            if !store.days.isEmpty || !store.subjects.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Zobrazení", selection: $mode) {
                            ForEach(store.availableModes) { mode in
                                Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                            }
                        }
                    } label: {
                        Label("Zobrazení", systemImage: activeMode.systemImage)
                    }
                }
            }
        }
        // Shows the cached copy right away and refreshes it from the server.
        .task {
            await store.absence.load()
        }
        .task(id: activeMode == .timetable ? store.timetableDaysKey : nil) {
            guard activeMode == .timetable else { return }
            await store.loadTimetables(force: false)
        }
        .refreshable {
            await store.absence.load()
            if activeMode == .timetable {
                await store.loadTimetables(force: true)
            }
        }
    }

    // MARK: Dny and Předměty

    private var summarySection: some View {
        Section {
            summary
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var modeSection: some View {
        if activeMode == .subjects {
            AbsenceSubjectsSection(subjects: store.subjects, threshold: store.threshold)
        } else if store.days.isEmpty {
            Section {
                Text("Žádné zameškané hodiny")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("Podle dnů") {
                ForEach(store.days) { AbsenceDayRow(day: $0) }
            }
        }
    }

    @ViewBuilder
    private var summary: some View {
        let totals = store.totals
        if totals.isEmpty {
            Label("Žádná absence", systemImage: "checkmark.seal")
                .font(.headline)
                .foregroundStyle(.green)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(totals, id: \.0) { kind, total in
                    VStack(alignment: .leading, spacing: 4) {
                        Image(systemName: kind.systemImage)
                            .font(.headline)
                            .foregroundStyle(kind.color)
                        Text("\(total)")
                            .font(.title.bold().monospacedDigit())
                        Text(kind.title)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .cardBackground(grouped: true)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: Rozvrh

    @ViewBuilder
    private func timetableList(_ entries: [AbsenceDayEntry], selected: SelectedLesson?) -> some View {
        if entries.isEmpty {
            ContentUnavailableView("Žádné omluvené hodiny ani školní akce", systemImage: "checkmark.seal")
        } else {
            GroupedList {
                ForEach(entries) { entry in
                    AbsenceTimetableSection(entry: entry) { week in
                        Task { await store.retryWeek(week) }
                    } lesson: { item in
                        LessonLink(lesson: item.lesson, select: duoSplit.isActive ? { selectedLesson = $0 } : nil) {
                            LessonRow(atom: item.lesson.atom, timetable: item.lesson.timetable)
                                .contentShape(Rectangle())
                        }
                        .listRowBackground(LessonRow.background(isSelected: selected?.id == item.lesson.id, isActive: false))
                    }
                }
            }
            .groupedList()
        }
    }

    /// The selected lesson while it's listed, else the first listed lesson.
    private func resolvedSelection(in entries: [AbsenceDayEntry]) -> SelectedLesson? {
        let lessons = entries.flatMap(\.lessons.listedLessons).map(\.lesson)
        return lessons.first { $0.id == selectedLesson } ?? lessons.first
    }

    @ViewBuilder
    private func timetableDetailPane(_ selected: SelectedLesson?) -> some View {
        if let selected {
            LessonDetailView(lesson: selected, isEmbeddedInSplit: true)
                .id(selected.id)
        } else {
            ContentUnavailableView(
                "Vyberte hodinu",
                systemImage: "calendar",
                description: Text("Klepnutím na hodinu zobrazíte její podrobnosti.")
            )
        }
    }
}
#endif
