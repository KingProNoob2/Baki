import SwiftUI

/// Decides what the watch shows: the open account's overview, the account picker, or sign-in. The
/// whole stack is rebuilt whenever another account opens.
struct RootView: View {
    enum Route: Hashable {
        case starting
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
                OverviewSkeleton()
                    .task { start() }

            case .opening(let id):
                OverviewSkeleton()
                    .task { await open(id) }

            case .picker:
                AccountPickerScreen()

            case .signIn(let id):
                signIn(for: id)

            case .main:
                Overview()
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

    /// The last used account, else the only one, else the picker; sign-in when there is none.
    private func start() {
        let accounts = AccountStore.accounts
        if accounts.isEmpty {
            route = .signIn(accountID: nil)
        } else if let id = AccountStore.activeAccountID {
            route = .opening(accountID: id)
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
        if AccountStore.account(id: id)?.displayName == nil {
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
    case menu, marks, timetable, komens, homework, accounts

    @ViewBuilder
    var view: some View {
        switch self {
        case .menu: MainScreen()
        case .marks: MarksScreen()
        case .timetable: TimetableScreen()
        case .komens: KomensScreen()
        case .homework: HomeworkScreen()
        case .accounts: AccountsScreen()
        }
    }
}

struct MainScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showingSignOutConfirmation = false

    private let columns = [GridItem(.adaptive(minimum: 120))]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 5) {
                NavigationLink("Známky", value: WatchScreen.marks)
                    .tint(.blue)
                NavigationLink("Rozvrh", value: WatchScreen.timetable)
                    .tint(.orange)
                NavigationLink("Komens", value: WatchScreen.komens)
                    .tint(.red)
                NavigationLink("Úkoly", value: WatchScreen.homework)
                    .tint(.green)
            }
            .padding(.top, 60)

            // Like the grid's links; the open account's name under the label.
            NavigationLink(value: WatchScreen.accounts) {
                VStack(spacing: 1) {
                    Text("Účty")
                    if let account = AccountStore.activeAccount {
                        Text(account.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .tint(.purple)
            .padding(.top, 5)

            Button(role: .destructive) {
                showingSignOutConfirmation = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                    Text("Odhlásit se")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
        }
        .bakiHeader("Menu")
        .confirmationDialog(
            "Odhlásit se?",
            isPresented: $showingSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Odhlásit se", role: .destructive) {
                signOut()
            }
            Button("Zrušit", role: .cancel) {}
        } message: {
            if AccountStore.accounts.count > 1 {
                Text("Účet se z hodinek odebere. Ostatní účty zůstanou přihlášené.")
            }
        }
    }

    private func signOut() {
        CredentialStorage.signOut()
        dismiss()
    }
}

#Preview {
    NavigationStack {
        MainScreen()
            .navigationDestination(for: WatchScreen.self) { $0.view }
    }
}
