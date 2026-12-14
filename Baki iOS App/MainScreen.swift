import SwiftUI
import UserNotifications

#if os(iOS)
import UIKit
#endif

/// Decides what the window shows: sign-in, the account picker, or the open account's app (`main`),
/// which is rebuilt from scratch whenever another account opens.
struct RootView<Main: View>: View {
    enum Route: Hashable {
        case starting
        case picker
        /// Sign-in, filled in for the account whose saved login stopped working.
        case signIn(accountID: String?)
        case main(accountID: String)
    }

    @State private var route: Route = .starting
    @State private var accounts = AccountList.shared
    /// The account that was showing before switching to one that has to sign in again, so cancelling
    /// that sign-in goes back to it.
    @State private var previousAccountID: String?
    /// The signed-in app: tabs on iOS, the sidebar window on the Mac.
    @ViewBuilder let main: () -> Main

    var body: some View {
        Group {
            switch route {
            case .starting:
                ProgressView()
                    .task { start() }

            case .picker:
                NavigationStack {
                    AccountPickerScreen(onSelect: open) {
                        route = .signIn(accountID: nil)
                    }
                }

            case .signIn(let accountID):
                NavigationStack {
                    LoginScreen(
                        prefill: accountID.flatMap { AccountStore.account(id: $0) },
                        onCancel: hasOtherAccounts(than: accountID) ? { cancelSignIn(for: accountID) } : nil
                    )
                }

            case .main:
                main()
                    .tint(accounts.activeAccount?.color?.color)
            }
        }
        .id(route)
        .onChange(of: accounts.activeID) { _, id in
            activeAccountChanged(to: id)
        }
        .onChange(of: accounts.activeAccount?.needsSignIn) { _, needsSignIn in
            if needsSignIn == true, case .main(let id) = route {
                route = .signIn(accountID: id)
            }
        }
        #if os(iOS)
        // A tapped notification opens its account first.
        .onChange(of: NotificationService.shared.pendingTarget) { _, target in
            openAccount(of: target)
        }
        // New names, or a second account, change the labels the push server puts on notifications.
        .onChange(of: accounts.accounts) {
            Task { await PushService.shared.syncIfNeeded() }
        }
        #endif
        .task {
            // Posted by the sign-in screen once the account it signed in to is open.
            for await _ in NotificationCenter.default.notifications(named: .bakiDidSignIn) {
                guard let id = AccountStore.activeAccountID else { continue }
                #if os(iOS)
                NotificationService.shared.activeAccountDidChange()
                #endif
                show(id, refreshingSession: false)
            }
        }
    }

    private func start() {
        #if os(iOS)
        // Launched by tapping a notification: its account, whatever the launch setting says.
        if let id = NotificationService.shared.pendingTarget?.accountID, AccountStore.account(id: id) != nil {
            open(id, refreshingSession: true)
            return
        }
        #endif
        if AccountStore.accounts.isEmpty {
            route = .signIn(accountID: nil)
        } else if let id = AccountStore.launchAccountID {
            open(id, refreshingSession: true)
        } else {
            route = .picker
        }
    }

    /// Makes the account the open one and shows it, or its sign-in if its login no longer works.
    private func open(_ id: String) {
        open(id, refreshingSession: false)
    }

    private func open(_ id: String, refreshingSession: Bool) {
        guard let account = AccountStore.account(id: id) else {
            route = AccountStore.accounts.isEmpty ? .signIn(accountID: nil) : .picker
            return
        }
        let changed = AccountStore.activeAccountID != id
        AccountStore.setActive(id)
        #if os(iOS)
        if changed {
            NotificationService.shared.activeAccountDidChange()
        }
        #endif
        if account.needsSignIn || !AccountCredentials(accountID: id).hasValidSession {
            if case .main(let current) = route, current != id {
                previousAccountID = current
            }
            route = .signIn(accountID: id)
        } else {
            show(id, refreshingSession: refreshingSession)
        }
    }

    #if os(iOS)
    private func openAccount(of target: NotificationTarget?) {
        guard let id = target?.accountID, route != .starting else { return }
        guard AccountStore.account(id: id) != nil else {
            // The account was removed since.
            NotificationService.shared.pendingTarget = nil
            return
        }
        switch route {
        case .main(let current) where current == id: return
        case .signIn(let current) where current == id: return
        default: open(id)
        }
    }
    #endif

    /// Shows the account's app right away, from cached data, and refreshes its login meanwhile. If the
    /// school rejects the login, the account is marked and its sign-in replaces the app.
    private func show(_ id: String, refreshingSession: Bool) {
        previousAccountID = nil
        route = .main(accountID: id)
        let client = BakiClient.client(for: id)
        Task {
            if refreshingSession {
                _ = await client.refreshSession()
            } else {
                await client.ensureFreshSession()
            }
            await client.refreshAccountProfile()
        }
    }

    /// Follows switches made elsewhere (the account menu, settings) while an account's app is showing.
    private func activeAccountChanged(to id: String?) {
        guard case .main(let current) = route, id != current else { return }
        if let id {
            open(id)
            return
        }
        // The open account was removed.
        let remaining = AccountStore.accounts
        if remaining.isEmpty {
            route = .signIn(accountID: nil)
        } else if remaining.count == 1 {
            open(remaining[0].id)
        } else {
            route = .picker
        }
    }

    private func cancelSignIn(for id: String?) {
        if let previous = previousAccountID, previous != id,
           let account = AccountStore.account(id: previous), !account.needsSignIn {
            previousAccountID = nil
            open(previous)
        } else {
            route = .picker
        }
    }

    private func hasOtherAccounts(than id: String?) -> Bool {
        AccountStore.accounts.contains { $0.id != id }
    }
}

enum AppTab: String {
    case marks, timetable, homework, komens, more

    static let restoreKey = "restoreLastTab"
    static let lastKey = "lastTab"
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let storageKey = "appAppearance"

    var id: Self { self }

    var title: String {
        switch self {
        case .system: return "Systém"
        case .light: return "Světlý"
        case .dark: return "Tmavý"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Remembers each screen's view mode (and the last tab or section) across launches, when the user
/// turned on "Pamatovat si poslední stav". Saved separately for each account.
enum SavedMode {
    /// The mode saved for a screen, or `fallback`.
    static func load<T: RawRepresentable>(_ key: String, default fallback: T) -> T where T.RawValue == String {
        restored(forKey: "mode.\(key)", default: fallback)
    }

    static func save<T: RawRepresentable>(_ key: String, _ mode: T) where T.RawValue == String {
        UserDefaults.standard.set(mode.rawValue, forKey: AccountDefaults.scoped("mode.\(key)"))
    }

    /// The value saved under `defaultsKey`, or `fallback` when restoring is off or nothing is saved.
    static func restored<T: RawRepresentable>(forKey defaultsKey: String, default fallback: T) -> T where T.RawValue == String {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: AccountDefaults.scoped(AppTab.restoreKey)),
              let raw = defaults.string(forKey: AccountDefaults.scoped(defaultsKey)),
              let value = T(rawValue: raw) else { return fallback }
        return value
    }
}

#if os(iOS)
private enum MoreSection: String, CaseIterable, Identifiable, Hashable {
    case account
    case accounts
    case absence
    case substitutions
    case events
    case certificate
    case noticeboard
    case predictor
    case themes
    case classFund
    case webModules
    case infochannel
    case gdpr
    case settings

    var id: Self { self }

    static let schoolSections: [MoreSection] = [.substitutions, .absence, .noticeboard, .events, .predictor, .themes, .certificate]
    static let serviceSections: [MoreSection] = [.classFund, .webModules, .infochannel, .gdpr]

    var title: String {
        switch self {
        case .account: return "Účet"
        case .accounts: return "Účty"
        case .absence: return "Absence"
        case .substitutions: return "Suplování"
        case .events: return "Plán akcí"
        case .certificate: return "Vysvědčení"
        case .noticeboard: return "Nástěnka"
        case .predictor: return "Předvídač"
        case .themes: return "Témata"
        case .classFund: return "Třídní fond"
        case .webModules: return "Webové moduly"
        case .infochannel: return "Informační kanál"
        case .gdpr: return "GDPR"
        case .settings: return "Nastavení"
        }
    }

    var systemImage: String {
        switch self {
        case .account: return "person.crop.circle"
        case .accounts: return "person.2"
        case .absence: return "person.badge.clock"
        case .substitutions: return "arrow.triangle.2.circlepath"
        case .events: return "sparkles"
        case .certificate: return "graduationcap"
        case .noticeboard: return "pin"
        case .predictor: return "wand.and.sparkles"
        case .themes: return "book.pages"
        case .classFund: return "creditcard"
        case .webModules: return "safari"
        case .infochannel: return "megaphone"
        case .gdpr: return "hand.raised"
        case .settings: return "gearshape"
        }
    }

    @MainActor @ViewBuilder
    func destinationView(user: UserInfo?, onUserLoaded: @escaping (UserInfo) -> Void) -> some View {
        switch self {
        case .account:
            UserProfileScreen(initialUser: user, onUserLoaded: onUserLoaded)
        case .accounts:
            AccountsSettingsScreen()
        case .absence:
            AbsenceScreen()
        case .substitutions:
            SubstitutionsScreen()
        case .events:
            EventsScreen()
        case .certificate:
            CertificateScreen()
        case .noticeboard:
            MessagesScreen(source: .noticeboard)
        case .predictor:
            PredictorScreen()
        case .themes:
            ThemesScreen()
        case .classFund:
            ClassFundScreen()
        case .webModules:
            WebModulesScreen()
        case .infochannel:
            InfochannelScreen()
        case .gdpr:
            GdprScreen()
        case .settings:
            SettingsScreen()
        }
    }
}

struct MainTabView: View {
    private var duoSplit = DuoSplitState()

    @State private var selection: AppTab = SavedMode.restored(forKey: AppTab.lastKey, default: .marks)
    @State private var unreadCount = BakiClient.shared.cachedMessages(type: .received)?.filter(\.isUnread).count ?? 0
    @State private var user = BakiClient.shared.cachedUser()
    @State private var morePath: [MoreSection] = []
    @State private var moreSplitSelection: MoreSection = .absence
    @State private var notificationService = NotificationService.shared

    var body: some View {
        TabView(selection: $selection) {
            Tab("Známky", systemImage: "list.number", value: AppTab.marks) {
                NavigationStack { MarksScreen() }
            }
            Tab("Rozvrh", systemImage: "calendar", value: AppTab.timetable) {
                NavigationStack { TimetableScreen() }
            }
            Tab("Úkoly", systemImage: "checklist", value: AppTab.homework) {
                NavigationStack { HomeworkScreen() }
            }
            Tab("Komens", systemImage: "envelope", value: AppTab.komens) {
                NavigationStack { MessagesScreen(source: .komens(.received)) }
            }
            .badge(unreadCount)
            Tab("Více", systemImage: "ellipsis", value: AppTab.more) {
                DuoAdaptiveSplit(primaryRatio: 0.38) {
                    NavigationStack(path: $morePath) {
                        MoreMenu(user: $user)
                            .navigationDestination(for: MoreSection.self) { section in
                                section.destinationView(user: user) { user = $0 }
                            }
                    }
                } primary: {
                    NavigationStack {
                        MoreMenu(user: $user, selection: $moreSplitSelection)
                    }
                } secondary: {
                    NavigationStack {
                        moreSplitSelection.destinationView(user: user) { user = $0 }
                    }
                    .id(moreSplitSelection)
                    // Prevent nested splits inside More's detail column.
                    .environment(\.allowsDuoSplit, false)
                }
            }
        }
        .duoPrefersTabBarCompression()
        .onChange(of: selection) {
            UserDefaults.standard.set(selection.rawValue, forKey: AccountDefaults.scoped(AppTab.lastKey))
        }
        // The new value, not the stored one: the screen showing the item may take it first.
        .onChange(of: notificationService.pendingTarget, initial: true) { _, target in
            if let target { showNotificationTarget(target) }
        }
        .task {
            await notificationService.requestInitialPermissionIfNeeded()
        }
        // Fetching the inbox broadcasts its unread count, which the badge follows.
        .task { await fetchInbox() }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .bakiKomensReadChanged) {
                await fetchInbox()
            }
        }
        .task {
            for await notification in NotificationCenter.default.notifications(named: .bakiKomensUnreadCountDidChange) {
                if let count = notification.userInfo?["count"] as? Int {
                    unreadCount = count
                }
            }
        }
    }

    /// Switches to the tapped notification's screen. A target with an item is left for that screen,
    /// which opens the item and clears it.
    private func showNotificationTarget(_ target: NotificationTarget) {
        // Another account's: `RootView` opens that account, whose tabs then show it.
        guard notificationService.isForActiveAccount(target) else { return }
        if !target.opensItem {
            notificationService.pendingTarget = nil
        }
        switch target.route {
        case .marks:
            selection = .marks
        case .timetable:
            selection = .timetable
        case .komens:
            selection = .komens
        case .noticeboard:
            selection = .more
            moreSplitSelection = .noticeboard
            if !duoSplit.isActive && morePath.last != .noticeboard {
                morePath = [.noticeboard]
            }
        }
    }

    private func fetchInbox() async {
        _ = try? await BakiClient.shared.fetchMessages(type: .received)
    }
}

/// The Více tab's menu. In a Duo split (`selection` set) the rows select the detail pane's
/// section; otherwise they push it onto the tab's navigation stack.
private struct MoreMenu: View {
    @Binding var user: UserInfo?
    var selection: Binding<MoreSection>?

    @State private var showingAddAccount = false

    var body: some View {
        GroupedList {
            Section {
                row(.account) {
                    MoreAccountRow(user: user)
                }
                .contextMenu {
                    AccountSwitcherMenuItems(onAdd: { showingAddAccount = true })
                }
                sectionRow(.accounts)
            }

            Section("Škola") {
                ForEach(MoreSection.schoolSections) { sectionRow($0) }
            }

            Section("Služby") {
                ForEach(MoreSection.serviceSections) { sectionRow($0) }
            }

            Section {
                sectionRow(.settings)
            }
        }
        .groupedList()
        .navigationTitle("Více")
        .toolbar {
            // Top-right like the other tabs' buttons. The ringed avatar is its own 44 pt circle, so the
            // bar's glass is off; without it the bar still insets the item by the glass's padding, which
            // the negative padding takes back so the avatar's edge lines up with the other buttons.
            ToolbarItem(placement: .topBarTrailing) {
                AccountSwitcherButton(onAdd: { showingAddAccount = true })
                    .padding(.trailing, -10)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .sheet(isPresented: $showingAddAccount) {
            AddAccountSheet()
        }
        .task {
            guard user == nil else { return }
            user = try? await BakiClient.shared.fetchUser()
        }
    }

    private func sectionRow(_ section: MoreSection) -> some View {
        row(section) {
            Label(section.title, systemImage: section.systemImage)
                .bakiRowSeparator()
        }
    }

    @ViewBuilder
    private func row<RowLabel: View>(_ section: MoreSection, @ViewBuilder label: () -> RowLabel) -> some View {
        if let selection {
            Button {
                selection.wrappedValue = section
            } label: {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(selection.wrappedValue == section ? Color.accentColor.opacity(0.14) : nil)
        } else {
            NavigationLink(value: section, label: label)
        }
    }
}

private struct MoreAccountRow: View {
    let user: UserInfo?

    var body: some View {
        let name = user?.displayName.nonEmptyTrimmed
        let details = [user?.className, user?.displayUserType]
            .compactMap { $0?.nonEmptyTrimmed }
            .joined(separator: " · ")
        let school = user?.schoolName?.nonEmptyTrimmed ?? URL(string: CredentialStorage.baseURL)?.host() ?? ""

        return HStack(spacing: 14) {
            SenderAvatar(name: name)
                .scaleEffect(1.25)
                .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? "Účet")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                if !details.isEmpty {
                    Text(details)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !school.isEmpty {
                    Text(school)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .bakiRow()
        .accessibilityElement(children: .combine)
    }
}

struct SettingsScreen: View {
    @State private var showingSignOutConfirmation = false
    @State private var notificationService = NotificationService.shared
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage(AccountDefaults.scoped(AppTab.restoreKey)) private var restoreLastTab = false

    var body: some View {
        GroupedList {
            Section("Účet") {
                LabeledContent {
                    Text(CredentialStorage.schoolHost)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } label: {
                    Label("Škola", systemImage: "building.columns")
                }

                Button(role: .destructive) {
                    showingSignOutConfirmation = true
                } label: {
                    Label("Odhlásit se", systemImage: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(.red)
                }
            }

            notificationsSection
            PushServerSection()

            Section {
                Picker(selection: $appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    Label("Vzhled", systemImage: "circle.lefthalf.filled")
                }

                Toggle(isOn: $restoreLastTab) {
                    Label("Pamatovat si poslední stav", systemImage: "arrow.uturn.backward.circle")
                }
            } header: {
                Text("Aplikace")
            } footer: {
                Text("Po spuštění se otevře poslední záložka a v každé obrazovce poslední zvolené zobrazení (např. u rozvrhu, známek, úkolů a absence). Jinak se vždy otevřou Známky ve výchozím zobrazení.")
            }

            Section("O aplikaci") {
                LabeledContent {
                    Text(Bundle.main.appVersionString)
                } label: {
                    Label("Verze", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("Nastavení")
        .task {
            await notificationService.refreshAuthorizationStatus()
        }
        .onChange(of: [notificationService.marksEnabled, notificationService.komensEnabled,
                       notificationService.noticeboardEnabled, notificationService.timetableEnabled]) {
            Task { try? await PushService.shared.syncPreferences() }
        }
        .confirmationDialog(
            "Odhlásit se?",
            isPresented: $showingSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Odhlásit se", role: .destructive) {
                CredentialStorage.signOut()
            }
            Button("Zrušit", role: .cancel) {}
        } message: {
            if AccountStore.accounts.count > 1, let account = AccountStore.activeAccount {
                Text("Účet \(account.title) se odebere. Ostatní účty zůstanou přihlášené.")
            }
        }
    }

    @ViewBuilder
    private var notificationsSection: some View {
        Section {
            switch notificationService.authorizationStatus {
            case .notDetermined:
                Button {
                    Task { await notificationService.requestAuthorization() }
                } label: {
                    Label("Povolit oznámení", systemImage: "bell.badge")
                }

            case .denied:
                Button(action: openSystemSettings) {
                    Label("Oznámení zakázána · Otevřít Nastavení", systemImage: "bell.slash")
                }

            default:
                Toggle(isOn: $notificationService.marksEnabled) {
                    Label("Nové známky", systemImage: "list.number")
                }

                Toggle(isOn: $notificationService.komensEnabled) {
                    Label("Zprávy Komens", systemImage: "envelope")
                }

                Toggle(isOn: $notificationService.noticeboardEnabled) {
                    Label("Nástěnka", systemImage: "pin")
                }

                Toggle(isOn: $notificationService.timetableEnabled) {
                    Label("Změny v rozvrhu", systemImage: "calendar")
                }

                if !notificationService.isBackgroundRefreshAvailable {
                    Button(action: openSystemSettings) {
                        Label("Obnovení na pozadí je vypnuto · Otevřít Nastavení", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }

                Button {
                    Task { await notificationService.checkForUpdates(notify: true) }
                } label: {
                    HStack {
                        Label("Zkontrolovat nyní", systemImage: "arrow.clockwise")
                        Spacer()
                        if notificationService.isChecking {
                            ProgressView()
                        }
                    }
                }
                .disabled(notificationService.isChecking || !notificationService.anyCategoryEnabled)
            }
        } header: {
            Text("Oznámení")
        } footer: {
            if let lastCheck = notificationService.lastCheckDate {
                Text("Změny se kontrolují automaticky na pozadí přes Obnovení na pozadí v iOS. Poslední kontrola: \(lastCheck.formatted(date: .omitted, time: .shortened)).")
            } else {
                Text("Změny se kontrolují automaticky na pozadí přes Obnovení na pozadí v iOS.")
            }
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// The Účty screen: saved accounts, adding one, and which opens at launch.
struct AccountsSettingsScreen: View {
    @State private var accounts = AccountList.shared

    var body: some View {
        List {
            AccountsSettingsSections()
        }
        .navigationTitle("Účty")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if accounts.accounts.count > 1 {
                EditButton()
            }
        }
    }
}

struct UserProfileScreen: View {
    @State private var user: UserInfo?
    @State private var isAtSchool: Bool?
    @State private var isLoading = false
    @State private var loadFailed = false
    private let onUserLoaded: ((UserInfo) -> Void)?

    init(initialUser: UserInfo? = nil, onUserLoaded: ((UserInfo) -> Void)? = nil) {
        _user = State(initialValue: initialUser ?? BakiClient.shared.cachedUser())
        self.onUserLoaded = onUserLoaded
    }

    var body: some View {
        Group {
            if user == nil && isLoading {
                ProgressView()
            } else if user == nil && loadFailed {
                LoadFailedView(title: "Údaje o uživateli se nepodařilo načíst") { await loadUser() }
            } else {
                profileList
            }
        }
        .navigationTitle("Účet")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadUser()
        }
        .refreshable {
            await loadUser()
        }
    }

    private var profileList: some View {
        let name = user?.displayName.nonEmptyTrimmed
        let subtitle = [
            user?.displayUserType?.capitalizedFirst,
            user?.className,
            user?.studyYear.flatMap { $0 > 0 ? "\($0). ročník" : nil },
        ]
        .compactMap { $0?.nonEmptyTrimmed }
        .joined(separator: " · ")
        let host = CredentialStorage.schoolHost.nonEmptyTrimmed
        let schoolName = user?.schoolName

        return GroupedList {
            Section {
                VStack(spacing: 10) {
                    SenderAvatar(name: name)
                        .scaleEffect(1.6)
                        .frame(width: 72, height: 72)

                    VStack(spacing: 3) {
                        Text(name ?? "Účet")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }

                    if let isAtSchool {
                        TagCapsule(
                            text: isAtSchool ? "Ve škole" : "Mimo školu",
                            tint: isAtSchool ? .green : nil
                        )
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            if schoolName != nil || host != nil {
                Section("Škola") {
                    HStack(spacing: 12) {
                        Image(systemName: "building.columns")
                            .font(.title3)
                            .foregroundStyle(.tint)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                            Text(schoolName ?? host ?? "")
                                .font(.headline)
                            if let host, schoolName != nil {
                                Text(host)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if let schoolType = user?.trimmedSchoolType {
                                Text(schoolType)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .bakiRow()
                }
            }

            if let semester = user?.actualSemester, let title = semester.displayTitle {
                Section("Pololetí") {
                    SemesterProgressRow(semester: semester, title: title)
                }
            }

            if let user {
                Section {
                    NavigationLink {
                        AccountDetailsScreen(user: user)
                    } label: {
                        Label("Podrobnosti účtu", systemImage: "info.circle")
                            .bakiRowSeparator()
                    }
                } footer: {
                    Text("Přihlašovací údaje, identifikátor a moduly, ke kterým má účet přístup.")
                }
            }
        }
        .groupedList()
    }

    private func loadUser() async {
        isLoading = true
        defer { isLoading = false }
        async let userTask = BakiClient.shared.fetchUser()
        async let presenceTask = BakiClient.shared.fetchStudentAtSchool()
        do {
            let fetched = try await userTask
            guard !Task.isCancelled else { return }
            user = fetched
            loadFailed = false
            onUserLoaded?(fetched)
        } catch {
            guard !error.isCancellation, !Task.isCancelled else { return }
            if user == nil { loadFailed = true }
        }
        if let presence = try? await presenceTask, !Task.isCancelled {
            isAtSchool = presence
        }
    }
}

/// The current semester with how much of it is left.
private struct SemesterProgressRow: View {
    let semester: UserActualSemester
    let title: String

    var body: some View {
        let start = BakiDate.parse(semester.from)
        let end = BakiDate.parse(semester.to)

        VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                Spacer(minLength: 8)
                if let remaining = Self.remainingText(until: end) {
                    Text(remaining)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            if let range = semester.dateRangeText {
                Text(range)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let start, let end, end > start {
                let progress = Date().timeIntervalSince(start) / end.timeIntervalSince(start)
                ProgressView(value: min(max(progress, 0), 1))
                    .tint(.accentColor)
                    .padding(.top, 4)
            }
        }
        .bakiRow()
    }

    private static func remainingText(until end: Date?) -> String? {
        guard let end else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: end)).day ?? 0
        switch days {
        case ..<0: return "Skončilo"
        case 0: return "Končí dnes"
        case 1: return "Zbývá 1 den"
        case 2...4: return "Zbývají \(days) dny"
        default: return "Zbývá \(days) dní"
        }
    }
}

/// The technical side of the account, kept off the main account page.
private struct AccountDetailsScreen: View {
    let user: UserInfo

    var body: some View {
        let username = CredentialStorage.username.nonEmptyTrimmed
        let modules = user.activeModules

        GroupedList {
            Section("Přihlášení") {
                if let username {
                    LabeledContent {
                        Text(username)
                            .textSelection(.enabled)
                    } label: {
                        Label("Uživatelské jméno", systemImage: "at")
                    }
                }
                if let fullName = user.trimmedFullName {
                    LabeledContent {
                        Text(fullName)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Label("Jméno v Bakalářích", systemImage: "person")
                    }
                }
                if let uid = user.trimmedUserUID {
                    LabeledContent {
                        Text(uid)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    } label: {
                        Label("UID uživatele", systemImage: "number")
                    }
                }
            }

            if !modules.isEmpty {
                Section {
                    ForEach(modules) { module in
                        DisclosureGroup {
                            ForEach(module.rights, id: \.self) { right in
                                Text(right)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        } label: {
                            HStack {
                                Label(module.displayName, systemImage: module.systemImage)
                                Spacer()
                                Text("\(module.rights.count)")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Povolené moduly (\(modules.count))")
                } footer: {
                    Text("Čísla udávají počet oprávnění, která škola účtu v daném modulu povolila.")
                }
            }
        }
        .groupedList()
        .navigationTitle("Podrobnosti účtu")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif
