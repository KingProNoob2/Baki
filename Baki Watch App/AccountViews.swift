import SwiftUI

/// An account in the style of the app's other lists: the full name as the headline, the school (or
/// a sign-in prompt) below, and a checkmark on the open account, like the system's own pickers.
extension Account {
    /// The colours an account can have on the iPhone, by their names there.
    private static let namedColors: [String: Color] = [
        "blue": .blue, "indigo": .indigo, "purple": .purple, "pink": .pink, "red": .red,
        "orange": .orange, "yellow": .yellow, "green": .green, "mint": .mint, "teal": .teal,
        "brown": .brown, "gray": .gray,
    ]
    /// Given out, in this order, to accounts with no colour from the iPhone. Blue first: it is
    /// what the iPhone shows for such an account.
    private static let spareColors = ["blue", "orange", "green", "pink", "purple", "teal", "yellow", "mint"]

    /// The colour that stands for this account: the one picked on the iPhone, else one no other
    /// account here has, so two accounts never look the same.
    var tint: Color {
        if let color, let named = Self.namedColors[color] { return named }
        let accounts = AccountStore.accounts
        let taken = Set(accounts.compactMap(\.color))
        let spare = Self.spareColors.filter { !taken.contains($0) }
        let position = accounts.filter { $0.color == nil }.firstIndex { $0.id == id } ?? 0
        return Self.namedColors[spare.isEmpty ? "blue" : spare[position % spare.count]] ?? .blue
    }
}

/// The dot in an account's colour.
struct AccountDot: View {
    let account: Account
    var size: CGFloat = 10

    var body: some View {
        Circle()
            .fill(account.tint)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct AccountRowLabel: View {
    let account: Account
    var isActive = false

    var body: some View {
        HStack(spacing: 8) {
            // The open account's dot is a check mark in the same colour. A check mark at the end of
            // the row took width from the name and wrapped it.
            ZStack {
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(account.tint)
                        .accessibilityLabel("Otevřený")
                } else {
                    AccountDot(account: account)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.title)
                    .font(.headline)
                    .lineLimit(2)
                // Kind of login and username: two logins of one person otherwise look the same.
                Text(account.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if account.needsSignIn {
                    Text("Přihlaste se")
                        .font(.caption2)
                        .foregroundStyle(BakiStatus.changed)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

/// "Přidat účet" as a full row at the end of an accounts list.
private struct AddAccountRow: View {
    var body: some View {
        Button(action: addAccount) {
            Label("Přidat účet", systemImage: "plus")
        }
    }
}

/// "Načíst z iPhonu": brings over the accounts of the iPhone app (school, username and name), each
/// still to be signed in with its password here. What happened is said under the button. Works as
/// rows of a list and as views in a stack.
struct PhoneImportRows: View {
    /// Called after an import with how many accounts it added.
    let onImport: (Int) -> Void

    @State private var isLoading = false
    @State private var message: String?

    var body: some View {
        Button {
            Task { await load() }
        } label: {
            Label(isLoading ? "Načítám…" : "Načíst z iPhonu", systemImage: "iphone")
        }
        .disabled(isLoading)

        if let message {
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let items = try await PhoneLinkManager.shared.fetchPhoneAccounts()
            let added = AccountStore.importFromPhone(items)
            onImport(added)
            if items.isEmpty {
                message = "Na iPhonu není žádný účet."
            } else if added == 0 {
                message = "Všechny účty z iPhonu už tu jsou."
            } else {
                message = Self.addedText(added)
            }
        } catch {
            // An unexpected failure shows the system's code, which says what to look at.
            message = (error as? PhoneLinkManager.AccountsError)?.errorDescription
                ?? "Načtení z iPhonu se nepodařilo (\((error as NSError).code))."
        }
    }

    private static func addedText(_ count: Int) -> String {
        switch count {
        case 1: return "Přidán 1 účet. Otevřete ho a zadejte heslo."
        case 2...4: return "Přidány \(count) účty. Otevřete je a zadejte heslo."
        default: return "Přidáno \(count) účtů. Otevřete je a zadejte heslo."
        }
    }
}

private func openAccount(_ id: String) {
    NotificationCenter.default.post(name: .bakiOpenAccount, object: id)
}

private func addAccount() {
    NotificationCenter.default.post(name: .bakiAddAccount, object: nil)
}

/// Shown at launch when there are several accounts and none was open.
struct AccountPickerScreen: View {
    @State private var accounts = AccountStore.accounts

    var body: some View {
        accountList
            // Names and colours the iPhone sent while this list is showing.
            .onReceive(NotificationCenter.default.publisher(for: .bakiAccountsChanged)) { _ in
                accounts = AccountStore.accounts
            }
    }

    private var accountList: some View {
        List {
            Section {
                ForEach(accounts) { account in
                    Button {
                        openAccount(account.id)
                    } label: {
                        AccountRowLabel(account: account)
                    }
                }
            }

            Section {
                AddAccountRow()
                PhoneImportRows { _ in
                    accounts = AccountStore.accounts
                }
            }
        }
        .screenTitle("Účty")
        .navigationBarTitleDisplayMode(.large)
    }
}

/// The accounts on the watch, from home's toolbar: switch to one, add one, or remove one.
struct AccountsScreen: View {
    @State private var accounts = AccountStore.accounts
    @State private var activeID = AccountStore.activeAccountID
    @State private var accountToRemove: Account?

    var body: some View {
        accountList
            // Names and colours the iPhone sent while this list is showing.
            .onReceive(NotificationCenter.default.publisher(for: .bakiAccountsChanged)) { _ in
                accounts = AccountStore.accounts
            }
    }

    private var accountList: some View {
        List {
            Section {
                ForEach(accounts) { account in
                    Button {
                        if account.id != activeID {
                            openAccount(account.id)
                        }
                    } label: {
                        AccountRowLabel(account: account, isActive: account.id == activeID)
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            accountToRemove = account
                        } label: {
                            Label("Odebrat", systemImage: "trash")
                        }
                    }
                }
            }

            Section {
                AddAccountRow()
                PhoneImportRows { _ in
                    accounts = AccountStore.accounts
                }
            }
        }
        .screenTitle("Účty")
        .navigationBarTitleDisplayMode(.large)
        .confirmationDialog(
            "Odebrat účet \(accountToRemove?.title ?? "")?",
            isPresented: Binding(get: { accountToRemove != nil }, set: { if !$0 { accountToRemove = nil } }),
            titleVisibility: .visible
        ) {
            Button("Odebrat", role: .destructive) {
                if let account = accountToRemove {
                    remove(account)
                }
            }
            Button("Zrušit", role: .cancel) {}
        } message: {
            Text("Odhlásí se jen tento účet.")
        }
    }

    private func remove(_ account: Account) {
        accountToRemove = nil
        // Removing the open account sends `RootView` to the next one (or the picker).
        CredentialStorage.signOut(accountID: account.id)
        accounts = AccountStore.accounts
        activeID = AccountStore.activeAccountID
    }
}
