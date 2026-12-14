#if os(iOS)
import BackgroundTasks
import CryptoKit
import Foundation
import Observation
import UIKit
import UserNotifications

enum NotificationRoute: String, Hashable, Sendable {
    case marks
    case timetable
    case komens
    case noticeboard
}

/// What a tapped notification opens: its screen and, when it is about one item, that item.
nonisolated struct NotificationTarget: Hashable, Sendable {
    let route: NotificationRoute
    /// The mark's or message's ID.
    var itemID: String? = nil
    /// The changed timetable day, `yyyy-MM-dd`.
    var day: String? = nil
    /// The account it is about (`Account.id`); nil in notifications from older versions.
    var accountID: String? = nil

    private enum Key {
        static let route = "route"
        static let itemID = "id"
        static let day = "day"
        static let account = "account"
    }

    var opensItem: Bool { itemID != nil || day != nil }

    init(route: NotificationRoute, itemID: String? = nil, day: String? = nil, accountID: String? = nil) {
        self.route = route
        self.itemID = itemID
        self.day = day
        self.accountID = accountID
    }

    /// Reads a local notification's or a push's payload (the push server sends the same keys).
    init?(userInfo: [AnyHashable: Any], threadIdentifier: String) {
        let rawRoute = (userInfo[Key.route] as? String) ?? threadIdentifier
        guard let route = NotificationRoute(rawValue: rawRoute) else { return nil }
        self.route = route
        self.itemID = (userInfo[Key.itemID] as? String)?.nonEmptyTrimmed
        self.day = (userInfo[Key.day] as? String)?.nonEmptyTrimmed
        self.accountID = (userInfo[Key.account] as? String)?.nonEmptyTrimmed
    }

    static func accountID(in userInfo: [AnyHashable: Any]) -> String? {
        (userInfo[Key.account] as? String)?.nonEmptyTrimmed
    }

    var userInfo: [String: String] {
        var info = [Key.route: route.rawValue]
        info[Key.itemID] = itemID
        info[Key.day] = day
        info[Key.account] = accountID
        return info
    }
}

enum NotificationPreferenceKey {
    static let marks = "notifications.marks"
    static let komens = "notifications.komens"
    static let noticeboard = "notifications.noticeboard"
    static let timetable = "notifications.timetable"
    static let lastCheckDate = "notifications.lastCheckDate"
    /// The account's unread Komens messages; the app badge adds them up over all accounts.
    static let unreadKomens = "notifications.unreadKomens"
    static let didRequestInitialPermission = "notifications.didRequestInitialPermission"
}

/// Checks Bakaláři for new marks, messages, noticeboard posts and timetable changes (in the background
/// and while the app is open) and posts local notifications for them. A snapshot of everything already
/// seen, kept in UserDefaults, prevents duplicate alerts.
@Observable
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()
    static let refreshTaskIdentifier = "com.kpn2.Baki.refresh"

    /// The last tapped notification, until it has been opened. `MainTabView` switches to its tab; the
    /// screen there takes its item with `takePendingItem(for:)`.
    var pendingTarget: NotificationTarget?
    var authorizationStatus: UNAuthorizationStatus = .notDetermined
    /// Accounts with a check running.
    private(set) var checkingAccounts: Set<String> = []
    /// Whether the open account is being checked.
    var isChecking: Bool {
        AccountStore.activeAccountID.map(checkingAccounts.contains) ?? false
    }
    var marksEnabled: Bool {
        didSet { didUpdatePreference(marksEnabled, key: NotificationPreferenceKey.marks, category: .marks) }
    }
    var komensEnabled: Bool {
        didSet { didUpdatePreference(komensEnabled, key: NotificationPreferenceKey.komens, category: .komens) }
    }
    var noticeboardEnabled: Bool {
        didSet { didUpdatePreference(noticeboardEnabled, key: NotificationPreferenceKey.noticeboard, category: .noticeboard) }
    }
    var timetableEnabled: Bool {
        didSet { didUpdatePreference(timetableEnabled, key: NotificationPreferenceKey.timetable, category: .timetable) }
    }
    var lastCheckDate: Date?

    private var foregroundPollingTask: Task<Void, Never>?

    var isBackgroundRefreshAvailable: Bool {
        UIApplication.shared.backgroundRefreshStatus == .available
    }

    private static let snapshotStorageKey = "notifications.snapshot.v1"

    private static let shortCzechDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "E d. M."
        return f
    }()

    private override init() {
        self.marksEnabled = Self.storedPreference(NotificationPreferenceKey.marks)
        self.komensEnabled = Self.storedPreference(NotificationPreferenceKey.komens)
        self.noticeboardEnabled = Self.storedPreference(NotificationPreferenceKey.noticeboard)
        self.timetableEnabled = Self.storedPreference(NotificationPreferenceKey.timetable)
        self.lastCheckDate = Self.storedLastCheckDate()
        super.init()
    }

    // Categories, the last check and the snapshot are kept per account (see `AccountDefaults`).

    /// On unless the open account turned it off.
    private static func storedPreference(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: AccountDefaults.scoped(key)) as? Bool ?? true
    }

    private static func storedLastCheckDate() -> Date? {
        AccountStore.activeAccountID.flatMap(storedLastCheckDate(for:))
    }

    private static func storedLastCheckDate(for accountID: String) -> Date? {
        let key = AccountDefaults.scoped(NotificationPreferenceKey.lastCheckDate, account: accountID)
        let ts = UserDefaults.standard.double(forKey: key)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    private func setLastCheckDate(_ date: Date, for accountID: String) {
        let key = AccountDefaults.scoped(NotificationPreferenceKey.lastCheckDate, account: accountID)
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: key)
        if accountID == AccountStore.activeAccountID {
            lastCheckDate = date
        }
    }

    /// True while the open account's settings are being loaded, so loading them doesn't save them.
    private var isLoadingAccount = false

    /// Loads the newly opened account's settings and restarts checking for it.
    func activeAccountDidChange() {
        stopForegroundPolling()
        isLoadingAccount = true
        marksEnabled = Self.storedPreference(NotificationPreferenceKey.marks)
        komensEnabled = Self.storedPreference(NotificationPreferenceKey.komens)
        noticeboardEnabled = Self.storedPreference(NotificationPreferenceKey.noticeboard)
        timetableEnabled = Self.storedPreference(NotificationPreferenceKey.timetable)
        lastCheckDate = Self.storedLastCheckDate()
        isLoadingAccount = false
        if let target = pendingTarget, target.accountID != AccountStore.activeAccountID {
            pendingTarget = nil
        }
        localCheckingDidChange()
        Task { await seedBaselineIfNeeded() }
    }

    var anyCategoryEnabled: Bool {
        marksEnabled || komensEnabled || noticeboardEnabled || timetableEnabled
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    /// Whether the tapped notification is about the open account (`RootView` switches to its account first).
    func isForActiveAccount(_ target: NotificationTarget) -> Bool {
        target.accountID == nil || target.accountID == AccountStore.activeAccountID
    }

    /// The tapped notification's target if it opens an item on `route`'s screen, handed out once.
    func takePendingItem(for route: NotificationRoute) -> NotificationTarget? {
        guard let target = pendingTarget, target.route == route, target.opensItem, isForActiveAccount(target) else { return nil }
        pendingTarget = nil
        return target
    }

    // MARK: - Setup & Permissions

    func configure() {
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshAuthorizationStatus() }
        registerBackgroundTask()
        scheduleBackgroundRefresh()
    }

    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        UserDefaults.standard.set(true, forKey: NotificationPreferenceKey.didRequestInitialPermission)
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            if granted {
                await seedBaselineIfNeeded()
                scheduleBackgroundRefresh()
            }
            return granted
        } catch {
            await refreshAuthorizationStatus()
            return false
        }
    }

    func requestInitialPermissionIfNeeded() async {
        await refreshAuthorizationStatus()
        guard authorizationStatus == .notDetermined else {
            if isAuthorized {
                await seedBaselineIfNeeded()
                scheduleBackgroundRefresh()
            }
            return
        }
        guard !UserDefaults.standard.bool(forKey: NotificationPreferenceKey.didRequestInitialPermission) else {
            return
        }
        _ = await requestAuthorization()
    }

    // MARK: - Background Task Scheduling

    private var didRegisterBackgroundTask = false

    private func registerBackgroundTask() {
        guard !didRegisterBackgroundTask else { return }
        didRegisterBackgroundTask = true

        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskIdentifier, using: .main) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                await NotificationService.shared.handleAppRefresh(task: refreshTask)
            }
        }
    }

    /// Signed-in accounts the app checks itself: some category on, and no push server doing it for them.
    private var locallyCheckedAccounts: [Account] {
        AccountStore.accounts.filter { account in
            !account.needsSignIn
                && AccountCredentials(accountID: account.id).hasValidSession
                && !PushService.shared.isConnected(account.id)
                && Category.allCases.contains { isEnabled($0, for: account.id) }
        }
    }

    /// Reschedules background refresh and restarts polling after accounts, categories or push changed.
    func localCheckingDidChange() {
        scheduleBackgroundRefresh()
        startForegroundPolling()
    }

    func scheduleBackgroundRefresh() {
        // Accounts with a push server connected are checked by the server instead.
        guard !locallyCheckedAccounts.isEmpty else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskIdentifier)
            return
        }

        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
        // Ask iOS for the earliest eligible slot without adding an artificial multi-minute floor.
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Ignored on simulator or when Background App Refresh is disabled in Settings.
        }
    }

    func startForegroundPolling() {
        stopForegroundPolling()
        guard !locallyCheckedAccounts.isEmpty else { return }
        foregroundPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self else { break }
                guard self.isAuthorized else { continue }
                await self.checkAllAccounts(notify: true)
            }
        }
    }

    func stopForegroundPolling() {
        foregroundPollingTask?.cancel()
        foregroundPollingTask = nil
    }

    private func handleAppRefresh(task: BGAppRefreshTask) async {
        scheduleBackgroundRefresh()

        let workTask = Task { @MainActor in
            await self.refreshAuthorizationStatus()
            return await self.checkAllAccounts(notify: true, isBackground: true)
        }

        task.expirationHandler = {
            workTask.cancel()
        }

        let success = await workTask.value
        task.setTaskCompleted(success: success)
    }

    // MARK: - Session & Snapshot Lifecycle

    /// After an account was removed (its settings and snapshot are already gone): drops its delivered
    /// notifications, updates the badge and the checking for the rest.
    func accountRemoved(_ accountID: String) {
        if pendingTarget?.accountID == accountID {
            pendingTarget = nil
        }
        if AccountStore.activeAccountID == nil {
            lastCheckDate = nil
        }
        let center = UNUserNotificationCenter.current()
        if AccountStore.accounts.isEmpty {
            center.removeAllDeliveredNotifications()
            center.removeAllPendingNotificationRequests()
        } else {
            Task {
                let ids = await center.deliveredNotifications()
                    .filter { NotificationTarget.accountID(in: $0.request.content.userInfo) == accountID }
                    .map(\.request.identifier)
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
        Task { await refreshBadge() }
        localCheckingDidChange()
    }

    /// The app badge: unread Komens messages of all accounts together.
    private func setUnreadCount(_ count: Int, for accountID: String) async {
        UserDefaults.standard.set(max(0, count), forKey: AccountDefaults.scoped(NotificationPreferenceKey.unreadKomens, account: accountID))
        await refreshBadge()
    }

    private func refreshBadge() async {
        let total = AccountStore.accounts.reduce(0) { sum, account in
            sum + UserDefaults.standard.integer(forKey: AccountDefaults.scoped(NotificationPreferenceKey.unreadKomens, account: account.id))
        }
        try? await UNUserNotificationCenter.current().setBadgeCount(total)
    }

    /// True while a check started at `stamp` is still wanted: not cancelled, and the account hasn't
    /// signed in again or been removed meanwhile.
    private func isCurrent(_ stamp: BakiClient.SessionStamp, client: BakiClient) -> Bool {
        guard let accountID = stamp.accountID else { return false }
        return !Task.isCancelled
            && client.sessionStamp == stamp
            && AccountCredentials(accountID: accountID).hasValidSession
    }

    // MARK: - Foreground Recording (prevents duplicate alerts for items already viewed in-app)

    func recordMarks(_ response: MarksResponse, accountID: String) {
        var snapshot = loadSnapshot(for: accountID)
        let ids = response.subjects.flatMap { $0.marks.map(\.id) }
        snapshot.seenMarkIds = (snapshot.seenMarkIds ?? []).union(ids)
        saveSnapshot(snapshot, for: accountID)
    }

    func recordMessages(_ messages: [KomensMessage], type: BakiClient.MessageType, accountID: String) {
        var snapshot = loadSnapshot(for: accountID)
        let ids = messages.map(\.id)
        // Messages first seen here, on screen: another account that got the same ones stays quiet
        // about them. (Not on the first load, when every message is new to the snapshot.)
        func claimFirstSeen(_ seen: Set<String>?, route: NotificationRoute) {
            guard let seen else { return }
            _ = claimMessages(messages.filter { !seen.contains($0.id) }, route: route, accountID: accountID)
        }
        switch type {
        case .received:
            claimFirstSeen(snapshot.seenKomensIds, route: .komens)
            snapshot.seenKomensIds = (snapshot.seenKomensIds ?? []).union(ids)
            let unreadCount = messages.filter(\.isUnread).count
            Task { await setUnreadCount(unreadCount, for: accountID) }
        case .noticeboard:
            claimFirstSeen(snapshot.seenNoticeboardIds, route: .noticeboard)
            snapshot.seenNoticeboardIds = (snapshot.seenNoticeboardIds ?? []).union(ids)
        default:
            return
        }
        saveSnapshot(snapshot, for: accountID)
    }

    func recordTimetable(_ response: TimetableResponse, accountID: String) {
        var snapshot = loadSnapshot(for: accountID)
        Self.absorb(Self.upcomingDays(in: [response]), into: &snapshot)
        saveSnapshot(snapshot, for: accountID)
    }

    // MARK: - Baseline Seeding & Update Checking

    private enum Category: CaseIterable {
        case marks, komens, noticeboard, timetable

        var preferenceKey: String {
            switch self {
            case .marks: return NotificationPreferenceKey.marks
            case .komens: return NotificationPreferenceKey.komens
            case .noticeboard: return NotificationPreferenceKey.noticeboard
            case .timetable: return NotificationPreferenceKey.timetable
            }
        }
    }

    private func isEnabled(_ category: Category) -> Bool {
        switch category {
        case .marks: return marksEnabled
        case .komens: return komensEnabled
        case .noticeboard: return noticeboardEnabled
        case .timetable: return timetableEnabled
        }
    }

    /// The category setting of any account (the open one's from its properties).
    private func isEnabled(_ category: Category, for accountID: String) -> Bool {
        if accountID == AccountStore.activeAccountID { return isEnabled(category) }
        let key = AccountDefaults.scoped(category.preferenceKey, account: accountID)
        return UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// The account's categories, for registering it with the push server.
    func enabledCategories(for accountID: String) -> (marks: Bool, komens: Bool, noticeboard: Bool, timetable: Bool) {
        (isEnabled(.marks, for: accountID), isEnabled(.komens, for: accountID),
         isEnabled(.noticeboard, for: accountID), isEnabled(.timetable, for: accountID))
    }

    /// Whether the snapshot already knows what this category looked like, so new items can be told apart.
    private static func hasBaseline(for category: Category, in snapshot: NotificationSnapshot) -> Bool {
        switch category {
        case .marks: return snapshot.seenMarkIds != nil
        case .komens: return snapshot.seenKomensIds != nil
        case .noticeboard: return snapshot.seenNoticeboardIds != nil
        case .timetable: return snapshot.timetableDays != nil
        }
    }

    private func didUpdatePreference(_ enabled: Bool, key: String, category: Category) {
        guard !isLoadingAccount else { return }
        UserDefaults.standard.set(enabled, forKey: AccountDefaults.scoped(key))
        localCheckingDidChange()
        if enabled {
            Task { await seedCategoryIfNeeded(category) }
        } else {
            clearCategorySnapshot(category)
        }
    }

    private func clearCategorySnapshot(_ category: Category) {
        guard let accountID = AccountStore.activeAccountID else { return }
        var snapshot = loadSnapshot(for: accountID)
        switch category {
        case .marks:
            snapshot.seenMarkIds = nil
        case .komens:
            snapshot.seenKomensIds = nil
        case .noticeboard:
            snapshot.seenNoticeboardIds = nil
        case .timetable:
            snapshot.timetableDays = nil
        }
        saveSnapshot(snapshot, for: accountID)
    }

    /// Fetches the open account's enabled categories that have no snapshot yet, so later checks can
    /// tell what's new. (Other accounts get theirs on their first check, which notifies nothing.)
    func seedBaselineIfNeeded() async {
        guard let accountID = AccountStore.activeAccountID,
              AccountCredentials(accountID: accountID).hasValidSession else { return }
        let snapshot = loadSnapshot(for: accountID)
        guard Category.allCases.contains(where: { isEnabled($0) && !Self.hasBaseline(for: $0, in: snapshot) }) else { return }
        _ = await checkForUpdates(accountID: accountID, notify: false, isBackground: false)
    }

    private func seedCategoryIfNeeded(_ category: Category) async {
        guard let accountID = AccountStore.activeAccountID,
              AccountCredentials(accountID: accountID).hasValidSession,
              !Self.hasBaseline(for: category, in: loadSnapshot(for: accountID)) else { return }
        let client = BakiClient.client(for: accountID)
        let stamp = client.sessionStamp
        for fetch in fetches(for: category, client: client, timeout: nil, updatesWidget: true) {
            let outcome = await fetch()
            guard isCurrent(stamp, client: client) else { return }
            switch outcome {
            case .marks(let response?): recordMarks(response, accountID: accountID)
            case .komens(let messages?): recordMessages(messages, type: .received, accountID: accountID)
            case .noticeboard(let messages?): recordMessages(messages, type: .noticeboard, accountID: accountID)
            case .timetableWeek(let response?): recordTimetable(response, accountID: accountID)
            default: break
            }
        }
    }

    /// Refreshes the notification permission state, then checks every account last checked over a
    /// minute ago. Background refreshes are scheduled by iOS and can be spaced far apart, so this runs
    /// whenever the app comes to the foreground.
    func checkOnForegroundIfStale() async {
        await refreshAuthorizationStatus()
        guard isAuthorized else { return }
        await checkAllAccounts(notify: true, staleAfter: 60)
    }

    /// Checks every account the app checks itself, at the same time. Returns whether all went fine:
    /// false if an account's check fetched nothing.
    @discardableResult
    func checkAllAccounts(notify: Bool, isBackground: Bool = false, staleAfter: TimeInterval? = nil) async -> Bool {
        let now = Date()
        let accountIDs = locallyCheckedAccounts.map(\.id).filter { id in
            guard let staleAfter, let last = Self.storedLastCheckDate(for: id) else { return true }
            return now.timeIntervalSince(last) >= staleAfter
        }
        return await withTaskGroup(of: Bool.self) { group in
            for accountID in accountIDs {
                group.addTask {
                    await self.checkForUpdates(accountID: accountID, notify: notify, isBackground: isBackground)
                }
            }
            var allSucceeded = true
            for await succeeded in group where !succeeded {
                allSucceeded = false
            }
            return allSucceeded
        }
    }

    /// One finished fetch of a check; nil means it failed.
    private enum FetchOutcome: Sendable {
        case marks(MarksResponse?)
        case komens([KomensMessage]?)
        case noticeboard([KomensMessage]?)
        case timetableWeek(TimetableResponse?)
        case deadline
    }

    private typealias Fetch = @Sendable @MainActor () async -> FetchOutcome

    /// The downloads behind one category. They bypass the cache (a failure must not look like "nothing
    /// new") and don't mark anything as seen. The timetable covers this week and next; `updatesWidget`
    /// lets the week the widget shows (next week from Saturday on) refresh its copy.
    private func fetches(for category: Category, client: BakiClient, timeout: TimeInterval?, updatesWidget: Bool) -> [Fetch] {
        switch category {
        case .marks:
            return [{ .marks(try? await client.fetchMarks(timeout: timeout, forBackgroundCheck: true)) }]
        case .komens:
            return [{
                .komens(try? await client.fetchMessages(type: .received, timeout: timeout, forBackgroundCheck: true))
            }]
        case .noticeboard:
            return [{
                .noticeboard(try? await client.fetchMessages(type: .noticeboard, timeout: timeout, forBackgroundCheck: true))
            }]
        case .timetable:
            let now = Date()
            let isWeekend = Calendar.current.isDateInWeekend(now)
            var weeks: [(date: Date, isWidgetWeek: Bool)] = [(now, !isWeekend)]
            if let nextWeek = Calendar.current.date(byAdding: .day, value: 7, to: now) {
                weeks.append((nextWeek, isWeekend))
            }
            return weeks.map { week -> Fetch in
                {
                    .timetableWeek(try? await client.fetchTimetable(
                        date: week.date,
                        updatesCache: updatesWidget && week.isWidgetWeek,
                        timeout: timeout,
                        forBackgroundCheck: true
                    ))
                }
            }
        }
    }

    private struct PendingNotification {
        let identifier: String
        let title: String
        var subtitle: String? = nil
        let body: String
        let route: NotificationRoute
        var itemID: String? = nil
        var day: String? = nil
    }

    /// Checks the open account now (the button in Settings).
    @discardableResult
    func checkForUpdates(notify: Bool) async -> Bool {
        guard let accountID = AccountStore.activeAccountID else { return false }
        return await checkForUpdates(accountID: accountID, notify: notify, isBackground: false)
    }

    /// Fetches the account's enabled categories, diffs them against its snapshot and posts notifications
    /// for what's new (when `notify` is set and allowed). Returns whether anything was fetched.
    private func checkForUpdates(accountID: String, notify: Bool, isBackground: Bool) async -> Bool {
        guard !checkingAccounts.contains(accountID),
              AccountCredentials(accountID: accountID).hasValidSession else { return false }

        let client = BakiClient.client(for: accountID)
        let generation = client.sessionStamp
        checkingAccounts.insert(accountID)
        defer { checkingAccounts.remove(accountID) }

        let categories = Category.allCases.filter { isEnabled($0, for: accountID) }
        guard !categories.isEmpty else { return true }
        let canDeliverAlerts = notify && isAuthorized

        // Refresh the bearer token once up front if it is expired/expiring so parallel
        // fetches don't all hit 401 and double round-trip latency in the background.
        await client.ensureFreshSession()

        let timeout: TimeInterval? = isBackground ? 8 : nil
        let allFetches = categories.flatMap {
            fetches(for: $0, client: client, timeout: timeout, updatesWidget: !isBackground)
        }

        var marks: MarksResponse?
        var komens: [KomensMessage]?
        var noticeboard: [KomensMessage]?
        var timetableWeeks: [TimetableResponse] = []

        // In background refreshes, enforce a soft deadline well under iOS's ~30s cutoff so
        // completed categories are still saved & notified and we avoid DAS expiration penalties.
        await withTaskGroup(of: FetchOutcome.self) { group in
            for fetch in allFetches {
                group.addTask(operation: fetch)
            }
            if isBackground {
                group.addTask {
                    try? await Task.sleep(for: .seconds(18))
                    return .deadline
                }
            }

            var remaining = allFetches.count
            while remaining > 0, let outcome = await group.next() {
                remaining -= 1
                switch outcome {
                case .marks(let response): marks = response
                case .komens(let messages): komens = messages
                case .noticeboard(let messages): noticeboard = messages
                case .timetableWeek(let response):
                    if let response { timetableWeeks.append(response) }
                case .deadline: remaining = 0
                }
            }
            group.cancelAll()
        }

        guard isCurrent(generation, client: client) else { return false }

        var snapshot = loadSnapshot(for: accountID)
        var pending: [PendingNotification] = []
        if let marks {
            pending += processMarks(marks, snapshot: &snapshot, notify: canDeliverAlerts)
        }
        if let komens {
            pending += processKomens(komens, snapshot: &snapshot, notify: canDeliverAlerts, accountID: accountID)
        }
        if let noticeboard {
            pending += processNoticeboard(noticeboard, snapshot: &snapshot, notify: canDeliverAlerts, accountID: accountID)
        }
        if !timetableWeeks.isEmpty {
            pending += processTimetable(timetableWeeks, snapshot: &snapshot, notify: canDeliverAlerts)
        }
        saveSnapshot(snapshot, for: accountID)

        let anyFetchSucceeded = marks != nil || komens != nil || noticeboard != nil || !timetableWeeks.isEmpty
        if anyFetchSucceeded {
            setLastCheckDate(Date(), for: accountID)
        }

        if let komens {
            guard isCurrent(generation, client: client) else { return false }
            await setUnreadCount(komens.filter(\.isUnread).count, for: accountID)
        }

        // Await every notification handoff to UNUserNotificationCenter before returning so iOS
        // doesn't suspend the background process before the XPC delivery completes.
        let label = Self.notificationLabel(for: accountID)
        for item in pending {
            guard isCurrent(generation, client: client) else { return false }
            await postNotification(item, accountID: accountID, label: label)
        }

        return anyFetchSucceeded
    }

    // MARK: - Diff Processors

    /// Adds the items' IDs to the seen set and returns the items that weren't in it. The first time
    /// (no seen set yet) everything becomes the baseline and nothing counts as new.
    private static func unseen<Item>(
        _ items: [Item],
        id: (Item) -> String,
        seen seenIds: WritableKeyPath<NotificationSnapshot, Set<String>?>,
        in snapshot: inout NotificationSnapshot
    ) -> [Item] {
        let allIds = Set(items.map(id))
        guard let existing = snapshot[keyPath: seenIds] else {
            snapshot[keyPath: seenIds] = allIds
            return []
        }
        snapshot[keyPath: seenIds] = existing.union(allIds)
        return items.filter { !existing.contains(id($0)) }
    }

    /// Up to three new items get a notification each; more are summed up in a single one.
    private static func individualOrBatch<Item>(
        _ items: [Item],
        individual: (Item) -> PendingNotification,
        batch: ([Item]) -> PendingNotification
    ) -> [PendingNotification] {
        guard !items.isEmpty else { return [] }
        return items.count <= 3 ? items.map(individual) : [batch(items)]
    }

    private static var batchTimestamp: Int { Int(Date().timeIntervalSince1970) }

    private func processMarks(_ response: MarksResponse, snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let allPairs: [(subject: Subject, mark: Mark)] = response.subjects.flatMap { subjectMarks in
            subjectMarks.marks.map { (subjectMarks.subject, $0) }
        }
        let newPairs = Self.unseen(allPairs, id: { $0.mark.id }, seen: \.seenMarkIds, in: &snapshot)
        guard notify else { return [] }

        return Self.individualOrBatch(newPairs) { subject, mark in
            // Subject names are trimmed when decoded.
            let subjectName = subject.name.isEmpty ? subject.displayName : subject.name
            let markText = mark.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            let title: String = {
                switch (subjectName.isEmpty, markText.isEmpty) {
                case (false, false): return "\(subjectName): \(markText)"
                case (false, true): return subjectName
                case (true, false): return "Nová známka: \(markText)"
                case (true, true): return "Nová známka"
                }
            }()

            let detail = [mark.caption, mark.theme].firstNonEmpty
            let weight = mark.weight.flatMap { $0 > 0 ? $0 : nil }
            let body: String = {
                switch (detail, weight) {
                case let (detail?, weight?): return "\(detail) (váha \(weight))"
                case let (detail?, nil): return detail
                case let (nil, weight?): return "Váha \(weight)"
                case (nil, nil): return "Nová známka"
                }
            }()

            return PendingNotification(identifier: "baki.mark.\(mark.id)", title: title, body: body, route: .marks, itemID: mark.id)
        } batch: { newPairs in
            let preview = newPairs.prefix(3).map { "\($0.subject.displayName): \($0.mark.displayText)" }
            return PendingNotification(
                identifier: "baki.marks.batch.\(Self.batchTimestamp)",
                title: "Nové známky (\(newPairs.count))",
                body: preview.joined(separator: ", ") + " (+\(newPairs.count - preview.count))",
                route: .marks
            )
        }
    }

    private func processKomens(_ messages: [KomensMessage], snapshot: inout NotificationSnapshot, notify: Bool, accountID: String) -> [PendingNotification] {
        let unreadMessages = Self.unseen(messages, id: \.id, seen: \.seenKomensIds, in: &snapshot)
            .filter { $0.read != true }
        guard notify else { return [] }
        let newMessages = claimMessages(unreadMessages, route: .komens, accountID: accountID)

        return Self.individualOrBatch(newMessages) { message in
            let subject = message.title?.nonEmptyTrimmed
            let preview = Self.previewText(fromHTML: message.text).nonEmptyTrimmed
            return PendingNotification(
                identifier: "baki.komens.\(message.id)",
                title: message.senderName ?? "Komens",
                subtitle: preview != nil ? subject : nil,
                body: preview ?? subject ?? "Nová zpráva",
                route: .komens,
                itemID: message.id
            )
        } batch: { newMessages in
            var seenSenders = Set<String>()
            let senders = newMessages.compactMap(\.senderName).filter { seenSenders.insert($0).inserted }.prefix(3)
            return PendingNotification(
                identifier: "baki.komens.batch.\(Self.batchTimestamp)",
                title: "Nové zprávy (\(newMessages.count))",
                body: senders.isEmpty ? "Máte nové zprávy v Komens." : senders.joined(separator: ", "),
                route: .komens
            )
        }
    }

    private func processNoticeboard(_ messages: [KomensMessage], snapshot: inout NotificationSnapshot, notify: Bool, accountID: String) -> [PendingNotification] {
        let unseenMessages = Self.unseen(messages, id: \.id, seen: \.seenNoticeboardIds, in: &snapshot)
        guard notify else { return [] }
        let newMessages = claimMessages(unseenMessages, route: .noticeboard, accountID: accountID)

        return Self.individualOrBatch(newMessages) { message in
            let sender = message.senderName
            let subject = message.title?.nonEmptyTrimmed
            let preview = Self.previewText(fromHTML: message.text).nonEmptyTrimmed
            // The most specific text is the body; the next one up, if any, the subtitle.
            let subtitle: String? = preview != nil ? (subject ?? sender) : (subject != nil ? sender : nil)
            return PendingNotification(
                identifier: "baki.noticeboard.\(message.id)",
                title: "Nástěnka",
                subtitle: subtitle,
                body: preview ?? subject ?? sender ?? "Nový příspěvek",
                route: .noticeboard,
                itemID: message.id
            )
        } batch: { newMessages in
            PendingNotification(
                identifier: "baki.noticeboard.batch.\(Self.batchTimestamp)",
                title: "Nástěnka (\(newMessages.count))",
                body: "Přibyly nové příspěvky.",
                route: .noticeboard
            )
        }
    }

    private func processTimetable(_ responses: [TimetableResponse], snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let latestDays = Self.upcomingDays(in: responses)

        guard let previousDays = snapshot.timetableDays else {
            Self.absorb(latestDays, into: &snapshot)
            return []
        }

        var mergedDays = previousDays
        var changeKeys = snapshot.notifiedChangeKeys
        var changedDays: [(dayKey: String, summary: String)] = []

        for key in latestDays.keys.sorted() {
            guard let newDay = latestDays[key] else { continue }

            if let oldDay = previousDays[key] {
                if oldDay != newDay {
                    for atom in newDay.atoms where atom.hasChange {
                        changeKeys.insert(Self.changeKey(dayKey: key, atom: atom))
                    }
                    changedDays.append((key, Self.describeTimetableDiff(old: oldDay, new: newDay)))
                }
            } else {
                // Day newly entered the 2-week window: only notify if it already carries an unseen Change.
                let unseenChangedAtoms = newDay.atoms.filter { atom in
                    atom.hasChange && !changeKeys.contains(Self.changeKey(dayKey: key, atom: atom))
                }
                for atom in unseenChangedAtoms {
                    changeKeys.insert(Self.changeKey(dayKey: key, atom: atom))
                }
                if !unseenChangedAtoms.isEmpty {
                    changedDays.append((key, Self.describeChangedAtoms(unseenChangedAtoms)))
                }
            }

            mergedDays[key] = newDay
        }

        let oldestKeptDay = Self.oldestKeptDayKey
        snapshot.timetableDays = Self.prunedDays(mergedDays, minDayKey: oldestKeptDay)
        snapshot.notifiedChangeKeys = Self.prunedChangeKeys(changeKeys, minDayKey: oldestKeptDay)

        guard notify else { return [] }

        return Self.individualOrBatch(changedDays) { day in
            PendingNotification(
                identifier: "baki.timetable.\(day.dayKey).\(Self.batchTimestamp)",
                title: "Změna rozvrhu",
                subtitle: Self.formattedDayLabel(forDayKey: day.dayKey),
                body: day.summary,
                route: .timetable,
                day: day.dayKey
            )
        } batch: { changedDays in
            let labels = changedDays.prefix(3).map { Self.formattedDayLabel(forDayKey: $0.dayKey) }
            return PendingNotification(
                identifier: "baki.timetable.batch.\(Self.batchTimestamp)",
                title: "Změny rozvrhu",
                body: labels.joined(separator: ", ") + " (+\(changedDays.count - labels.count))",
                route: .timetable,
                // The earliest changed day.
                day: changedDays.first?.dayKey
            )
        }
    }

    // MARK: - One Alert per Message across Accounts

    /// Which account first alerted about (or showed) a message, and when.
    private struct MessageClaim: Codable {
        let account: String
        let at: Date
    }

    private static let messageClaimsKey = "notifications.messageClaims"
    /// The other account's copy can turn up much later, when that account is checked rarely.
    private static let messageClaimLifetime: TimeInterval = 14 * 24 * 3600

    /// A teacher's message to a pupil and their parents arrives on each of their accounts, and a
    /// noticeboard post on every account of the school. Returns the messages no other account on
    /// this phone has alerted about yet, and remembers them as this account's.
    private func claimMessages(_ messages: [KomensMessage], route: NotificationRoute, accountID: String) -> [KomensMessage] {
        guard !messages.isEmpty, AccountStore.accounts.count > 1,
              let school = AccountStore.account(id: accountID)?.schoolHost.lowercased() else { return messages }

        let defaults = UserDefaults.standard
        var claims = defaults.data(forKey: Self.messageClaimsKey)
            .flatMap { try? JSONDecoder().decode([String: MessageClaim].self, from: $0) } ?? [:]
        let now = Date()
        let knownAccounts = Set(AccountStore.accounts.map(\.id))
        let before = claims.count
        claims = claims.filter { now.timeIntervalSince($0.value.at) < Self.messageClaimLifetime && knownAccounts.contains($0.value.account) }
        var changed = claims.count != before

        let mine = messages.filter { message in
            guard let key = Self.fingerprint(of: message, route: route, school: school) else { return true }
            if let claim = claims[key] { return claim.account == accountID }
            claims[key] = MessageClaim(account: accountID, at: now)
            changed = true
            return true
        }
        if changed, let data = try? JSONEncoder().encode(claims) {
            defaults.set(data, forKey: Self.messageClaimsKey)
        }
        return mine
    }

    /// The same for one message on any account of a school: its sender, time, subject and text.
    /// (Not its ID, which need not match between two recipients.) Nil when there is too little to
    /// tell two messages apart.
    private static func fingerprint(of message: KomensMessage, route: NotificationRoute, school: String) -> String? {
        let subject = message.title?.nonEmptyTrimmed ?? ""
        let text = previewText(fromHTML: message.text)
        let sent = message.sentDate?.nonEmptyTrimmed ?? ""
        guard !sent.isEmpty || !text.isEmpty, !(subject.isEmpty && text.isEmpty) else { return nil }
        let parts = [school, route.rawValue, message.senderName?.nonEmptyTrimmed ?? "", sent, subject, text]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - UNUserNotificationCenter Posting & Delegate

    /// The account's name, put before the subtitle of its notifications once there are several accounts
    /// (the push server does the same).
    private static func notificationLabel(for accountID: String) -> String? {
        guard AccountStore.accounts.count > 1 else { return nil }
        return AccountStore.account(id: accountID)?.title
    }

    private func postNotification(_ item: PendingNotification, accountID: String, label: String?) async {
        let content = UNMutableNotificationContent()
        content.title = item.title
        let subtitle = [label, item.subtitle].compactMap { $0?.nonEmptyTrimmed }.joined(separator: " · ")
        if !subtitle.isEmpty {
            content.subtitle = subtitle
        }
        content.body = item.body
        content.sound = .default
        content.threadIdentifier = "\(item.route.rawValue).\(accountID)"
        content.userInfo = NotificationTarget(route: item.route, itemID: item.itemID, day: item.day, accountID: accountID).userInfo
        content.interruptionLevel = .active

        // Item IDs are only unique within a school.
        let request = UNNotificationRequest(identifier: "\(item.identifier).\(accountID)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let content = response.notification.request.content
            if let target = NotificationTarget(userInfo: content.userInfo, threadIdentifier: content.threadIdentifier) {
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        NotificationService.shared.open(target)
                    }
                } else {
                    Task { @MainActor in
                        NotificationService.shared.open(target)
                    }
                }
            }
        }
        completionHandler()
    }

    /// Hands the tapped notification to the UI. One about an account that's gone opens in the open account.
    private func open(_ target: NotificationTarget) {
        var target = target
        if let id = target.accountID, AccountStore.account(id: id) == nil {
            target.accountID = nil
        }
        pendingTarget = target
    }

    // MARK: - Snapshot Persistence & Formatting Helpers

    private func loadSnapshot(for accountID: String) -> NotificationSnapshot {
        let key = AccountDefaults.scoped(Self.snapshotStorageKey, account: accountID)
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(NotificationSnapshot.self, from: data) else {
            return NotificationSnapshot()
        }
        return decoded
    }

    private func saveSnapshot(_ snapshot: NotificationSnapshot, for accountID: String) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: AccountDefaults.scoped(Self.snapshotStorageKey, account: accountID))
    }

    private static func previewText(fromHTML html: String?) -> String {
        let cleaned = cleanHTML(html ?? "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard cleaned.count > 140 else { return cleaned }
        let idx = cleaned.index(cleaned.startIndex, offsetBy: 137)
        return String(cleaned[..<idx]) + "…"
    }

    private static func formattedDayLabel(forDayKey key: String) -> String {
        guard let date = BakiDate.dayFormatter.date(from: key) else { return key }
        if Calendar.current.isDateInToday(date) { return "Dnes" }
        if Calendar.current.isDateInTomorrow(date) { return "Zítra" }
        return shortCzechDateFormatter.string(from: date).capitalized
    }

    /// Snapshots are kept from yesterday on.
    private static var oldestKeptDayKey: String {
        BakiDate.string(from: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())
    }

    /// Today's and later days of the responses, keyed by `yyyy-MM-dd`.
    private static func upcomingDays(in responses: [TimetableResponse]) -> [String: TimetableDaySnapshot] {
        let todayKey = BakiDate.string(from: Date())
        var days: [String: TimetableDaySnapshot] = [:]
        for response in responses {
            for day in response.days {
                guard let key = BakiDate.dayString(of: day.date), key >= todayKey else { continue }
                days[key] = makeDaySnapshot(day: day, in: response)
            }
        }
        return days
    }

    /// Stores the days in the snapshot and marks their changes as already notified.
    private static func absorb(_ days: [String: TimetableDaySnapshot], into snapshot: inout NotificationSnapshot) {
        var storedDays = snapshot.timetableDays ?? [:]
        var changeKeys = snapshot.notifiedChangeKeys
        for (key, day) in days {
            storedDays[key] = day
            for atom in day.atoms where atom.hasChange {
                changeKeys.insert(changeKey(dayKey: key, atom: atom))
            }
        }
        snapshot.timetableDays = prunedDays(storedDays, minDayKey: oldestKeptDayKey)
        snapshot.notifiedChangeKeys = prunedChangeKeys(changeKeys, minDayKey: oldestKeptDayKey)
    }

    private static func makeDaySnapshot(day: Day, in response: TimetableResponse) -> TimetableDaySnapshot {
        let atoms = day.atoms.map { atom -> TimetableAtomSnapshot in
            let hour = response.hour(id: atom.hourId)
            let subject = response.subject(id: atom.subjectId)
            let room = response.room(id: atom.roomId)
            return TimetableAtomSnapshot(
                hourId: atom.hourId,
                hourCaption: hour?.caption ?? "\(atom.hourId)",
                subjectId: atom.subjectId ?? "",
                subjectName: subject?.displayName ?? "",
                teacherId: atom.teacherId ?? "",
                roomId: atom.roomId ?? "",
                roomName: room?.displayName ?? "",
                changeType: atom.change?.changeType ?? "",
                changeDescription: atom.change?.description ?? "",
                changeTypeName: atom.change?.typeName ?? ""
            )
        }
        .sorted()

        return TimetableDaySnapshot(
            dayType: day.dayType ?? "",
            dayDescription: day.dayDescription ?? "",
            atoms: atoms
        )
    }

    private static func changeKey(dayKey: String, atom: TimetableAtomSnapshot) -> String {
        "\(dayKey)|\(atom.hourId)|\(atom.changeType)|\(atom.changeDescription)|\(atom.changeTypeName)"
    }

    private static func prunedDays(_ days: [String: TimetableDaySnapshot], minDayKey: String) -> [String: TimetableDaySnapshot] {
        days.filter { $0.key >= minDayKey }
    }

    private static func prunedChangeKeys(_ keys: Set<String>, minDayKey: String) -> Set<String> {
        keys.filter { key in
            guard let dayPart = key.split(separator: "|").first else { return false }
            return String(dayPart) >= minDayKey
        }
    }

    /// One line per item for the first three, then how many more there are.
    private static func summary<Item>(_ items: [Item], line: (Item) -> String) -> String {
        var result = items.prefix(3).map(line).joined(separator: "\n")
        if items.count > 3 {
            result += "\n+\(items.count - 3) další"
        }
        return result
    }

    private static func hourPrefix(_ atom: TimetableAtomSnapshot) -> String {
        atom.hourCaption.isEmpty ? "" : "\(atom.hourCaption). hod. "
    }

    private static func describeChangedAtoms(_ atoms: [TimetableAtomSnapshot]) -> String {
        summary(atoms) { atom in
            let desc = [atom.changeDescription, atom.changeTypeName, atom.changeType]
                .first { !$0.isEmpty }
                .map(Change.localizeCzech) ?? ""
            let detail = [atom.subjectName, desc].filter { !$0.isEmpty }.joined(separator: " – ")
            return hourPrefix(atom) + (detail.isEmpty ? "Změna" : detail)
        }
    }

    private static func describeTimetableDiff(old: TimetableDaySnapshot, new: TimetableDaySnapshot) -> String {
        if old.dayType != new.dayType || old.dayDescription != new.dayDescription {
            if !new.dayDescription.isEmpty {
                return new.dayDescription
            }
            if new.dayType != "WorkDay", !new.dayType.isEmpty {
                return "Změna dne (\(Day.localizedDayType(new.dayType)))"
            }
        }

        let oldSet = Set(old.atoms)
        let addedOrModified = new.atoms.filter { !oldSet.contains($0) }
        let changedAtoms = addedOrModified.filter(\.hasChange)
        if !changedAtoms.isEmpty {
            return describeChangedAtoms(changedAtoms)
        }

        if !addedOrModified.isEmpty {
            return summary(addedOrModified) { atom in
                let subject = atom.subjectName.isEmpty ? "Hodina" : atom.subjectName
                let room = atom.roomName.isEmpty ? "" : " (\(atom.roomName))"
                return hourPrefix(atom) + subject + room
            }
        }

        let newSet = Set(new.atoms)
        let removed = old.atoms.filter { !newSet.contains($0) }
        if !removed.isEmpty {
            return summary(removed) { atom in
                hourPrefix(atom) + (atom.subjectName.isEmpty ? "odebráno" : "\(atom.subjectName) – odebráno")
            }
        }

        return "Rozvrh byl aktualizován."
    }
}

private struct NotificationSnapshot: Codable {
    var seenMarkIds: Set<String>?
    var seenKomensIds: Set<String>?
    var seenNoticeboardIds: Set<String>?
    var timetableDays: [String: TimetableDaySnapshot]?
    var notifiedChangeKeys: Set<String> = []
}

private struct TimetableDaySnapshot: Codable, Equatable {
    let dayType: String
    let dayDescription: String
    let atoms: [TimetableAtomSnapshot]
}

/// A lesson as far as change detection goes; captions and names are only for the notification text.
private struct TimetableAtomSnapshot: Codable, Hashable, Comparable {
    let hourId: Int
    let hourCaption: String
    let subjectId: String
    let subjectName: String
    let teacherId: String
    let roomId: String
    let roomName: String
    let changeType: String
    let changeDescription: String
    let changeTypeName: String

    var hasChange: Bool {
        !changeType.isEmpty || !changeDescription.isEmpty || !changeTypeName.isEmpty
    }

    static func == (lhs: TimetableAtomSnapshot, rhs: TimetableAtomSnapshot) -> Bool {
        lhs.hourId == rhs.hourId &&
        lhs.subjectId == rhs.subjectId &&
        lhs.teacherId == rhs.teacherId &&
        lhs.roomId == rhs.roomId &&
        lhs.changeType == rhs.changeType &&
        lhs.changeDescription == rhs.changeDescription &&
        lhs.changeTypeName == rhs.changeTypeName
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(hourId)
        hasher.combine(subjectId)
        hasher.combine(teacherId)
        hasher.combine(roomId)
        hasher.combine(changeType)
        hasher.combine(changeDescription)
        hasher.combine(changeTypeName)
    }

    static func < (lhs: TimetableAtomSnapshot, rhs: TimetableAtomSnapshot) -> Bool {
        if lhs.hourId != rhs.hourId { return lhs.hourId < rhs.hourId }
        if lhs.subjectId != rhs.subjectId { return lhs.subjectId < rhs.subjectId }
        if lhs.teacherId != rhs.teacherId { return lhs.teacherId < rhs.teacherId }
        if lhs.roomId != rhs.roomId { return lhs.roomId < rhs.roomId }
        if lhs.changeType != rhs.changeType { return lhs.changeType < rhs.changeType }
        if lhs.changeDescription != rhs.changeDescription { return lhs.changeDescription < rhs.changeDescription }
        return lhs.changeTypeName < rhs.changeTypeName
    }
}
#endif
