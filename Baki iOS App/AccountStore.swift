import Foundation
import CryptoKit
import SwiftUI

/// One saved Bakaláři login. Its tokens live in `AccountCredentials`, under keys prefixed with `id`.
struct Account: Codable, Identifiable, Hashable {
    /// Derived from the school URL and username exactly like the push server's registration ID, so a
    /// push can be matched back to its account.
    let id: String
    var baseURL: String
    var username: String
    /// The student's name from Bakaláři, once known.
    var displayName: String?
    var schoolName: String?
    /// Who the login belongs to, as shown to the user ("Žák", "Rodič"), once known.
    var userType: String?
    /// A label the user picked, shown instead of `displayName`.
    var nickname: String?
    /// Tints the app while this account is open. Nil keeps the app's own accent color.
    var color: AccountColor?
    /// Set when the school rejected the saved login, so the user has to type the password again.
    var needsSignIn: Bool
    var addedAt: Date

    init(baseURL: String, username: String, addedAt: Date = Date()) {
        let base = ServerURL.normalize(baseURL)
        self.id = Self.makeID(baseURL: base, username: username)
        self.baseURL = base
        self.username = username
        self.needsSignIn = false
        self.addedAt = addedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        username = try c.decode(String.self, forKey: .username)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        schoolName = try c.decodeIfPresent(String.self, forKey: .schoolName)
        userType = try c.decodeIfPresent(String.self, forKey: .userType)
        nickname = try c.decodeIfPresent(String.self, forKey: .nickname)
        color = try? c.decodeIfPresent(AccountColor.self, forKey: .color)
        needsSignIn = try c.decodeIfPresent(Bool.self, forKey: .needsSignIn) ?? false
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
    }

    /// The first 8 bytes of SHA-256 over the lowercased school URL and username, in hex. Matches
    /// `registrationID` in server/manager.go.
    static func makeID(baseURL: String, username: String) -> String {
        let input = ServerURL.normalize(baseURL).lowercased() + "\n" + username.lowercased()
        return SHA256.hash(data: Data(input.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Nickname, else the name from Bakaláři, else the username.
    var title: String {
        nickname?.nonEmptyTrimmed ?? displayName?.nonEmptyTrimmed ?? username
    }

    var schoolHost: String {
        URL(string: baseURL)?.host() ?? baseURL
    }

    /// School name (or address), plus the student's name when a nickname replaced it in `title`.
    var subtitle: String {
        let school = schoolName?.nonEmptyTrimmed ?? schoolHost
        if nickname?.nonEmptyTrimmed != nil, let name = displayName?.nonEmptyTrimmed {
            return "\(name) · \(school)"
        }
        return school
    }

    /// The account color, or the app's own accent color. (Not `Color.accentColor`, which follows the
    /// open account's tint.)
    var tint: Color { color?.color ?? Self.appAccent }

    /// The app's accent: the AccentColor asset is left empty, so it is the system blue.
    static let appAccent = Color.blue
}

/// The colors an account can have besides the default blue.
enum AccountColor: String, Codable, CaseIterable, Identifiable {
    case indigo, purple, pink, red, orange, yellow, green, mint, teal, brown, gray

    var id: Self { self }

    var color: Color {
        switch self {
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .mint: return .mint
        case .teal: return .teal
        case .brown: return .brown
        case .gray: return .gray
        }
    }

    var title: String {
        switch self {
        case .indigo: return "Indigová"
        case .purple: return "Fialová"
        case .pink: return "Růžová"
        case .red: return "Červená"
        case .orange: return "Oranžová"
        case .yellow: return "Žlutá"
        case .green: return "Zelená"
        case .mint: return "Mátová"
        case .teal: return "Tyrkysová"
        case .brown: return "Hnědá"
        case .gray: return "Šedá"
        }
    }
}

/// Which account opens when the app starts.
enum AccountLaunchMode: String, CaseIterable, Identifiable {
    /// The account that was open last.
    case lastUsed
    /// The account chosen as default; the picker if there is none.
    case defaultAccount
    /// Always ask.
    case picker

    var id: Self { self }

    var title: String {
        switch self {
        case .lastUsed: return "Naposledy použitý"
        case .defaultAccount: return "Výchozí účet"
        case .picker: return "Zeptat se"
        }
    }
}

/// The saved accounts and which one is open. Kept in the app-group defaults.
enum AccountStore {
    private static let accountsKey = "accounts.v1"
    private static let activeKey = "accounts.activeID"
    private static let launchModeKey = "accounts.launchMode"
    private static let defaultKey = "accounts.defaultID"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: CredentialStorage.appGroupId) ?? .standard
    }

    private static var loaded: [Account]?

    /// In the order they were added.
    static var accounts: [Account] {
        if let loaded { return loaded }
        let accounts: [Account]
        if let data = defaults.data(forKey: accountsKey) {
            accounts = (try? JSONDecoder().decode([Account].self, from: data)) ?? []
        } else {
            accounts = CredentialStorage.migrateLegacyAccount().map { [$0] } ?? []
            if let first = accounts.first {
                defaults.set(first.id, forKey: activeKey)
            }
            write(accounts)
        }
        loaded = accounts
        // Accounts from before each had its own colour.
        if withDistinctColors(accounts) != accounts {
            write(accounts)
        }
        AccountDefaults.migrateGlobalSettingsIfNeeded(into: storedActiveID(in: accounts))
        return loaded ?? accounts
    }

    /// The order colours are handed out in. Nil is the default blue.
    private static let colorOrder: [AccountColor?] = [
        nil, .orange, .green, .pink, .purple, .teal, .yellow, .red, .indigo, .mint, .brown, .gray,
    ]

    /// The colours other accounts have, which `id` therefore can't take.
    static func colorsTaken(byAccountsOtherThan id: String) -> Set<AccountColor?> {
        Set(accounts.filter { $0.id != id }.map(\.color))
    }

    /// No two accounts with the same colour: the first account with a colour keeps it, and every
    /// later one gets the next colour nobody has. With more accounts than colours, the rest repeat.
    private static func withDistinctColors(_ list: [Account]) -> [Account] {
        var result = list
        var taken = Set(list.map(\.color))
        var owned = Set<AccountColor?>()
        for index in result.indices where !owned.insert(result[index].color).inserted {
            guard let free = colorOrder.first(where: { !taken.contains($0) }) else { continue }
            result[index].color = free
            taken.insert(free)
        }
        return result
    }

    private static func storedActiveID(in list: [Account]) -> String? {
        guard let id = defaults.string(forKey: activeKey), list.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// The open account, or nil while nobody is signed in or the picker is showing.
    static var activeAccountID: String? {
        storedActiveID(in: accounts)
    }

    static var activeAccount: Account? {
        activeAccountID.flatMap { account(id: $0) }
    }

    static func account(id: String) -> Account? {
        accounts.first { $0.id == id }
    }

    static var launchMode: AccountLaunchMode {
        get { defaults.string(forKey: launchModeKey).flatMap(AccountLaunchMode.init) ?? .lastUsed }
        set {
            defaults.set(newValue.rawValue, forKey: launchModeKey)
            AccountList.instance?.launchMode = newValue
        }
    }

    /// The account the "default account" launch mode opens.
    static var defaultAccountID: String? {
        get {
            guard let id = defaults.string(forKey: defaultKey), account(id: id) != nil else { return nil }
            return id
        }
        set {
            defaults.set(newValue, forKey: defaultKey)
            AccountList.instance?.defaultID = newValue
        }
    }

    /// The account to open at launch, or nil when the picker (or, with no accounts, sign-in) should show.
    static var launchAccountID: String? {
        let list = accounts
        guard list.count > 1 else { return list.first?.id }
        switch launchMode {
        case .lastUsed: return activeAccountID ?? defaultAccountID
        case .defaultAccount: return defaultAccountID
        case .picker: return nil
        }
    }

    /// Adds the account, or updates the saved one with the same ID (keeping what the user set on it).
    static func save(_ account: Account) {
        var list = accounts
        if let index = list.firstIndex(where: { $0.id == account.id }) {
            var updated = account
            let old = list[index]
            updated.nickname = account.nickname ?? old.nickname
            updated.displayName = account.displayName ?? old.displayName
            updated.schoolName = account.schoolName ?? old.schoolName
            updated.userType = account.userType ?? old.userType
            updated.color = account.color ?? old.color
            updated.addedAt = old.addedAt
            list[index] = updated
        } else {
            list.append(account)
        }
        write(list)
    }

    /// Changes a saved account in place.
    static func update(_ id: String, _ change: (inout Account) -> Void) {
        var list = accounts
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        var account = list[index]
        change(&account)
        guard account != list[index] else { return }
        list[index] = account
        write(list)
    }

    /// Opens the account (nil closes it, e.g. for the picker).
    static func setActive(_ id: String?) {
        defaults.set(id, forKey: activeKey)
        AccountList.instance?.activeID = activeAccountID
    }

    /// Forgets the account. If it was the open one, no account is open afterwards.
    static func remove(id: String) {
        write(accounts.filter { $0.id != id })
        if defaults.string(forKey: activeKey) == id {
            defaults.removeObject(forKey: activeKey)
        }
        if defaults.string(forKey: defaultKey) == id {
            defaults.removeObject(forKey: defaultKey)
        }
        AccountList.instance?.sync()
    }

    static func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = accounts
        list.move(fromOffsets: source, toOffset: destination)
        write(list)
    }

    private static func write(_ list: [Account]) {
        let list = withDistinctColors(list)
        loaded = list
        if let data = try? JSONEncoder().encode(list) {
            defaults.set(data, forKey: accountsKey)
        }
        AccountList.instance?.sync()
        #if os(iOS)
        // The watch shows the same names and colours.
        PhoneLinkManager.shared.pushAccountsToWatch()
        #endif
    }
}

/// `AccountStore` for SwiftUI: views reading it update when accounts change or another one opens.
@Observable
final class AccountList {
    fileprivate static var instance: AccountList?

    static var shared: AccountList {
        if let instance { return instance }
        let list = AccountList()
        instance = list
        list.sync()
        return list
    }

    fileprivate(set) var accounts: [Account] = []
    fileprivate(set) var activeID: String?
    fileprivate(set) var defaultID: String?
    fileprivate(set) var launchMode: AccountLaunchMode = .lastUsed

    private init() {}

    var activeAccount: Account? {
        activeID.flatMap { id in accounts.first { $0.id == id } }
    }

    fileprivate func sync() {
        let list = AccountStore.accounts
        if accounts != list { accounts = list }
        let active = AccountStore.activeAccountID
        if activeID != active { activeID = active }
        let defaultID = AccountStore.defaultAccountID
        if self.defaultID != defaultID { self.defaultID = defaultID }
        let mode = AccountStore.launchMode
        if launchMode != mode { launchMode = mode }
    }
}

/// Settings kept separately for each account, in the app's own defaults under `acct.<id>.<key>`.
enum AccountDefaults {
    private static let migratedKey = "accounts.settingsMigrated.v1"

    /// `key` for the open account (unchanged while none is open).
    static func scoped(_ key: String) -> String {
        scoped(key, account: AccountStore.activeAccountID)
    }

    static func scoped(_ key: String, account id: String?) -> String {
        guard let id else { return key }
        return "acct.\(id).\(key)"
    }

    /// Deletes every setting saved for the account.
    static func removeAll(for id: String) {
        let defaults = UserDefaults.standard
        let prefix = "acct.\(id)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// Settings that are per account now but were app-wide before: tab and view restoring, and the
    /// notification choices and history. They move to the account that was signed in.
    private static let globalKeys = [
        "restoreLastTab", "lastTab", "lastSection",
        "notifications.marks", "notifications.komens", "notifications.noticeboard", "notifications.timetable",
        "notifications.lastCheckDate", "notifications.snapshot.v1"
    ]

    static func migrateGlobalSettingsIfNeeded(into activeID: String?) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedKey) else { return }
        defaults.set(true, forKey: migratedKey)
        let modeKeys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("mode.") }
        for key in globalKeys + modeKeys {
            guard let value = defaults.object(forKey: key) else { continue }
            if let activeID {
                defaults.set(value, forKey: scoped(key, account: activeID))
            }
            defaults.removeObject(forKey: key)
        }
    }
}
