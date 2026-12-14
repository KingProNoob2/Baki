import Foundation
import WatchConnectivity
import WidgetKit
import KeychainSwift

extension Notification.Name {
    static let bakiDidSignIn = Notification.Name("bakiDidSignIn")
    static let bakiDidSignOut = Notification.Name("bakiDidSignOut")
    /// Asks `RootView` to open the account whose ID is the notification's object.
    static let bakiOpenAccount = Notification.Name("bakiOpenAccount")
    /// Asks `RootView` for the sign-in screen, to add an account.
    static let bakiAddAccount = Notification.Name("bakiAddAccount")
    /// Tells `RootView` that accounts came over from the iPhone, so it leaves sign-in for them.
    static let bakiAccountsImported = Notification.Name("bakiAccountsImported")
    /// Names or colours of accounts changed, after the iPhone sent its own.
    static let bakiAccountsChanged = Notification.Name("bakiAccountsChanged")
}

/// The open account's login (see `AccountStore` and `AccountCredentials`), plus raw storage helpers.
struct CredentialStorage {
    static let appGroupId = "group.com.kpn2.baki"
    static let widgetKind = "BakiTimetableWidget"
    private static let defaults = UserDefaults(suiteName: appGroupId)
    private static let keychain = KeychainSwift()

    static var active: AccountCredentials? {
        AccountStore.activeAccountID.map(AccountCredentials.init)
    }

    static var baseURL: String { AccountStore.activeAccount?.baseURL ?? "" }

    static var bearer: String {
        get { active?.bearer ?? "" }
        set { active?.bearer = newValue }
    }

    static var refreshToken: String {
        get { active?.refreshToken ?? "" }
        set { active?.refreshToken = newValue }
    }

    static var tokenExpiresAt: Date? {
        get { active?.tokenExpiresAt }
        set { active?.tokenExpiresAt = newValue }
    }

    static var hasValidSession: Bool { active?.hasValidSession ?? false }

    static var cachedTimetable: TimetableResponse? { active?.cachedTimetable }

    static func cacheTimetable(_ data: Data) {
        active?.cacheTimetable(data)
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

    static func remove(_ key: String) {
        defaults?.removeObject(forKey: key)
        keychain.delete(key)
    }

    /// Forgets the open account: its tokens, cached data and its place in the list.
    static func signOut() {
        if let id = AccountStore.activeAccountID {
            signOut(accountID: id)
        }
    }

    /// Forgets the account. If it was the open one, no account is open afterwards and `RootView` picks
    /// what to show next.
    static func signOut(accountID id: String) {
        let wasActive = id == AccountStore.activeAccountID
        if wasActive {
            BakiClient.shared.resetSession()
        }
        AccountCredentials(accountID: id).clear()
        APICache.removeAll(forAccount: id)
        AccountStore.remove(id: id)
        if wasActive {
            NotificationCenter.default.post(name: .bakiDidSignOut, object: nil)
        }
    }

    /// The school rejected the saved login: drops the tokens but keeps the account (and any complication
    /// set to it), marked so the next sign-in fills it in again.
    static func expireSession() {
        guard let id = AccountStore.activeAccountID else { return }
        BakiClient.shared.resetSession()
        AccountCredentials(accountID: id).clearTokens()
        AccountStore.update(id) { $0.needsSignIn = true }
        NotificationCenter.default.post(name: .bakiDidSignOut, object: nil)
    }

    /// Before several accounts, the watch kept one login under plain keys and no username. Moves it to
    /// an account (whose ID then can't match the phone's) and returns it; nil if there was none.
    static func migrateLegacyAccount() -> Account? {
        let base = get("baseURL")
        let bearer = get("bearer")
        let refresh = get("refreshToken")
        defer {
            for key in ["baseURL", "bearer", "refreshToken"] { remove(key) }
            defaults?.removeObject(forKey: "tokenExpiresAt")
            defaults?.removeObject(forKey: "cachedTimetable")
        }
        guard !base.isEmpty, !bearer.isEmpty || !refresh.isEmpty else { return nil }
        let account = Account(id: Account.makeID(baseURL: base, username: ""), baseURL: base, username: "")
        let credentials = AccountCredentials(accountID: account.id)
        credentials.bearer = bearer
        credentials.refreshToken = refresh
        let expiry = defaults?.double(forKey: "tokenExpiresAt") ?? 0
        if expiry > 0 {
            credentials.tokenExpiresAt = Date(timeIntervalSince1970: expiry)
        }
        if let timetable = defaults?.data(forKey: "cachedTimetable") {
            credentials.cacheTimetable(timetable)
        }
        APICache.adoptLegacyFiles(intoAccount: account.id)
        return account
    }
}

/// Each account's downloaded responses, in its own folder under Caches/BakiAPICache.
@MainActor
final class APICache {
    private static var caches: [String: APICache] = [:]
    private static let noAccount = APICache(directory: nil)

    /// The open account's cache.
    static var shared: APICache {
        AccountStore.activeAccountID.map(forAccount) ?? noAccount
    }

    static func forAccount(_ id: String) -> APICache {
        if let cache = caches[id] { return cache }
        let cache = APICache(directory: rootDirectory?.appendingPathComponent(id, isDirectory: true))
        caches[id] = cache
        return cache
    }

    static func removeAll(forAccount id: String) {
        forAccount(id).clearAll()
        caches[id] = nil
    }

    private static var rootDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BakiAPICache", isDirectory: true)
    }

    /// Moves the files of the single cache kept before several accounts into the account's folder.
    static func adoptLegacyFiles(intoAccount id: String) {
        let fm = FileManager.default
        guard let root = rootDirectory,
              let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        let target = root.appendingPathComponent(id, isDirectory: true)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        for file in files where file.pathExtension == "json" {
            try? fm.moveItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))
        }
    }

    private var memory: [String: Data] = [:]
    private let directory: URL?

    private init(directory: URL?) {
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        self.directory = directory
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

        guard let request = tokenRequest(base: base, params: [
            "grant_type": "password",
            "username": username,
            "password": password
        ]) else {
            throw APIError.invalidURL
        }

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

        let id = Account.makeID(baseURL: base, username: username)
        AccountStore.save(Account(id: id, baseURL: base, username: username))
        AccountStore.setActive(id)
        // The login kept from before several accounts had no username; this sign-in replaces it.
        for old in AccountStore.accounts where old.id != id && old.username.isEmpty
            && old.baseURL.lowercased() == base.lowercased() {
            AccountCredentials(accountID: old.id).clear()
            APICache.removeAll(forAccount: old.id)
            AccountStore.remove(id: old.id)
        }
        resetSession()
        let credentials = AccountCredentials(accountID: id)
        credentials.bearer = accessToken
        credentials.refreshToken = refreshToken
        storeTokenExpiry(from: json)
        Task { await refreshProfile() }
    }

    /// Saves the student's name onto the open account, for telling accounts apart (also in the
    /// complication's setup). Done after signing in and for accounts that don't have it yet.
    func refreshProfile() async {
        guard let id = AccountStore.activeAccountID,
              let data = try? await performAuthorizedRequest(path: "/api/3/user", method: "GET"),
              AccountStore.activeAccountID == id,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let name = (json["FullName"] as? String)?.nonBlank
        let type = Account.userTypeLabel((json["UserTypeText"] as? String)?.nonBlank ?? json["UserType"] as? String)
        AccountStore.update(id) { account in
            account.displayName = name ?? account.displayName
            account.userType = type ?? account.userType
        }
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
        let refreshToken = CredentialStorage.refreshToken
        guard !refreshToken.isEmpty,
              let request = tokenRequest(base: CredentialStorage.baseURL, params: [
                  "grant_type": "refresh_token",
                  "refresh_token": refreshToken
              ]) else {
            return false
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled, sessionGeneration == generation else {
                return false
            }
            guard let http = response as? HTTPURLResponse else {
                return false
            }
            if http.statusCode == 400 || http.statusCode == 401 {
                // Another process (the widget) may have rotated the refresh token meanwhile.
                let latestRefresh = CredentialStorage.refreshToken
                if !latestRefresh.isEmpty && latestRefresh != refreshToken {
                    return !CredentialStorage.bearer.isEmpty
                }
                CredentialStorage.expireSession()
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

    private func timetableCacheKey(for date: Date) -> String {
        let weekStart = BakiDate.mondayFirstCalendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        return "timetable_\(BakiDate.string(from: weekStart))"
    }

    /// The cached timetable for the week containing `date`: its own cache entry, else the shared copy
    /// kept for the complication if that happens to be the same week.
    func cachedTimetable(for date: Date = Date()) -> TimetableResponse? {
        cachedTimetableWeek(for: date) ?? sharedTimetable(ifCovering: date, shared: CredentialStorage.cachedTimetable)
    }

    /// Only the week's own cache entry, without the shared-copy fallback.
    func cachedTimetableWeek(for date: Date) -> TimetableResponse? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: timetableCacheKey(for: date)) else { return nil }
        return try? JSONDecoder().decode(TimetableResponse.self, from: data)
    }

    /// `shared` if the user is signed in and it covers the week containing `date`.
    func sharedTimetable(ifCovering date: Date, shared: TimetableResponse?) -> TimetableResponse? {
        guard CredentialStorage.hasValidSession,
              let shared,
              let week = BakiDate.mondayFirstCalendar.dateInterval(of: .weekOfYear, for: date),
              shared.days.contains(where: { guard let d = BakiDate.parse($0.date) else { return false }; return d >= week.start && d < week.end })
        else { return nil }
        return shared
    }

    func fetchTimetable(date: Date? = nil, updatesCache: Bool = true) async throws -> TimetableResponse {
        let targetDate = date ?? Date()
        let (data, fromCache) = try await fetchCachedData(
            path: "/api/3/timetable/actual?date=\(BakiDate.string(from: targetDate))",
            method: "GET",
            cacheKey: timetableCacheKey(for: targetDate)
        )

        let response = try JSONDecoder().decode(TimetableResponse.self, from: data)

        if updatesCache && !fromCache {
            CredentialStorage.cacheTimetable(data)
            WidgetCenter.shared.reloadTimelines(ofKind: CredentialStorage.widgetKind)
        }

        return response
    }

    func cachedMarks() -> MarksResponse? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "marks") else { return nil }
        return try? JSONDecoder().decode(MarksResponse.self, from: data)
    }

    func fetchMarks() async throws -> MarksResponse {
        let (data, _) = try await fetchCachedData(path: "/api/3/marks", method: "GET", cacheKey: "marks")
        return try JSONDecoder().decode(MarksResponse.self, from: data)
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

    func fetchMessages(type: MessageType) async throws -> [KomensMessage] {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/komens/messages/\(type.rawValue)",
            method: "POST",
            cacheKey: "messages_\(type.rawValue)"
        )
        return try decodeMessages(from: data)
    }

    func cachedHomeworks() -> [Homework]? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "homeworks") else { return nil }
        return try? JSONDecoder().decode(HomeworksResponse.self, from: data).homeworks ?? []
    }

    func fetchHomeworks(from: Date, to: Date) async throws -> [Homework] {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/homeworks?from=\(BakiDate.string(from: from))&to=\(BakiDate.string(from: to))",
            method: "GET",
            cacheKey: "homeworks"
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

    func markMessageAsRead(_ message: KomensMessage) async throws {
        let encodedId = message.id.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? message.id
        _ = try await performAuthorizedRequest(path: "/api/3/komens/message/\(encodedId)/mark-as-read", method: "PUT")
    }

    /// Fetches `path` and caches the response. When the request fails (other than by cancellation
    /// or an expired login) the last cached response is returned instead, flagged `fromCache`.
    private func fetchCachedData(path: String, method: String, cacheKey: String) async throws -> (data: Data, fromCache: Bool) {
        let generation = sessionGeneration
        do {
            let data = try await performAuthorizedRequest(path: path, method: method)
            APICache.shared.store(data, forKey: cacheKey)
            return (data, false)
        } catch {
            let isUnauthorized = if case APIError.unauthorized = error { true } else { false }
            if !error.isCancellation, !isUnauthorized,
               sessionGeneration == generation,
               CredentialStorage.hasValidSession,
               let cached = APICache.shared.data(forKey: cacheKey) {
                return (cached, true)
            }
            throw error
        }
    }

    /// Sends an authorized request; on 401 refreshes the token once and retries.
    /// Throws `CancellationError` when the session changed (sign-out/sign-in) meanwhile.
    private func performAuthorizedRequest(path: String, method: String) async throws -> Data {
        let generation = sessionGeneration
        let base = CredentialStorage.baseURL
        guard Self.isValidBaseURL(base), let url = URL(string: base + path) else {
            throw APIError.invalidURL
        }

        func send() async throws -> (bearer: String, data: Data, response: URLResponse) {
            let bearer = CredentialStorage.bearer
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
            let (data, response) = try await session.data(for: request)
            guard sessionGeneration == generation else { throw CancellationError() }
            return (bearer, data, response)
        }

        let first = try await send()
        guard (first.response as? HTTPURLResponse)?.statusCode == 401 else {
            return try validated(first.data, first.response)
        }
        let refreshed = await refreshSession(failingToken: first.bearer)
        guard sessionGeneration == generation else { throw CancellationError() }
        guard refreshed else { throw APIError.unauthorized }
        let retry = try await send()
        return try validated(retry.data, retry.response)
    }

    /// True for an http(s) URL with a host.
    private static func isValidBaseURL(_ base: String) -> Bool {
        guard let url = URL(string: base), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && !(url.host?.isEmpty ?? true)
    }

    /// POST /api/login with the given grant parameters (password login or token refresh).
    private func tokenRequest(base: String, params: [String: String]) -> URLRequest? {
        guard Self.isValidBaseURL(base), let url = URL(string: base + "/api/login") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.httpBody = formBody(params.merging(["client_id": "ANDR"]) { current, _ in current })
        return request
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
    static let mondayFirstCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }()

    /// The date the timetable is shown for: today, or the coming Monday on weekends.
    static func timetableAnchorDate(now: Date = Date()) -> Date {
        let weekday = Calendar.current.component(.weekday, from: now) // 1 = Sunday, 7 = Saturday
        let daysAhead = weekday == 7 ? 2 : (weekday == 1 ? 1 : 0)
        return Calendar.current.date(byAdding: .day, value: daysAhead, to: now) ?? now
    }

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

    static func weekdayName(for date: Date) -> String {
        czechWeekdayFormatter.string(from: date).capitalized
    }
}

@MainActor
final class PhoneLinkManager: NSObject, WCSessionDelegate {
    static let shared = PhoneLinkManager()

    private var currentActivity: NSUserActivity?
    private var pendingPayload: [String: String]?
    /// The request for the phone's accounts that is waiting for its answer, and which one it is.
    private var accountsContinuation: CheckedContinuation<[[String: String]], Error>?
    private var accountsRequest = 0

    override init() {
        super.init()
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    func openOnPhone(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return
        }

        stopHandoff()

        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = url
        activity.title = url.host ?? url.absoluteString
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPublicIndexing = false
        activity.becomeCurrent()
        self.currentActivity = activity

        guard WCSession.isSupported() else { return }
        let payload = ["action": "openURL", "url": url.absoluteString]
        if WCSession.default.activationState == .activated {
            pendingPayload = nil
            send(payload)
        } else {
            pendingPayload = payload
            WCSession.default.activate()
        }
    }

    private func flushPendingPayload() {
        guard let payload = pendingPayload else { return }
        pendingPayload = nil
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        send(payload)
    }

    /// Sends live when the phone is reachable, otherwise (or if that fails) queues it as user info.
    private func send(_ payload: [String: String]) {
        let session = WCSession.default
        let message: [String: Any] = payload
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { [weak session] _ in
                session?.transferUserInfo(message)
            }
        } else {
            session.transferUserInfo(message)
        }
    }

    func stopHandoff() {
        currentActivity?.resignCurrent()
        currentActivity?.invalidate()
        currentActivity = nil
    }

    enum AccountsError: LocalizedError {
        /// The watch has no Baki on the iPhone to talk to.
        case notLinked
        case unreachable

        var errorDescription: String? {
            switch self {
            case .notLinked: return "Hodinky nevidí Baki na iPhonu"
            case .unreachable: return "iPhone není v dosahu"
            }
        }
    }

    /// The iPhone app's accounts: where each signs in and as whom, never a password or a token.
    func fetchPhoneAccounts() async throws -> [[String: String]] {
        guard WCSession.isSupported() else { throw AccountsError.notLinked }
        let session = WCSession.default
        if session.activationState != .activated {
            session.activate()
        }
        // Activation, and the phone showing up as reachable after it, both take a moment.
        for _ in 0..<30 where session.activationState != .activated || !session.isReachable {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard session.activationState == .activated else { throw AccountsError.unreachable }

        // An earlier request still waiting gives way to this one.
        finishAccountsRequest(accountsRequest, with: .failure(AccountsError.unreachable))
        accountsRequest += 1
        let request = accountsRequest

        return try await withCheckedThrowingContinuation { continuation in
            accountsContinuation = continuation
            session.sendMessage(["action": "accounts"], replyHandler: { reply in
                let accounts = reply["accounts"] as? [[String: String]] ?? []
                Task { @MainActor in
                    self.finishAccountsRequest(request, with: .success(accounts))
                }
            }, errorHandler: { error in
                // The system's own verdict is the one to report, not a guess made beforehand.
                let failure: Error
                switch (error as? WCError)?.code {
                case .companionAppNotInstalled, .watchAppNotInstalled: failure = AccountsError.notLinked
                case .notReachable, .deviceNotPaired: failure = AccountsError.unreachable
                default: failure = error
                }
                Task { @MainActor in
                    self.finishAccountsRequest(request, with: .failure(failure))
                }
            })
            // The system can take minutes to give up on a phone that never answers.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                self.finishAccountsRequest(request, with: .failure(AccountsError.unreachable))
            }
        }
    }

    /// Answers the waiting request once: with the phone's reply, its error, or the time limit.
    private func finishAccountsRequest(_ request: Int, with result: Result<[[String: String]], Error>) {
        guard request == accountsRequest, let continuation = accountsContinuation else { return }
        accountsContinuation = nil
        continuation.resume(with: result)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard error == nil, activationState == .activated else { return }
        // What the iPhone sent while this app wasn't running.
        let accounts = session.receivedApplicationContext["accounts"] as? [[String: String]]
        Task { @MainActor [weak self] in
            self?.flushPendingPayload()
            if let accounts { Self.takeAccounts(accounts) }
        }
    }

    /// The iPhone's accounts, sent whenever they change there.
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let accounts = applicationContext["accounts"] as? [[String: String]] else { return }
        Task { @MainActor in
            Self.takeAccounts(accounts)
        }
    }

    /// Names, kinds of login and colours follow the iPhone. Never adds an account by itself.
    private static func takeAccounts(_ items: [[String: String]]) {
        _ = AccountStore.importFromPhone(items, addsNew: false)
    }
}
