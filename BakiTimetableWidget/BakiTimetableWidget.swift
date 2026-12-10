import WidgetKit
import SwiftUI

struct TimetableResponse: Decodable {
    let hours: [Hour]
    let days: [Day]
    let subjects: [Subject]?
    let teachers: [Teacher]?
    let rooms: [Room]?

    enum CodingKeys: String, CodingKey {
        case hours = "Hours"
        case days = "Days"
        case subjects = "Subjects"
        case teachers = "Teachers"
        case rooms = "Rooms"
    }
}

struct Hour: Decodable, Identifiable {
    let id: Int
    let caption: String
    let beginTime: String
    let endTime: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case caption = "Caption"
        case beginTime = "BeginTime"
        case endTime = "EndTime"
    }
}

struct Day: Decodable {
    let atoms: [Atom]
    let date: String

    enum CodingKeys: String, CodingKey {
        case atoms = "Atoms"
        case date = "Date"
    }
}

struct Atom: Decodable {
    let hourId: Int
    let subjectId: String?
    let teacherId: String?
    let roomId: String?
    let theme: String?
    let change: Change?

    var isCancelled: Bool { change?.isCancelled == true }

    enum CodingKeys: String, CodingKey {
        case hourId = "HourId"
        case subjectId = "SubjectId"
        case teacherId = "TeacherId"
        case roomId = "RoomId"
        case theme = "Theme"
        case change = "Change"
    }
}

struct Change: Decodable {
    let changeType: String?
    let description: String?
    let typeName: String?

    var isCancelled: Bool {
        let values = [description, changeType, typeName].compactMap { $0 }
        return values.contains { text in
            text.localizedCaseInsensitiveContains("odpad") ||
            text.localizedCaseInsensitiveContains("zruš") ||
            text.localizedCaseInsensitiveContains("cancel") ||
            text.localizedCaseInsensitiveContains("removed") ||
            text.localizedCaseInsensitiveContains("dropped")
        }
    }

    var displayDescription: String {
        let raw = [description, typeName, changeType]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let raw else { return "" }
        let lower = raw.lowercased()
        let exactMap: [String: String] = [
            "canceled": "Zrušeno",
            "cancelled": "Zrušeno",
            "removed": "Odpadá",
            "added": "Přidaná hodina",
            "room": "Změna místnosti",
            "substitution": "Suplování",
            "change": "Změna",
            "change of room": "Změna místnosti",
            "room change": "Změna místnosti",
            "event": "Akce"
        ]
        if let mapped = exactMap[lower] { return mapped }
        let prefixMap: [(String, String)] = [
            ("change of room:", "Změna místnosti:"),
            ("room change:", "Změna místnosti:"),
            ("substitution:", "Suplování:"),
            ("canceled:", "Zrušeno:"),
            ("cancelled:", "Zrušeno:"),
            ("removed:", "Odpadá:"),
            ("added:", "Přidáno:"),
            ("moved to:", "Přesunuto na:"),
            ("replaced by:", "Nahrazeno:")
        ]
        for (prefix, replacement) in prefixMap where lower.hasPrefix(prefix) {
            let suffix = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return suffix.isEmpty ? replacement.trimmingCharacters(in: CharacterSet(charactersIn: ":")) : "\(replacement) \(suffix)"
        }
        return raw
    }

    enum CodingKeys: String, CodingKey {
        case changeType = "ChangeType"
        case description = "Description"
        case typeName = "TypeName"
    }
}

struct Teacher: Decodable, Identifiable {
    let id: String
    let abbrev: String
    let name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        abbrev = try c.decodeIfPresent(String.self, forKey: .abbrev) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

struct Subject: Decodable, Identifiable {
    let id: String
    let abbrev: String
    let name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        abbrev = try c.decodeIfPresent(String.self, forKey: .abbrev) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

struct Room: Decodable, Identifiable {
    let id: String
    let abbrev: String
    let name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case abbrev = "Abbrev"
        case name = "Name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        abbrev = try c.decodeIfPresent(String.self, forKey: .abbrev) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

struct LessonInfo {
    let subject: String
    let room: String
    let hourCaption: String
    let timeRange: String
    /// Begin time as shown, e.g. "07:55".
    let startTime: String
    /// Whether the entry shows this lesson as running (set on the entry that starts at `startDate`).
    var isNow: Bool
    let teacher: String
    let changeInfo: String
    let startDate: Date
    let endDate: Date

    /// The running lesson's time span, for progress and countdowns.
    var ongoingInterval: ClosedRange<Date>? {
        isNow && startDate < endDate ? startDate...endDate : nil
    }
}

private let sharedDefaults = WidgetAccount.defaults
private let jsonDecoder = JSONDecoder()

// Each account's tokens and timetable copy are kept under `acct.<id>.` keys by the watch app.

private func accountKey(_ name: String, _ accountID: String) -> String {
    "acct.\(accountID).\(name)"
}

private func getCredential(_ key: String, account accountID: String) -> String {
    sharedDefaults?.string(forKey: accountKey(key, accountID)) ?? ""
}

private func saveCredential(_ val: String, key: String, account accountID: String) {
    sharedDefaults?.set(val, forKey: accountKey(key, accountID))
}

private func saveTokenExpiry(from json: [String: Any], account accountID: String) {
    let expiresIn = (json["expires_in"] as? TimeInterval) ?? (json["expires_in"] as? Int).map(TimeInterval.init)
    if let expiresIn, expiresIn > 0 {
        sharedDefaults?.set(Date(timeIntervalSinceNow: expiresIn).timeIntervalSince1970,
                            forKey: accountKey("tokenExpiresAt", accountID))
    }
}

private func loadCachedTimetable(account accountID: String) -> TimetableResponse? {
    guard let data = sharedDefaults?.data(forKey: accountKey("cachedTimetable", accountID)) else { return nil }
    return try? jsonDecoder.decode(TimetableResponse.self, from: data)
}

private func saveCachedTimetable(_ data: Data, account accountID: String) {
    sharedDefaults?.set(data, forKey: accountKey("cachedTimetable", accountID))
}

private func cachedOr(_ error: String, account accountID: String) -> (response: TimetableResponse?, error: String?) {
    if let cached = loadCachedTimetable(account: accountID) {
        return (cached, nil)
    }
    return (nil, error)
}

private let dayDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}()

private let isoFractionalFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

private let isoFormatter = ISO8601DateFormatter()

private func parseDateFromDay(_ dateString: String) -> Date? {
    if let datePart = dateString.split(separator: "T").first, datePart.count == 10,
       let d = dayDateFormatter.date(from: String(datePart)) {
        return d
    }
    return isoFractionalFormatter.date(from: dateString) ?? isoFormatter.date(from: dateString)
}

/// Same rule as the watch app: on weekends the timetable shows the coming week.
private func timetableAnchorDate(now: Date) -> Date {
    let weekday = Calendar.current.component(.weekday, from: now) // 1 = Sunday, 7 = Saturday
    let daysAhead = weekday == 7 ? 2 : (weekday == 1 ? 1 : 0)
    return Calendar.current.date(byAdding: .day, value: daysAhead, to: now) ?? now
}

private struct TimetableLookup {
    let hours: [Int: Hour]
    let subjects: [String: Subject]
    let teachers: [String: Teacher]
    let rooms: [String: Room]

    init(_ response: TimetableResponse) {
        hours = Dictionary(response.hours.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        subjects = Dictionary((response.subjects ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        teachers = Dictionary((response.teachers ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rooms = Dictionary((response.rooms ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

private let widgetSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 6.0
    config.timeoutIntervalForResource = 8.0
    config.waitsForConnectivity = false
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}()

private enum WidgetFetchResult {
    case success(TimetableResponse)
    case unauthorized
    case failed
}

private func requestTimetable(_ url: URL, bearer: String, account accountID: String) async -> WidgetFetchResult {
    var request = URLRequest(url: url)
    request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
    request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
    guard let (data, response) = try? await widgetSession.data(for: request),
          let http = response as? HTTPURLResponse else {
        return .failed
    }
    if http.statusCode == 401 {
        return .unauthorized
    }
    guard http.statusCode == 200,
          let decoded = try? jsonDecoder.decode(TimetableResponse.self, from: data) else {
        return .failed
    }
    saveCachedTimetable(data, account: accountID)
    return .success(decoded)
}

/// Refreshes an account's access token for the widget. Concurrent timeline reloads share one refresh per
/// account, because the server rotates the refresh token and a second request with the old one would fail.
private actor WidgetAuthRefresher {
    static let shared = WidgetAuthRefresher()

    enum RefreshResult: Sendable {
        case refreshed(String)
        case unauthorized
        case failed(String)
    }

    private var inFlight: [String: Task<RefreshResult, Never>] = [:]

    func refresh(account accountID: String, baseURL: String, failingToken: String?) async -> RefreshResult {
        if let task = inFlight[accountID] {
            return await task.value
        }
        let bearer = getCredential("bearer", account: accountID)
        if let failingToken, !bearer.isEmpty, bearer != failingToken {
            return .refreshed(bearer)
        }
        let task = Task { await Self.performRefresh(account: accountID, baseURL: baseURL) }
        inFlight[accountID] = task
        defer { inFlight[accountID] = nil }
        return await task.value
    }

    private static func performRefresh(account accountID: String, baseURL: String) async -> RefreshResult {
        let refreshToken = getCredential("refreshToken", account: accountID)
        guard !refreshToken.isEmpty, let loginURL = URL(string: baseURL + "/api/login") else {
            return .unauthorized
        }

        var request = URLRequest(url: loginURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedRefresh = refreshToken.addingPercentEncoding(withAllowedCharacters: allowed) ?? refreshToken
        request.httpBody = "client_id=ANDR&grant_type=refresh_token&refresh_token=\(encodedRefresh)".data(using: .utf8)

        guard let (data, response) = try? await widgetSession.data(for: request),
              let http = response as? HTTPURLResponse else {
            return .failed("Chyba sítě")
        }
        if http.statusCode == 400 || http.statusCode == 401 {
            // The app may have rotated the refresh token meanwhile; then its new bearer is valid.
            let latestRefresh = getCredential("refreshToken", account: accountID)
            let latestBearer = getCredential("bearer", account: accountID)
            if !latestRefresh.isEmpty, latestRefresh != refreshToken, !latestBearer.isEmpty {
                return .refreshed(latestBearer)
            }
            return .unauthorized
        }
        guard http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newBearer = json["access_token"] as? String, !newBearer.isEmpty else {
            return .failed("Chyba přihlášení (\(http.statusCode))")
        }
        saveCredential(newBearer, key: "bearer", account: accountID)
        if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
            saveCredential(newRefresh, key: "refreshToken", account: accountID)
        }
        saveTokenExpiry(from: json, account: accountID)
        return .refreshed(newBearer)
    }
}

private func fetchTimetableResponse(for account: WidgetAccount?) async -> (response: TimetableResponse?, error: String?) {
    guard let account else { return (nil, "Přihlaste se v aplikaci") }
    let id = account.id
    let baseURL = account.baseURL
    guard let parsedBase = URL(string: baseURL),
          let scheme = parsedBase.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          !(parsedBase.host?.isEmpty ?? true),
          !getCredential("refreshToken", account: id).isEmpty else {
        return cachedOr("Přihlaste se v aplikaci", account: id)
    }

    let queryDate = dayDateFormatter.string(from: timetableAnchorDate(now: Date()))
    guard let ttURL = URL(string: baseURL + "/api/3/timetable/actual?date=\(queryDate)") else {
        return (loadCachedTimetable(account: id), "Chybná URL")
    }

    let initialBearer = getCredential("bearer", account: id)

    if !initialBearer.isEmpty {
        switch await requestTimetable(ttURL, bearer: initialBearer, account: id) {
        case .success(let decoded):
            return (decoded, nil)
        case .failed:
            return cachedOr("Chyba sítě", account: id)
        case .unauthorized:
            break
        }
    }

    switch await WidgetAuthRefresher.shared.refresh(
        account: id, baseURL: baseURL, failingToken: initialBearer.isEmpty ? nil : initialBearer
    ) {
    case .unauthorized:
        return (nil, "Přihlaste se znovu")
    case .failed(let message):
        return cachedOr(message, account: id)
    case .refreshed(let freshBearer):
        switch await requestTimetable(ttURL, bearer: freshBearer, account: id) {
        case .success(let decoded):
            return (decoded, nil)
        case .unauthorized:
            return (nil, "Přihlaste se znovu")
        case .failed:
            return cachedOr("Chyba rozvrhu", account: id)
        }
    }
}

private func parseLessons(for day: Day, lookup: TimetableLookup, on baseDate: Date) -> [LessonInfo] {
    var lessons: [LessonInfo] = []

    let groupedAtoms = Dictionary(grouping: day.atoms, by: { $0.hourId })

    for hourId in groupedAtoms.keys.sorted() {
        guard let atoms = groupedAtoms[hourId], !atoms.isEmpty,
              let hour = lookup.hours[hourId] else { continue }

        let beginTime = hour.beginTime.trimmingCharacters(in: .whitespacesAndNewlines)
        let endParts = hour.endTime.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        let begParts = beginTime.split(separator: ":")
        guard endParts.count >= 2, begParts.count >= 2,
              let endH = Int(endParts[0]), let endM = Int(endParts[1]),
              let begH = Int(begParts[0]), let begM = Int(begParts[1]),
              let startDate = Calendar.current.date(bySettingHour: begH, minute: begM, second: 0, of: baseDate),
              let endDate = Calendar.current.date(bySettingHour: endH, minute: endM, second: 0, of: baseDate) else {
            continue
        }

        let validAtoms = atoms.filter { $0.subjectId != nil || $0.change != nil || $0.theme != nil }
        guard let selectedAtom = validAtoms.first(where: { !$0.isCancelled }) else { continue }

        let subject = selectedAtom.subjectId.flatMap { lookup.subjects[$0] }
        let room = selectedAtom.roomId.flatMap { lookup.rooms[$0] }
        let teacher = selectedAtom.teacherId.flatMap { lookup.teachers[$0] }

        let sub = [subject?.abbrev, subject?.name, selectedAtom.change?.displayDescription]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Hodina"
        let rm = (room?.abbrev.isEmpty == false ? room?.abbrev : room?.name) ?? ""
        let tc = (teacher?.name.isEmpty == false ? teacher?.name : teacher?.abbrev) ?? ""

        lessons.append(LessonInfo(
            subject: sub,
            room: rm,
            hourCaption: hour.caption.isEmpty ? "" : "\(hour.caption). hodina",
            timeRange: "\(hour.beginTime) - \(hour.endTime)",
            startTime: beginTime,
            isNow: false,
            teacher: tc,
            changeInfo: selectedAtom.change?.displayDescription ?? "",
            startDate: startDate,
            endDate: endDate
        ))
    }

    return lessons.sorted { $0.startDate < $1.startDate }
}

private func lessons(on date: Date, in response: TimetableResponse, lookup: TimetableLookup) -> [LessonInfo] {
    let target = dayDateFormatter.string(from: date)
    let day = response.days.first { day in
        if day.date.contains(target) { return true }
        guard let d = parseDateFromDay(day.date) else { return false }
        return Calendar.current.isDate(d, inSameDayAs: date)
    }
    guard let day else { return [] }
    return parseLessons(for: day, lookup: lookup, on: date)
}

/// Days of the response after the day of `referenceDate`, in order.
private func days(after referenceDate: Date, in response: TimetableResponse) -> [(day: Day, date: Date)] {
    response.days
        .compactMap { day -> (day: Day, date: Date)? in
            guard let d = parseDateFromDay(day.date),
                  !Calendar.current.isDate(d, inSameDayAs: referenceDate),
                  d > referenceDate else { return nil }
            return (day, d)
        }
        .sorted { $0.date < $1.date }
}

private func currentOrNextLesson(in lessons: [LessonInfo], at now: Date) -> LessonInfo? {
    if var ongoing = lessons.first(where: { $0.startDate <= now && now < $0.endDate }) {
        ongoing.isNow = true
        return ongoing
    }
    return lessons.first { $0.startDate > now }
}

struct NextSchoolDayInfo {
    let dayLabel: String
    let firstSubject: String
    let startTime: String
    let room: String
    let lessonCount: Int
}

enum WidgetIdleState {
    case finishedToday(nextDay: NextSchoolDayInfo?)
    case freeDay(nextDay: NextSchoolDayInfo?)
    case info(String)
}

enum WidgetContent {
    case lesson(LessonInfo)
    case idle(WidgetIdleState)
}

struct SimpleEntry: TimelineEntry {
    let date: Date
    let configuration: ConfigurationAppIntent
    let content: WidgetContent

    init(date: Date, configuration: ConfigurationAppIntent, lesson: LessonInfo) {
        self.date = date
        self.configuration = configuration
        self.content = .lesson(lesson)
    }

    init(date: Date, configuration: ConfigurationAppIntent, idle: WidgetIdleState) {
        self.date = date
        self.configuration = configuration
        self.content = .idle(idle)
    }

    var showsOngoingLesson: Bool {
        if case .lesson(let lesson) = content { return lesson.isNow }
        return false
    }
}

struct Provider: AppIntentTimelineProvider {
    typealias Entry = SimpleEntry
    typealias Intent = ConfigurationAppIntent

    private static let czechShortWeekdays = ["Ne", "Po", "Út", "St", "Čt", "Pá", "So"]

    func placeholder(in context: Context) -> SimpleEntry {
        let now = Date()
        return SimpleEntry(
            date: now,
            configuration: ConfigurationAppIntent(),
            lesson: LessonInfo(
                subject: "Matematika",
                room: "U1",
                hourCaption: "2. hodina",
                timeRange: "08:55 - 09:40",
                startTime: "08:55",
                isNow: true,
                teacher: "Novák",
                changeInfo: "",
                startDate: now.addingTimeInterval(-15 * 60),
                endDate: now.addingTimeInterval(30 * 60)
            )
        )
    }

    func snapshot(for configuration: ConfigurationAppIntent, in context: Context) async -> SimpleEntry {
        if context.isPreview {
            return placeholder(in: context)
        }

        let now = Date()
        let account = WidgetAccount.resolve(configuration)

        if let account, let cached = loadCachedTimetable(account: account.id) {
            let lookup = TimetableLookup(cached)
            let cachedLessons = lessons(on: now, in: cached, lookup: lookup)
            if !cachedLessons.isEmpty {
                let nextDay = nextSchoolDay(after: now, in: cached, lookup: lookup)
                return currentEntry(for: cachedLessons, at: now, nextDay: nextDay, configuration: configuration)
            }
        }

        let (resOpt, msg) = await fetchTimetableResponse(for: account)
        guard let res = resOpt else {
            return SimpleEntry(date: now, configuration: configuration, idle: .info(msg ?? "Žádné hodiny"))
        }
        let lookup = TimetableLookup(res)
        let todayLessons = lessons(on: now, in: res, lookup: lookup)
        let nextDay = nextSchoolDay(after: now, in: res, lookup: lookup)
        return currentEntry(for: todayLessons, at: now, nextDay: nextDay, configuration: configuration)
    }

    private func nextSchoolDay(after referenceDate: Date, in response: TimetableResponse, lookup: TimetableLookup) -> NextSchoolDayInfo? {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: referenceDate)

        for candidate in days(after: referenceDate, in: response) {
            let dayLessons = parseLessons(for: candidate.day, lookup: lookup, on: candidate.date)
            guard let first = dayLessons.first else { continue }

            let dayLabel: String
            if let tomorrow, calendar.isDate(candidate.date, inSameDayAs: tomorrow) {
                dayLabel = "Zítra"
            } else {
                let weekdayIndex = max(0, min(6, calendar.component(.weekday, from: candidate.date) - 1))
                let dayNum = calendar.component(.day, from: candidate.date)
                let monthNum = calendar.component(.month, from: candidate.date)
                dayLabel = "\(Self.czechShortWeekdays[weekdayIndex]) \(dayNum). \(monthNum)."
            }

            return NextSchoolDayInfo(
                dayLabel: dayLabel,
                firstSubject: first.subject,
                startTime: first.startTime,
                room: first.room,
                lessonCount: dayLessons.count
            )
        }

        return nil
    }

    private func currentEntry(
        for lessons: [LessonInfo],
        at now: Date,
        nextDay: NextSchoolDayInfo?,
        configuration: ConfigurationAppIntent
    ) -> SimpleEntry {
        if let lesson = currentOrNextLesson(in: lessons, at: now) {
            return SimpleEntry(date: now, configuration: configuration, lesson: lesson)
        }
        return SimpleEntry(
            date: now,
            configuration: configuration,
            idle: lessons.isEmpty ? .freeDay(nextDay: nextDay) : .finishedToday(nextDay: nextDay)
        )
    }

    /// An entry when each lesson starts (shown as running) and when it ends (next lesson, or end of day).
    private func appendTransitions(
        for lessons: [LessonInfo],
        after now: Date,
        nextDay: NextSchoolDayInfo?,
        configuration: ConfigurationAppIntent,
        to entries: inout [SimpleEntry]
    ) {
        for (idx, lesson) in lessons.enumerated() {
            if lesson.startDate > now {
                var ongoingLesson = lesson
                ongoingLesson.isNow = true
                entries.append(SimpleEntry(date: lesson.startDate, configuration: configuration, lesson: ongoingLesson))
            }
            if lesson.endDate > now {
                if idx + 1 < lessons.count {
                    entries.append(SimpleEntry(date: lesson.endDate, configuration: configuration, lesson: lessons[idx + 1]))
                } else {
                    entries.append(SimpleEntry(date: lesson.endDate, configuration: configuration, idle: .finishedToday(nextDay: nextDay)))
                }
            }
        }
    }

    func timeline(for configuration: ConfigurationAppIntent, in context: Context) async -> Timeline<SimpleEntry> {
        let (responseOpt, errorMsg) = await fetchTimetableResponse(for: WidgetAccount.resolve(configuration))
        let now = Date()

        guard let response = responseOpt else {
            let entry = SimpleEntry(date: now, configuration: configuration, idle: .info(errorMsg ?? "Žádné hodiny"))
            return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(30 * 60)))
        }

        let lookup = TimetableLookup(response)
        let todayLessons = lessons(on: now, in: response, lookup: lookup)
        let nextAfterToday = nextSchoolDay(after: now, in: response, lookup: lookup)

        var entries = [currentEntry(for: todayLessons, at: now, nextDay: nextAfterToday, configuration: configuration)]
        appendTransitions(for: todayLessons, after: now, nextDay: nextAfterToday, configuration: configuration, to: &entries)

        for futureDay in days(after: now, in: response).prefix(2) {
            let futureLessons = parseLessons(for: futureDay.day, lookup: lookup, on: futureDay.date)
            let nextAfterFuture = nextSchoolDay(after: futureDay.date, in: response, lookup: lookup)
            if let firstLesson = futureLessons.first {
                if let morningDate = Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: futureDay.date),
                   morningDate > now {
                    entries.append(SimpleEntry(date: morningDate, configuration: configuration, lesson: firstLesson))
                }

                appendTransitions(for: futureLessons, after: now, nextDay: nextAfterFuture, configuration: configuration, to: &entries)
            } else {
                let dayStart = Calendar.current.startOfDay(for: futureDay.date)
                if dayStart > now {
                    entries.append(SimpleEntry(date: dayStart, configuration: configuration, idle: .freeDay(nextDay: nextAfterFuture)))
                }
            }
        }

        // Entries less than a second apart collapse into one, preferring the running lesson.
        entries.sort(by: { $0.date < $1.date })
        var uniqueEntries: [SimpleEntry] = []
        for entry in entries {
            if let last = uniqueEntries.last, abs(last.date.timeIntervalSince(entry.date)) < 1 {
                if entry.showsOngoingLesson {
                    uniqueEntries.removeLast()
                    uniqueEntries.append(entry)
                }
            } else {
                uniqueEntries.append(entry)
            }
        }

        let isSchoolActiveToday = todayLessons.contains(where: { $0.endDate > now })
        let reloadDate: Date

        if isSchoolActiveToday {
            reloadDate = now.addingTimeInterval(90 * 60)
        } else {
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
            let tomorrow6AM = Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: tomorrow)
            if let morning = tomorrow6AM, morning > now.addingTimeInterval(3600) {
                reloadDate = min(now.addingTimeInterval(3 * 3600), morning)
            } else {
                reloadDate = now.addingTimeInterval(3 * 3600)
            }
        }

        return Timeline(entries: uniqueEntries, policy: .after(reloadDate))
    }

    /// watchOS offers complications as ready-made setups: with several accounts, one following the open
    /// account and one for each account.
    func recommendations() -> [AppIntentRecommendation<ConfigurationAppIntent>] {
        let accounts = WidgetAccount.all
        let following = AppIntentRecommendation(intent: ConfigurationAppIntent(), description: "Příští hodina")
        guard accounts.count > 1 else { return [following] }
        return [AppIntentRecommendation(intent: ConfigurationAppIntent(), description: "Příští hodina (otevřený účet)")]
            + accounts.map { account in
                AppIntentRecommendation(
                    intent: ConfigurationAppIntent(account: AccountEntity(account)),
                    description: "Příští hodina – \(account.title)"
                )
            }
    }
}

/// Minute-precision countdown from `start` to `end`, rounded up so it never shows 0 while time remains.
private func countdownText(from start: Date, to end: Date) -> Text {
    Text(.currentDate, format: .timer(countingDownIn: start..<end.addingTimeInterval(59), maxPrecision: .seconds(60)))
}

struct BakiTimetableWidgetEntryView: View {
    @Environment(\.widgetFamily) var family
    var entry: Provider.Entry

    var body: some View {
        switch entry.content {
        case .lesson(let lesson):
            lessonView(lesson)
        case .idle(let state):
            switch family {
            case .accessoryCircular: idleCircularView(state)
            case .accessoryInline: idleInlineView(state)
            case .accessoryCorner: idleCornerView(state)
            default: idleRectangularView(state)
            }
        }
    }

    /// Start of an upcoming lesson, when it is still ahead of this entry.
    private func upcomingStart(of lesson: LessonInfo) -> Date? {
        lesson.startDate > entry.date ? lesson.startDate : nil
    }

    @ViewBuilder
    private func lessonView(_ lesson: LessonInfo) -> some View {
        switch family {
        case .accessoryCircular:
            if let interval = lesson.ongoingInterval {
                ProgressView(timerInterval: interval, countsDown: false) {
                    VStack(spacing: 1) {
                        Text(lesson.subject)
                            .font(.system(size: 15, weight: .bold))
                            .minimumScaleFactor(0.6)
                        if !lesson.room.isEmpty {
                            Text(lesson.room)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .progressViewStyle(.circular)
            } else {
                VStack(spacing: 1) {
                    Text(lesson.subject)
                        .font(.system(size: 16, weight: .bold))
                        .minimumScaleFactor(0.6)
                    if !lesson.room.isEmpty {
                        Text(lesson.room)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.tint)
                    }
                }
            }

        case .accessoryInline:
            let roomStr = lesson.room.isEmpty ? "" : " • \(lesson.room)"
            if let interval = lesson.ongoingInterval {
                Text("\(lesson.subject)\(roomStr) • \(countdownText(from: interval.lowerBound, to: interval.upperBound))")
            } else if let start = upcomingStart(of: lesson) {
                Text("Příští: \(lesson.subject)\(roomStr) • za \(countdownText(from: entry.date, to: start))")
            } else {
                Text("Příští: \(lesson.subject)\(roomStr)")
            }

        case .accessoryCorner:
            Text(lesson.subject)
                .font(.title3)
                .bold()
                .widgetLabel {
                    if let interval = lesson.ongoingInterval {
                        HStack(spacing: 2) {
                            if !lesson.room.isEmpty {
                                Text("\(lesson.room) • ")
                            }
                            countdownText(from: interval.lowerBound, to: interval.upperBound)
                        }
                    } else if let start = upcomingStart(of: lesson) {
                        HStack(spacing: 2) {
                            Text(lesson.room.isEmpty ? "za " : "\(lesson.room) • za ")
                            countdownText(from: entry.date, to: start)
                        }
                    } else {
                        Text(lesson.room.isEmpty ? lesson.timeRange : "\(lesson.room) • \(lesson.timeRange)")
                    }
                }

        default:
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    let statusColor: Color = lesson.isNow ? .green : .orange
                    HStack(spacing: 4) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 5, height: 5)
                        Text(lesson.isNow ? "Probíhá" : "Nadcházející")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(statusColor)
                    }

                    if !lesson.hourCaption.isEmpty {
                        Text("• \(lesson.hourCaption)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !lesson.room.isEmpty {
                        Text(lesson.room)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }

                HStack(alignment: .firstTextBaseline) {
                    Text(lesson.subject)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Spacer()

                    Text(lesson.timeRange)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                if let interval = lesson.ongoingInterval {
                    HStack(spacing: 0) {
                        ProgressView(timerInterval: interval, countsDown: false) {
                            EmptyView()
                        } currentValueLabel: {
                            EmptyView()
                        }
                        .tint(.green)
                        .labelsHidden()
                        .frame(width: 110)

                        Spacer()

                        countdownText(from: interval.lowerBound, to: interval.upperBound)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                            .multilineTextAlignment(.trailing)
                    }
                } else if !lesson.changeInfo.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                        Text(lesson.changeInfo)
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                } else if let start = upcomingStart(of: lesson) {
                    HStack(spacing: 4) {
                        Text("Začíná za")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        countdownText(from: entry.date, to: start)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)

                        if !lesson.teacher.isEmpty {
                            Spacer()
                            Text(lesson.teacher)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } else if !lesson.teacher.isEmpty {
                    Text(lesson.teacher)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func idleRectangularView(_ state: WidgetIdleState) -> some View {
        switch state {
        case .finishedToday(let nextDay):
            statusIdleRectangularView(
                icon: "checkmark.circle.fill",
                tint: .green,
                activeHeader: "Konec vyučování",
                emptyHeader: "Hotovo pro dnešek",
                emptyTitle: "Konec vyučování",
                emptySubtitle: "Žádné další hodiny",
                nextDay: nextDay
            )
        case .freeDay(let nextDay):
            statusIdleRectangularView(
                icon: "sun.max.fill",
                tint: .orange,
                activeHeader: "Dnes volno",
                emptyHeader: "Volný den",
                emptyTitle: "Dnes volno",
                emptySubtitle: "Žádné hodiny",
                nextDay: nextDay
            )
        case .info(let message):
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("Rozvrh")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(message)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func statusIdleRectangularView(
        icon: String,
        tint: Color,
        activeHeader: String,
        emptyHeader: String,
        emptyTitle: String,
        emptySubtitle: String,
        nextDay: NextSchoolDayInfo?
    ) -> some View {
        if let next = nextDay {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(tint)
                    Text(activeHeader)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .widgetAccentable()

                    Spacer(minLength: 4)

                    Text(next.dayLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(next.firstSubject)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    if !next.room.isEmpty {
                        Text(next.room)
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.22))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }

                    Spacer(minLength: 4)

                    if !next.startTime.isEmpty {
                        Text(next.startTime)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                }

                HStack {
                    Text("První hodina")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(next.lessonCount) hod.")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.system(size: 11))
                        .foregroundStyle(tint)
                    Text(emptyHeader)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                        .widgetAccentable()
                }
                Text(emptyTitle)
                    .font(.system(size: 16, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(emptySubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func idleCircularView(_ state: WidgetIdleState) -> some View {
        switch state {
        case .finishedToday(let nextDay):
            VStack(spacing: 1) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.green)
                    .widgetAccentable()
                Text(nextDay?.startTime.isEmpty == false ? (nextDay?.startTime ?? "") : "Hotovo")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .minimumScaleFactor(0.7)
            }
        case .freeDay:
            Image(systemName: "sun.max.fill")
                .font(.system(size: 18))
                .foregroundStyle(.orange)
                .widgetAccentable()
        case .info:
            Image(systemName: "calendar")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func idleCornerView(_ state: WidgetIdleState) -> some View {
        switch state {
        case .finishedToday(let nextDay):
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .widgetAccentable()
                .widgetLabel {
                    if let next = nextDay, !next.startTime.isEmpty {
                        Text("\(next.dayLabel) \(next.startTime)")
                    } else {
                        Text("Konec vyučování")
                    }
                }
        case .freeDay:
            Image(systemName: "sun.max.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .widgetAccentable()
                .widgetLabel {
                    Text("Dnes volno")
                }
        case .info(let message):
            Image(systemName: "calendar")
                .font(.title3)
                .widgetLabel {
                    Text(message)
                }
        }
    }

    @ViewBuilder
    private func idleInlineView(_ state: WidgetIdleState) -> some View {
        switch state {
        case .finishedToday(let nextDay):
            if let next = nextDay, !next.startTime.isEmpty {
                Label("Hotovo · \(next.dayLabel) \(next.startTime)", systemImage: "checkmark.circle.fill")
            } else {
                Label("Konec vyučování", systemImage: "checkmark.circle.fill")
            }
        case .freeDay:
            Label("Dnes volno", systemImage: "sun.max.fill")
        case .info(let message):
            Text(message)
        }
    }
}

struct BakiTimetableWidget: Widget {
    let kind: String = "BakiTimetableWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: ConfigurationAppIntent.self, provider: Provider()) { entry in
            BakiTimetableWidgetEntryView(entry: entry)
                .containerBackground(for: .widget) {
                    widgetBackground(for: entry)
                }
        }
        .configurationDisplayName("Příští hodina")
        .description("Příští hodina, učebna a čas z rozvrhu.")
        .supportedFamilies([
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline,
            .accessoryCorner
        ])
    }

    @ViewBuilder
    private func widgetBackground(for entry: SimpleEntry) -> some View {
        switch entry.content {
        case .idle(.finishedToday):
            LinearGradient(
                colors: [Color.green.opacity(0.22), Color.teal.opacity(0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .background(.black)
        case .idle(.freeDay):
            LinearGradient(
                colors: [Color.orange.opacity(0.20), Color.yellow.opacity(0.06)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .background(.black)
        case .idle(.info), .lesson:
            if entry.showsOngoingLesson {
                LinearGradient(
                    colors: [Color.green.opacity(0.16), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .background(.fill.tertiary)
            } else {
                Color.clear
                    .background(.fill.tertiary)
            }
        }
    }
}

#Preview(as: .accessoryRectangular) {
    BakiTimetableWidget()
} timeline: {
    let now = Date()
    SimpleEntry(
        date: now,
        configuration: ConfigurationAppIntent(),
        lesson: LessonInfo(
            subject: "Matematika",
            room: "U1",
            hourCaption: "2. hodina",
            timeRange: "08:55 - 09:40",
            startTime: "08:55",
            isNow: true,
            teacher: "Novák",
            changeInfo: "",
            startDate: now.addingTimeInterval(-20 * 60),
            endDate: now.addingTimeInterval(25 * 60)
        )
    )
    SimpleEntry(
        date: now.addingTimeInterval(25 * 60),
        configuration: ConfigurationAppIntent(),
        idle: .finishedToday(
            nextDay: NextSchoolDayInfo(
                dayLabel: "Zítra",
                firstSubject: "Český jazyk",
                startTime: "07:55",
                room: "302",
                lessonCount: 6
            )
        )
    )
}
