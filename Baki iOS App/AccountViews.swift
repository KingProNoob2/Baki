import SwiftUI

/// A circle in the account's color with the initials of its title.
struct AccountAvatar: View {
    let account: Account?
    var size: CGFloat = 40
    /// A thin light ring a little outside the circle, like the account picture in the App Store.
    /// It adds `ringOutset(for:)` on every side.
    var showsRing = false

    static func ringWidth(for size: CGFloat) -> CGFloat { max(1, size / 18) }
    static func ringGap(for size: CGFloat) -> CGFloat { max(1, size / 24) }
    static func ringOutset(for size: CGFloat) -> CGFloat { ringWidth(for: size) + ringGap(for: size) }

    private var initials: String {
        guard let title = account?.title else { return "" }
        return title
            .split(separator: " ")
            .filter { !$0.hasSuffix(".") && !$0.hasSuffix(",") }
            .prefix(2)
            .compactMap(\.first)
            .map { String($0).uppercased() }
            .joined()
    }

    var body: some View {
        ZStack {
            Circle().fill((account?.tint ?? Account.appAccent).gradient)
            if initials.isEmpty {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.42))
            } else {
                Text(initials)
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.6)
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .overlay {
            if showsRing {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.primary.opacity(0.38), .primary.opacity(0.16)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: Self.ringWidth(for: size)
                    )
                    .padding(-Self.ringOutset(for: size))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Avatar, title and school of an account, with its state.
struct AccountRowLabel: View {
    let account: Account
    var isDefault = false
    var isActive = false

    var body: some View {
        HStack(spacing: 12) {
            AccountAvatar(account: account, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if isDefault {
                        Text("Výchozí")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: .capsule)
                    }
                }
                Text(account.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if account.needsSignIn {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.circle.fill")
                        Text("Přihlaste se znovu")
                    }
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 0)
            if isActive {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Menu items that open another account, add one, or manage them. The open account carries the menu's
/// checkmark instead of being greyed out; each shows its avatar and school.
struct AccountSwitcherMenuItems: View {
    var onAdd: () -> Void
    var onManage: (() -> Void)?

    @State private var accounts = AccountList.shared
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // Toggles: the open account carries the menu's checkmark, and unlike picker rows they keep
        // the second line (school) in the menu.
        Section {
            ForEach(accounts.accounts) { account in
                Toggle(isOn: Binding(
                    get: { account.id == accounts.activeID },
                    set: { isOn in
                        if isOn, account.id != accounts.activeID {
                            AccountStore.setActive(account.id)
                        }
                    }
                )) {
                    // Title, subtitle and icon as siblings: the layout a menu row reads them from.
                    Text(account.title)
                    Text(account.needsSignIn ? "Přihlaste se znovu" : account.schoolName ?? account.schoolHost)
                    menuAvatar(account)
                }
            }
        }

        Section {
            Button(action: onAdd) {
                Label("Přidat účet", systemImage: "person.crop.circle.badge.plus")
            }
            if let onManage {
                Button(action: onManage) {
                    Label("Spravovat účty", systemImage: "person.2")
                }
            }
        }
    }

    /// Menus only draw images, so the avatar is rendered to one at the screen's scale.
    private func menuAvatar(_ account: Account) -> Image {
        let renderer = ImageRenderer(content: AccountAvatar(account: account, size: 28))
        renderer.scale = displayScale
        guard let image = renderer.cgImage else { return Image(systemName: "person.crop.circle.fill") }
        return Image(decorative: image, scale: displayScale).renderingMode(.original)
    }
}

/// The open account's avatar, as in the App Store. Tapping it opens the account menu, which grows out
/// of the button: every account with its avatar and school, the open one checked.
struct AccountSwitcherButton: View {
    /// The picture's diameter; with the ring the button is 44 pt, the App Store's size.
    var size: CGFloat = 36
    /// Off in a toolbar, where the bar's glass circle already rings the avatar.
    var showsRing = true
    var onAdd: () -> Void
    var onManage: (() -> Void)?

    @State private var accounts = AccountList.shared

    var body: some View {
        Menu {
            AccountSwitcherMenuItems(onAdd: onAdd, onManage: onManage)
        } label: {
            AccountAvatar(account: accounts.activeAccount, size: size, showsRing: showsRing)
                .padding(showsRing ? AccountAvatar.ringOutset(for: size) : 0)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Účet: \(accounts.activeAccount?.title ?? "")")
        .accessibilityHint("Přepne na jiný účet")
    }
}

/// Signs in to another account and opens it.
struct AddAccountSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LoginScreen(onCancel: { dismiss() }, onSignedIn: { account in
                dismiss()
                AccountStore.setActive(account.id)
            })
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }
}

// MARK: - Settings

/// The account list, adding accounts, which account opens at launch, and signing out of all.
struct AccountsSettingsSections: View {
    @State private var accounts = AccountList.shared
    @State private var showingAddAccount = false
    @State private var showingSignOutAll = false
    #if os(macOS)
    @State private var editing: Account?
    #endif

    var body: some View {
        Section {
            ForEach(accounts.accounts) { account in
                row(account)
            }
            .onMove { AccountStore.move(fromOffsets: $0, toOffset: $1) }

            Button {
                showingAddAccount = true
            } label: {
                Label("Přidat účet", systemImage: "person.badge.plus")
            }
        } header: {
            Text("Účty")
        }
        .sheet(isPresented: $showingAddAccount) {
            AddAccountSheet()
        }
        #if os(macOS)
        .sheet(item: $editing) { account in
            NavigationStack {
                AccountEditForm(accountID: account.id)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Hotovo") { editing = nil }
                        }
                    }
            }
            .frame(minWidth: 420, minHeight: 480)
        }
        #endif

        if accounts.accounts.count > 1 {
            Section {
                Picker(selection: Binding(
                    get: { accounts.launchMode },
                    set: { AccountStore.launchMode = $0 }
                )) {
                    ForEach(AccountLaunchMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                } label: {
                    Label("Otevřít", systemImage: "arrow.up.forward.app")
                }

                if accounts.launchMode == .defaultAccount {
                    Picker(selection: Binding(
                        get: { accounts.defaultID },
                        set: { AccountStore.defaultAccountID = $0 }
                    )) {
                        Text("Žádný").tag(String?.none)
                        ForEach(accounts.accounts) { account in
                            Text(account.title).tag(String?.some(account.id))
                        }
                    } label: {
                        Label("Výchozí účet", systemImage: "star")
                    }
                }
            } header: {
                Text("Po spuštění")
            } footer: {
                Text(launchFooter)
            }

            Section {
                Button(role: .destructive) {
                    showingSignOutAll = true
                } label: {
                    Label("Odhlásit všechny účty", systemImage: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(.red)
                }
            }
            .confirmationDialog(
                "Odhlásit všechny účty?",
                isPresented: $showingSignOutAll,
                titleVisibility: .visible
            ) {
                Button("Odhlásit všechny", role: .destructive) {
                    CredentialStorage.signOutAll()
                }
                Button("Zrušit", role: .cancel) {}
            } message: {
                Text("Z aplikace se odeberou všechny účty i jejich uložená data.")
            }
        }
    }

    private var launchFooter: String {
        switch accounts.launchMode {
        case .lastUsed: return "Otevře se účet, který byl otevřený naposledy."
        case .defaultAccount: return "Otevře se výchozí účet. Když žádný není, aplikace se zeptá."
        case .picker: return "Při každém spuštění si vyberete, který účet otevřít."
        }
    }

    @ViewBuilder
    private func row(_ account: Account) -> some View {
        let label = AccountRowLabel(
            account: account,
            isDefault: accounts.launchMode == .defaultAccount && account.id == accounts.defaultID,
            isActive: account.id == accounts.activeID && accounts.accounts.count > 1
        )
        #if os(iOS)
        NavigationLink {
            AccountEditForm(accountID: account.id)
        } label: {
            label
        }
        #else
        Button {
            editing = account
        } label: {
            label.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #endif
    }
}

/// One account's nickname, color and default flag, plus signing in again and removing it.
struct AccountEditForm: View {
    let accountID: String

    @Environment(\.dismiss) private var dismiss
    @State private var accounts = AccountList.shared
    @State private var nickname = ""
    @State private var showingRemove = false
    @State private var showingSignIn = false

    private var account: Account? {
        accounts.accounts.first { $0.id == accountID }
    }

    var body: some View {
        Group {
            if let account {
                form(account)
            } else {
                ContentUnavailableView("Účet byl odebrán", systemImage: "person.crop.circle.badge.xmark")
            }
        }
        .navigationTitle(account?.title ?? "Účet")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { nickname = account?.nickname ?? "" }
    }

    private func form(_ account: Account) -> some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        AccountAvatar(account: account, size: 64)
                        Text(account.displayName ?? account.username)
                            .font(.headline)
                        Text(account.schoolName ?? account.schoolHost)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }

            Section {
                TextField("Přezdívka", text: $nickname, prompt: Text(account.displayName ?? account.username))
                    .onSubmit(saveNickname)
                    .onChange(of: nickname) { saveNickname() }
            } header: {
                Text("Přezdívka")
            } footer: {
                Text("Zobrazí se místo jména v přepínači účtů.")
            }

            Section {
                colorGrid(selected: account.color)
            } header: {
                Text("Barva")
            } footer: {
                if accounts.accounts.count > 1 {
                    Text("Každý účet má svou barvu. Barvu jiného účtu nelze vybrat.")
                }
            }

            if accounts.accounts.count > 1 {
                Section {
                    Toggle(isOn: Binding(
                        get: { accounts.defaultID == accountID },
                        set: { isOn in
                            AccountStore.defaultAccountID = isOn ? accountID : nil
                            if isOn { AccountStore.launchMode = .defaultAccount }
                        }
                    )) {
                        Label("Výchozí účet", systemImage: "star")
                    }
                } footer: {
                    Text("Výchozí účet se otevře po spuštění aplikace.")
                }
            }

            Section {
                if account.needsSignIn {
                    Button {
                        showingSignIn = true
                    } label: {
                        Label("Přihlásit se znovu", systemImage: "key")
                    }
                }
                LabeledContent {
                    Text(account.username)
                        .textSelection(.enabled)
                } label: {
                    Label("Uživatelské jméno", systemImage: "at")
                }
                Button(role: .destructive) {
                    showingRemove = true
                } label: {
                    Label("Odhlásit a odebrat účet", systemImage: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Odebrat účet \(account.title)?",
            isPresented: $showingRemove,
            titleVisibility: .visible
        ) {
            Button("Odhlásit a odebrat", role: .destructive) {
                dismiss()
                CredentialStorage.signOut(accountID: accountID)
            }
            Button("Zrušit", role: .cancel) {}
        } message: {
            Text("Odeberou se i data tohoto účtu uložená v zařízení.")
        }
        .sheet(isPresented: $showingSignIn) {
            NavigationStack {
                LoginScreen(prefill: account, onCancel: { showingSignIn = false }, onSignedIn: { _ in
                    showingSignIn = false
                })
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 560)
            #endif
        }
    }

    private func colorGrid(selected: AccountColor?) -> some View {
        // Read through `accounts` so the grid follows a colour change on another account.
        let taken = Set(accounts.accounts.filter { $0.id != accountID }.map(\.color))
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 12)], spacing: 12) {
            colorSwatch(nil, fill: Account.appAccent, isSelected: selected == nil, isTaken: taken.contains(nil))
            ForEach(AccountColor.allCases) { color in
                colorSwatch(color, fill: color.color, isSelected: selected == color, isTaken: taken.contains(color))
            }
        }
        .padding(.vertical, 6)
    }

    private func colorSwatch(_ color: AccountColor?, fill: Color, isSelected: Bool, isTaken: Bool) -> some View {
        Button {
            AccountStore.update(accountID) { $0.color = color }
        } label: {
            Circle()
                .fill(fill.gradient)
                .frame(width: 32, height: 32)
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(2)
                .overlay(Circle().strokeBorder(isSelected ? fill : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .disabled(isTaken && !isSelected)
        .opacity(isTaken && !isSelected ? 0.25 : 1)
        .accessibilityLabel(color?.title ?? "Výchozí (modrá)")
        .accessibilityHint(isTaken && !isSelected ? "Tuto barvu má jiný účet" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func saveNickname() {
        let trimmed = nickname.nonEmptyTrimmed
        AccountStore.update(accountID) { $0.nickname = trimmed }
    }
}
