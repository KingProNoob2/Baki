import CryptoKit
import Foundation
import WidgetKit

/// A Bakaláři login kept on the watch. Same shape, keys and ID formula as the phone's accounts, and
/// stored in the app group so the complication can read it (see `BakiTimetableWidget`).
struct Account: Codable, Identifiable, Hashable {
    let id: String
    var baseURL: String
    /// Empty for an account signed in before the watch kept several accounts; it didn't save usernames.
    var username: String
    /// The student's name from Bakaláři.
    var displayName: String?
    var nickname: String?
    /// The school rejected the saved login; the password has to be entered again.
    var needsSignIn: Bool
    var addedAt: Date

    init(id: String, baseURL: String, username: String) {
        self.id = id
        self.baseURL = baseURL
        self.username = username
        self.needsSignIn = false
        self.addedAt = Date()
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        nickname = try c.decodeIfPresent(String.self, forKey: .nickname)
        needsSignIn = try c.decodeIfPresent(Bool.self, forKey: .needsSignIn) ?? false
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }

    /// The same ID the phone (and the push server) give this login.
    static func makeID(baseURL: String, username: String) -> String {
        let input = baseURL.lowercased() + "\n" + username.lowercased()
        return SHA256.hash(data: Data(input.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    var schoolHost: String { URL(string: baseURL)?.host ?? baseURL }

    /// Nickname, else the name from Bakaláři, else the username, else the school.
    var title: String {
        for candidate in [nickname, displayName, username] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return schoolHost
    }
}

/// The watch's accounts and which one is open. Everything lives in the app group defaults.
enum AccountStore {
    static let defaults = UserDefaults(suiteName: CredentialStorage.appGroupId) ?? .standard

    private enum Key {
        static let accounts = "accounts.v1"
        static let activeID = "accounts.activeID"
    }

    private static var loaded: [Account]?

    static var accounts: [Account] {
        if let loaded { return loaded }
        var list = (defaults.data(forKey: Key.accounts)).flatMap { try? JSONDecoder().decode([Account].self, from: $0) } ?? []
        if list.isEmpty, let legacy = CredentialStorage.migrateLegacyAccount() {
            list = [legacy]
            loaded = list
            write(list)
            defaults.set(legacy.id, forKey: Key.activeID)
        }
        loaded = list
        return list
    }

    static func account(id: String) -> Account? {
        accounts.first { $0.id == id }
    }

    /// The open account; nil when none is stored or the stored one is gone.
    static var activeAccountID: String? {
        // The list first: loading it moves a login from before several accounts into it.
        let list = accounts
        guard let id = defaults.string(forKey: Key.activeID), list.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    static var activeAccount: Account? { activeAccountID.flatMap { account(id: $0) } }

    static func setActive(_ id: String?) {
        guard id != activeAccountID else { return }
        if let id {
            defaults.set(id, forKey: Key.activeID)
        } else {
            defaults.removeObject(forKey: Key.activeID)
        }
        BakiClient.shared.resetSession()
        // A complication following "the open account" shows another one now.
        WidgetCenter.shared.reloadTimelines(ofKind: CredentialStorage.widgetKind)
    }

    /// Adds the account or updates its login, keeping what the user set on it (nickname).
    static func save(_ account: Account) {
        var list = accounts
        if let index = list.firstIndex(where: { $0.id == account.id }) {
            var updated = account
            updated.nickname = list[index].nickname
            updated.displayName = account.displayName ?? list[index].displayName
            updated.addedAt = list[index].addedAt
            list[index] = updated
        } else {
            list.append(account)
        }
        write(list)
    }

    static func update(_ id: String, _ change: (inout Account) -> Void) {
        var list = accounts
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        let before = list[index]
        change(&list[index])
        if list[index] != before {
            write(list)
        }
    }

    static func remove(id: String) {
        if defaults.string(forKey: Key.activeID) == id {
            setActive(nil)
        }
        write(accounts.filter { $0.id != id })
    }

    private static func write(_ list: [Account]) {
        loaded = list
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: Key.accounts)
        }
        // The complication offers one setup per account.
        WidgetCenter.shared.invalidateConfigurationRecommendations()
        WidgetCenter.shared.reloadTimelines(ofKind: CredentialStorage.widgetKind)
    }
}

/// One account's tokens and the timetable copy the complication shows, under `acct.<id>.` keys
/// (app group defaults, which the complication reads, and the keychain).
struct AccountCredentials {
    let accountID: String

    private func key(_ name: String) -> String { "acct.\(accountID).\(name)" }
    private var defaults: UserDefaults { AccountStore.defaults }

    var baseURL: String { AccountStore.account(id: accountID)?.baseURL ?? "" }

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
        nonmutating set { defaults.set(newValue?.timeIntervalSince1970 ?? 0, forKey: key("tokenExpiresAt")) }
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
    }
}
