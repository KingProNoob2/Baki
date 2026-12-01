import Foundation
import SwiftUI
import WatchConnectivity
import WidgetKit
import KeychainSwift

extension Notification.Name {
    static let bakiDidSignIn = Notification.Name("bakiDidSignIn")
    static let bakiDidSignOut = Notification.Name("bakiDidSignOut")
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
        defaults?.removeObject(forKey: "cachedTimetable")
        defaults?.removeObject(forKey: "tokenExpiresAt")
        UserDefaults.standard.removeObject(forKey: "tokenExpiresAt")
        APICache.shared.clearAll()
        keychain.delete("baseURL")
        keychain.delete("bearer")
        keychain.delete("refreshToken")
        WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
    }

    static func signOut() {
        BakiClient.shared.resetSession()
        clear()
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
                let latestRefresh = CredentialStorage.refreshToken
                if !latestRefresh.isEmpty && latestRefresh != refreshToken {
                    return !CredentialStorage.bearer.isEmpty
                }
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
        fallbackToCache: Bool = true
    ) async throws -> TimetableResponse {
        let targetDate = date ?? Date()
        let dateStr = BakiDate.string(from: targetDate)
        let path = "/api/3/timetable/actual?date=\(dateStr)"
        let (data, fromCache) = try await fetchCachedData(
            path: path,
            method: "GET",
            cacheKey: timetableCacheKey(for: targetDate),
            fallbackToCache: fallbackToCache
        )

        let response = try JSONDecoder().decode(TimetableResponse.self, from: data)

        if updatesCache && !fromCache {
            CredentialStorage.cacheTimetable(data)
            WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
        }

        return response
    }

    func cachedMarks() -> MarksResponse? {
        guard CredentialStorage.hasValidSession,
              let data = APICache.shared.data(forKey: "marks") else { return nil }
        return try? JSONDecoder().decode(MarksResponse.self, from: data)
    }

    func fetchMarks(fallbackToCache: Bool = true) async throws -> MarksResponse {
        let (data, _) = try await fetchCachedData(
            path: "/api/3/marks",
            method: "GET",
            cacheKey: "marks",
            fallbackToCache: fallbackToCache
        )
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

    func fetchMessages(type: MessageType, fallbackToCache: Bool = true) async throws -> [KomensMessage] {
        let path = "/api/3/komens/messages/\(type.rawValue)"
        let (data, _) = try await fetchCachedData(
            path: path,
            method: "POST",
            cacheKey: "messages_\(type.rawValue)",
            fallbackToCache: fallbackToCache
        )
        return try decodeMessages(from: data)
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

    func markMessageAsRead(_ message: KomensMessage) async throws {
        let encodedId = message.id.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? message.id
        _ = try await performAuthorizedRequest(path: "/api/3/komens/message/\(encodedId)/mark-as-read", method: "PUT")
    }

    private func fetchCachedData(
        path: String,
        method: String,
        cacheKey: String,
        fallbackToCache: Bool
    ) async throws -> (data: Data, fromCache: Bool) {
        let generation = sessionGeneration
        do {
            let data = try await performAuthorizedRequest(path: path, method: method)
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

    private func performAuthorizedRequest(path: String, method: String) async throws -> Data {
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

        let initialBearer = CredentialStorage.bearer
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(initialBearer)", forHTTPHeaderField: "Authorization")
        request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await session.data(for: request)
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
            var retryRequest = URLRequest(url: url)
            retryRequest.httpMethod = method
            retryRequest.setValue("Bearer \(CredentialStorage.bearer)", forHTTPHeaderField: "Authorization")
            retryRequest.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
            let (retryData, retryResponse) = try await session.data(for: retryRequest)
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

    static func weekdayName(for date: Date) -> String {
        czechWeekdayFormatter.string(from: date).capitalized
    }
}

struct WatchErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
            Button("Zkusit znovu", action: retry)
                .tint(.blue)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct InfoRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption)
                    .bold()

                if let subtitle = subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct BakiHeaderModifier: ViewModifier {
    let title: String
    var blurred: Bool = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                Text(title)
                    .font(.title3)
                    .bold()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
                    .padding(.bottom, 8)
                    .background(blurred ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.clear))
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea(edges: .top)
            ._statusBarHidden(true)
    }
}

extension View {
    func bakiHeader(_ title: String, blurred: Bool = false) -> some View {
        modifier(BakiHeaderModifier(title: title, blurred: blurred))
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

@MainActor
final class PhoneLinkManager: NSObject, WCSessionDelegate {
    static let shared = PhoneLinkManager()

    private var currentActivity: NSUserActivity?
    private var pendingPayload: [String: String]?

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

        if WCSession.isSupported() {
            let session = WCSession.default
            let payload: [String: String] = [
                "action": "openURL",
                "url": url.absoluteString
            ]
            if session.activationState != .activated {
                pendingPayload = payload
                session.activate()
                return
            }
            pendingPayload = nil
            let message: [String: Any] = payload
            if session.isReachable {
                session.sendMessage(message, replyHandler: nil) { [weak session] _ in
                    session?.transferUserInfo(message)
                }
            } else {
                session.transferUserInfo(message)
            }
        }
    }

    private func flushPendingPayload() {
        guard let payload = pendingPayload else { return }
        pendingPayload = nil
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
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

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard error == nil, activationState == .activated else { return }
        Task { @MainActor [weak self] in
            self?.flushPendingPayload()
        }
    }
}
