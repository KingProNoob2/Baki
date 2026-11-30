#if os(iOS)
import SwiftUI
import UIKit

/// Connects the app to a self-hosted baki-notify server (see /server) so new marks, messages and
/// timetable changes arrive as real pushes instead of waiting for iOS to schedule a background refresh.
@Observable
@MainActor
final class PushService {
    static let shared = PushService()

    private enum Key {
        static let serverURL = "push.serverURL"
        static let apiKey = "push.apiKey"
        static let connected = "push.connected"
        static let deviceToken = "push.deviceToken"
        static let syncedDeviceToken = "push.syncedDeviceToken"
    }

    private(set) var isConnected: Bool
    private(set) var deviceToken: String?
    private(set) var syncedDeviceToken: String?

    var serverURL: String {
        get { Self.normalizeURL(CredentialStorage.get(Key.serverURL)) }
        set { CredentialStorage.set(Self.normalizeURL(newValue), forKey: Key.serverURL) }
    }

    private static func normalizeURL(_ raw: String) -> String {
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

    var apiKey: String {
        get { CredentialStorage.get(Key.apiKey) }
        set { CredentialStorage.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.apiKey) }
    }

    private init() {
        isConnected = UserDefaults.standard.bool(forKey: Key.connected)
        deviceToken = UserDefaults.standard.string(forKey: Key.deviceToken)
        syncedDeviceToken = UserDefaults.standard.string(forKey: Key.syncedDeviceToken)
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
        if isConnected && syncedDeviceToken != token {
            Task { await syncIfNeeded() }
        }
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

    private func post(_ path: String, body: [String: Any]) async throws {
        guard let url = URL(string: serverURL + path), serverURL.hasPrefix("http") else {
            throw PushError.invalidServer
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PushError.failed(0) }
        switch http.statusCode {
        case 200..<300: return
        case 401: throw PushError.badKey
        case 403: throw PushError.loginFailed
        default: throw PushError.failed(http.statusCode)
        }
    }

    private func body(password: String? = nil, previousDeviceToken: String? = nil) throws -> [String: Any] {
        guard let deviceToken else { throw PushError.noDeviceToken }
        let notifications = NotificationService.shared
        var body: [String: Any] = [
            "school_url": CredentialStorage.baseURL,
            "username": CredentialStorage.username,
            "device_token": deviceToken,
            "sandbox": usesSandbox,
            "marks": notifications.marksEnabled,
            "komens": notifications.komensEnabled,
            "noticeboard": notifications.noticeboardEnabled,
            "timetable": notifications.timetableEnabled
        ]
        if let previousDeviceToken, !previousDeviceToken.isEmpty, previousDeviceToken != deviceToken {
            body["previous_device_token"] = previousDeviceToken
        }
        if let password { body["password"] = password }
        return body
    }

    /// Registers this device and the account with the server. The password is sent once so the
    /// server can poll Bakaláři; the app doesn't store it.
    func connect(password: String) async throws {
        let generation = BakiClient.shared.sessionGeneration
        let requestBody = try body(password: password)
        let sentToken = requestBody["device_token"] as? String
        try await post("/v1/register", body: requestBody)
        guard BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession else { return }
        isConnected = true
        syncedDeviceToken = sentToken
        UserDefaults.standard.set(true, forKey: Key.connected)
        if let sentToken {
            UserDefaults.standard.set(sentToken, forKey: Key.syncedDeviceToken)
        }
        // The server takes over, so the app stops polling by itself.
        NotificationService.shared.stopForegroundPolling()
        NotificationService.shared.scheduleBackgroundRefresh()
    }

    /// Sends changed notification categories (or a new device token) to the server.
    func syncPreferences() async throws {
        guard isConnected, let currentToken = deviceToken else { return }
        try await post("/v1/update", body: body(previousDeviceToken: syncedDeviceToken))
        syncedDeviceToken = currentToken
        UserDefaults.standard.set(currentToken, forKey: Key.syncedDeviceToken)
    }

    func syncIfNeeded() async {
        guard isConnected, CredentialStorage.hasValidSession, let deviceToken, syncedDeviceToken != deviceToken else {
            return
        }
        try? await syncPreferences()
    }

    func disconnect() async {
        if let body = try? body() {
            try? await post("/v1/unregister", body: body)
        }
        markDisconnected()
    }

    /// Called while signing out, before the credentials are wiped.
    func disconnectOnSignOut() {
        let base = serverURL
        guard isConnected,
              !base.isEmpty,
              base.hasPrefix("http"),
              let url = URL(string: base + "/v1/unregister"),
              let body = try? body(),
              let payloadData = try? JSONSerialization.data(withJSONObject: body) else {
            markDisconnected()
            return
        }
        let key = apiKey
        markDisconnected()
        Task.detached {
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payloadData
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    private func markDisconnected() {
        isConnected = false
        syncedDeviceToken = nil
        UserDefaults.standard.set(false, forKey: Key.connected)
        UserDefaults.standard.removeObject(forKey: Key.syncedDeviceToken)
        NotificationService.shared.scheduleBackgroundRefresh()
        NotificationService.shared.startForegroundPolling()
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
                 ? "Nové známky, zprávy a změny rozvrhu posílá váš server. Aplikace už je sama na pozadí nekontroluje."
                 : "Volitelné. Vlastní server kontroluje Bakaláře každé dvě minuty a pošle upozornění hned. Heslo se odešle jen na váš server a aplikace si ho nepamatuje.")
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
