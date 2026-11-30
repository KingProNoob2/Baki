import SwiftUI
import UserNotifications

#if os(iOS)
import UIKit
#endif

struct RootView<Main: View>: View {
    enum AuthState {
        case checking
        case authenticated
        case unauthenticated
    }

    @State private var authState: AuthState = .checking
    /// The signed-in app: tabs on iOS, the sidebar window on the Mac.
    @ViewBuilder let main: () -> Main

    var body: some View {
        Group {
            switch authState {
            case .checking:
                ProgressView()
                    .task {
                        await checkAuth()
                    }

            case .authenticated:
                main()

            case .unauthenticated:
                NavigationStack {
                    LoginScreen()
                }
            }
        }
        .id(authState)
        .task {
            for await _ in NotificationCenter.default.notifications(named: .bakiDidSignOut) {
                authState = .unauthenticated
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .bakiDidSignIn) {
                authState = .authenticated
                #if os(iOS)
                NotificationService.shared.scheduleBackgroundRefresh()
                NotificationService.shared.startForegroundPolling()
                #endif
            }
        }
    }

    private func checkAuth() async {
        guard CredentialStorage.hasValidSession else {
            authState = .unauthenticated
            return
        }

        let success = await BakiClient.shared.refreshSession()
        if success || CredentialStorage.hasValidSession {
            authState = .authenticated
        } else {
            authState = .unauthenticated
        }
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

enum SavedMode {
    static func load<T: RawRepresentable>(_ key: String, default fallback: T) -> T where T.RawValue == String {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: AppTab.restoreKey),
              let raw = defaults.string(forKey: "mode.\(key)"),
              let mode = T(rawValue: raw) else { return fallback }
        return mode
    }

    static func save<T: RawRepresentable>(_ key: String, _ mode: T) where T.RawValue == String {
        UserDefaults.standard.set(mode.rawValue, forKey: "mode.\(key)")
    }
}

#if os(iOS)
private enum MoreSection: String, CaseIterable, Identifiable, Hashable {
    case account
    case absence
    case certificate
    case noticeboard
    case predictor
    case themes
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .account: return "Účet"
        case .absence: return "Absence"
        case .certificate: return "Vysvědčení"
        case .noticeboard: return "Nástěnka"
        case .predictor: return "Předvídač"
        case .themes: return "Témata"
        case .settings: return "Nastavení"
        }
    }

    var systemImage: String {
        switch self {
        case .account: return "person.crop.circle"
        case .absence: return "person.badge.clock"
        case .certificate: return "graduationcap"
        case .noticeboard: return "pin"
        case .predictor: return "wand.and.sparkles"
        case .themes: return "book.pages"
        case .settings: return "gearshape"
        }
    }

    @MainActor @ViewBuilder
    func destinationView(user: UserInfo?, onUserLoaded: ((UserInfo) -> Void)? = nil) -> some View {
        switch self {
        case .account:
            UserProfileScreen(initialUser: user, onUserLoaded: onUserLoaded)
        case .absence:
            AbsenceScreen()
        case .certificate:
            CertificateScreen()
        case .noticeboard:
            NoticeboardScreen()
        case .predictor:
            PredictorScreen()
        case .themes:
            ThemesScreen()
        case .settings:
            SettingsScreen()
        }
    }
}

struct MainTabView: View {
    @State private var unreadCount = 0
    @State private var selection: AppTab
    @State private var user: UserInfo?
    @State private var morePath: [MoreSection] = []
    @State private var moreSplitSelection: MoreSection = .absence
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var notificationService = NotificationService.shared
    @AppStorage(AppTab.lastKey) private var lastTab = AppTab.marks.rawValue

    init() {
        let defaults = UserDefaults.standard
        let restore = defaults.bool(forKey: AppTab.restoreKey)
        let saved = defaults.string(forKey: AppTab.lastKey).flatMap(AppTab.init(rawValue:))
        _selection = State(initialValue: restore ? saved ?? .marks : .marks)
    }

    private var usesMoreSplit: Bool {
        DuoEnvironment.isSplitAvailable(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass
        )
    }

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
                NavigationStack { KomensScreen() }
            }
            .badge(unreadCount)
            Tab("Více", systemImage: "ellipsis", value: AppTab.more) {
                DuoAdaptiveSplit(primaryRatio: 0.38) {
                    compactMoreTab
                } primary: {
                    NavigationStack {
                        MoreSplitMenu(selection: $moreSplitSelection, user: $user)
                    }
                } secondary: {
                    NavigationStack {
                        moreSplitSelection.destinationView(user: user) { updated in
                            user = updated
                        }
                    }
                    .id(moreSplitSelection)
                    // Prevent nested splits inside More's detail column.
                    .environment(\.allowsDuoSplit, false)
                }
            }
        }
        .duoPrefersTabBarCompression()
        .onChange(of: selection) {
            lastTab = selection.rawValue
        }
        .onAppear {
            consumePendingNotificationRoute()
        }
        .onChange(of: notificationService.pendingRoute) {
            consumePendingNotificationRoute()
        }
        .task { await refreshUnreadCount() }
        .task {
            await notificationService.requestInitialPermissionIfNeeded()
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .bakiKomensReadChanged) {
                await refreshUnreadCount()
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

    private func consumePendingNotificationRoute() {
        guard let route = notificationService.pendingRoute else { return }
        notificationService.pendingRoute = nil
        switch route {
        case .marks:
            selection = .marks
        case .timetable:
            selection = .timetable
        case .komens:
            selection = .komens
        case .noticeboard:
            selection = .more
            moreSplitSelection = .noticeboard
            if !usesMoreSplit && morePath.last != .noticeboard {
                morePath = [.noticeboard]
            }
        }
    }

    private var compactMoreTab: some View {
        NavigationStack(path: $morePath) {
            MoreScreen(user: $user)
                .navigationDestination(for: MoreSection.self) { section in
                    section.destinationView(user: user) { updated in
                        user = updated
                    }
                }
        }
    }

    private func refreshUnreadCount() async {
        if let messages = try? await BakiClient.shared.fetchMessages(type: .received) {
            unreadCount = messages.filter(\.isUnread).count
        }
    }
}

struct MoreScreen: View {
    @Binding var user: UserInfo?

    var body: some View {
        GroupedList {
            Section {
                NavigationLink(value: MoreSection.account) {
                    MoreAccountRow(user: user)
                }
            }

            Section {
                ForEach([MoreSection.absence, .certificate, .noticeboard, .predictor, .themes]) { section in
                    NavigationLink(value: section) {
                        Label(section.title, systemImage: section.systemImage)
                    }
                }
            }

            Section {
                NavigationLink(value: MoreSection.settings) {
                    Label(MoreSection.settings.title, systemImage: MoreSection.settings.systemImage)
                }
            }
        }
        .navigationTitle("Více")
        .task {
            guard user == nil else { return }
            user = try? await BakiClient.shared.fetchUser()
        }
    }
}

private struct MoreAccountRow: View {
    let user: UserInfo?

    var body: some View {
        let name = user?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let details = [user?.className, user?.userTypeText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        let rawSchool = user?.schoolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackHost = URL(string: CredentialStorage.baseURL)?.host() ?? ""
        let school = rawSchool.isEmpty ? fallbackHost : rawSchool

        return HStack(spacing: 14) {
            SenderAvatar(name: name.isEmpty ? nil : name)
                .scaleEffect(1.25)
                .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 2) {
                Text(name.isEmpty ? "Účet" : name)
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
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct MoreSplitMenu: View {
    @Binding var selection: MoreSection
    @Binding var user: UserInfo?

    var body: some View {
        GroupedList {
            Section {
                Button {
                    selection = .account
                } label: {
                    MoreAccountRow(user: user)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(selection == .account ? Color.accentColor.opacity(0.14) : nil)
            }

            Section {
                ForEach([MoreSection.absence, .certificate, .noticeboard, .predictor, .themes]) { section in
                    sectionRow(section)
                }
            }

            Section {
                sectionRow(.settings)
            }
        }
        .groupedList()
        .navigationTitle("Více")
        .task {
            guard user == nil else { return }
            user = try? await BakiClient.shared.fetchUser()
        }
    }

    private func sectionRow(_ section: MoreSection) -> some View {
        let isSelected = selection == section
        return Button {
            selection = section
        } label: {
            Label(section.title, systemImage: section.systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.14) : nil)
    }
}
struct SettingsScreen: View {
    @State private var showingSignOutConfirmation = false
    @State private var notificationService = NotificationService.shared
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage(AppTab.restoreKey) private var restoreLastTab = false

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
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("Oznámení zakázána · Otevřít Nastavení", systemImage: "bell.slash")
                }

            default:
                Toggle(isOn: Binding(
                    get: { notificationService.marksEnabled },
                    set: { notificationService.marksEnabled = $0 }
                )) {
                    Label("Nové známky", systemImage: "list.number")
                }

                Toggle(isOn: Binding(
                    get: { notificationService.komensEnabled },
                    set: { notificationService.komensEnabled = $0 }
                )) {
                    Label("Zprávy Komens", systemImage: "envelope")
                }

                Toggle(isOn: Binding(
                    get: { notificationService.noticeboardEnabled },
                    set: { notificationService.noticeboardEnabled = $0 }
                )) {
                    Label("Nástěnka", systemImage: "pin")
                }

                Toggle(isOn: Binding(
                    get: { notificationService.timetableEnabled },
                    set: { notificationService.timetableEnabled = $0 }
                )) {
                    Label("Změny v rozvrhu", systemImage: "calendar")
                }

                if !notificationService.isBackgroundRefreshAvailable {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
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
}

struct UserProfileScreen: View {
    @State private var user: UserInfo?
    @State private var isLoading = false
    @State private var loadFailed = false
    private let onUserLoaded: ((UserInfo) -> Void)?

    init(initialUser: UserInfo? = nil, onUserLoaded: ((UserInfo) -> Void)? = nil) {
        _user = State(initialValue: initialUser)
        self.onUserLoaded = onUserLoaded
    }

    var body: some View {
        Group {
            if user == nil && isLoading {
                ProgressView()
            } else if user == nil && loadFailed {
                ContentUnavailableView {
                    Label("Údaje o uživateli se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { Task { await loadUser() } }
                }
            } else {
                profileList
            }
        }
        .navigationTitle("Účet")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard user == nil else { return }
            await loadUser()
        }
        .refreshable {
            await loadUser()
        }
    }

    private var profileList: some View {
        let name = user?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let roleText = user?.userTypeText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subtitleParts = [roleText.isEmpty ? nil : roleText.capitalizedFirst, user?.className]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        let school = user?.schoolName ?? CredentialStorage.schoolHost
        let username = CredentialStorage.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let semester = user?.actualSemester
        let modules = user?.activeModules ?? []

        return GroupedList {
            Section {
                VStack(spacing: 10) {
                    SenderAvatar(name: name.isEmpty ? nil : name)
                        .scaleEffect(1.6)
                        .frame(width: 72, height: 72)

                    VStack(spacing: 3) {
                        Text(name.isEmpty ? "Účet" : name)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        if !subtitleParts.isEmpty {
                            Text(subtitleParts.joined(separator: " · "))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section("Informace o účtu") {
                if let fullName = user?.trimmedFullName {
                    LabeledContent {
                        Text(fullName)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Label("Celé jméno", systemImage: "person")
                    }
                }

                let displayedRole = roleText.isEmpty
                    ? (user?.userType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                    : roleText
                if !displayedRole.isEmpty {
                    LabeledContent {
                        Text(displayedRole.capitalizedFirst)
                    } label: {
                        Label("Role", systemImage: "person.badge.key")
                    }
                }

                if let className = user?.fullClassName {
                    LabeledContent {
                        Text(className)
                    } label: {
                        Label("Třída", systemImage: "person.3")
                    }
                }

                if let studyYear = user?.studyYear, studyYear > 0 {
                    LabeledContent {
                        Text("\(studyYear). ročník")
                    } label: {
                        Label("Ročník studia", systemImage: "graduationcap")
                    }
                }

                if !school.isEmpty {
                    LabeledContent {
                        Text(school)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Label("Škola", systemImage: "building.columns")
                    }
                }

                if let schoolType = user?.trimmedSchoolType {
                    LabeledContent {
                        Text(schoolType)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Label("Typ školy", systemImage: "book.closed")
                    }
                }

                if !username.isEmpty {
                    LabeledContent {
                        Text(username)
                            .textSelection(.enabled)
                    } label: {
                        Label("Uživatelské jméno", systemImage: "at")
                    }
                }

                if let uid = user?.trimmedUserUID {
                    LabeledContent {
                        Text(uid)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                    } label: {
                        Label("UID uživatele", systemImage: "number")
                    }
                }
            }

            if let semester, semester.displayTitle != nil || semester.dateRangeText != nil {
                Section("Aktuální pololetí") {
                    if let title = semester.displayTitle {
                        LabeledContent {
                            Text(title)
                        } label: {
                            Label("Pololetí", systemImage: "calendar")
                        }
                    }

                    if let range = semester.dateRangeText {
                        LabeledContent {
                            Text(range)
                        } label: {
                            Label("Období", systemImage: "calendar.badge.clock")
                        }
                    }
                }
            }

            if !modules.isEmpty {
                Section("Povolené moduly (\(modules.count))") {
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
                }
            }
        }
        .groupedList()
    }

    private func loadUser() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await BakiClient.shared.fetchUser()
            guard !Task.isCancelled else { return }
            user = fetched
            loadFailed = false
            onUserLoaded?(fetched)
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if user == nil { loadFailed = true }
        }
    }
}
#endif
