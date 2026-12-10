#if os(iOS)
import SwiftUI
import UIKit

/// Connects the app to a self-hosted baki-notify server (see /server) so new marks, messages and
/// timetable changes arrive as real pushes instead of waiting for iOS to schedule a background refresh.
/// The server and API key are shared; each account is connected on its own.
@Observable
@MainActor
final class PushService {
    static let shared = PushService()

    private enum Key {
        static let serverURL = "push.serverURL"
        static let apiKey = "push.apiKey"
        static let deviceToken = "push.deviceToken"
        // Per account (see `AccountDefaults`):
        static let connected = "push.connected"
        static let syncedDeviceToken = "push.syncedDeviceToken"
        static let syncedLabel = "push.syncedLabel"
    }

    /// Accounts registered with the server.
    private(set) var connectedAccounts: Set<String>
    private(set) var deviceToken: String?

    /// Whether the open account is connected.
    var isConnected: Bool {
        AccountStore.activeAccountID.map(isConnected) ?? false
    }

    func isConnected(_ accountID: String) -> Bool {
        connectedAccounts.contains(accountID)
    }

    private func syncedDeviceToken(for accountID: String) -> String? {
        UserDefaults.standard.string(forKey: AccountDefaults.scoped(Key.syncedDeviceToken, account: accountID))
    }

    /// Nil until the account was synced with a label and account ID, which older versions didn't send.
    private func syncedLabel(for accountID: String) -> String? {
        UserDefaults.standard.string(forKey: AccountDefaults.scoped(Key.syncedLabel, account: accountID))
    }

    /// What the server puts before the account's notifications: its name once there are several accounts.
    private func label(for account: Account) -> String {
        AccountStore.accounts.count > 1 ? account.title : ""
    }

    /// Stored normalised (see `ServerURL.normalize`).
    var serverURL: String {
        get { CredentialStorage.get(Key.serverURL) }
        set { CredentialStorage.set(ServerURL.normalize(newValue), forKey: Key.serverURL) }
    }

    var apiKey: String {
        get { CredentialStorage.get(Key.apiKey) }
        set { CredentialStorage.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.apiKey) }
    }

    private init() {
        deviceToken = UserDefaults.standard.string(forKey: Key.deviceToken)
        let defaults = UserDefaults.standard
        // Before several accounts, one connection was kept app-wide; it belongs to the signed-in account.
        if defaults.object(forKey: Key.connected) != nil {
            if defaults.bool(forKey: Key.connected), let id = AccountStore.activeAccountID {
                defaults.set(true, forKey: AccountDefaults.scoped(Key.connected, account: id))
                defaults.set(defaults.string(forKey: Key.syncedDeviceToken),
                             forKey: AccountDefaults.scoped(Key.syncedDeviceToken, account: id))
            }
            defaults.removeObject(forKey: Key.connected)
            defaults.removeObject(forKey: Key.syncedDeviceToken)
        }
        connectedAccounts = Set(AccountStore.accounts.map(\.id).filter {
            defaults.bool(forKey: AccountDefaults.scoped(Key.connected, account: $0))
        })
    }

    enum PushError: LocalizedError {
        case invalidServer
        case noDeviceToken
        case badKey
        case loginFailed
        case failed(Int)

        var errorDescription: String? {
            switch self {
            case .invalidServer: return "Neplatná adresa serveru"
            case .noDeviceToken: return "Zařízení zatím nemá push token. Povolte oznámení a zkuste to znovu."
            case .badKey: return "Nesprávný API klíč"
            case .loginFailed: return "Server se nepodařilo přihlásit do Bakalářů. Zkontrolujte heslo."
            case .failed(let code): return "Chyba serveru (\(code))"
            }
        }
    }

    // MARK: - Device token

    func registerForPush() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    func didReceiveDeviceToken(_ data: Data) {
        let token = data.map { String(format: "%02x", $0) }.joined()
        deviceToken = token
        UserDefaults.standard.set(token, forKey: Key.deviceToken)
        Task { await syncIfNeeded() }
    }

    /// Apple uses a separate server for builds signed with the development push entitlement
    /// (anything run from Xcode), read here from the embedded provisioning profile.
    private var usesSandbox: Bool {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .isoLatin1),
              let range = text.range(of: #"aps-environment</key>\s*<string>\w+"#, options: .regularExpression)
        else { return false }
        return text[range].hasSuffix("development")
    }

    // MARK: - Server calls

    /// A JSON POST to the push server, authorized with the API key.
    private func makeRequest(_ path: String, body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        guard let url = ServerURL.validated(serverURL, path: path) else {
            throw PushError.invalidServer
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func post(_ path: String, body: [String: Any]) async throws {
        let request = try makeRequest(path, body: body, timeout: 20)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PushError.failed(0) }
        switch http.statusCode {
        case 200..<300: return
        case 401: throw PushError.badKey
        case 403: throw PushError.loginFailed
        default: throw PushError.failed(http.statusCode)
        }
    }

    private func body(for account: Account, password: String? = nil, previousDeviceToken: String? = nil) throws -> [String: Any] {
        guard let deviceToken else { throw PushError.noDeviceToken }
        let categories = NotificationService.shared.enabledCategories(for: account.id)
        var body: [String: Any] = [
            "school_url": account.baseURL,
            "username": account.username,
            "device_token": deviceToken,
            "sandbox": usesSandbox,
            "marks": categories.marks,
            "komens": categories.komens,
            "noticeboard": categories.noticeboard,
            "timetable": categories.timetable,
            "label": label(for: account),
            "account_id": account.id
        ]
        if let previousDeviceToken, !previousDeviceToken.isEmpty, previousDeviceToken != deviceToken {
            body["previous_device_token"] = previousDeviceToken
        }
        if let password { body["password"] = password }
        return body
    }

    /// Registers this device and the open account with the server. The password is sent once so the
    /// server can poll Bakaláři; the app doesn't store it.
    func connect(password: String) async throws {
        guard let account = AccountStore.activeAccount else { return }
        let client = BakiClient.client(for: account.id)
        let stamp = client.sessionStamp
        guard let sentToken = deviceToken else { throw PushError.noDeviceToken }
        let body = try body(for: account, password: password)
        try await post("/v1/register", body: body)
        guard client.sessionStamp == stamp, AccountStore.account(id: account.id) != nil,
              AccountCredentials(accountID: account.id).hasValidSession else { return }
        markConnected(account.id, token: sentToken, label: body["label"] as? String ?? "")
    }

    /// Sends the account's (by default the open one's) notification categories, label and device token
    /// to the server.
    func syncPreferences(for accountID: String? = nil) async throws {
        guard let accountID = accountID ?? AccountStore.activeAccountID, isConnected(accountID), let account = AccountStore.account(id: accountID),
              let currentToken = deviceToken else { return }
        let body = try body(for: account, previousDeviceToken: syncedDeviceToken(for: accountID))
        try await post("/v1/update", body: body)
        guard isConnected(accountID) else { return }
        markConnected(accountID, token: currentToken, label: body["label"] as? String ?? "")
    }

    /// Updates every connected account whose device token or label the server doesn't have yet.
    func syncIfNeeded() async {
        guard let deviceToken else { return }
        for account in AccountStore.accounts where isConnected(account.id) && !account.needsSignIn {
            if syncedDeviceToken(for: account.id) != deviceToken || syncedLabel(for: account.id) != label(for: account) {
                try? await syncPreferences(for: account.id)
            }
        }
    }

    /// Unregisters the open account.
    func disconnect() async {
        guard let account = AccountStore.activeAccount else { return }
        if let body = try? body(for: account) {
            try? await post("/v1/unregister", body: body)
        }
        markDisconnected(account.id)
    }

    /// Called while an account is removed, before its login and settings are wiped, so the request is
    /// built right away and sent without waiting for it.
    func disconnectOnSignOut(accountID: String) {
        guard isConnected(accountID) else { return }
        let request = AccountStore.account(id: accountID).flatMap { account in
            try? makeRequest("/v1/unregister", body: body(for: account), timeout: 10)
        }
        markDisconnected(accountID)
        if let request {
            Task.detached {
                _ = try? await URLSession.shared.data(for: request)
            }
        }
    }

    private func markConnected(_ accountID: String, token: String, label: String) {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: AccountDefaults.scoped(Key.connected, account: accountID))
        defaults.set(token, forKey: AccountDefaults.scoped(Key.syncedDeviceToken, account: accountID))
        defaults.set(label, forKey: AccountDefaults.scoped(Key.syncedLabel, account: accountID))
        if !connectedAccounts.contains(accountID) {
            connectedAccounts.insert(accountID)
            // The server takes over, so the app stops checking this account by itself.
            NotificationService.shared.localCheckingDidChange()
        }
    }

    private func markDisconnected(_ accountID: String) {
        let defaults = UserDefaults.standard
        for key in [Key.connected, Key.syncedDeviceToken, Key.syncedLabel] {
            defaults.removeObject(forKey: AccountDefaults.scoped(key, account: accountID))
        }
        connectedAccounts.remove(accountID)
        NotificationService.shared.localCheckingDidChange()
    }
}

/// Settings section for connecting to the push server.
struct PushServerSection: View {
    @State private var push = PushService.shared
    @State private var serverURL = PushService.shared.serverURL
    @State private var apiKey = PushService.shared.apiKey
    @State private var password = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            if push.isConnected {
                Label("Připojeno k serveru", systemImage: "checkmark.icloud")
                    .foregroundStyle(.green)
                Button(role: .destructive) {
                    Task {
                        isWorking = true
                        await push.disconnect()
                        isWorking = false
                    }
                } label: {
                    Label("Odpojit", systemImage: "icloud.slash")
                }
                .disabled(isWorking)
            } else {
                TextField("Adresa serveru (https://…)", text: $serverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("API klíč", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Heslo do Bakalářů", text: $password)
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Label("Připojit", systemImage: "icloud.and.arrow.up")
                        Spacer()
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || serverURL.isEmpty || apiKey.isEmpty || password.isEmpty)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Push server")
        } footer: {
            Text(push.isConnected
                 ? "Nové známky, zprávy a změny rozvrhu tohoto účtu posílá váš server. Aplikace už ho sama na pozadí nekontroluje."
                 : "Volitelné. Vlastní server kontroluje Bakaláře každé dvě minuty a pošle upozornění hned. Platí jen pro tento účet. Heslo se odešle jen na váš server a aplikace si ho nepamatuje.")
        }
    }

    private func connect() async {
        isWorking = true
        errorMessage = nil
        push.serverURL = serverURL
        push.apiKey = apiKey
        do {
            try await push.connect(password: password)
            password = ""
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }
}
#endif
