import AppIntents
import WidgetKit

struct ConfigurationAppIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Rozvrh" }
    static var description: IntentDescription { "Příští hodina z rozvrhu." }

    /// Nil follows the account open in the watch app.
    @Parameter(title: "Účet")
    var account: AccountEntity?

    init() {}

    init(account: AccountEntity?) {
        self.account = account
    }
}

/// One of the watch's accounts, as the complication's setup offers it.
struct AccountEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Účet" }
    static var defaultQuery: AccountQuery { AccountQuery() }

    let id: String
    let title: String
    let school: String

    init(_ account: WidgetAccount) {
        id = account.id
        title = account.title
        school = account.schoolHost
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(school)")
    }
}

struct AccountQuery: EntityQuery {
    func entities(for identifiers: [AccountEntity.ID]) async throws -> [AccountEntity] {
        WidgetAccount.all.filter { identifiers.contains($0.id) }.map(AccountEntity.init)
    }

    func suggestedEntities() async throws -> [AccountEntity] {
        WidgetAccount.all.map(AccountEntity.init)
    }
}

/// The watch app's account list (`AccountStore` there), read from the app group.
struct WidgetAccount: Decodable {
    let id: String
    let baseURL: String
    let username: String?
    let displayName: String?
    let nickname: String?

    static let appGroupId = "group.com.kpn2.baki"
    static var defaults: UserDefaults? { UserDefaults(suiteName: appGroupId) }

    static var all: [WidgetAccount] {
        guard let data = defaults?.data(forKey: "accounts.v1") else { return [] }
        return (try? JSONDecoder().decode([WidgetAccount].self, from: data)) ?? []
    }

    static var activeID: String? { defaults?.string(forKey: "accounts.activeID") }

    var schoolHost: String { URL(string: baseURL)?.host ?? baseURL }

    var title: String {
        for candidate in [nickname, displayName, username] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return value
            }
        }
        return schoolHost
    }

    /// The configured account if it still exists, else the one open in the app.
    static func resolve(_ configuration: ConfigurationAppIntent) -> WidgetAccount? {
        let accounts = all
        if let id = configuration.account?.id, let account = accounts.first(where: { $0.id == id }) {
            return account
        }
        return accounts.first { $0.id == activeID }
    }
}
