import Foundation
import SwiftUI
#if os(iOS)
import WatchConnectivity
#endif
import WidgetKit
import KeychainSwift

extension Notification.Name {
    static let bakiDidSignIn = Notification.Name("bakiDidSignIn")
    static let bakiDidSignOut = Notification.Name("bakiDidSignOut")
    static let bakiKomensReadChanged = Notification.Name("bakiKomensReadChanged")
    static let bakiKomensUnreadCountDidChange = Notification.Name("bakiKomensUnreadCountDidChange")
}

struct CredentialStorage {
    static let appGroupId = "group.com.kpn2.baki"
    private static let defaults = UserDefaults(suiteName: appGroupId)
    private static let keychain = KeychainSwift()

    static var baseURL: String {
        get { get("baseURL") }
        set { set(newValue, forKey: "baseURL") }
    }

    static var bearer: String {
        get { get("bearer") }
        set { set(newValue, forKey: "bearer") }
    }

    static var username: String {
        get { get("username") }
        set { set(newValue, forKey: "username") }
    }

    static var refreshToken: String {
        get { get("refreshToken") }
        set { set(newValue, forKey: "refreshToken") }
    }

    static var tokenExpiresAt: Date? {
        get {
            let ts = defaults?.double(forKey: "tokenExpiresAt") ?? UserDefaults.standard.double(forKey: "tokenExpiresAt")
            return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        }
        set {
            let ts = newValue?.timeIntervalSince1970 ?? 0
            defaults?.set(ts, forKey: "tokenExpiresAt")
            UserDefaults.standard.set(ts, forKey: "tokenExpiresAt")
        }
    }

    static var hasValidSession: Bool {
        !baseURL.isEmpty && (!bearer.isEmpty || !refreshToken.isEmpty)
    }

    static var schoolHost: String {
        let url = baseURL
        return URL(string: url)?.host() ?? url
    }

    static var cachedTimetable: TimetableResponse? {
        guard let data = defaults?.data(forKey: "cachedTimetable") else { return nil }
        return try? JSONDecoder().decode(TimetableResponse.self, from: data)
    }

    static func cacheTimetable(_ data: Data) {
        defaults?.set(data, forKey: "cachedTimetable")
    }

    static func get(_ key: String) -> String {
        if let val = defaults?.string(forKey: key), !val.isEmpty {
            return val
        }
        return keychain.get(key) ?? ""
    }

    static func set(_ value: String, forKey key: String) {
        defaults?.set(value, forKey: key)
        keychain.set(value, forKey: key)
    }

    static func clear() {
        defaults?.removeObject(forKey: "baseURL")
        defaults?.removeObject(forKey: "bearer")
        defaults?.removeObject(forKey: "refreshToken")
        defaults?.removeObject(forKey: "username")
        defaults?.removeObject(forKey: "cachedTimetable")
        defaults?.removeObject(forKey: "tokenExpiresAt")
        UserDefaults.standard.removeObject(forKey: "tokenExpiresAt")
        APICache.shared.clearAll()
        keychain.delete("baseURL")
        keychain.delete("bearer")
        keychain.delete("refreshToken")
        keychain.delete("username")
        let attachmentsDir = FileManager.default.temporaryDirectory.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.removeItem(at: attachmentsDir)
    }

    static func signOut() {
        #if os(iOS)
        PushService.shared.disconnectOnSignOut()
        #endif
        BakiClient.shared.resetSession()
        clear()
        WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
        #if os(iOS)
        NotificationService.shared.clearState()
        #endif
        NotificationCenter.default.post(name: .bakiDidSignOut, object: nil)
    }
}

@MainActor
final class APICache {
    static let shared = APICache()

    private var memory: [String: Data] = [:]
    private let directory: URL?

    private init() {
        if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = cachesDir.appendingPathComponent("BakiAPICache", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.directory = dir
        } else {
            self.directory = nil
        }
    }

    func data(forKey key: String) -> Data? {
        if let cached = memory[key] {
            return cached
        }
        guard let url = fileURL(forKey: key),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        memory[key] = data
        return data
    }

    func store(_ data: Data, forKey key: String) {
        memory[key] = data
        guard let url = fileURL(forKey: key) else { return }
        if let dir = directory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try? data.write(to: url, options: .atomic)
    }

    func remove(forKey key: String) {
        memory.removeValue(forKey: key)
        if let url = fileURL(forKey: key) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func clearAll() {
        memory.removeAll()
        guard let dir = directory else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    private func fileURL(forKey key: String) -> URL? {
        guard let dir = directory else { return nil }
        let safe = key.map { ch -> Character in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-") ? ch : "_"
        }
        return dir.appendingPathComponent(String(safe) + ".json")
    }
}

enum APIError: LocalizedError {
    case invalidURL
    case unauthorized
    case decodingError(Error)
    case serverError(Int)
    case noData

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Neplatná adresa školy"
        case .unauthorized:
            return "Neplatné přihlašovací údaje"
        case .decodingError(let err):
            return "Chyba zpracování dat: \(err.localizedDescription)"
        case .serverError(let code):
            return "Chyba serveru (\(code))"
        case .noData:
            return "Žádná data ze serveru"
        }
    }
}

@MainActor
final class BakiClient {
    static let shared = BakiClient()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    func login(schoolURL: String, username: String, password: String) async throws {
        var base = schoolURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.hasPrefix("http://") && !base.hasPrefix("https://") {
            base = "https://" + base
        }
        while base.hasSuffix("/") {
            base.removeLast()
        }

        guard let parsed = URL(string: base),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !(parsed.host?.isEmpty ?? true),
              let url = URL(string: base + "/api/login") else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")

        let bodyParams = [
            "client_id": "ANDR",
            "grant_type": "password",
            "username": username,
            "password": password
        ]
        request.httpBody = formBody(bodyParams)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.noData
        }

        guard httpResponse.statusCode == 200 else {
            if httpResponse.statusCode == 400 || httpResponse.statusCode == 401 {
                throw APIError.unauthorized
            }
            throw APIError.serverError(httpResponse.statusCode)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              let refreshToken = json["refresh_token"] as? String else {
            throw APIError.decodingError(
                NSError(domain: "BakiClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Nelze přečíst tokeny"])
            )
        }

        resetSession()
        APICache.shared.clearAll()
        CredentialStorage.baseURL = base
        CredentialStorage.username = username
        CredentialStorage.bearer = accessToken
        CredentialStorage.refreshToken = refreshToken
        storeTokenExpiry(from: json)
    }

    private func storeTokenExpiry(from json: [String: Any]) {
        if let expiresIn = json["expires_in"] as? TimeInterval, expiresIn > 0 {
            CredentialStorage.tokenExpiresAt = Date(timeIntervalSinceNow: expiresIn)
        } else if let expiresInInt = json["expires_in"] as? Int, expiresInInt > 0 {
            CredentialStorage.tokenExpiresAt = Date(timeIntervalSinceNow: TimeInterval(expiresInInt))
        }
    }

    private(set) var sessionGeneration: Int = 0
    private var refreshTask: Task<Bool, Never>?

    func resetSession() {
        sessionGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Proactively refreshes the access token if it is missing or close to expiring,
    /// avoiding multiple concurrent 401 retries during background checks.
    func ensureFreshSession() async {
        guard CredentialStorage.hasValidSession else { return }
        let needsRefresh: Bool
        if CredentialStorage.bearer.isEmpty {
            needsRefresh = true
        } else if let expiresAt = CredentialStorage.tokenExpiresAt {
            needsRefresh = expiresAt.timeIntervalSinceNow < 90
        } else {
            needsRefresh = false
        }
        if needsRefresh {
            _ = await refreshSession()
        }
    }

    func refreshSession(failingToken: String? = nil) async -> Bool {
        if Task.isCancelled { return false }
        if let refreshTask {
            return await refreshTask.value
        }
        if let failingToken, !CredentialStorage.bearer.isEmpty, CredentialStorage.bearer != failingToken {
            return true
        }
        let generation = sessionGeneration
        let task = Task { await performRefresh(generation: generation) }
        refreshTask = task
        defer {
            if refreshTask == task {
                refreshTask = nil
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performRefresh(generation: Int) async -> Bool {
        let base = CredentialStorage.baseURL
        let refreshToken = CredentialStorage.refreshToken
        guard !base.isEmpty, !refreshToken.isEmpty,
              let url = URL(string: base + "/api/login") else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")

        let bodyParams = [
            "client_id": "ANDR",
            "grant_type": "refresh_token",
            "refresh_token": refreshToken
        ]
        request.httpBody = formBody(bodyParams)

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled, sessionGeneration == generation else {
                return false
            }
            guard let http = response as? HTTPURLResponse else {
                return false
            }
            if http.statusCode == 400 || http.statusCode == 401 {
                CredentialStorage.signOut()
                return false
            }
            guard http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newAccess = json["access_token"] as? String else {
                return false
            }

            CredentialStorage.bearer = newAccess
            if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
                CredentialStorage.refreshToken = newRefresh
            }
            storeTokenExpiry(from: json)
            return true
        } catch {
            return false
        }
    }

    private static let mondayFirstCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        return cal
    }()

    private func timetableCacheKey(for date: Date) -> String {
        let weekStart = Self.mondayFirstCalendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        return "timetable_\(BakiDate.string(from: weekStart))"
    }

    func cachedTimetable(for date: Date = Date()) -> TimetableResponse? {
        guard CredentialStorage.hasValidSession else { return nil }
        let key = timetableCacheKey(for: date)
        if let data = APICache.shared.data(forKey: key),
           let decoded = try? JSONDecoder().decode(TimetableResponse.self, from: data) {
            return decoded
        }
        if let week = Self.mondayFirstCalendar.dateInterval(of: .weekOfYear, for: date),
           let cached = CredentialStorage.cachedTimetable,
           cached.days.contains(where: { BakiDate.parse($0.date).map(week.contains) == true }) {
            return cached
        }
        return nil
    }

    func fetchTimetable(
        date: Date? = nil,
        updatesCache: Bool = true,
        recordSnapshot: Bool = true,
        timeout: TimeInterval? = nil,
        fallbackToCache: Bool = true
    ) async throws -> TimetableResponse {
        let targetDate = date ?? Date()
        let dateStr = BakiDate.string(from: targetDate)
        let path = "/api/3/timetable/actual?date=\(dateStr)"
        let (data, fromCache) = try await fetchCachedData(
            path: path,
            method: "GET",
            cacheKey: timetableCacheKey(for: targetDate),
            timeout: timeout,
            fallbackToCache: fallbackToCache
        )

        let response = try JSONDecoder().decode(TimetableResponse.self, from: data)

        if updatesCache && !fromCache {
            CredentialStorage.cacheTimetable(data)
            WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
        }

        #if os(iOS)
        if recordSnapshot && !fromCache {
            NotificationService.shared.recordTimetable(response)
        }
        #endif

        return response
    }

    func cachedMarks() -> MarksResponse? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "marks") else { return nil }
        return try? JSONDecoder().decode(MarksResponse.self, from: data)
    }

    func fetchMarks(
        recordSnapshot: Bool = true,
        timeout: TimeInterval? = nil,
        fallbackToCache: Bool = true
    ) async throws -> MarksResponse {
        let (data, fromCache) = try await fetchCachedData(
            path: "/api/3/marks",
            method: "GET",
            cacheKey: "marks",
            timeout: timeout,
            fallbackToCache: fallbackToCache
        )
        let response = try JSONDecoder().decode(MarksResponse.self, from: data)
        #if os(iOS)
        if recordSnapshot && !fromCache {
            NotificationService.shared.recordMarks(response)
        }
        #endif
        return response
    }

    func cachedFinalMarks() -> [CertificateTerm]? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "marks_final") else { return nil }
        return try? JSONDecoder().decode(FinalMarksResponse.self, from: data).certificateTerms
    }

    func fetchFinalMarks(fallbackToCache: Bool = true) async throws -> [CertificateTerm] {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/marks/final",
            method: "GET",
            cacheKey: "marks_final",
            fallbackToCache: fallbackToCache
        )
        return try JSONDecoder().decode(FinalMarksResponse.self, from: data).certificateTerms
    }

    private func decodeSubjects(from data: Data) throws -> [SubjectInfo] {
        let raw = try JSONDecoder().decode(SubjectsResponse.self, from: data).subjects
        var seen: [String: SubjectInfo] = [:]
        var order: [String] = []
        for item in raw where !item.subjectID.isEmpty {
            if let existing = seen[item.subjectID] {
                if let newTeacher = item.teacherName?.trimmingCharacters(in: .whitespacesAndNewlines), !newTeacher.isEmpty {
                    let existingTeacher = existing.teacherName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let mergedTeacher: String
                    if existingTeacher.isEmpty {
                        mergedTeacher = newTeacher
                    } else if !existingTeacher.localizedCaseInsensitiveContains(newTeacher) {
                        mergedTeacher = "\(existingTeacher), \(newTeacher)"
                    } else {
                        mergedTeacher = existingTeacher
                    }
                    if mergedTeacher != existing.teacherName {
                        seen[item.subjectID] = SubjectInfo(
                            subjectID: existing.subjectID,
                            subjectName: existing.subjectName,
                            subjectAbbrev: existing.subjectAbbrev,
                            teacherName: mergedTeacher
                        )
                    }
                }
            } else {
                seen[item.subjectID] = item
                order.append(item.subjectID)
            }
        }
        return order.compactMap { seen[$0] }
    }

    func cachedSubjects() -> [SubjectInfo]? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "subjects") else { return nil }
        return try? decodeSubjects(from: data)
    }

    func fetchSubjects(fallbackToCache: Bool = true) async throws -> [SubjectInfo] {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/subjects",
            method: "GET",
            cacheKey: "subjects",
            fallbackToCache: fallbackToCache
        )
        return try decodeSubjects(from: data)
    }

    func cachedSubjectThemes(subjectId: String) -> SubjectThemesResponse? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "subject_themes_\(subjectId)") else { return nil }
        return try? JSONDecoder().decode(SubjectThemesResponse.self, from: data)
    }

    func fetchSubjectThemes(subjectId: String, fallbackToCache: Bool = true) async throws -> SubjectThemesResponse {
        let encodedId = subjectId.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? subjectId
        let (data, _) = try await fetchCachedData(
            path: "/api/3/subjects/themes/\(encodedId)",
            method: "GET",
            cacheKey: "subject_themes_\(subjectId)",
            fallbackToCache: fallbackToCache
        )
        return try JSONDecoder().decode(SubjectThemesResponse.self, from: data)
    }

    enum MessageType: String {
        case received = "received"
        case noticeboard = "noticeboard"
    }

    private func decodeMessages(from data: Data) throws -> [KomensMessage] {
        let response = try JSONDecoder().decode(KomensResponse.self, from: data)
        let messages = response.messages ?? []
        return messages
            .map { ($0, $0.parsedDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    func cachedMessages(type: MessageType) -> [KomensMessage]? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "messages_\(type.rawValue)") else { return nil }
        return try? decodeMessages(from: data)
    }

    func fetchMessages(
        type: MessageType,
        recordSnapshot: Bool = true,
        timeout: TimeInterval? = nil,
        fallbackToCache: Bool = true
    ) async throws -> [KomensMessage] {
        let path = "/api/3/komens/messages/\(type.rawValue)"
        let (data, fromCache) = try await fetchCachedData(
            path: path,
            method: "POST",
            cacheKey: "messages_\(type.rawValue)",
            timeout: timeout,
            fallbackToCache: fallbackToCache
        )
        let sorted = try decodeMessages(from: data)

        #if os(iOS)
        if recordSnapshot && !fromCache {
            NotificationService.shared.recordMessages(sorted, type: type)
        }
        #endif

        if type == .received {
            NotificationCenter.default.post(
                name: .bakiKomensUnreadCountDidChange,
                object: nil,
                userInfo: ["count": sorted.filter(\.isUnread).count]
            )
        }

        return sorted
    }

    func cachedUser() -> UserInfo? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "user") else { return nil }
        return try? JSONDecoder().decode(UserInfo.self, from: data)
    }

    func fetchUser(fallbackToCache: Bool = true) async throws -> UserInfo {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/user",
            method: "GET",
            cacheKey: "user",
            fallbackToCache: fallbackToCache
        )
        return try JSONDecoder().decode(UserInfo.self, from: data)
    }

    func cachedAbsence() -> AbsenceResponse? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "absence") else { return nil }
        return try? JSONDecoder().decode(AbsenceResponse.self, from: data)
    }

    func fetchAbsence(fallbackToCache: Bool = true) async throws -> AbsenceResponse {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/absence/student",
            method: "GET",
            cacheKey: "absence",
            fallbackToCache: fallbackToCache
        )
        return try JSONDecoder().decode(AbsenceResponse.self, from: data)
    }

    func cachedHomeworks() -> [Homework]? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "homeworks") else { return nil }
        return try? JSONDecoder().decode(HomeworksResponse.self, from: data).homeworks ?? []
    }

    func fetchHomeworks(from: Date, to: Date, fallbackToCache: Bool = true) async throws -> [Homework] {
        let path = "/api/3/homeworks?from=\(BakiDate.string(from: from))&to=\(BakiDate.string(from: to))"
        let (data, _) = try await fetchCachedData(
            path: path,
            method: "GET",
            cacheKey: "homeworks",
            fallbackToCache: fallbackToCache
        )
        return try JSONDecoder().decode(HomeworksResponse.self, from: data).homeworks ?? []
    }

    func setHomeworkDone(_ homework: Homework, done: Bool) async throws {
        let encodedId = homework.id.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? homework.id
        _ = try await performAuthorizedRequest(
            path: "/api/3/homeworks/\(encodedId)/student-done/\(done ? "true" : "false")",
            method: "PUT"
        )
    }

    func cachedMessageTypes() -> KomensMessageTypesResponse? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "komens_message_types") else { return nil }
        return try? JSONDecoder().decode(KomensMessageTypesResponse.self, from: data)
    }

    func fetchMessageTypes(fallbackToCache: Bool = true) async throws -> KomensMessageTypesResponse {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/komens/message-types",
            method: "GET",
            cacheKey: "komens_message_types",
            fallbackToCache: fallbackToCache
        )
        return try JSONDecoder().decode(KomensMessageTypesResponse.self, from: data)
    }

    func sendMessage(_ message: NewKomensMessage) async throws {
        let body = try JSONEncoder().encode(message)
        _ = try await performAuthorizedRequest(
            path: "/api/3/komens/message",
            method: "POST",
            body: body,
            contentType: "application/json; charset=utf-8"
        )
    }

    func markMessageAsRead(_ message: KomensMessage) async throws {
        let encodedId = message.id.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? message.id
        _ = try await performAuthorizedRequest(path: "/api/3/komens/message/\(encodedId)/mark-as-read", method: "PUT")
    }

    func downloadAttachment(_ attachment: KomensAttachment) async throws -> URL {
        let encodedId = attachment.id.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? attachment.id
        let folderName = encodedId.replacingOccurrences(of: "%", with: "_")
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Attachments", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let rawName = attachment.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var sanitized = URL(fileURLWithPath: rawName).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitized.isEmpty || sanitized == "." || sanitized == ".." {
            sanitized = "Příloha"
        }
        let fileURL = folder.appendingPathComponent(sanitized)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            return fileURL
        }

        let data = try await performAuthorizedRequest(path: "/api/3/komens/attachment/\(encodedId)", method: "GET")
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private func fetchCachedData(
        path: String,
        method: String,
        cacheKey: String,
        timeout: TimeInterval? = nil,
        fallbackToCache: Bool
    ) async throws -> (data: Data, fromCache: Bool) {
        let generation = sessionGeneration
        do {
            let data = try await performAuthorizedRequest(path: path, method: method, timeout: timeout)
            guard sessionGeneration == generation, CredentialStorage.hasValidSession else {
                throw CancellationError()
            }
            APICache.shared.store(data, forKey: cacheKey)
            return (data, false)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw urlError
        } catch APIError.unauthorized {
            throw APIError.unauthorized
        } catch {
            if fallbackToCache,
               sessionGeneration == generation,
               CredentialStorage.hasValidSession,
               let cached = APICache.shared.data(forKey: cacheKey) {
                return (cached, true)
            }
            throw error
        }
    }

    private func performAuthorizedRequest(
        path: String,
        method: String,
        body: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        let generation = sessionGeneration
        let base = CredentialStorage.baseURL
        guard !base.isEmpty,
              let parsedBase = URL(string: base),
              let scheme = parsedBase.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              !(parsedBase.host?.isEmpty ?? true),
              let url = URL(string: base + path) else {
            throw APIError.invalidURL
        }

        func makeRequest(bearer: String) -> URLRequest {
            var request = URLRequest(url: url)
            request.httpMethod = method
            if let timeout {
                request.timeoutInterval = timeout
            }
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
            if let contentType {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            request.httpBody = body
            return request
        }

        let initialBearer = CredentialStorage.bearer
        let (data, response) = try await session.data(for: makeRequest(bearer: initialBearer))
        guard sessionGeneration == generation else {
            throw CancellationError()
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            let refreshed = await refreshSession(failingToken: initialBearer)
            guard sessionGeneration == generation else {
                throw CancellationError()
            }
            guard refreshed else {
                throw APIError.unauthorized
            }
            let (retryData, retryResponse) = try await session.data(for: makeRequest(bearer: CredentialStorage.bearer))
            guard sessionGeneration == generation else {
                throw CancellationError()
            }
            return try validated(retryData, retryResponse)
        }

        return try validated(data, response)
    }

    private func validated(_ data: Data, _ response: URLResponse) throws -> Data {
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw APIError.unauthorized }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.serverError(http.statusCode)
            }
        }
        return data
    }

    private static let formAllowedCharacters: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    private func formBody(_ params: [String: String]) -> Data? {
        let allowed = Self.formAllowedCharacters
        let string = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return string.data(using: .utf8)
    }
}

enum BakiDate {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoStandard: ISO8601DateFormatter = ISO8601DateFormatter()

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let czechDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "d. M. yyyy"
        return f
    }()

    private static let czechDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "d. M. yyyy HH:mm"
        return f
    }()

    private static let czechWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "EEEE"
        return f
    }()

    static func parse(_ dateString: String?) -> Date? {
        guard let s = dateString, !s.isEmpty else { return nil }
        if let d = isoFractional.date(from: s) { return d }
        if let d = isoStandard.date(from: s) { return d }
        if let part = s.split(separator: "T").first, part.count == 10 {
            return dayFormatter.date(from: String(part))
        }
        return nil
    }

    static func string(from date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    static func formatCzechDate(_ dateString: String) -> String {
        guard let date = parse(dateString) else { return dateString }
        return czechDateFormatter.string(from: date)
    }

    static func formatDisplayDate(_ dateString: String) -> String {
        guard let date = parse(dateString) else { return dateString }
        let cal = Calendar.current
        let hasTime = cal.component(.hour, from: date) != 0 || cal.component(.minute, from: date) != 0
        return (hasTime ? czechDateTimeFormatter : czechDateFormatter).string(from: date)
    }

    static func weekdayName(dayOfWeek: Int, date: Date?) -> String {
        if let date {
            return czechWeekdayFormatter.string(from: date).capitalized
        }
        let fallback = [1: "Pondělí", 2: "Úterý", 3: "Středa", 4: "Čtvrtek", 5: "Pátek", 6: "Sobota", 7: "Neděle"]
        return fallback[dayOfWeek] ?? ""
    }
}

struct SkeletonPulseModifier: ViewModifier {
    @State private var isPulsing = false

    func body(content: Content) -> some View {
        content
            .redacted(reason: .placeholder)
            .opacity(isPulsing ? 0.45 : 0.95)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}

extension View {
    func skeletonPulse() -> some View {
        modifier(SkeletonPulseModifier())
    }
}

#if os(iOS)
@MainActor
final class PhoneLinkManager: NSObject, WCSessionDelegate {
    static let shared = PhoneLinkManager()

    override init() {
        super.init()
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleIncomingPayload(message)
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        handleIncomingPayload(message)
        replyHandler([:])
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handleIncomingPayload(userInfo)
    }

    nonisolated private func handleIncomingPayload(_ payload: [String: Any]) {
        guard payload["action"] as? String == "openURL",
              let raw = payload["url"] as? String,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        Task { @MainActor in
            UIApplication.shared.open(url)
        }
    }
}
#endif

extension String {
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }

    func linkified() -> AttributedString {
        var attributed = AttributedString(self)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return attributed
        }
        let range = NSRange(startIndex..., in: self)
        for match in detector.matches(in: self, range: range) {
            guard let url = match.url,
                  let stringRange = Range(match.range, in: self),
                  let attributedRange = Range(stringRange, in: attributed) else { continue }
            attributed[attributedRange].link = url
        }
        return attributed
    }
}

extension Bundle {
    var appVersionString: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }
}

extension ContainerValues {
    @Entry var plainGroupedRow: Bool = false
}

extension View {
    /// Marks a row that draws its own cards, so macOS GroupedList doesn't wrap it in a glass card.
    func plainGroupedRow() -> some View {
        containerValue(\.plainGroupedRow, true)
    }
}

/// Inset grouped List on iOS. On macOS every Section becomes one Liquid Glass card with uniform
/// padding, built by hand because a Form/List there applies its own uneven row insets.
struct GroupedList<Content: View>: View {
    @ViewBuilder let content: Content

    #if os(macOS)
    private static var padding: CGFloat { 20 }
    #endif

    var body: some View {
        #if os(macOS)
        ScrollView {
            VStack(spacing: 20) {
                Group(sections: content) { sections in
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            if !section.header.isEmpty {
                                section.header
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 6)
                            }

                            Group(subviews: section.content) { rows in
                                let stack = VStack(alignment: .leading, spacing: 12) {
                                    ForEach(rows.indices, id: \.self) { index in
                                        // Plain style stops NavigationLink/Button rows drawing a grey bordered box.
                                        rows[index]
                                            .buttonStyle(.plain)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(.rect)
                                        if index < rows.count - 1 {
                                            Divider()
                                        }
                                    }
                                }

                                // A section that draws its own cards opts out of the outer glass card.
                                if rows.count == 1, rows[0].containerValues.plainGroupedRow {
                                    stack
                                } else {
                                    stack
                                        .padding(Self.padding)
                                        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
                                }
                            }

                            if !section.footer.isEmpty {
                                section.footer
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                            }
                        }
                    }
                }
            }
            .padding(Self.padding)
        }
        #else
        List { content }
        #endif
    }
}

#if os(macOS)
import AppKit

// macOS shims for iOS-only SwiftUI/UIKit APIs used by the shared screens.
extension ToolbarItemPlacement {
    static var topBarTrailing: ToolbarItemPlacement { .automatic }
}

enum TitleDisplayModeShim {
    case automatic, inline, large
}

enum AutocapitalizationShim {
    case never, words, sentences, characters
}

extension View {
    func navigationBarTitleDisplayMode(_ mode: TitleDisplayModeShim) -> some View {
        toolbarTitleDisplayMode(mode == .inline ? .inline : .automatic)
    }
    func textInputAutocapitalization(_ style: AutocapitalizationShim?) -> some View { self }

    /// GroupedList is already a grouped Form on macOS.
    func groupedList() -> some View { self }

    /// Liquid Glass card on macOS.
    func cardBackground(grouped: Bool = false) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: 14, style: .continuous))
    }
}
#else
extension View {
    func groupedList() -> some View {
        listStyle(.insetGrouped)
    }

    /// System secondary background card on iOS.
    func cardBackground(grouped: Bool = false) -> some View {
        background(
            Color(grouped ? UIColor.secondarySystemGroupedBackground : UIColor.secondarySystemBackground),
            in: .rect(cornerRadius: 14, style: .continuous)
        )
    }
}
#endif

