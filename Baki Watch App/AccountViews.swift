import SwiftUI

/// An account in the style of the app's other lists: the full name as the headline, the school (or
/// a sign-in prompt) below, and a checkmark on the open account, like the system's own pickers.
struct AccountRowLabel: View {
    let account: Account
    var isActive = false

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(account.needsSignIn ? "Přihlaste se znovu" : account.schoolHost)
                    .font(.caption2)
                    .foregroundStyle(account.needsSignIn ? BakiStatus.changed : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isActive {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(BakiPalette.blue)
                    .accessibilityLabel("Otevřený")
            }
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
            }

            Section {
                AddAccountRow()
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
