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

/// Shared storage helpers, plus shortcuts to the open account's details for screens.
struct CredentialStorage {
    static let appGroupId = "group.com.kpn2.baki"
    private static let defaults = UserDefaults(suiteName: appGroupId)
    private static let keychain = KeychainSwift()

    /// The open account's credentials, or nil when nobody is signed in.
    static var active: AccountCredentials? {
        AccountStore.activeAccountID.map(AccountCredentials.init)
    }

    static var baseURL: String { active?.baseURL ?? "" }
    static var username: String { active?.username ?? "" }
    static var hasValidSession: Bool { active?.hasValidSession ?? false }
    static var cachedTimetable: TimetableResponse? { active?.cachedTimetable }

    static var schoolHost: String {
        let url = baseURL
        return URL(string: url)?.host() ?? url
    }

    static func get(_ key: String) -> String {
        if let val = defaults?.string(forKey: key), !val.isEmpty {
            return val
        }
        return keychain.get(key) ?? ""
    }

    /// Writes to the app-group defaults as well as the Keychain on purpose: background refreshes and
    /// notification checks run while the device is locked, when Keychain items (KeychainSwift's default
    /// accessibility) can't be read, so the tokens must also be readable from the defaults.
    static func set(_ value: String, forKey key: String) {
        defaults?.set(value, forKey: key)
        keychain.set(value, forKey: key)
    }

    static func remove(_ key: String) {
        defaults?.removeObject(forKey: key)
        keychain.delete(key)
    }

    static func signOut() {
        if let id = AccountStore.activeAccountID {
            signOut(accountID: id)
        }
    }

    /// Forgets the account: its tokens, cached data, settings, push registration and notifications.
    /// If it was the open one, afterwards no account is open.
    static func signOut(accountID: String) {
        let wasActive = accountID == AccountStore.activeAccountID
        #if os(iOS)
        // Needs the account's login and settings, so it runs before they are removed.
        PushService.shared.disconnectOnSignOut(accountID: accountID)
        #endif
        BakiClient.discard(accountID: accountID)
        AccountCredentials(accountID: accountID).clear()
        AccountDefaults.removeAll(for: accountID)
        AccountStore.remove(id: accountID)
        let attachmentsDir = FileManager.default.temporaryDirectory.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.removeItem(at: attachmentsDir)
        WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
        #if os(iOS)
        NotificationService.shared.accountRemoved(accountID)
        #endif
        if wasActive {
            NotificationCenter.default.post(name: .bakiDidSignOut, object: nil)
        }
    }

    static func signOutAll() {
        // The open account last, so the others don't briefly open in its place.
        let active = AccountStore.activeAccountID
        for account in AccountStore.accounts where account.id != active {
            signOut(accountID: account.id)
        }
        if let active {
            signOut(accountID: active)
        }
    }

    /// The school rejected the saved login: drops the tokens but keeps the account, its cached data and
    /// settings, and marks it so the user is asked for the password again.
    static func expireSession(accountID: String) {
        BakiClient.client(for: accountID).resetSession()
        AccountCredentials(accountID: accountID).clearTokens()
        AccountStore.update(accountID) { $0.needsSignIn = true }
    }

    // MARK: - Single-account data from before multiple accounts

    private enum LegacyKey {
        static let baseURL = "baseURL"
        static let username = "username"
        static let bearer = "bearer"
        static let refreshToken = "refreshToken"
        static let tokenExpiresAt = "tokenExpiresAt"
        static let cachedTimetable = "cachedTimetable"
    }

    /// Turns the login saved by older versions into an account, moves its tokens and cached data
    /// over, and deletes the old keys. Returns nil when there was no usable login.
    static func migrateLegacyAccount() -> Account? {
        let baseURL = get(LegacyKey.baseURL)
        let username = get(LegacyKey.username)
        let bearer = get(LegacyKey.bearer)
        let refreshToken = get(LegacyKey.refreshToken)
        let expiry = defaults?.double(forKey: LegacyKey.tokenExpiresAt) ?? 0
        let timetable = defaults?.data(forKey: LegacyKey.cachedTimetable)

        var migrated: Account?
        if !baseURL.isEmpty, !bearer.isEmpty || !refreshToken.isEmpty {
            let account = Account(baseURL: baseURL, username: username)
            let credentials = AccountCredentials(accountID: account.id)
            credentials.bearer = bearer
            credentials.refreshToken = refreshToken
            if expiry > 0 {
                credentials.tokenExpiresAt = Date(timeIntervalSince1970: expiry)
            }
            if let timetable {
                credentials.cacheTimetable(timetable)
            }
            APICache.adoptLegacyFiles(intoAccount: account.id)
            migrated = account
        } else {
            APICache.removeLegacyFiles()
        }

        for key in [LegacyKey.baseURL, LegacyKey.username, LegacyKey.bearer, LegacyKey.refreshToken] {
            remove(key)
        }
        defaults?.removeObject(forKey: LegacyKey.tokenExpiresAt)
        defaults?.removeObject(forKey: LegacyKey.cachedTimetable)
        UserDefaults.standard.removeObject(forKey: LegacyKey.tokenExpiresAt)
        return migrated
    }
}

/// One account's tokens and widget timetable, stored under keys prefixed with its ID.
struct AccountCredentials {
    let accountID: String

    private func key(_ name: String) -> String { "acct.\(accountID).\(name)" }
    private var defaults: UserDefaults { AccountStore.defaults }

    var baseURL: String { AccountStore.account(id: accountID)?.baseURL ?? "" }
    var username: String { AccountStore.account(id: accountID)?.username ?? "" }

    var bearer: String {
        get { CredentialStorage.get(key("bearer")) }
        nonmutating set { CredentialStorage.set(newValue, forKey: key("bearer")) }
    }

    var refreshToken: String {
        get { CredentialStorage.get(key("refreshToken")) }
        nonmutating set { CredentialStorage.set(newValue, forKey: key("refreshToken")) }
    }

    var tokenExpiresAt: Date? {
        get {
            let ts = defaults.double(forKey: key("tokenExpiresAt"))
            return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        }
        nonmutating set {
            defaults.set(newValue?.timeIntervalSince1970 ?? 0, forKey: key("tokenExpiresAt"))
        }
    }

    var hasValidSession: Bool {
        !baseURL.isEmpty && (!bearer.isEmpty || !refreshToken.isEmpty)
    }

    var cachedTimetable: TimetableResponse? {
        guard let data = defaults.data(forKey: key("cachedTimetable")) else { return nil }
        return try? JSONDecoder().decode(TimetableResponse.self, from: data)
    }

    func cacheTimetable(_ data: Data) {
        defaults.set(data, forKey: key("cachedTimetable"))
    }

    func clearTokens() {
        CredentialStorage.remove(key("bearer"))
        CredentialStorage.remove(key("refreshToken"))
        defaults.removeObject(forKey: key("tokenExpiresAt"))
    }

    func clear() {
        clearTokens()
        defaults.removeObject(forKey: key("cachedTimetable"))
        APICache.removeAll(forAccount: accountID)
    }
}

/// Raw API responses kept in memory and on disk, so screens can show the last data instantly and
/// offline. Each account has its own cache in its own folder.
@MainActor
final class APICache {
    private static var instances: [String: APICache] = [:]

    private static var rootDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BakiAPICache", isDirectory: true)
    }

    static func forAccount(_ accountID: String) -> APICache {
        if let cache = instances[accountID] { return cache }
        let cache = APICache(directory: rootDirectory?.appendingPathComponent(accountID, isDirectory: true))
        instances[accountID] = cache
        return cache
    }

    static func removeAll(forAccount accountID: String) {
        forAccount(accountID).clearAll()
        instances[accountID] = nil
    }

    /// Older versions kept one account's responses directly in the root folder.
    static func adoptLegacyFiles(intoAccount accountID: String) {
        guard let root = rootDirectory else { return }
        let target = root.appendingPathComponent(accountID, isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        for file in legacyFiles(in: root) {
            try? fm.moveItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))
        }
    }

    static func removeLegacyFiles() {
        guard let root = rootDirectory else { return }
        for file in legacyFiles(in: root) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func legacyFiles(in root: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.pathExtension == "json" }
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
    /// HTTP status plus the server's own explanation, if it sent one (already trimmed and non-empty).
    case serverError(Int, String? = nil)
    case noData

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Neplatná adresa školy"
        case .unauthorized:
            return "Neplatné přihlašovací údaje"
        case .decodingError(let err):
            return "Chyba zpracování dat: \(err.localizedDescription)"
        case .serverError(let code, let message):
            if let message {
                return "Chyba serveru (\(code)): \(message)"
            }
            return "Chyba serveru (\(code))"
        case .noData:
            return "Žádná data ze serveru"
        }
    }
}

extension Error {
    /// True for task cancellation and cancelled URL loads, which screens should silently ignore.
    nonisolated var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }
}

struct BakiErrorPresentation: Equatable {
    enum Context {
        case komensInbox
        case komensSent
        case komensApology
        case komensRating
        case komensConcepts
        case noticeboard
        case measures
        case events
        case substitutions
        case classFund
        case webModules
        case infochannel
        case gdpr
    }

    let title: String
    let description: String
    let systemImage: String
    let canRetry: Bool

    private static func isGenericEnglishAuthMessage(_ msg: String) -> Bool {
        let lower = msg.lowercased()
        return lower.isEmpty
            || lower.contains("authorization has been denied")
            || lower.contains("access denied")
            || lower == "forbidden"
            || lower == "unauthorized"
    }

    private static func indicatesPermissionOrAgeRestriction(_ msg: String) -> Bool {
        let lower = msg.lowercased()
        return lower.contains("oprávněn")
            || lower.contains("opravnen")
            || lower.contains("plnolet")
            || lower.contains("zletil")
            || lower.contains("18")
            || lower.contains("rodič")
            || lower.contains("rodic")
            || lower.contains("zástupce")
            || lower.contains("zastupce")
            || lower.contains("omluven")
            || lower.contains("práva")
            || lower.contains("prava")
            || lower.contains("permission")
            || lower.contains("forbidden")
            || lower.contains("access denied")
    }

    private static func permissionExplanation(for context: Context) -> (title: String, description: String) {
        switch context {
        case .komensApology:
            return (
                "Omluvenky nejsou dostupné",
                "Tento účet nemá oprávnění k omluvenkám — v Bakalářích je mohou používat jen zákonní zástupci nebo zletilí žáci (18+)."
            )
        case .komensRating:
            return ("Hodnocení není dostupné", "Tento účet nemá oprávnění ke složce Hodnocení.")
        case .komensSent:
            return ("Odeslané zprávy nejsou dostupné", "Tento účet nemá oprávnění k odesílání nebo zobrazení odeslaných zpráv.")
        case .komensConcepts:
            return ("Koncepty nejsou dostupné", "Tento účet nemá oprávnění ke konceptům zpráv.")
        case .komensInbox:
            return ("Komens není dostupný", "Tento účet nemá oprávnění ke čtení zpráv v modulu Komens.")
        case .noticeboard:
            return ("Nástěnka není dostupná", "Tento účet nemá oprávnění k zobrazení nástěnky.")
        case .classFund:
            return ("Třídní fond není povolen", "Škola tento modul nepoužívá nebo k němu účet nemá oprávnění.")
        case .measures:
            return ("Výchovná opatření nejsou dostupná", "Tento účet nemá oprávnění k zobrazení výchovných opatření.")
        case .events:
            return ("Plán akcí není dostupný", "Tento účet nemá oprávnění k tomuto přehledu akcí.")
        case .substitutions:
            return ("Suplování není dostupné", "Tento účet nemá oprávnění k zobrazení suplování.")
        case .webModules:
            return ("Webové moduly nejsou dostupné", "Tento účet nemá oprávnění k webovým modulům.")
        case .infochannel:
            return ("Informační kanál není dostupný", "Informační kanál není pro tuto školu nebo účet dostupný.")
        case .gdpr:
            return ("GDPR není dostupné", "Tento účet nemá oprávnění k modulu GDPR.")
        }
    }

    static func from(_ error: Error, context: Context) -> BakiErrorPresentation {
        if let apiError = error as? APIError {
            switch apiError {
            case .serverError(let code, let msg):
                if code == 403 || code == 401 || (code == 400 && msg.map { indicatesPermissionOrAgeRestriction($0) } == true) {
                    let fallback = permissionExplanation(for: context)
                    // Prefer the school's own (usually Czech) explanation over the generic one.
                    let serverExplanation = msg.flatMap { isGenericEnglishAuthMessage($0) ? nil : $0 }
                    return BakiErrorPresentation(
                        title: fallback.title,
                        description: serverExplanation ?? fallback.description,
                        systemImage: "lock.shield",
                        canRetry: false
                    )
                }

                if code == 404 || code == 405 || code == 501 {
                    let desc: String
                    if let msg, !msg.lowercased().contains("not found") {
                        desc = msg
                    } else {
                        desc = "Školní server Bakalářů tuto funkci nepodporuje nebo je vypnutá (HTTP \(code))."
                    }
                    return BakiErrorPresentation(
                        title: "Funkce není na serveru školy dostupná",
                        description: desc,
                        systemImage: "slash.circle",
                        canRetry: false
                    )
                }

                if (500...599).contains(code) {
                    return BakiErrorPresentation(
                        title: "Chyba školního serveru (\(code))",
                        description: msg ?? "Server školy dočasně hlásí chybu. Zkuste to za chvíli znovu.",
                        systemImage: "exclamationmark.icloud",
                        canRetry: true
                    )
                }

                return BakiErrorPresentation(
                    title: "Požadavek se nepodařil (HTTP \(code))",
                    description: msg ?? "Server požadavek odmítl.",
                    systemImage: "exclamationmark.triangle",
                    canRetry: true
                )

            case .unauthorized:
                return BakiErrorPresentation(
                    title: "Přihlášení vypršelo",
                    description: "Znovu se přihlaste v Nastavení.",
                    systemImage: "person.badge.key",
                    canRetry: false
                )

            case .decodingError(let underlying):
                return BakiErrorPresentation(
                    title: "Neočekávaná odpověď serveru",
                    description: underlying.localizedDescription,
                    systemImage: "doc.questionmark",
                    canRetry: true
                )

            case .invalidURL:
                return BakiErrorPresentation(
                    title: "Neplatná adresa školy",
                    description: "Zkontrolujte adresu školního serveru v Nastavení.",
                    systemImage: "link.badge.plus",
                    canRetry: false
                )

            case .noData:
                return BakiErrorPresentation(
                    title: "Žádná data ze serveru",
                    description: "Server školy nevrátil žádná data.",
                    systemImage: "tray",
                    canRetry: true
                )
            }
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return BakiErrorPresentation(
                    title: "Bez připojení k internetu",
                    description: "Zkontrolujte síťové připojení a zkuste to znovu.",
                    systemImage: "wifi.slash",
                    canRetry: true
                )
            case .timedOut:
                return BakiErrorPresentation(
                    title: "Server neodpovídá",
                    description: "Připojení k serveru školy vypršelo.",
                    systemImage: "clock.badge.exclamationmark",
                    canRetry: true
                )
            default:
                return BakiErrorPresentation(
                    title: "Chyba připojení",
                    description: urlError.localizedDescription,
                    systemImage: "wifi.exclamationmark",
                    canRetry: true
                )
            }
        }

        if error is DecodingError {
            return BakiErrorPresentation(
                title: "Neočekávaná odpověď serveru",
                description: "Data ze serveru mají jiný formát, než aplikace očekává.",
                systemImage: "doc.questionmark",
                canRetry: true
            )
        }

        return BakiErrorPresentation(
            title: "Nepodařilo se načíst data",
            description: error.localizedDescription,
            systemImage: "exclamationmark.triangle",
            canRetry: true
        )
    }
}

/// Full-screen "couldn't load" state for a `BakiErrorPresentation`, with a retry button when retrying can help.
struct LoadErrorView: View {
    let error: BakiErrorPresentation
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(error.title, systemImage: error.systemImage)
        } description: {
            Text(error.description)
        } actions: {
            if error.canRetry {
                Button("Zkusit znovu") { Task { await retry() } }
            }
        }
    }
}

/// Full-screen "couldn't load" state with a retry button, for screens without a specific error message.
struct LoadFailedView: View {
    let title: String
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } actions: {
            Button("Zkusit znovu") { Task { await retry() } }
        }
    }
}

/// An address the user typed for a server (the school's Bakaláři or the push server).
enum ServerURL {
    /// Trims the input, assumes `https://` when no scheme is given and drops trailing slashes.
    /// Blank input stays blank.
    static func normalize(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        if !value.hasPrefix("http://") && !value.hasPrefix("https://") {
            value = "https://" + value
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    /// `base + path` as a URL, or nil unless `base` is an http(s) address with a host.
    static func validated(_ base: String, path: String = "") -> URL? {
        guard let parsed = URL(string: base),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              parsed.host?.isEmpty == false else {
            return nil
        }
        return URL(string: base + path)
    }
}

/// One cacheable API resource: where to download it, the key its last good response is cached under,
/// and how to decode it.
private struct Endpoint<Value> {
    enum Source {
        /// A path on the school's Bakaláři server, requested with the user's bearer token.
        case school(path: String, method: String = "GET")
        /// A public URL outside the school server, requested without authorization.
        case external(URL)
    }

    let source: Source
    let cacheKey: String
    let decode: (Data) throws -> Value
}

extension Endpoint where Value: Decodable {
    init(_ source: Source, cacheKey: String) {
        self.init(source: source, cacheKey: cacheKey) { try JSONDecoder().decode(Value.self, from: $0) }
    }
}

extension Endpoint {
    /// For responses that wrap the useful part, such as `{"Events": [...]}`.
    init<Response: Decodable>(
        _ source: Source,
        cacheKey: String,
        decoding _: Response.Type,
        _ unwrap: @escaping (Response) -> Value
    ) {
        self.init(source: source, cacheKey: cacheKey) { unwrap(try JSONDecoder().decode(Response.self, from: $0)) }
    }
}

/// Every cacheable resource the app reads from the API.
private enum Endpoints {
    static func timetable(date: Date) -> Endpoint<TimetableResponse> {
        let weekStart = BakiDate.week(containing: date)?.start ?? date
        return Endpoint(
            .school(path: "/api/3/timetable/actual?date=\(BakiDate.string(from: date))"),
            cacheKey: "timetable_\(BakiDate.string(from: weekStart))"
        )
    }

    static let permanentTimetable = Endpoint<TimetableResponse>(.school(path: "/api/3/timetable/permanent"), cacheKey: "timetable_permanent")

    static let marks = Endpoint<MarksResponse>(.school(path: "/api/3/marks"), cacheKey: "marks")

    static let pedagogicalMeasures = Endpoint(
        .school(path: "/api/3/marks/measures"),
        cacheKey: "marks_measures",
        decoding: PedagogicalMeasuresResponse.self
    ) { $0.pedagogicalMeasures }

    static let finalMarks = Endpoint(
        .school(path: "/api/3/marks/final"),
        cacheKey: "marks_final",
        decoding: FinalMarksResponse.self
    ) { $0.certificateTerms }

    static let subjects: Endpoint<[SubjectInfo]> = Endpoint(source: .school(path: "/api/3/subjects"), cacheKey: "subjects") { try decodeSubjects(from: $0) }

    static func subjectThemes(subjectId: String) -> Endpoint<SubjectThemesResponse> {
        Endpoint(.school(path: "/api/3/subjects/themes/\(subjectId.percentEscaped)"), cacheKey: "subject_themes_\(subjectId)")
    }

    static func messages(_ type: BakiClient.MessageType) -> Endpoint<[KomensMessage]> {
        Endpoint(
            source: .school(path: "/api/3/komens/messages/\(type.rawValue)", method: "POST"),
            cacheKey: "messages_\(type.rawValue)"
        ) { data in
            guard !data.isEmpty else { return [] }
            return newestFirst(try JSONDecoder().decode(KomensResponse.self, from: data).messages ?? [], by: \.parsedDate)
        }
    }

    static let komensConcepts: Endpoint<[KomensConcept]> = Endpoint(
        source: .school(path: "/api/3/komens/concepts", method: "POST"),
        cacheKey: "komens_concepts"
    ) { data in
        guard !data.isEmpty else { return [] }
        return newestFirst(try JSONDecoder().decode(KomensConceptsResponse.self, from: data).messages, by: \.parsedDate)
    }

    static let messageTypes = Endpoint<KomensMessageTypesResponse>(.school(path: "/api/3/komens/message-types"), cacheKey: "komens_message_types")

    static let user = Endpoint<UserInfo>(.school(path: "/api/3/user"), cacheKey: "user")

    static let absence = Endpoint<AbsenceResponse>(.school(path: "/api/3/absence/student"), cacheKey: "absence")

    /// Cached per student and week (the week containing `from`).
    static func studentTimetableAbsence(studentId: String, from: Date, to: Date) -> Endpoint<StudentTimetableAbsenceResponse> {
        let weekStart = BakiDate.week(containing: from)?.start ?? from
        let range = "fromDate=\(BakiDate.unpaddedString(from: from))&toDate=\(BakiDate.unpaddedString(from: to))"
        return Endpoint(
            .school(path: "/api/3/timetable/student/\(studentId.percentEscaped)?\(range)"),
            cacheKey: "student_timetable_absence_\(studentId)_\(BakiDate.string(from: weekStart))"
        )
    }

    /// Cached per scope and start date, so a query from an earlier date doesn't replace the default list.
    static func events(_ scope: BakiClient.EventScope, from: Date?) -> Endpoint<[BakiEvent]> {
        let day = from.map { BakiDate.string(from: $0) }
        return Endpoint(
            .school(path: scope.path + (day.map { "?from=\($0)" } ?? "")),
            cacheKey: "events_\(scope.rawValue)" + (day.map { "_\($0)" } ?? ""),
            decoding: EventsResponse.self
        ) { $0.events ?? [] }
    }

    /// Homework due from 60 days ago to 60 days ahead. The window moves with today's date but keeps a
    /// single cache key, so the previous day's response still shows while the new one loads.
    static var homeworks: Endpoint<[Homework]> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let from = calendar.date(byAdding: .day, value: -60, to: today) ?? today
        let to = calendar.date(byAdding: .day, value: 60, to: today) ?? today
        return Endpoint(
            .school(path: "/api/3/homeworks?from=\(BakiDate.string(from: from))&to=\(BakiDate.string(from: to))"),
            cacheKey: "homeworks",
            decoding: HomeworksResponse.self
        ) { $0.homeworks ?? [] }
    }

    static func substitutions(from: Date?) -> Endpoint<SubstitutionsResponse> {
        let day = from.map { BakiDate.string(from: $0) }
        return Endpoint(
            .school(path: "/api/3/substitutions" + (day.map { "?from=\($0)" } ?? "")),
            cacheKey: "substitutions_\(day ?? "current")"
        )
    }

    static let classFundSummary = Endpoint<ClassFundSummary>(.school(path: "/api/3/payments/classfund/summary"), cacheKey: "classfund_summary")

    static let classFund = Endpoint<ClassFundResponse>(.school(path: "/api/3/payments/classfund?sort=desc"), cacheKey: "classfund")

    static let classFundPaymentInfo = Endpoint<ClassFundPaymentInfo>(
        .school(path: "/api/3/payments/classfund/paymentsinfo"),
        cacheKey: "classfund_paymentinfo"
    )

    static let gdprCommissioners = Endpoint(
        .school(path: "/api/3/gdpr/commissioners"),
        cacheKey: "gdpr_commissioners",
        decoding: GdprCommissionersResponse.self
    ) { $0.commissioners }

    static let webModules = Endpoint<WebModulesResponse>(.school(path: "/api/3/webmodule"), cacheKey: "webmodules")

    /// Bakaláři's public banner service; nil for an empty category code.
    static func campaignBanners(categoryCode: String) -> Endpoint<[CampaignBanner]>? {
        let code = categoryCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty,
              let url = URL(string: "https://campaign.bakalari.cz/bannerinfo/mobileapp/\(code.percentEscaped)") else {
            return nil
        }
        return Endpoint(.external(url), cacheKey: "campaign_\(code)", decoding: CampaignResponse.self) { response in
            response.banners.sorted { $0.priority > $1.priority }
        }
    }

    /// Merges subjects listed once per teacher into one entry with all teacher names.
    private static func decodeSubjects(from data: Data) throws -> [SubjectInfo] {
        let raw = try JSONDecoder().decode(SubjectsResponse.self, from: data).subjects
        var seen: [String: SubjectInfo] = [:]
        var order: [String] = []
        for item in raw where !item.subjectID.isEmpty {
            guard let existing = seen[item.subjectID] else {
                seen[item.subjectID] = item
                order.append(item.subjectID)
                continue
            }
            // Teacher names are trimmed and non-empty after decoding.
            guard let newTeacher = item.teacherName else { continue }
            if let existingTeacher = existing.teacherName {
                guard !existingTeacher.localizedCaseInsensitiveContains(newTeacher) else { continue }
                seen[item.subjectID] = existing.withTeacherName("\(existingTeacher), \(newTeacher)")
            } else {
                seen[item.subjectID] = existing.withTeacherName(newTeacher)
            }
        }
        return order.compactMap { seen[$0] }
    }

    /// Newest first; items without a parseable date go last.
    private static func newestFirst<Item>(_ items: [Item], by date: (Item) -> Date?) -> [Item] {
        items
            .map { ($0, date($0) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }
}

@MainActor
final class BakiClient {
    /// The open account's client. With nobody signed in it is a client without an account, whose
    /// requests fail and whose caches are empty.
    static var shared: BakiClient { client(for: AccountStore.activeAccountID) }

    private static var clients: [String: BakiClient] = [:]
    private static let signedOut = BakiClient(accountID: nil)

    static func client(for accountID: String?) -> BakiClient {
        guard let accountID else { return signedOut }
        if let client = clients[accountID] { return client }
        let client = BakiClient(accountID: accountID)
        clients[accountID] = client
        return client
    }

    /// Cancels the account's in-flight work and forgets its client.
    static func discard(accountID: String) {
        clients.removeValue(forKey: accountID)?.resetSession()
    }

    private static let urlSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    let accountID: String?
    private let session = BakiClient.urlSession
    private let credentials: AccountCredentials?
    private let cache: APICache?

    private init(accountID: String?) {
        self.accountID = accountID
        self.credentials = accountID.map(AccountCredentials.init)
        self.cache = accountID.map(APICache.forAccount)
    }

    private var hasValidSession: Bool { credentials?.hasValidSession ?? false }
    private var baseURL: String { credentials?.baseURL ?? "" }
    private var bearer: String { credentials?.bearer ?? "" }

    // MARK: - Session

    /// Signs in and saves the account (replacing the saved tokens if it already exists). Doesn't open
    /// it: see `AccountStore.setActive`.
    @discardableResult
    static func login(schoolURL: String, username: String, password: String) async throws -> Account {
        let base = ServerURL.normalize(schoolURL)
        let (status, json) = try await requestTokens(base: base, grant: [
            "grant_type": "password",
            "username": username,
            "password": password
        ])
        guard status == 200 else {
            throw status == 400 || status == 401 ? APIError.unauthorized : APIError.serverError(status)
        }
        guard let json,
              let accessToken = json["access_token"] as? String,
              let refreshToken = json["refresh_token"] as? String else {
            throw APIError.decodingError(
                NSError(domain: "BakiClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Nelze přečíst tokeny"])
            )
        }

        let account = Account(baseURL: base, username: username)
        let client = client(for: account.id)
        client.resetSession()
        client.cache?.clearAll()
        AccountStore.save(account)
        let credentials = AccountCredentials(accountID: account.id)
        credentials.bearer = accessToken
        credentials.refreshToken = refreshToken
        storeTokenExpiry(from: json, in: credentials)
        return AccountStore.account(id: account.id) ?? account
    }

    private static func storeTokenExpiry(from json: [String: Any], in credentials: AccountCredentials) {
        if let expiresIn = json["expires_in"] as? TimeInterval, expiresIn > 0 {
            credentials.tokenExpiresAt = Date(timeIntervalSinceNow: expiresIn)
        }
    }

    /// POSTs an OAuth grant to the school's `/api/login` the way the official Android app does.
    private static func requestTokens(base: String, grant: [String: String]) async throws -> (status: Int, json: [String: Any]?) {
        guard let url = ServerURL.validated(base, path: "/api/login") else {
            throw APIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.httpBody = formBody(grant.merging(["client_id": "ANDR"]) { current, _ in current })

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.noData
        }
        return (http.statusCode, try? JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Identifies one sign-in of one account, so work started for it can tell when it is outdated.
    struct SessionStamp: Equatable {
        let accountID: String?
        let generation: Int
    }

    /// Bumped on every sign-in/sign-out so responses that arrive for an old session are dropped.
    private(set) var sessionGeneration: Int = 0
    private var refreshTask: Task<Bool, Never>?

    /// Compare against `BakiClient.shared.sessionStamp` later: it changes when the account signs in or
    /// out, and when another account is opened.
    var sessionStamp: SessionStamp {
        SessionStamp(accountID: accountID, generation: sessionGeneration)
    }

    func resetSession() {
        sessionGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Proactively refreshes the access token if it is missing or close to expiring,
    /// avoiding multiple concurrent 401 retries during background checks.
    func ensureFreshSession() async {
        guard let credentials, credentials.hasValidSession else { return }
        let needsRefresh: Bool
        if credentials.bearer.isEmpty {
            needsRefresh = true
        } else if let expiresAt = credentials.tokenExpiresAt {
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
        if let failingToken, !bearer.isEmpty, bearer != failingToken {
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
        guard let accountID, let credentials else { return false }
        let refreshToken = credentials.refreshToken
        guard !refreshToken.isEmpty,
              let result = try? await Self.requestTokens(
                base: credentials.baseURL,
                grant: ["grant_type": "refresh_token", "refresh_token": refreshToken]
              ),
              !Task.isCancelled, sessionGeneration == generation else {
            return false
        }
        if result.status == 400 || result.status == 401 {
            CredentialStorage.expireSession(accountID: accountID)
            return false
        }
        guard result.status == 200,
              let json = result.json,
              let newAccess = json["access_token"] as? String else {
            return false
        }

        credentials.bearer = newAccess
        if let newRefresh = json["refresh_token"] as? String, !newRefresh.isEmpty {
            credentials.refreshToken = newRefresh
        }
        Self.storeTokenExpiry(from: json, in: credentials)
        return true
    }

    // MARK: - Timetable

    /// The week's timetable from the API cache, or else the widget's copy if it covers that week.
    func cachedTimetable(for date: Date = Date()) -> TimetableResponse? {
        guard hasValidSession else { return nil }
        if let cached = cached(Endpoints.timetable(date: date)) {
            return cached
        }
        if let week = BakiDate.week(containing: date),
           let widgetCopy = credentials?.cachedTimetable,
           widgetCopy.days.contains(where: { day in
               BakiDate.parse(day.date).map { $0 >= week.start && $0 < week.end } == true
           }) {
            return widgetCopy
        }
        return nil
    }

    /// - Parameters:
    ///   - updatesCache: Makes this week the widget's timetable (only the current week should).
    ///   - recordSnapshot: Marks the lessons as seen, so change notifications skip them.
    ///   - forBackgroundCheck: For `NotificationService`, which diffs the result itself: never falls back to
    ///     cached data (stale data would look like "nothing changed") and never records a snapshot.
    func fetchTimetable(
        date: Date? = nil,
        updatesCache: Bool = true,
        recordSnapshot: Bool = true,
        timeout: TimeInterval? = nil,
        forBackgroundCheck: Bool = false
    ) async throws -> TimetableResponse {
        let endpoint = Endpoints.timetable(date: date ?? Date())
        let (data, fromCache) = try await fetchData(endpoint, timeout: timeout, fallbackToCache: !forBackgroundCheck)
        let response = try endpoint.decode(data)
        guard !fromCache else { return response }

        if updatesCache {
            credentials?.cacheTimetable(data)
            WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
        }
        #if os(iOS)
        if recordSnapshot && !forBackgroundCheck, let accountID {
            NotificationService.shared.recordTimetable(response, accountID: accountID)
        }
        #endif
        return response
    }

    func cachedPermanentTimetable() -> TimetableResponse? { cached(Endpoints.permanentTimetable) }
    func fetchPermanentTimetable() async throws -> TimetableResponse { try await fetch(Endpoints.permanentTimetable) }

    // MARK: - Marks & Subjects

    func cachedMarks() -> MarksResponse? { cached(Endpoints.marks) }

    /// - Parameter forBackgroundCheck: See `fetchTimetable`.
    func fetchMarks(timeout: TimeInterval? = nil, forBackgroundCheck: Bool = false) async throws -> MarksResponse {
        let (response, fromCache) = try await load(Endpoints.marks, timeout: timeout, fallbackToCache: !forBackgroundCheck)
        #if os(iOS)
        if !fromCache && !forBackgroundCheck, let accountID {
            NotificationService.shared.recordMarks(response, accountID: accountID)
        }
        #endif
        return response
    }

    func cachedPedagogicalMeasures() -> [PedagogicalMeasure]? { cached(Endpoints.pedagogicalMeasures) }
    func fetchPedagogicalMeasures() async throws -> [PedagogicalMeasure] { try await fetch(Endpoints.pedagogicalMeasures) }

    func cachedFinalMarks() -> [CertificateTerm]? { cached(Endpoints.finalMarks) }
    func fetchFinalMarks() async throws -> [CertificateTerm] { try await fetch(Endpoints.finalMarks) }

    func cachedSubjects() -> [SubjectInfo]? { cached(Endpoints.subjects) }
    func fetchSubjects() async throws -> [SubjectInfo] { try await fetch(Endpoints.subjects) }

    func cachedSubjectThemes(subjectId: String) -> SubjectThemesResponse? {
        cached(Endpoints.subjectThemes(subjectId: subjectId))
    }

    func fetchSubjectThemes(subjectId: String) async throws -> SubjectThemesResponse {
        try await fetch(Endpoints.subjectThemes(subjectId: subjectId))
    }

    // MARK: - Komens

    enum MessageType: String {
        case received = "received"
        case sent = "sent"
        case noticeboard = "noticeboard"
        case apology = "apology"
        case rating = "rating"
    }

    /// Newest first.
    func cachedMessages(type: MessageType) -> [KomensMessage]? { cached(Endpoints.messages(type)) }

    /// Newest first. Fetching the inbox also broadcasts its unread count.
    /// - Parameter forBackgroundCheck: See `fetchTimetable`.
    func fetchMessages(
        type: MessageType,
        timeout: TimeInterval? = nil,
        forBackgroundCheck: Bool = false
    ) async throws -> [KomensMessage] {
        let (messages, fromCache) = try await load(Endpoints.messages(type), timeout: timeout, fallbackToCache: !forBackgroundCheck)

        #if os(iOS)
        if !fromCache && !forBackgroundCheck, let accountID {
            NotificationService.shared.recordMessages(messages, type: type, accountID: accountID)
        }
        #endif

        if type == .received {
            NotificationCenter.default.post(
                name: .bakiKomensUnreadCountDidChange,
                object: nil,
                userInfo: ["count": messages.filter(\.isUnread).count]
            )
        }
        return messages
    }

    func cachedKomensConcepts() -> [KomensConcept]? { cached(Endpoints.komensConcepts) }
    func fetchKomensConcepts() async throws -> [KomensConcept] { try await fetch(Endpoints.komensConcepts) }

    private static func isApologyMessage(_ message: KomensMessage) -> Bool {
        message.type?.uppercased() == "OMLUVENKA" || message.title?.localizedCaseInsensitiveContains("omluvenk") == true
    }

    /// The apology folder plus apologies found among sent messages, without duplicates.
    private static func mergeApologies(_ apology: [KomensMessage], sent: [KomensMessage]) -> [KomensMessage] {
        var seen = Set<String>()
        return (apology + sent.filter(isApologyMessage)).filter { seen.insert($0.id).inserted }
    }

    func cachedApologyMessages() -> [KomensMessage]? {
        let apology = cached(Endpoints.messages(.apology))
        let sent = cached(Endpoints.messages(.sent))
        guard apology != nil || sent != nil else { return nil }
        return Self.mergeApologies(apology ?? [], sent: sent ?? [])
    }

    /// Either folder failing just leaves its part out.
    func fetchApologyMessages() async -> [KomensMessage] {
        async let apology = try? fetch(Endpoints.messages(.apology))
        async let sent = try? fetch(Endpoints.messages(.sent))
        return await Self.mergeApologies(apology ?? [], sent: sent ?? [])
    }

    func cachedMessageTypes() -> KomensMessageTypesResponse? { cached(Endpoints.messageTypes) }
    func fetchMessageTypes() async throws -> KomensMessageTypesResponse { try await fetch(Endpoints.messageTypes) }

    func sendMessage(_ message: NewKomensMessage) async throws {
        let body = try JSONEncoder().encode(message)
        _ = try await performAuthorizedRequest(
            path: "/api/3/komens/message",
            method: "POST",
            body: body,
            contentType: "application/json; charset=utf-8"
        )
    }

    func confirmMessage(_ message: KomensMessage) async throws {
        _ = try await performAuthorizedRequest(path: "/api/3/komens/message/\(message.id.percentEscaped)/mark-as-confirmed", method: "PUT")
    }

    func markMessageAsRead(_ message: KomensMessage) async throws {
        _ = try await performAuthorizedRequest(path: "/api/3/komens/message/\(message.id.percentEscaped)/mark-as-read", method: "PUT")
    }

    func downloadAttachment(_ attachment: KomensAttachment) async throws -> URL {
        let encodedId = attachment.id.percentEscaped
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Attachments", isDirectory: true)
            .appendingPathComponent(encodedId.replacingOccurrences(of: "%", with: "_"), isDirectory: true)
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

    // MARK: - User & Absence

    func cachedUser() -> UserInfo? { cached(Endpoints.user) }
    func fetchUser() async throws -> UserInfo {
        let user = try await fetch(Endpoints.user)
        saveProfile(from: user)
        return user
    }

    /// Copies the student's and school's names onto the saved account, for the account picker.
    private func saveProfile(from user: UserInfo) {
        guard let accountID else { return }
        AccountStore.update(accountID) { account in
            if let name = user.displayName.nonEmptyTrimmed { account.displayName = name }
            if let school = user.schoolName { account.schoolName = school }
            if let type = user.displayUserType { account.userType = type }
        }
    }

    /// Fills in the account's names from the cached profile, then from a fresh download.
    func refreshAccountProfile() async {
        if let accountID, AccountStore.account(id: accountID)?.displayName == nil, let cached = cachedUser() {
            saveProfile(from: cached)
        }
        _ = try? await fetchUser()
    }

    func cachedAbsence() -> AbsenceResponse? { cached(Endpoints.absence) }
    func fetchAbsence() async throws -> AbsenceResponse { try await fetch(Endpoints.absence) }

    func cachedStudentTimetableAbsence(studentId: String, weekStart: Date) -> StudentTimetableAbsenceResponse? {
        // Only the cache key matters for a lookup, and it depends on the week alone.
        cached(Endpoints.studentTimetableAbsence(studentId: studentId, from: weekStart, to: weekStart))
    }

    func fetchStudentTimetableAbsence(studentId: String, from: Date, to: Date) async throws -> StudentTimetableAbsenceResponse {
        try await fetch(Endpoints.studentTimetableAbsence(studentId: studentId, from: from, to: to))
    }

    func resolveStudentIdForTimetable() async -> String? {
        if let cached = cachedUser()?.studentIdForTimetable {
            return cached
        }
        return (try? await fetchUser())?.studentIdForTimetable
    }

    // MARK: - Events & Homework

    enum EventScope: String, CaseIterable, Identifiable {
        case my = "my"
        case all = "all"
        case publicEvents = "public"

        var id: Self { self }

        var title: String {
            switch self {
            case .my: return "Moje"
            case .all: return "Vše"
            case .publicEvents: return "Veřejné"
            }
        }

        var path: String {
            switch self {
            case .my: return "/api/3/events/my"
            case .all: return "/api/3/events"
            case .publicEvents: return "/api/3/events/public"
            }
        }
    }

    /// `from` must match the one the events were fetched with (nil: the server's default range).
    func cachedEvents(scope: EventScope, from: Date? = nil) -> [BakiEvent]? {
        cached(Endpoints.events(scope, from: from))
    }

    func fetchEvents(scope: EventScope, from: Date? = nil) async throws -> [BakiEvent] {
        try await fetch(Endpoints.events(scope, from: from))
    }

    /// Homework due between 60 days ago and 60 days ahead.
    func cachedHomeworks() -> [Homework]? { cached(Endpoints.homeworks) }
    func fetchHomeworks() async throws -> [Homework] { try await fetch(Endpoints.homeworks) }

    func setHomeworkDone(_ homework: Homework, done: Bool) async throws {
        _ = try await performAuthorizedRequest(
            path: "/api/3/homeworks/\(homework.id.percentEscaped)/student-done/\(done ? "true" : "false")",
            method: "PUT"
        )
    }

    // MARK: - Substitutions

    func cachedSubstitutions(from: Date? = nil) -> SubstitutionsResponse? { cached(Endpoints.substitutions(from: from)) }

    func fetchSubstitutions(from: Date? = nil) async throws -> SubstitutionsResponse {
        try await fetch(Endpoints.substitutions(from: from))
    }

    // MARK: - Class Fund / Payments

    func cachedClassFundSummary() -> ClassFundSummary? { cached(Endpoints.classFundSummary) }
    func fetchClassFundSummary() async throws -> ClassFundSummary { try await fetch(Endpoints.classFundSummary) }

    /// Newest month first.
    func cachedClassFund() -> ClassFundResponse? { cached(Endpoints.classFund) }
    func fetchClassFund() async throws -> ClassFundResponse { try await fetch(Endpoints.classFund) }

    func cachedClassFundPaymentInfo() -> ClassFundPaymentInfo? { cached(Endpoints.classFundPaymentInfo) }
    func fetchClassFundPaymentInfo() async throws -> ClassFundPaymentInfo { try await fetch(Endpoints.classFundPaymentInfo) }

    // MARK: - GDPR

    func cachedGdprCommissioners() -> [GdprCommissioner]? { cached(Endpoints.gdprCommissioners) }
    func fetchGdprCommissioners() async throws -> [GdprCommissioner] { try await fetch(Endpoints.gdprCommissioners) }

    func fetchGdprNewConsentsCount() async throws -> Int {
        let data = try await performAuthorizedRequest(path: "/api/3/gdpr/consents/person/new", method: "GET")
        if let count = try? JSONDecoder().decode(Int.self, from: data) {
            return count
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let count = Int(raw) {
            return count
        }
        throw APIError.noData
    }

    // MARK: - Web Modules & SSO

    func cachedWebModules() -> WebModulesResponse? { cached(Endpoints.webModules) }
    func fetchWebModules() async throws -> WebModulesResponse { try await fetch(Endpoints.webModules) }

    /// A one-time link that signs the user in to the school's web interface and opens `returnUrl`.
    func fetchWebLoginURL(returnUrl: String) async throws -> URL {
        let data = try await performAuthorizedRequest(path: "/api/3/logintoken", method: "GET")
        let token: String
        if let decoded = try? JSONDecoder().decode(String.self, from: data) {
            token = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let raw = String(data: data, encoding: .utf8) {
            token = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        } else {
            throw APIError.noData
        }
        guard !token.isEmpty else {
            throw APIError.noData
        }

        // The base URL is stored without a trailing slash (see `ServerURL.normalize`).
        let path = "/api/3/login/\(token.percentEscaped)?returnUrl=\(returnUrl.percentEscaped)"
        guard let url = URL(string: baseURL + path) else {
            throw APIError.invalidURL
        }
        return url
    }

    // MARK: - Student at School

    func fetchStudentAtSchool() async throws -> Bool {
        let data = try await performAuthorizedRequest(path: "/api/3/user/student-at-school", method: "GET")
        if let value = try? JSONDecoder().decode(Bool.self, from: data) {
            return value
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if raw == "true" { return true }
            if raw == "false" { return false }
        }
        throw APIError.noData
    }

    // MARK: - Campaign / Infochannel

    /// Highest priority first.
    func cachedCampaignBanners(categoryCode: String) -> [CampaignBanner]? {
        Endpoints.campaignBanners(categoryCode: categoryCode).flatMap { cached($0) }
    }

    /// Highest priority first; empty for an empty category code.
    func fetchCampaignBanners(categoryCode: String) async throws -> [CampaignBanner] {
        guard let endpoint = Endpoints.campaignBanners(categoryCode: categoryCode) else { return [] }
        return try await fetch(endpoint)
    }

    // MARK: - Requests

    private func cached<Value>(_ endpoint: Endpoint<Value>) -> Value? {
        guard hasValidSession,
              let data = cache?.data(forKey: endpoint.cacheKey) else { return nil }
        return try? endpoint.decode(data)
    }

    private func fetch<Value>(_ endpoint: Endpoint<Value>) async throws -> Value {
        try await load(endpoint).value
    }

    private func load<Value>(
        _ endpoint: Endpoint<Value>,
        timeout: TimeInterval? = nil,
        fallbackToCache: Bool = true
    ) async throws -> (value: Value, fromCache: Bool) {
        let (data, fromCache) = try await fetchData(endpoint, timeout: timeout, fallbackToCache: fallbackToCache)
        return (try endpoint.decode(data), fromCache)
    }

    /// Downloads the endpoint and caches the response. If the download fails for a reason other than
    /// cancellation or an expired login, the last cached response is returned instead (`fromCache`).
    private func fetchData<Value>(
        _ endpoint: Endpoint<Value>,
        timeout: TimeInterval?,
        fallbackToCache: Bool
    ) async throws -> (data: Data, fromCache: Bool) {
        let generation = sessionGeneration
        do {
            let data: Data
            switch endpoint.source {
            case .school(let path, let method):
                data = try await performAuthorizedRequest(path: path, method: method, timeout: timeout)
            case .external(let url):
                data = try await performPublicRequest(url: url)
            }
            cache?.store(data, forKey: endpoint.cacheKey)
            return (data, false)
        } catch {
            if error.isCancellation { throw error }
            if case APIError.unauthorized = error { throw error }
            if fallbackToCache,
               sessionGeneration == generation,
               hasValidSession,
               let cached = cache?.data(forKey: endpoint.cacheKey) {
                return (cached, true)
            }
            throw error
        }
    }

    private func performPublicRequest(url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            throw APIError.serverError(status)
        }
        return data
    }

    /// Sends a request to the school server with the bearer token, refreshing it once on a 401.
    /// Throws `CancellationError` if the session changed (sign-out/sign-in) meanwhile.
    private func performAuthorizedRequest(
        path: String,
        method: String,
        body: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> Data {
        let generation = sessionGeneration
        guard let url = ServerURL.validated(baseURL, path: path) else {
            throw APIError.invalidURL
        }

        func makeRequest(bearer: String) -> URLRequest {
            var request = URLRequest(url: url)
            request.httpMethod = method
            if let timeout {
                request.timeoutInterval = timeout
            }
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Accept")
            request.setValue("cs-CZ,cs;q=0.9", forHTTPHeaderField: "Accept-Language")
            if let contentType {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
            request.httpBody = body
            return request
        }

        let initialBearer = bearer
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
            let (retryData, retryResponse) = try await session.data(for: makeRequest(bearer: bearer))
            guard sessionGeneration == generation else {
                throw CancellationError()
            }
            return try validated(retryData, retryResponse)
        }

        return try validated(data, response)
    }

    private static func extractServerMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["Message", "message", "error_description", "ErrorMessage", "detail", "title"] {
                if let message = (json[key] as? String)?.nonEmptyTrimmed {
                    return message
                }
            }
        }
        if let text = String(data: data, encoding: .utf8)?.nonEmptyTrimmed,
           text.count <= 300,
           !text.hasPrefix("<") {
            return text
        }
        return nil
    }

    private func validated(_ data: Data, _ response: URLResponse) throws -> Data {
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw APIError.unauthorized }
            guard (200..<300).contains(http.statusCode) else {
                throw APIError.serverError(http.statusCode, Self.extractServerMessage(from: data))
            }
        }
        return data
    }

    private static func formBody(_ params: [String: String]) -> Data? {
        params
            .map { key, value in "\(key.percentEscaped)=\(value.percentEscaped)" }
            .joined(separator: "&")
            .data(using: .utf8)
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

    private static let unpaddedDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-M-d"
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

    private static let czechMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "LLLL yyyy"
        return f
    }()

    private static let czechWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "EEEE"
        return f
    }()

    private static let mondayFirstCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        return cal
    }()

    static func parse(_ dateString: String?) -> Date? {
        guard let s = dateString, !s.isEmpty else { return nil }
        if let d = isoFractional.date(from: s) { return d }
        if let d = isoStandard.date(from: s) { return d }
        return dayPrefix(of: s).flatMap { dayFormatter.date(from: $0) }
    }

    /// The `yyyy-MM-dd` calendar day of a server timestamp. It's read from the string itself when
    /// possible, so it never shifts across time zones.
    static func dayString(of raw: String?) -> String? {
        guard let raw else { return nil }
        return dayPrefix(of: raw) ?? parse(raw).map { string(from: $0) }
    }

    /// The `yyyy-MM-dd` part of e.g. "2025-01-15T00:00:00+01:00".
    private static func dayPrefix(of s: String) -> String? {
        guard let part = s.split(separator: "T").first, part.count == 10 else { return nil }
        return String(part)
    }

    static func string(from date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    static func unpaddedString(from date: Date = Date()) -> String {
        unpaddedDayFormatter.string(from: date)
    }

    /// The Monday-to-Monday week containing `date`.
    static func week(containing date: Date) -> DateInterval? {
        mondayFirstCalendar.dateInterval(of: .weekOfYear, for: date)
    }

    static func formatCzechDate(_ dateString: String) -> String {
        guard let date = parse(dateString) else { return dateString }
        return czechDateFormatter.string(from: date)
    }

    /// "15. 1. 2025".
    static func czechDate(_ date: Date) -> String {
        czechDateFormatter.string(from: date)
    }

    /// "15. 1. 2025 08:00".
    static func czechDateTime(_ date: Date) -> String {
        czechDateTimeFormatter.string(from: date)
    }

    /// "Leden 2025".
    static func czechMonth(_ date: Date) -> String {
        czechMonthFormatter.string(from: date).capitalized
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
/// Receives the watch app's requests: "open this link", and "which accounts do you have".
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

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard error == nil, activationState == .activated else { return }
        Task { @MainActor in
            self.pushAccountsToWatch()
        }
    }

    /// Hands the watch the current accounts (names, kinds, colours). The system delivers the latest
    /// state whenever the watch app next runs, so nothing has to be open or in reach right now.
    func pushAccountsToWatch() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        try? WCSession.default.updateApplicationContext(["accounts": Self.accountsForWatch()])
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handleIncomingPayload(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        handleIncomingPayload(userInfo)
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        guard message["action"] as? String == "accounts" else {
            handleIncomingPayload(message)
            replyHandler([:])
            return
        }
        Task { @MainActor in
            replyHandler(["accounts": Self.accountsForWatch()])
        }
    }

    /// Where each account signs in and as whom, so the watch only has to ask for the password.
    /// Never a password or a token: a token works once, so the watch using it would sign the phone out.
    private static func accountsForWatch() -> [[String: String]] {
        AccountStore.accounts.map { account in
            var item = ["baseURL": account.baseURL, "username": account.username]
            item["displayName"] = account.displayName?.nonEmptyTrimmed
            item["nickname"] = account.nickname?.nonEmptyTrimmed
            item["userType"] = account.userType?.nonEmptyTrimmed
            // Always sent, by name; the default is blue.
            item["color"] = account.color?.rawValue ?? "blue"
            return item
        }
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

    /// Trimmed of whitespace and newlines, or nil when nothing is left. Use `optional?.nonEmptyTrimmed`
    /// for optionals.
    nonisolated var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated private static let unreservedURLCharacters: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    /// Percent-encodes everything but letters, digits and `-._~`, so the string is safe as a URL path
    /// segment, query value or form field.
    nonisolated var percentEscaped: String {
        addingPercentEncoding(withAllowedCharacters: Self.unreservedURLCharacters) ?? self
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

extension Sequence where Element == String? {
    /// The first value that isn't empty after trimming, trimmed.
    nonisolated var firstNonEmpty: String? {
        for value in self {
            if let nonEmpty = value?.nonEmptyTrimmed {
                return nonEmpty
            }
        }
        return nil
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

/// A short label in a tinted capsule, such as the type of an event or a timetable change.
struct TagCapsule: View {
    let text: String
    /// Text color and background tint; nil for the neutral secondary style.
    var tint: Color? = nil
    var font: Font = .caption.weight(.semibold)
    /// The roomier capsule of a detail header, which may wrap; list rows use a compact one-line capsule.
    var isProminent = false

    #if os(macOS)
    private static let rowVerticalPadding: CGFloat = 2
    #else
    private static let rowVerticalPadding: CGFloat = 3
    #endif

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, isProminent ? 10 : 8)
            .padding(.vertical, isProminent ? 4 : Self.rowVerticalPadding)
            .background(tint?.opacity(0.14) ?? Color.secondary.opacity(0.12), in: Capsule())
            .lineLimit(isProminent ? nil : 1)
    }
}

/// One row style for every list in the app, so all pages share the same row height and separators.
enum BakiRowStyle {
    /// Padding above and below a row's content, on top of the list's own row inset.
    static let verticalPadding: CGFloat = 4
    /// Spacing between the title, subtitle and meta lines of a row.
    static let lineSpacing: CGFloat = 3
    /// Horizontal content inset of an inset grouped list row (used by hand-built cards).
    static let horizontalInset: CGFloat = 20
    /// Vertical inset an inset grouped list adds around row content (used by hand-built cards).
    static let listVerticalInset: CGFloat = 15
}

extension View {
    /// Standard content row: uniform vertical padding, plus the shared separator alignment.
    func bakiRow() -> some View {
        self
            .padding(.vertical, BakiRowStyle.verticalPadding)
            .bakiRowSeparator()
    }

    /// A content row with each platform's padding: `bakiRow()` on iOS, a little more room in the
    /// Mac's inset lists (which draw their own separators).
    func bakiListRow() -> some View {
        #if os(macOS)
        padding(.vertical, 6)
        #else
        bakiRow()
        #endif
    }

    /// Makes the row separator start at the row's leading edge rather than at whichever text the
    /// system picks, so separators line up on every page. Use alone for single-line menu rows,
    /// which keep the system row height.
    func bakiRowSeparator() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
    }
}

#if os(macOS)
import AppKit

// macOS shims for iOS-only SwiftUI/UIKit APIs used by the shared screens.
extension ToolbarItemPlacement {
    static var topBarTrailing: ToolbarItemPlacement { .automatic }
}

enum TitleDisplayModeShim {
    case inline, large
}

extension View {
    func navigationBarTitleDisplayMode(_ mode: TitleDisplayModeShim) -> some View {
        toolbarTitleDisplayMode(mode == .inline ? .inline : .automatic)
    }

    /// No-op: GroupedList builds its own cards on macOS instead of using a list style.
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
