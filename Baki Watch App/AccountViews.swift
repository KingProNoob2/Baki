import SwiftUI

/// An account in the style of the app's other lists: name as the headline, school below, and a small
/// tinted capsule for the open account or one that has to sign in again (like Komens' source tags).
struct AccountRowLabel: View {
    let account: Account
    var isActive = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(account.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if account.needsSignIn {
                    tag("Přihlásit", tint: .orange)
                } else if isActive {
                    tag("Otevřený", tint: .blue)
                }
            }
            Text(account.schoolHost)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2)
    }

    private func tag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.2), in: Capsule())
    }
}

/// "Přidat účet" as the app's quiet footnote action (like "Obnovit" or "Odhlásit se"), below a list.
private struct AddAccountRow: View {
    var body: some View {
        Button(action: addAccount) {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                Text("Přidat účet")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .padding(.top, 4)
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
    private let accounts = AccountStore.accounts

    var body: some View {
        List {
            ForEach(accounts) { account in
                Button {
                    openAccount(account.id)
                } label: {
                    AccountRowLabel(account: account)
                }
            }
            AddAccountRow()
        }
        .padding(.top, 60)
        .bakiHeader("Účty")
    }
}

/// The accounts on the watch, from the menu: switch to one, add one, or remove one.
struct AccountsScreen: View {
    @State private var accounts = AccountStore.accounts
    @State private var activeID = AccountStore.activeAccountID
    @State private var accountToRemove: Account?

    var body: some View {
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
            } footer: {
                Text("Přejetím doleva účet odeberete.")
                    .padding(.top, 2)
            }
            AddAccountRow()
        }
        .padding(.top, 60)
        .bakiHeader("Účty")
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
