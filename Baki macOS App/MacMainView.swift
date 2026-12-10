#if os(macOS)
import SwiftUI

/// Sidebar destinations of the Mac app. First 9 items match the ⌘1–⌘9 shortcuts in the Přejít menu.
enum AppSection: String, CaseIterable, Identifiable {
    case marks, timetable, homework, komens, substitutions, absence, noticeboard, events, predictor, themes, certificate, classFund, webModules, infochannel, gdpr

    static let lastKey = "lastSection"

    var id: Self { self }

    var title: String {
        switch self {
        case .marks: return "Známky"
        case .timetable: return "Rozvrh"
        case .homework: return "Úkoly"
        case .komens: return "Komens"
        case .absence: return "Absence"
        case .substitutions: return "Suplování"
        case .events: return "Plán akcí"
        case .noticeboard: return "Nástěnka"
        case .predictor: return "Předvídač"
        case .certificate: return "Vysvědčení"
        case .themes: return "Témata"
        case .classFund: return "Třídní fond"
        case .webModules: return "Webové moduly"
        case .infochannel: return "Informační kanál"
        case .gdpr: return "GDPR"
        }
    }

    var systemImage: String {
        switch self {
        case .marks: return "list.number"
        case .timetable: return "calendar"
        case .homework: return "checklist"
        case .komens: return "envelope"
        case .absence: return "person.badge.clock"
        case .substitutions: return "arrow.triangle.2.circlepath"
        case .events: return "sparkles"
        case .noticeboard: return "pin"
        case .predictor: return "wand.and.sparkles"
        case .certificate: return "graduationcap"
        case .themes: return "book.pages"
        case .classFund: return "creditcard"
        case .webModules: return "safari"
        case .infochannel: return "megaphone"
        case .gdpr: return "hand.raised"
        }
    }

    @ViewBuilder
    var screen: some View {
        switch self {
        case .marks: MacMarksView()
        case .timetable: MacTimetableView()
        case .homework: MacHomeworkView()
        case .komens: MacMessagesView(source: .komens(.received))
        case .absence: MacAbsenceView()
        case .substitutions: MacSubstitutionsView()
        case .events: MacEventsView()
        case .noticeboard: MacMessagesView(source: .noticeboard)
        case .predictor: MacPredictorView()
        case .certificate: MacCertificateView()
        case .themes: MacThemesView()
        case .classFund: MacClassFundView()
        case .webModules: MacWebModulesView()
        case .infochannel: MacInfochannelView()
        case .gdpr: MacGdprView()
        }
    }
}

// MARK: - Menu command plumbing

/// Lets the Přejít menu switch the sidebar selection of the focused window.
struct SectionNavigator {
    let select: (AppSection) -> Void
}

/// Reloads the data of the screen currently shown in the focused window (⌘R).
struct RefreshAction {
    let perform: () -> Void
}

/// Week navigation of the timetable, driven from the Rozvrh menu.
struct TimetableCommands {
    let previousWeek: (() -> Void)?
    let nextWeek: (() -> Void)?
    let today: (() -> Void)?
}

extension FocusedValues {
    @Entry var sectionNavigator: SectionNavigator?
    @Entry var refreshAction: RefreshAction?
    @Entry var timetableCommands: TimetableCommands?
}

struct BakiCommands: Commands {
    @FocusedValue(\.sectionNavigator) private var navigator
    @FocusedValue(\.refreshAction) private var refresh
    @FocusedValue(\.timetableCommands) private var timetable
    private let accounts = AccountList.shared

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Obnovit") { refresh?.perform() }
                .keyboardShortcut("r")
                .disabled(refresh == nil)
        }

        CommandMenu("Přejít") {
            ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { index, section in
                Button(section.title) { navigator?.select(section) }
                    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command) : nil)
                    .disabled(navigator == nil)
            }
        }

        CommandMenu("Účet") {
            ForEach(Array(accounts.accounts.enumerated()), id: \.element.id) { index, account in
                Toggle(account.title, isOn: Binding(
                    get: { account.id == accounts.activeID },
                    set: { if $0 { AccountStore.setActive(account.id) } }
                ))
                .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .control]) : nil)
            }
        }

        CommandMenu("Rozvrh") {
            Button("Dnes") { timetable?.today?() }
                .keyboardShortcut("t")
                .disabled(timetable?.today == nil)
            Divider()
            Button("Předchozí týden") { timetable?.previousWeek?() }
                .keyboardShortcut("[")
                .disabled(timetable?.previousWeek == nil)
            Button("Další týden") { timetable?.nextWeek?() }
                .keyboardShortcut("]")
                .disabled(timetable?.nextWeek == nil)
        }
    }
}

// MARK: - Main window

/// Mail-style window: glass sidebar | list | detail. Screens fill the middle column and show the
/// selected item in the detail column through `MacDetailModel`.
struct MacMainView: View {
    @State private var selection: AppSection? = SavedMode.restored(forKey: AppSection.lastKey, default: AppSection.marks)
    @State private var unreadCount = BakiClient.shared.cachedMessages(type: .received)?.filter(\.isUnread).count ?? 0
    @State private var user = BakiClient.shared.cachedUser()
    @State private var isAtSchool: Bool?
    @State private var detailModel = MacDetailModel()
    @State private var accounts = AccountList.shared
    @State private var showingAddAccount = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    sidebarRow(.marks)
                    sidebarRow(.timetable)
                    sidebarRow(.homework)
                    sidebarRow(.komens)
                }
                Section("Další") {
                    sidebarRow(.substitutions)
                    sidebarRow(.absence)
                    sidebarRow(.noticeboard)
                    sidebarRow(.events)
                    sidebarRow(.predictor)
                    sidebarRow(.themes)
                    sidebarRow(.certificate)
                }
                Section("Služby") {
                    sidebarRow(.classFund)
                    sidebarRow(.webModules)
                    sidebarRow(.infochannel)
                    sidebarRow(.gdpr)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
            .safeAreaInset(edge: .bottom, spacing: 0) { accountFooter }
        } content: {
            let section = selection ?? .marks
            NavigationStack {
                section.screen
            }
            // A fresh stack per section, so a pushed screen doesn't survive switching sidebar items.
            .id(section)
            .navigationSplitViewColumnWidth(min: 340, ideal: 420, max: 560)
        } detail: {
            MacDetailPane(model: detailModel)
        }
        .environment(detailModel)
        .focusedSceneValue(\.sectionNavigator, SectionNavigator { selection = $0 })
        .onChange(of: selection) {
            detailModel.reset()
            if let selection {
                UserDefaults.standard.set(selection.rawValue, forKey: AccountDefaults.scoped(AppSection.lastKey))
            }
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

    private func sidebarRow(_ section: AppSection) -> some View {
        // The tag must be applied after the badge, or the row can't be selected (Komens has a badge).
        Label {
            Text(section.title)
        } icon: {
            Image(systemName: section.systemImage)
                .foregroundStyle(.blue)
        }
        .badge(section == .komens ? unreadCount : 0)
        .tag(section)
    }

    /// Signed-in account at the bottom of the sidebar, with a shortcut to Settings.
    private var accountFooter: some View {
        let name = user?.displayName.nonEmptyTrimmed
        let details = [user?.className, user?.displayUserType].compactMap { $0 }.joined(separator: " · ")

        return HStack(spacing: 10) {
            Menu {
                AccountSwitcherMenuItems(onAdd: { showingAddAccount = true })
            } label: {
                HStack(spacing: 10) {
                    AccountAvatar(account: accounts.activeAccount, size: 34)
                    accountSummary(name: name, details: details)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("Přepnout účet")

            SettingsLink {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Nastavení")
        }
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16, style: .continuous))
        .padding(10)
        .sheet(isPresented: $showingAddAccount) {
            AddAccountSheet()
        }
        .task {
            if user == nil {
                user = try? await BakiClient.shared.fetchUser()
            }
            if let presence = try? await BakiClient.shared.fetchStudentAtSchool() {
                isAtSchool = presence
            }
        }
    }

    private func accountSummary(name: String?, details: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(accounts.activeAccount?.nickname?.nonEmptyTrimmed ?? name ?? "Účet")
                .font(.callout.weight(.medium))
                .lineLimit(1)
            if !details.isEmpty || isAtSchool != nil {
                HStack(spacing: 5) {
                    if let isAtSchool {
                        Circle()
                            .fill(isAtSchool ? Color.green : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6)
                            .accessibilityLabel(isAtSchool ? "Ve škole" : "Mimo školu")
                    }
                    if !details.isEmpty {
                        Text(details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let isAtSchool {
                        Text(isAtSchool ? "Ve škole" : "Mimo školu")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func fetchInbox() async {
        _ = try? await BakiClient.shared.fetchMessages(type: .received)
    }
}

// MARK: - Settings window (⌘,)

struct MacSettingsView: View {
    @State private var accounts = AccountList.shared

    var body: some View {
        // Rebuilt for each account, whose own settings it shows.
        MacSettingsForm()
            .id(accounts.activeID)
    }
}

private struct MacSettingsForm: View {
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage(AccountDefaults.scoped(AppTab.restoreKey)) private var restoreLastTab = false

    var body: some View {
        Form {
            AccountsSettingsSections()

            Section {
                Picker("Vzhled", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }

                Toggle("Pamatovat si poslední stav", isOn: $restoreLastTab)
            } header: {
                Text("Aplikace")
            } footer: {
                Text("Po spuštění se otevře poslední sekce a v každé obrazovce poslední zvolené zobrazení. Jinak se vždy otevřou Známky ve výchozím zobrazení.")
            }

            Section("O aplikaci") {
                LabeledContent("Verze", value: Bundle.main.appVersionString)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
