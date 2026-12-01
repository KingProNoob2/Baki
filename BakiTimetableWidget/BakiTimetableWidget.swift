import WidgetKit
import SwiftUI

struct TimetableResponse: Codable {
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

struct Hour: Codable, Identifiable {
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

struct Day: Codable {
    let atoms: [Atom]
    let date: String

    enum CodingKeys: String, CodingKey {
        case atoms = "Atoms"
        case date = "Date"
    }
}

struct Atom: Codable {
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

struct Change: Codable {
    let changeType: String?
    let description: String?
    let time: String?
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
        case time = "Time"
        case typeName = "TypeName"
    }
}

struct Teacher: Codable, Identifiable {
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

struct Subject: Codable, Identifiable {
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

struct Room: Codable, Identifiable {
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
    var isNow: Bool
    let teacher: String
    let changeInfo: String
    let startDate: Date?
    let endDate: Date?
}

private let appGroupId = "group.com.kpn2.baki"
private let sharedDefaults = UserDefaults(suiteName: appGroupId)
private let jsonDecoder = JSONDecoder()

private func getCredential(_ key: String) -> String {
    sharedDefaults?.string(forKey: key) ?? ""
}

private func saveCredential(_ val: String, key: String) {
    sharedDefaults?.set(val, forKey: key)
}

private func loadCachedTimetable() -> TimetableResponse? {
    guard let data = sharedDefaults?.data(forKey: "cachedTimetable") else { return nil }
    return try? jsonDecoder.decode(TimetableResponse.self, from: data)
}

private func saveCachedTimetable(_ data: Data) {
    sharedDefaults?.set(data, forKey: "cachedTimetable")
}

private func cachedOr(_ error: String) -> (response: TimetableResponse?, error: String?) {
    if let cached = loadCachedTimetable() {
        return (cached, nil)
    }
    return (nil, error)
}

private func makeDayDateFormatter() -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
}

private func parseDateFromDay(_ dateString: String) -> Date? {
    if let datePart = dateString.split(separator: "T").first, datePart.count == 10,
       let d = makeDayDateFormatter().date(from: String(datePart)) {
        return d
    }
    let isoFractional = ISO8601DateFormatter()
    isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = isoFractional.date(from: dateString) {
        return d
    }
    return ISO8601DateFormatter().date(from: dateString)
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

private func requestTimetable(_ url: URL, bearer: String) async -> WidgetFetchResult {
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
    saveCachedTimetable(data)
    return .success(decoded)
}

private func saveTokenExpiry(from json: [String: Any]) {
    if let expiresIn = json["expires_in"] as? TimeInterval, expiresIn > 0 {
        sharedDefaults?.set(Date(timeIntervalSinceNow: expiresIn).timeIntervalSince1970, forKey: "tokenExpiresAt")
    } else if let expiresInInt = json["expires_in"] as? Int, expiresInInt > 0 {
        sharedDefaults?.set(Date(timeIntervalSinceNow: TimeInterval(expiresInInt)).timeIntervalSince1970, forKey: "tokenExpiresAt")
    }
}

private actor WidgetAuthRefresher {
    static let shared = WidgetAuthRefresher()

    enum RefreshResult: Sendable {
        case refreshed(String)
        case unauthorized
        case failed(String)
    }

    func refresh(baseURL: String, failingToken: String?) async -> RefreshResult {
        let credentials = await MainActor.run {
            (bearer: getCredential("bearer"), refreshToken: getCredential("refreshToken"))
        }
        if let failingToken, !credentials.bearer.isEmpty, credentials.bearer != failingToken {
            return .refreshed(credentials.bearer)
        }
        guard !credentials.refreshToken.isEmpty, let loginURL = URL(string: baseURL + "/api/login") else {
            return .unauthorized
        }

        var loginReq = URLRequest(url: loginURL)
        loginReq.httpMethod = "POST"
        loginReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        loginReq.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encRefresh = credentials.refreshToken.addingPercentEncoding(withAllowedCharacters: allowed) ?? credentials.refreshToken
        loginReq.httpBody = "client_id=ANDR&grant_type=refresh_token&refresh_token=\(encRefresh)".data(using: .utf8)

        let session = await MainActor.run { widgetSession }
        do {
            let (loginData, loginResp) = try await session.data(for: loginReq)
            guard let httpLogin = loginResp as? HTTPURLResponse else {
                return .failed("Chyba sítě")
            }
            if httpLogin.statusCode == 400 || httpLogin.statusCode == 401 {
                return .unauthorized
            }
            guard httpLogin.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: loginData) as? [String: Any],
                  let newBearer = json["access_token"] as? String, !newBearer.isEmpty else {
                return .failed("Chyba přihlášení (\(httpLogin.statusCode))")
            }
            let newRefresh = json["refresh_token"] as? String
            let expiresIn = (json["expires_in"] as? TimeInterval)
                ?? (json["expires_in"] as? Int).map(TimeInterval.init)
            await MainActor.run {
                saveCredential(newBearer, key: "bearer")
                if let newRefresh, !newRefresh.isEmpty {
                    saveCredential(newRefresh, key: "refreshToken")
                }
                if let expiresIn, expiresIn > 0 {
                    sharedDefaults?.set(Date(timeIntervalSinceNow: expiresIn).timeIntervalSince1970, forKey: "tokenExpiresAt")
                }
            }
            return .refreshed(newBearer)
        } catch {
            return .failed("Chyba sítě")
        }
    }
}

private func fetchTimetableResponse() async -> (response: TimetableResponse?, error: String?) {
    let baseURL = getCredential("baseURL")
    let refreshToken = getCredential("refreshToken")
    guard !baseURL.isEmpty,
          let parsedBase = URL(string: baseURL),
          let scheme = parsedBase.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          !(parsedBase.host?.isEmpty ?? true) else {
        return cachedOr("Přihlaste se v aplikaci")
    }
    guard !refreshToken.isEmpty else {
        return cachedOr("Přihlaste se v aplikaci")
    }

    let now = Date()
    let weekday = Calendar.current.component(.weekday, from: now)
    let daysAhead = weekday == 7 ? 2 : (weekday == 1 ? 1 : 0)
    let queryDate = Calendar.current.date(byAdding: .day, value: daysAhead, to: now) ?? now
    let todayStr = makeDayDateFormatter().string(from: queryDate)

    guard let ttURL = URL(string: baseURL + "/api/3/timetable/actual?date=\(todayStr)") else {
        return (loadCachedTimetable(), "Chybná URL")
    }

    let initialBearer = getCredential("bearer")

    if !initialBearer.isEmpty {
        switch await requestTimetable(ttURL, bearer: initialBearer) {
        case .success(let decoded):
            return (decoded, nil)
        case .failed:
            return cachedOr("Chyba sítě")
        case .unauthorized:
            break
        }
    }

    switch await WidgetAuthRefresher.shared.refresh(baseURL: baseURL, failingToken: initialBearer.isEmpty ? nil : initialBearer) {
    case .unauthorized:
        return (nil, "Přihlaste se znovu")
    case .failed(let message):
        return cachedOr(message)
    case .refreshed(let freshBearer):
        switch await requestTimetable(ttURL, bearer: freshBearer) {
        case .success(let decoded):
            return (decoded, nil)
        case .unauthorized:
            return (nil, "Přihlaste se znovu")
        case .failed:
            return cachedOr("Chyba rozvrhu")
        }
    }
}

private func parseLessons(for day: Day, lookup: TimetableLookup, on baseDate: Date) -> [LessonInfo] {
    var lessons: [LessonInfo] = []

    let groupedAtoms = Dictionary(grouping: day.atoms, by: { $0.hourId })

    for hourId in groupedAtoms.keys.sorted() {
        guard let atoms = groupedAtoms[hourId], !atoms.isEmpty,
              let hour = lookup.hours[hourId] else { continue }

        let endParts = hour.endTime.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        let begParts = hour.beginTime.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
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
        let caption = hour.caption.isEmpty ? "" : "\(hour.caption). hodina"
        let timeRange = "\(hour.beginTime) - \(hour.endTime)"
        let changeDesc = selectedAtom.change?.displayDescription ?? ""

        lessons.append(LessonInfo(
            subject: sub,
            room: rm,
            hourCaption: caption,
            timeRange: timeRange,
            isNow: false,
            teacher: tc,
            changeInfo: changeDesc,
            startDate: startDate,
            endDate: endDate
        ))
    }

    return lessons.sorted(by: { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) })
}

private func lessons(on date: Date, in response: TimetableResponse, lookup: TimetableLookup) -> [LessonInfo] {
    let target = makeDayDateFormatter().string(from: date)
    let day = response.days.first { day in
        if day.date.contains(target) { return true }
        guard let d = parseDateFromDay(day.date) else { return false }
        return Calendar.current.isDate(d, inSameDayAs: date)
    }
    guard let day else { return [] }
    return parseLessons(for: day, lookup: lookup, on: date)
}

private func currentOrNextLesson(in lessons: [LessonInfo], at now: Date) -> LessonInfo? {
    if var ongoing = lessons.first(where: { ($0.startDate ?? .distantFuture) <= now && now < ($0.endDate ?? .distantPast) }) {
        ongoing.isNow = true
        return ongoing
    }
    if var upcoming = lessons.first(where: { ($0.startDate ?? .distantPast) > now }) {
        upcoming.isNow = false
        return upcoming
    }
    return nil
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

    var fallbackText: String {
        switch self {
        case .finishedToday: return "Konec vyučování"
        case .freeDay: return "Dnes volno"
        case .info(let message): return message
        }
    }
}

struct SimpleEntry: TimelineEntry {
    let date: Date
    let configuration: ConfigurationAppIntent
    let lesson: LessonInfo?
    let idleState: WidgetIdleState?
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
                isNow: true,
                teacher: "Novák",
                changeInfo: "",
                startDate: now.addingTimeInterval(-15 * 60),
                endDate: now.addingTimeInterval(30 * 60)
            ),
            idleState: nil
        )
    }

    func snapshot(for configuration: ConfigurationAppIntent, in context: Context) async -> SimpleEntry {
        if context.isPreview {
            return placeholder(in: context)
        }

        let now = Date()

        if let cached = loadCachedTimetable() {
            let lookup = TimetableLookup(cached)
            let cachedLessons = lessons(on: now, in: cached, lookup: lookup)
            if let lesson = currentOrNextLesson(in: cachedLessons, at: now) {
                return SimpleEntry(date: now, configuration: configuration, lesson: lesson, idleState: nil)
            }
            if !cachedLessons.isEmpty {
                let nextDay = nextSchoolDay(after: now, in: cached, lookup: lookup)
                return currentEntry(for: cachedLessons, at: now, nextDay: nextDay, configuration: configuration)
            }
        }

        let (resOpt, msg) = await fetchTimetableResponse()
        guard let res = resOpt else {
            return SimpleEntry(date: now, configuration: configuration, lesson: nil, idleState: .info(msg ?? "Žádné hodiny"))
        }
        let lookup = TimetableLookup(res)
        let todayLessons = lessons(on: now, in: res, lookup: lookup)
        let nextDay = nextSchoolDay(after: now, in: res, lookup: lookup)
        return currentEntry(for: todayLessons, at: now, nextDay: nextDay, configuration: configuration)
    }

    private func nextSchoolDay(after referenceDate: Date, in response: TimetableResponse, lookup: TimetableLookup) -> NextSchoolDayInfo? {
        let calendar = Calendar.current
        let futureDays = response.days
            .compactMap { day -> (day: Day, date: Date)? in
                guard let d = parseDateFromDay(day.date),
                      !calendar.isDate(d, inSameDayAs: referenceDate),
                      d > referenceDate else { return nil }
                return (day, d)
            }
            .sorted { $0.date < $1.date }

        let tomorrow = calendar.date(byAdding: .day, value: 1, to: referenceDate)

        for candidate in futureDays {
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

            let startTime = first.timeRange
                .split(separator: "-")
                .first
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""

            return NextSchoolDayInfo(
                dayLabel: dayLabel,
                firstSubject: first.subject,
                startTime: startTime,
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
            return SimpleEntry(date: now, configuration: configuration, lesson: lesson, idleState: nil)
        }
        return SimpleEntry(
            date: now,
            configuration: configuration,
            lesson: nil,
            idleState: lessons.isEmpty ? .freeDay(nextDay: nextDay) : .finishedToday(nextDay: nextDay)
        )
    }

    private func appendTransitions(
        for lessons: [LessonInfo],
        after now: Date,
        nextDay: NextSchoolDayInfo?,
        configuration: ConfigurationAppIntent,
        to entries: inout [SimpleEntry]
    ) {
        for (idx, lesson) in lessons.enumerated() {
            if let start = lesson.startDate, start > now {
                var ongoingLesson = lesson
                ongoingLesson.isNow = true
                entries.append(SimpleEntry(date: start, configuration: configuration, lesson: ongoingLesson, idleState: nil))
            }
            if let end = lesson.endDate, end > now {
                if idx + 1 < lessons.count {
                    var nextLesson = lessons[idx + 1]
                    nextLesson.isNow = false
                    entries.append(SimpleEntry(date: end, configuration: configuration, lesson: nextLesson, idleState: nil))
                } else {
                    entries.append(SimpleEntry(date: end, configuration: configuration, lesson: nil, idleState: .finishedToday(nextDay: nextDay)))
                }
            }
        }
    }

    func timeline(for configuration: ConfigurationAppIntent, in context: Context) async -> Timeline<SimpleEntry> {
        let (responseOpt, errorMsg) = await fetchTimetableResponse()
        let now = Date()

        guard let response = responseOpt else {
            let entry = SimpleEntry(date: now, configuration: configuration, lesson: nil, idleState: .info(errorMsg ?? "Žádné hodiny"))
            return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(30 * 60)))
        }

        let lookup = TimetableLookup(response)
        let todayLessons = lessons(on: now, in: response, lookup: lookup)
        let nextAfterToday = nextSchoolDay(after: now, in: response, lookup: lookup)

        var entries = [currentEntry(for: todayLessons, at: now, nextDay: nextAfterToday, configuration: configuration)]
        appendTransitions(for: todayLessons, after: now, nextDay: nextAfterToday, configuration: configuration, to: &entries)

        let futureDays = response.days
            .compactMap { day -> (day: Day, date: Date)? in
                guard let d = parseDateFromDay(day.date),
                      !Calendar.current.isDate(d, inSameDayAs: now),
                      d > now else { return nil }
                return (day, d)
            }
            .sorted(by: { $0.date < $1.date })

        for futureDay in futureDays.prefix(2) {
            let futureLessons = parseLessons(for: futureDay.day, lookup: lookup, on: futureDay.date)
            let nextAfterFuture = nextSchoolDay(after: futureDay.date, in: response, lookup: lookup)
            if var firstLesson = futureLessons.first {
                if let morningDate = Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: futureDay.date),
                   morningDate > now {
                    firstLesson.isNow = false
                    entries.append(SimpleEntry(date: morningDate, configuration: configuration, lesson: firstLesson, idleState: nil))
                }

                appendTransitions(for: futureLessons, after: now, nextDay: nextAfterFuture, configuration: configuration, to: &entries)
            } else {
                let dayStart = Calendar.current.startOfDay(for: futureDay.date)
                if dayStart > now {
                    entries.append(SimpleEntry(date: dayStart, configuration: configuration, lesson: nil, idleState: .freeDay(nextDay: nextAfterFuture)))
                }
            }
        }

        entries.sort(by: { $0.date < $1.date })
        var uniqueEntries: [SimpleEntry] = []
        for entry in entries {
            if let last = uniqueEntries.last, abs(last.date.timeIntervalSince(entry.date)) < 1 {
                if entry.lesson?.isNow == true {
                    uniqueEntries.removeLast()
                    uniqueEntries.append(entry)
                }
            } else {
                uniqueEntries.append(entry)
            }
        }

        let isSchoolActiveToday = todayLessons.contains(where: { ($0.endDate ?? .distantPast) > now })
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

    func recommendations() -> [AppIntentRecommendation<ConfigurationAppIntent>] {
        [AppIntentRecommendation(intent: ConfigurationAppIntent(), description: "Příští hodina")]
    }
}

struct BakiTimetableWidgetEntryView: View {
    @Environment(\.widgetFamily) var family
    var entry: Provider.Entry

    private var idleState: WidgetIdleState {
        entry.idleState ?? .info("Žádné hodiny")
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            if let lesson = entry.lesson {
                if lesson.isNow, let start = lesson.startDate, let end = lesson.endDate, start < end {
                    ProgressView(timerInterval: start...end, countsDown: false) {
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
            } else {
                idleCircularView(idleState)
            }

        case .accessoryInline:
            if let lesson = entry.lesson {
                let roomStr = lesson.room.isEmpty ? "" : " • \(lesson.room)"
                if lesson.isNow, let start = lesson.startDate, let end = lesson.endDate, start < end {
                    Text("\(lesson.subject)\(roomStr) • \(Text(.currentDate, format: .timer(countingDownIn: start..<end.addingTimeInterval(59), maxPrecision: .seconds(60))))")
                } else if let start = lesson.startDate, start > entry.date {
                    Text("Příští: \(lesson.subject)\(roomStr) • za \(Text(.currentDate, format: .timer(countingDownIn: entry.date..<start.addingTimeInterval(59), maxPrecision: .seconds(60))))")
                } else {
                    Text("Příští: \(lesson.subject)\(roomStr)")
                }
            } else {
                idleInlineView(idleState)
            }

        case .accessoryCorner:
            if let lesson = entry.lesson {
                Text(lesson.subject)
                    .font(.title3)
                    .bold()
                    .widgetLabel {
                        if lesson.isNow, let start = lesson.startDate, let end = lesson.endDate, start < end {
                            HStack(spacing: 2) {
                                if !lesson.room.isEmpty {
                                    Text("\(lesson.room) • ")
                                }
                                Text(.currentDate, format: .timer(countingDownIn: start..<end.addingTimeInterval(59), maxPrecision: .seconds(60)))
                            }
                        } else if let start = lesson.startDate, start > entry.date {
                            HStack(spacing: 2) {
                                if !lesson.room.isEmpty {
                                    Text("\(lesson.room) • za ")
                                } else {
                                    Text("za ")
                                }
                                Text(.currentDate, format: .timer(countingDownIn: entry.date..<start.addingTimeInterval(59), maxPrecision: .seconds(60)))
                            }
                        } else {
                            Text(lesson.room.isEmpty ? lesson.timeRange : "\(lesson.room) • \(lesson.timeRange)")
                        }
                    }
            } else {
                idleCornerView(idleState)
            }

        default:
            if let lesson = entry.lesson {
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

                    if lesson.isNow, let start = lesson.startDate, let end = lesson.endDate, start < end {
                        HStack(spacing: 0) {
                            ProgressView(timerInterval: start...end, countsDown: false) {
                                EmptyView()
                            } currentValueLabel: {
                                EmptyView()
                            }
                            .tint(.green)
                            .labelsHidden()
                            .frame(width: 110)

                            Spacer()

                            Text(.currentDate, format: .timer(countingDownIn: start..<end.addingTimeInterval(59), maxPrecision: .seconds(60)))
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
                    } else if let start = lesson.startDate, start > entry.date {
                        HStack(spacing: 4) {
                            Text("Začíná za")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Text(.currentDate, format: .timer(countingDownIn: entry.date..<start.addingTimeInterval(59), maxPrecision: .seconds(60)))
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
            } else {
                idleRectangularView(idleState)
            }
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
        switch entry.idleState {
        case .finishedToday:
            LinearGradient(
                colors: [Color.green.opacity(0.22), Color.teal.opacity(0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .background(.black)
        case .freeDay:
            LinearGradient(
                colors: [Color.orange.opacity(0.20), Color.yellow.opacity(0.06)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .background(.black)
        case .info, .none:
            if entry.lesson?.isNow == true {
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
            isNow: true,
            teacher: "Novák",
            changeInfo: "",
            startDate: now.addingTimeInterval(-20 * 60),
            endDate: now.addingTimeInterval(25 * 60)
        ),
        idleState: nil
    )
    SimpleEntry(
        date: now.addingTimeInterval(25 * 60),
        configuration: ConfigurationAppIntent(),
        lesson: nil,
        idleState: .finishedToday(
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
