import SwiftUI

/// Decides what the watch shows: the open account's home, the account picker, or sign-in. The
/// whole stack is rebuilt whenever another account opens.
struct RootView: View {
    enum Route: Hashable {
        case starting
        /// First launch: asking the iPhone app for its accounts before falling back to typing.
        case importing
        /// Refreshing the account's login before showing it.
        case opening(accountID: String)
        case picker
        /// Sign-in: a new account (nil), or the account whose saved login stopped working.
        case signIn(accountID: String?)
        case main(accountID: String)
    }

    @State private var route: Route = .starting
    /// The account that was showing before switching or adding, so cancelling a sign-in goes back to it.
    @State private var previousAccountID: String?

    var body: some View {
        NavigationStack {
            switch route {
            case .starting:
                HomeSkeleton()
                    .task { start(isLaunch: true) }

            case .importing:
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Načítám účty z iPhonu…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .task { await importFromPhone() }

            case .opening(let id):
                HomeSkeleton()
                    .task { await open(id) }

            case .picker:
                AccountPickerScreen()

            case .signIn(let id):
                signIn(for: id)

            case .main:
                HomeScreen()
                    .navigationDestination(for: WatchScreen.self) { $0.view }
            }
        }
        .id(route)
        .onReceive(NotificationCenter.default.publisher(for: .bakiDidSignOut)) { _ in
            // The open account was removed, or its login expired (then it opens its sign-in).
            start()
        }
        .onReceive(NotificationCenter.default.publisher(for: .bakiDidSignIn)) { _ in
            guard let id = AccountStore.activeAccountID else { return }
            previousAccountID = nil
            route = .main(accountID: id)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bakiOpenAccount)) { note in
            guard let id = note.object as? String else { return }
            rememberCurrentAccount()
            route = .opening(accountID: id)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bakiAddAccount)) { _ in
            rememberCurrentAccount()
            route = .signIn(accountID: nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bakiAccountsImported)) { _ in
            showImportedAccounts()
        }
    }

    @ViewBuilder
    private func signIn(for id: String?) -> some View {
        Group {
            if let id, let account = AccountStore.account(id: id) {
                LoginView(schoolURL: account.baseURL, initialUsername: account.username, expiredAccount: account)
            } else {
                SchoolSelectScreen()
            }
        }
        .toolbar {
            if canCancelSignIn(for: id) {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zrušit", systemImage: "xmark") { cancelSignIn() }
                }
            }
        }
    }

    /// The last used account, else the only one, else the picker. With no account at all, a launch
    /// first asks the iPhone for its accounts; removing the last account goes straight to sign-in,
    /// so the removed account doesn't come right back.
    private func start(isLaunch: Bool = false) {
        let accounts = AccountStore.accounts
        if accounts.isEmpty {
            route = isLaunch ? .importing : .signIn(accountID: nil)
        } else if let id = AccountStore.activeAccountID {
            route = .opening(accountID: id)
        } else if accounts.count == 1 {
            route = .opening(accountID: accounts[0].id)
        } else {
            route = .picker
        }
    }

    /// First launch: takes the iPhone app's accounts (school, username and name) so only the
    /// password is left to type. Typing everything is the fallback when the phone can't be asked
    /// or has no account.
    private func importFromPhone() async {
        let items = (try? await PhoneLinkManager.shared.fetchPhoneAccounts()) ?? []
        guard !Task.isCancelled, route == .importing else { return }
        _ = AccountStore.importFromPhone(items)
        showImportedAccounts()
    }

    /// After an import: the only account's sign-in, the list when there are several, and typing
    /// everything when nothing came over.
    private func showImportedAccounts() {
        let accounts = AccountStore.accounts
        if accounts.isEmpty {
            route = .signIn(accountID: nil)
        } else if accounts.count == 1 {
            route = .opening(accountID: accounts[0].id)
        } else {
            route = .picker
        }
    }

    /// Makes the account the open one and shows it, or its sign-in if its login no longer works.
    private func open(_ id: String) async {
        guard let account = AccountStore.account(id: id) else {
            start()
            return
        }
        AccountStore.setActive(id)
        let credentials = AccountCredentials(accountID: id)
        guard !account.needsSignIn, credentials.hasValidSession else {
            route = .signIn(accountID: id)
            return
        }
        await BakiClient.shared.ensureFreshSession()
        guard !Task.isCancelled, AccountStore.activeAccountID == id else { return }
        guard credentials.hasValidSession, AccountStore.account(id: id)?.needsSignIn != true else {
            route = .signIn(accountID: id)
            return
        }
        previousAccountID = nil
        route = .main(accountID: id)
        // Colours, nicknames and kinds of login follow the iPhone; this never adds an account.
        Task {
            if let items = try? await PhoneLinkManager.shared.fetchPhoneAccounts() {
                _ = AccountStore.importFromPhone(items, addsNew: false)
            }
        }
        if let opened = AccountStore.account(id: id), opened.displayName == nil || opened.userType == nil {
            Task { await BakiClient.shared.refreshProfile() }
        }
    }

    private func rememberCurrentAccount() {
        if case .main(let id) = route {
            previousAccountID = id
        }
    }

    /// Whether there is somewhere to go back to: the account showing before, or any other account.
    private func canCancelSignIn(for id: String?) -> Bool {
        AccountStore.accounts.contains { $0.id != id }
    }

    private func cancelSignIn() {
        let current: String? = {
            if case .signIn(let id) = route { return id }
            return nil
        }()
        if let previous = previousAccountID, previous != current, AccountStore.account(id: previous) != nil {
            route = .opening(accountID: previous)
        } else {
            let others = AccountStore.accounts.filter { $0.id != current }
            route = others.count == 1 ? .opening(accountID: others[0].id) : .picker
        }
        previousAccountID = nil
    }
}

/// The watch's full screens, opened by value. A `NavigationLink` with a destination closure builds
/// its screen — which reads and decodes its cache — every time the linking view redraws; opening by
/// value builds a screen only when it is actually pushed.
enum WatchScreen: Hashable {
    case marks, timetable, komens, homework, accounts

    @ViewBuilder
    var view: some View {
        switch self {
        case .marks: MarksScreen()
        case .timetable: TimetableScreen()
        case .komens: KomensScreen()
        case .homework: HomeworkScreen()
        case .accounts: AccountsScreen()
        }
    }
}
