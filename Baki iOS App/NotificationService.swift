#if os(iOS)
import BackgroundTasks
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

    private enum Key {
        static let route = "route"
        static let itemID = "id"
        static let day = "day"
    }

    var opensItem: Bool { itemID != nil || day != nil }

    init(route: NotificationRoute, itemID: String? = nil, day: String? = nil) {
        self.route = route
        self.itemID = itemID
        self.day = day
    }

    /// Reads a local notification's or a push's payload (the push server sends the same keys).
    init?(userInfo: [AnyHashable: Any], threadIdentifier: String) {
        let rawRoute = (userInfo[Key.route] as? String) ?? threadIdentifier
        guard let route = NotificationRoute(rawValue: rawRoute) else { return nil }
        self.route = route
        self.itemID = (userInfo[Key.itemID] as? String)?.nonEmptyTrimmed
        self.day = (userInfo[Key.day] as? String)?.nonEmptyTrimmed
    }

    var userInfo: [String: String] {
        var info = [Key.route: route.rawValue]
        info[Key.itemID] = itemID
        info[Key.day] = day
        return info
    }
}

enum NotificationPreferenceKey {
    static let marks = "notifications.marks"
    static let komens = "notifications.komens"
    static let noticeboard = "notifications.noticeboard"
    static let timetable = "notifications.timetable"
    static let lastCheckDate = "notifications.lastCheckDate"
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
    var isChecking = false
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
        UserDefaults.standard.register(defaults: [
            NotificationPreferenceKey.marks: true,
            NotificationPreferenceKey.komens: true,
            NotificationPreferenceKey.noticeboard: true,
            NotificationPreferenceKey.timetable: true
        ])
        let defaults = UserDefaults.standard
        self.marksEnabled = defaults.bool(forKey: NotificationPreferenceKey.marks)
        self.komensEnabled = defaults.bool(forKey: NotificationPreferenceKey.komens)
        self.noticeboardEnabled = defaults.bool(forKey: NotificationPreferenceKey.noticeboard)
        self.timetableEnabled = defaults.bool(forKey: NotificationPreferenceKey.timetable)
        let ts = defaults.double(forKey: NotificationPreferenceKey.lastCheckDate)
        self.lastCheckDate = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        super.init()
    }

    var anyCategoryEnabled: Bool {
        marksEnabled || komensEnabled || noticeboardEnabled || timetableEnabled
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    /// The tapped notification's target if it opens an item on `route`'s screen, handed out once.
    func takePendingItem(for route: NotificationRoute) -> NotificationTarget? {
        guard let target = pendingTarget, target.route == route, target.opensItem else { return nil }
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

    func scheduleBackgroundRefresh() {
        // With a push server connected, it does the checking instead.
        guard CredentialStorage.hasValidSession, anyCategoryEnabled, !PushService.shared.isConnected else {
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
        guard CredentialStorage.hasValidSession, anyCategoryEnabled, !PushService.shared.isConnected else { return }
        foregroundPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self else { break }
                guard !PushService.shared.isConnected, self.anyCategoryEnabled, self.isAuthorized else { continue }
                await self.checkForUpdates(notify: true)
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
            return await self.checkForUpdates(notify: true, isBackground: true)
        }

        task.expirationHandler = {
            workTask.cancel()
        }

        let success = await workTask.value
        task.setTaskCompleted(success: success)
    }

    // MARK: - Session & Snapshot Lifecycle

    func clearState() {
        UserDefaults.standard.removeObject(forKey: Self.snapshotStorageKey)
        UserDefaults.standard.removeObject(forKey: NotificationPreferenceKey.lastCheckDate)
        lastCheckDate = nil
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        UNUserNotificationCenter.current().setBadgeCount(0)
        stopForegroundPolling()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskIdentifier)
    }

    private func updateBadgeCount(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }

    /// True while a check started in `generation` is still wanted: not cancelled, and the user hasn't
    /// signed out or in again meanwhile.
    private func isCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled && BakiClient.shared.sessionGeneration == generation && CredentialStorage.hasValidSession
    }

    // MARK: - Foreground Recording (prevents duplicate alerts for items already viewed in-app)

    func recordMarks(_ response: MarksResponse) {
        var snapshot = loadSnapshot()
        let ids = response.subjects.flatMap { $0.marks.map(\.id) }
        snapshot.seenMarkIds = (snapshot.seenMarkIds ?? []).union(ids)
        saveSnapshot(snapshot)
    }

    func recordMessages(_ messages: [KomensMessage], type: BakiClient.MessageType) {
        var snapshot = loadSnapshot()
        let ids = messages.map(\.id)
        switch type {
        case .received:
            snapshot.seenKomensIds = (snapshot.seenKomensIds ?? []).union(ids)
            let unreadCount = messages.filter(\.isUnread).count
            Task { await updateBadgeCount(unreadCount) }
        case .noticeboard:
            snapshot.seenNoticeboardIds = (snapshot.seenNoticeboardIds ?? []).union(ids)
        default:
            return
        }
        saveSnapshot(snapshot)
    }

    func recordTimetable(_ response: TimetableResponse) {
        var snapshot = loadSnapshot()
        Self.absorb(Self.upcomingDays(in: [response]), into: &snapshot)
        saveSnapshot(snapshot)
    }

    // MARK: - Baseline Seeding & Update Checking

    private enum Category: CaseIterable {
        case marks, komens, noticeboard, timetable
    }

    private func isEnabled(_ category: Category) -> Bool {
        switch category {
        case .marks: return marksEnabled
        case .komens: return komensEnabled
        case .noticeboard: return noticeboardEnabled
        case .timetable: return timetableEnabled
        }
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
        UserDefaults.standard.set(enabled, forKey: key)
        scheduleBackgroundRefresh()
        startForegroundPolling()
        if enabled {
            Task { await seedCategoryIfNeeded(category) }
        } else {
            clearCategorySnapshot(category)
        }
    }

    private func clearCategorySnapshot(_ category: Category) {
        var snapshot = loadSnapshot()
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
        saveSnapshot(snapshot)
    }

    func seedBaselineIfNeeded() async {
        guard CredentialStorage.hasValidSession else { return }
        let snapshot = loadSnapshot()
        guard Category.allCases.contains(where: { isEnabled($0) && !Self.hasBaseline(for: $0, in: snapshot) }) else { return }
        _ = await checkForUpdates(notify: false)
    }

    private func seedCategoryIfNeeded(_ category: Category) async {
        guard CredentialStorage.hasValidSession, !Self.hasBaseline(for: category, in: loadSnapshot()) else { return }
        let generation = BakiClient.shared.sessionGeneration
        for fetch in fetches(for: category, timeout: nil, updatesWidget: true) {
            let outcome = await fetch()
            guard isCurrent(generation) else { return }
            switch outcome {
            case .marks(let response?): recordMarks(response)
            case .komens(let messages?): recordMessages(messages, type: .received)
            case .noticeboard(let messages?): recordMessages(messages, type: .noticeboard)
            case .timetableWeek(let response?): recordTimetable(response)
            default: break
            }
        }
    }

    /// Refreshes the notification permission state, then checks for updates if the last check is
    /// older than a minute. Background refreshes are scheduled by iOS and can be spaced far apart,
    /// so this runs whenever the app comes to the foreground.
    func checkOnForegroundIfStale() async {
        await refreshAuthorizationStatus()
        guard anyCategoryEnabled, isAuthorized, !PushService.shared.isConnected else { return }
        if let lastCheckDate, Date().timeIntervalSince(lastCheckDate) < 60 { return }
        await checkForUpdates(notify: true)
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
    private func fetches(for category: Category, timeout: TimeInterval?, updatesWidget: Bool) -> [Fetch] {
        switch category {
        case .marks:
            return [{ .marks(try? await BakiClient.shared.fetchMarks(timeout: timeout, forBackgroundCheck: true)) }]
        case .komens:
            return [{
                .komens(try? await BakiClient.shared.fetchMessages(type: .received, timeout: timeout, forBackgroundCheck: true))
            }]
        case .noticeboard:
            return [{
                .noticeboard(try? await BakiClient.shared.fetchMessages(type: .noticeboard, timeout: timeout, forBackgroundCheck: true))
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
                    .timetableWeek(try? await BakiClient.shared.fetchTimetable(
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

    /// Fetches every enabled category, diffs it against the snapshot and posts notifications for what's
    /// new (when `notify` is set and allowed). Returns whether anything was fetched.
    @discardableResult
    func checkForUpdates(notify: Bool, isBackground: Bool = false) async -> Bool {
        guard !isChecking, CredentialStorage.hasValidSession else { return false }

        let generation = BakiClient.shared.sessionGeneration
        isChecking = true
        defer { isChecking = false }

        let categories = Category.allCases.filter(isEnabled)
        guard !categories.isEmpty else { return true }
        let canDeliverAlerts = notify && isAuthorized

        // Refresh the bearer token once up front if it is expired/expiring so parallel
        // fetches don't all hit 401 and double round-trip latency in the background.
        await BakiClient.shared.ensureFreshSession()

        let timeout: TimeInterval? = isBackground ? 8 : nil
        let allFetches = categories.flatMap { fetches(for: $0, timeout: timeout, updatesWidget: !isBackground) }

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

        guard isCurrent(generation) else { return false }

        var snapshot = loadSnapshot()
        var pending: [PendingNotification] = []
        if let marks {
            pending += processMarks(marks, snapshot: &snapshot, notify: canDeliverAlerts)
        }
        if let komens {
            pending += processKomens(komens, snapshot: &snapshot, notify: canDeliverAlerts)
        }
        if let noticeboard {
            pending += processNoticeboard(noticeboard, snapshot: &snapshot, notify: canDeliverAlerts)
        }
        if !timetableWeeks.isEmpty {
            pending += processTimetable(timetableWeeks, snapshot: &snapshot, notify: canDeliverAlerts)
        }
        saveSnapshot(snapshot)

        let anyFetchSucceeded = marks != nil || komens != nil || noticeboard != nil || !timetableWeeks.isEmpty
        if anyFetchSucceeded {
            let now = Date()
            lastCheckDate = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: NotificationPreferenceKey.lastCheckDate)
        }

        if let komens {
            guard isCurrent(generation) else { return false }
            await updateBadgeCount(komens.filter(\.isUnread).count)
        }

        // Await every notification handoff to UNUserNotificationCenter before returning so iOS
        // doesn't suspend the background process before the XPC delivery completes.
        for item in pending {
            guard isCurrent(generation) else { return false }
            await postNotification(item)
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

    private func processKomens(_ messages: [KomensMessage], snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let newMessages = Self.unseen(messages, id: \.id, seen: \.seenKomensIds, in: &snapshot)
            .filter { $0.read != true }
        guard notify else { return [] }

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

    private func processNoticeboard(_ messages: [KomensMessage], snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let newMessages = Self.unseen(messages, id: \.id, seen: \.seenNoticeboardIds, in: &snapshot)
        guard notify else { return [] }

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

    // MARK: - UNUserNotificationCenter Posting & Delegate

    private func postNotification(_ item: PendingNotification) async {
        let content = UNMutableNotificationContent()
        content.title = item.title
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            content.subtitle = subtitle
        }
        content.body = item.body
        content.sound = .default
        content.threadIdentifier = item.route.rawValue
        content.userInfo = NotificationTarget(route: item.route, itemID: item.itemID, day: item.day).userInfo
        content.interruptionLevel = .active

        let request = UNNotificationRequest(identifier: item.identifier, content: content, trigger: nil)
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
                        NotificationService.shared.pendingTarget = target
                    }
                } else {
                    Task { @MainActor in
                        NotificationService.shared.pendingTarget = target
                    }
                }
            }
        }
        completionHandler()
    }

    // MARK: - Snapshot Persistence & Formatting Helpers

    private func loadSnapshot() -> NotificationSnapshot {
        guard let data = UserDefaults.standard.data(forKey: Self.snapshotStorageKey),
              let decoded = try? JSONDecoder().decode(NotificationSnapshot.self, from: data) else {
            return NotificationSnapshot()
        }
        return decoded
    }

    private func saveSnapshot(_ snapshot: NotificationSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: Self.snapshotStorageKey)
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
