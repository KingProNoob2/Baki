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

enum NotificationPreferenceKey {
    static let marks = "notifications.marks"
    static let komens = "notifications.komens"
    static let noticeboard = "notifications.noticeboard"
    static let timetable = "notifications.timetable"
    static let lastCheckDate = "notifications.lastCheckDate"
    static let didRequestInitialPermission = "notifications.didRequestInitialPermission"
}

@Observable
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()
    static let refreshTaskIdentifier = "com.kpn2.Baki.refresh"

    var pendingRoute: NotificationRoute?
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
            await self.checkForUpdates(notify: true, isBackground: true)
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

    func updateBadgeCount(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }

    private func updateBadgeCountAsync(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }

    // MARK: - Foreground Recording (prevents duplicate alerts for items already viewed in-app)

    func recordMarks(_ response: MarksResponse) {
        var snapshot = loadSnapshot()
        let ids = response.subjects.flatMap { $0.marks.map(\.id) }
        var set = snapshot.seenMarkIds ?? []
        set.formUnion(ids)
        snapshot.seenMarkIds = set
        saveSnapshot(snapshot)
    }

    func recordMessages(_ messages: [KomensMessage], type: BakiClient.MessageType) {
        var snapshot = loadSnapshot()
        let ids = messages.map(\.id)
        switch type {
        case .received:
            var set = snapshot.seenKomensIds ?? []
            set.formUnion(ids)
            snapshot.seenKomensIds = set
            updateBadgeCount(messages.filter(\.isUnread).count)
        case .noticeboard:
            var set = snapshot.seenNoticeboardIds ?? []
            set.formUnion(ids)
            snapshot.seenNoticeboardIds = set
        }
        saveSnapshot(snapshot)
    }

    func recordTimetable(_ response: TimetableResponse) {
        var snapshot = loadSnapshot()
        let todayKey = Self.dayKey(for: Date())
        let yesterdayKey = Self.dayKey(for: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())

        var days = snapshot.timetableDays ?? [:]
        var changeKeys = snapshot.notifiedChangeKeys

        for day in response.days {
            guard let key = Self.normalizedDayKey(day.date), key >= todayKey else { continue }
            let daySnap = Self.makeDaySnapshot(day: day, in: response)
            days[key] = daySnap
            for atom in daySnap.atoms where atom.hasChange {
                changeKeys.insert(Self.changeKey(dayKey: key, atom: atom))
            }
        }

        snapshot.timetableDays = Self.prunedDays(days, minDayKey: yesterdayKey)
        snapshot.notifiedChangeKeys = Self.prunedChangeKeys(changeKeys, minDayKey: yesterdayKey)
        saveSnapshot(snapshot)
    }

    // MARK: - Baseline Seeding & Update Checking

    private enum Category {
        case marks, komens, noticeboard, timetable
    }

    private func didUpdatePreference(_ enabled: Bool, key: String, category: Category) {
        UserDefaults.standard.set(enabled, forKey: key)
        scheduleBackgroundRefresh()
        if anyCategoryEnabled {
            startForegroundPolling()
        } else {
            stopForegroundPolling()
        }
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

        let needMarks = marksEnabled && snapshot.seenMarkIds == nil
        let needKomens = komensEnabled && snapshot.seenKomensIds == nil
        let needNoticeboard = noticeboardEnabled && snapshot.seenNoticeboardIds == nil
        let needTimetable = timetableEnabled && snapshot.timetableDays == nil

        guard needMarks || needKomens || needNoticeboard || needTimetable else { return }
        _ = await checkForUpdates(notify: false)
    }

    private func seedCategoryIfNeeded(_ category: Category) async {
        guard CredentialStorage.hasValidSession else { return }
        let generation = BakiClient.shared.sessionGeneration
        let snapshot = loadSnapshot()

        switch category {
        case .marks:
            guard snapshot.seenMarkIds == nil else { return }
            if let response = try? await BakiClient.shared.fetchMarks(recordSnapshot: false, fallbackToCache: false),
               !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession {
                recordMarks(response)
            }
        case .komens:
            guard snapshot.seenKomensIds == nil else { return }
            if let messages = try? await BakiClient.shared.fetchMessages(type: .received, recordSnapshot: false, fallbackToCache: false),
               !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession {
                recordMessages(messages, type: .received)
            }
        case .noticeboard:
            guard snapshot.seenNoticeboardIds == nil else { return }
            if let messages = try? await BakiClient.shared.fetchMessages(type: .noticeboard, recordSnapshot: false, fallbackToCache: false),
               !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession {
                recordMessages(messages, type: .noticeboard)
            }
        case .timetable:
            guard snapshot.timetableDays == nil else { return }
            let isWeekend = Calendar.current.isDateInWeekend(Date())
            if let week1 = try? await BakiClient.shared.fetchTimetable(date: Date(), updatesCache: !isWeekend, recordSnapshot: false, fallbackToCache: false),
               !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession {
                recordTimetable(week1)
            }
            guard !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession else { return }
            if let nextWeekDate = Calendar.current.date(byAdding: .day, value: 7, to: Date()),
               let week2 = try? await BakiClient.shared.fetchTimetable(date: nextWeekDate, updatesCache: isWeekend, recordSnapshot: false, fallbackToCache: false),
               !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession {
                recordTimetable(week2)
            }
        }
    }

    /// Background refreshes are scheduled by iOS and can be spaced apart, so also check whenever
    /// the app comes to the foreground if the last check is older than a minute.
    func checkOnForegroundIfStale() async {
        guard anyCategoryEnabled, isAuthorized, !PushService.shared.isConnected else { return }
        if let lastCheckDate, Date().timeIntervalSince(lastCheckDate) < 60 { return }
        await checkForUpdates(notify: true)
    }

    private enum FetchOutcome: Sendable {
        case marks(MarksResponse?)
        case komens([KomensMessage]?)
        case noticeboard([KomensMessage]?)
        case week1(TimetableResponse?)
        case week2(TimetableResponse?)
        case deadline
    }

    private struct PendingNotification {
        let identifier: String
        let title: String
        var subtitle: String? = nil
        let body: String
        let threadIdentifier: String
        let route: NotificationRoute
    }

    @discardableResult
    func checkForUpdates(notify: Bool, isBackground: Bool = false) async -> Bool {
        guard !isChecking else { return false }
        guard CredentialStorage.hasValidSession else { return false }

        let generation = BakiClient.shared.sessionGeneration
        isChecking = true
        defer { isChecking = false }

        await refreshAuthorizationStatus()
        guard !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession else {
            return false
        }
        let canDeliverAlerts = notify && isAuthorized

        let checkMarks = marksEnabled
        let checkKomens = komensEnabled
        let checkNoticeboard = noticeboardEnabled
        let checkTimetable = timetableEnabled

        guard checkMarks || checkKomens || checkNoticeboard || checkTimetable else {
            return true
        }

        // Refresh the bearer token once up front if it is expired/expiring so parallel
        // fetches don't all hit 401 and double round-trip latency in the background.
        await BakiClient.shared.ensureFreshSession()

        let requestTimeout: TimeInterval? = isBackground ? 8 : nil
        let nextWeekDate = Calendar.current.date(byAdding: .day, value: 7, to: Date())

        var marks: MarksResponse?
        var komens: [KomensMessage]?
        var noticeboard: [KomensMessage]?
        var week1: TimetableResponse?
        var week2: TimetableResponse?

        // In background refreshes, enforce a soft deadline well under iOS's ~30s cutoff so
        // completed categories are still saved & notified and we avoid DAS expiration penalties.
        await withTaskGroup(of: FetchOutcome.self) { group in
            var remaining = 0

            if checkMarks {
                remaining += 1
                group.addTask {
                    .marks(try? await BakiClient.shared.fetchMarks(recordSnapshot: false, timeout: requestTimeout, fallbackToCache: false))
                }
            }
            if checkKomens {
                remaining += 1
                group.addTask {
                    .komens(try? await BakiClient.shared.fetchMessages(type: .received, recordSnapshot: false, timeout: requestTimeout, fallbackToCache: false))
                }
            }
            if checkNoticeboard {
                remaining += 1
                group.addTask {
                    .noticeboard(try? await BakiClient.shared.fetchMessages(type: .noticeboard, recordSnapshot: false, timeout: requestTimeout, fallbackToCache: false))
                }
            }
            if checkTimetable {
                let isWeekend = Calendar.current.isDateInWeekend(Date())
                remaining += 1
                group.addTask {
                    .week1(try? await BakiClient.shared.fetchTimetable(
                        date: Date(),
                        updatesCache: !isBackground && !isWeekend,
                        recordSnapshot: false,
                        timeout: requestTimeout,
                        fallbackToCache: false
                    ))
                }
                if let nextWeekDate {
                    remaining += 1
                    group.addTask {
                        .week2(try? await BakiClient.shared.fetchTimetable(
                            date: nextWeekDate,
                            updatesCache: !isBackground && isWeekend,
                            recordSnapshot: false,
                            timeout: requestTimeout,
                            fallbackToCache: false
                        ))
                    }
                }
            }

            if isBackground {
                group.addTask {
                    try? await Task.sleep(for: .seconds(18))
                    return .deadline
                }
            }

            while remaining > 0, let outcome = await group.next() {
                switch outcome {
                case .marks(let r):
                    marks = r
                    remaining -= 1
                case .komens(let m):
                    komens = m
                    remaining -= 1
                case .noticeboard(let m):
                    noticeboard = m
                    remaining -= 1
                case .week1(let t):
                    week1 = t
                    remaining -= 1
                case .week2(let t):
                    week2 = t
                    remaining -= 1
                case .deadline:
                    group.cancelAll()
                    remaining = 0
                }
            }

            group.cancelAll()
        }

        guard !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession else {
            return false
        }

        var snapshot = loadSnapshot()
        var anyFetchSucceeded = false
        var pending: [PendingNotification] = []
        var unreadKomensCount: Int?

        if let marks {
            anyFetchSucceeded = true
            pending += processMarks(marks, snapshot: &snapshot, notify: canDeliverAlerts)
        }

        if let komens {
            anyFetchSucceeded = true
            unreadKomensCount = komens.filter(\.isUnread).count
            pending += processKomens(komens, snapshot: &snapshot, notify: canDeliverAlerts)
        }

        if let noticeboard {
            anyFetchSucceeded = true
            pending += processNoticeboard(noticeboard, snapshot: &snapshot, notify: canDeliverAlerts)
        }

        let timetableResponses = [week1, week2].compactMap { $0 }
        if !timetableResponses.isEmpty {
            anyFetchSucceeded = true
            pending += processTimetable(timetableResponses, snapshot: &snapshot, notify: canDeliverAlerts)
        }

        saveSnapshot(snapshot)
        if anyFetchSucceeded {
            let now = Date()
            lastCheckDate = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: NotificationPreferenceKey.lastCheckDate)
        }

        if let unreadKomensCount {
            guard !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession else {
                return false
            }
            await updateBadgeCountAsync(unreadKomensCount)
        }

        // Await every notification handoff to UNUserNotificationCenter before returning so iOS
        // doesn't suspend the background process before the XPC delivery completes.
        for item in pending {
            guard !Task.isCancelled, BakiClient.shared.sessionGeneration == generation, CredentialStorage.hasValidSession else {
                return false
            }
            await postNotification(item)
        }

        return anyFetchSucceeded
    }

    // MARK: - Diff Processors

    private func processMarks(_ response: MarksResponse, snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let allPairs: [(subject: Subject, mark: Mark)] = response.subjects.flatMap { subjectMarks in
            subjectMarks.marks.map { (subjectMarks.subject, $0) }
        }
        let allIds = Set(allPairs.map { $0.mark.id })

        guard let existing = snapshot.seenMarkIds else {
            snapshot.seenMarkIds = allIds
            return []
        }

        let newPairs = allPairs.filter { !existing.contains($0.mark.id) }
        snapshot.seenMarkIds = existing.union(allIds)

        guard notify, !newPairs.isEmpty else { return [] }

        var notifications: [PendingNotification] = []
        if newPairs.count <= 3 {
            for (subject, mark) in newPairs {
                let subjectName = (subject.name.isEmpty ? subject.displayName : subject.name)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let markText = mark.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                let title: String = {
                    switch (subjectName.isEmpty, markText.isEmpty) {
                    case (false, false): return "\(subjectName): \(markText)"
                    case (false, true): return subjectName
                    case (true, false): return "Nová známka: \(markText)"
                    case (true, true): return "Nová známka"
                    }
                }()

                let detail = [mark.caption, mark.theme]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                let weightText = (mark.weight ?? 0) > 0 ? "\(mark.weight ?? 0)" : nil
                let body: String = {
                    switch (detail.isEmpty, weightText) {
                    case (false, let weight?): return "\(detail) (váha \(weight))"
                    case (false, nil): return detail
                    case (true, let weight?): return "Váha \(weight)"
                    case (true, nil): return "Nová známka"
                    }
                }()

                notifications.append(PendingNotification(
                    identifier: "baki.mark.\(mark.id)",
                    title: title,
                    body: body,
                    threadIdentifier: "marks",
                    route: .marks
                ))
            }
        } else {
            let previewItems = newPairs.prefix(3).map { pair in
                "\(pair.subject.displayName): \(pair.mark.displayText)"
            }
            let remaining = newPairs.count - previewItems.count
            var body = previewItems.joined(separator: ", ")
            if remaining > 0 {
                body += " (+\(remaining))"
            }
            notifications.append(PendingNotification(
                identifier: "baki.marks.batch.\(Int(Date().timeIntervalSince1970))",
                title: "Nové známky (\(newPairs.count))",
                body: body,
                threadIdentifier: "marks",
                route: .marks
            ))
        }
        return notifications
    }

    private func processKomens(_ messages: [KomensMessage], snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let allIds = Set(messages.map(\.id))
        guard let existing = snapshot.seenKomensIds else {
            snapshot.seenKomensIds = allIds
            return []
        }

        let newMessages = messages.filter { !existing.contains($0.id) && $0.read != true }
        snapshot.seenKomensIds = existing.union(allIds)

        guard notify, !newMessages.isEmpty else { return [] }

        var notifications: [PendingNotification] = []
        if newMessages.count <= 3 {
            for message in newMessages {
                let sender = [message.sender?.name, message.relevantName]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                let title = sender.isEmpty ? "Komens" : sender
                let subject = message.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let preview = Self.previewText(fromHTML: message.text)
                let subtitle = (!subject.isEmpty && !preview.isEmpty) ? subject : nil
                let body = !preview.isEmpty ? preview : (!subject.isEmpty ? subject : "Nová zpráva")

                notifications.append(PendingNotification(
                    identifier: "baki.komens.\(message.id)",
                    title: title,
                    subtitle: subtitle,
                    body: body,
                    threadIdentifier: "komens",
                    route: .komens
                ))
            }
        } else {
            var seenSenders = Set<String>()
            var uniqueSenders: [String] = []
            for message in newMessages {
                let sender = [message.sender?.name, message.relevantName]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                if !sender.isEmpty && seenSenders.insert(sender).inserted {
                    uniqueSenders.append(sender)
                    if uniqueSenders.count == 3 { break }
                }
            }
            let body = uniqueSenders.isEmpty
                ? "Máte nové zprávy v Komens."
                : uniqueSenders.joined(separator: ", ")
            notifications.append(PendingNotification(
                identifier: "baki.komens.batch.\(Int(Date().timeIntervalSince1970))",
                title: "Nové zprávy (\(newMessages.count))",
                body: body,
                threadIdentifier: "komens",
                route: .komens
            ))
        }
        return notifications
    }

    private func processNoticeboard(_ messages: [KomensMessage], snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let allIds = Set(messages.map(\.id))
        guard let existing = snapshot.seenNoticeboardIds else {
            snapshot.seenNoticeboardIds = allIds
            return []
        }

        let newMessages = messages.filter { !existing.contains($0.id) }
        snapshot.seenNoticeboardIds = existing.union(allIds)

        guard notify, !newMessages.isEmpty else { return [] }

        var notifications: [PendingNotification] = []
        if newMessages.count <= 3 {
            for message in newMessages {
                let sender = [message.sender?.name, message.relevantName]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                let subject = message.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let preview = Self.previewText(fromHTML: message.text)
                let subtitle: String? = {
                    if !subject.isEmpty && !preview.isEmpty { return subject }
                    if !sender.isEmpty && (!preview.isEmpty || !subject.isEmpty) { return sender }
                    return nil
                }()
                let body = !preview.isEmpty ? preview
                    : (!subject.isEmpty ? subject : (!sender.isEmpty ? sender : "Nový příspěvek"))

                notifications.append(PendingNotification(
                    identifier: "baki.noticeboard.\(message.id)",
                    title: "Nástěnka",
                    subtitle: subtitle,
                    body: body,
                    threadIdentifier: "noticeboard",
                    route: .noticeboard
                ))
            }
        } else {
            notifications.append(PendingNotification(
                identifier: "baki.noticeboard.batch.\(Int(Date().timeIntervalSince1970))",
                title: "Nástěnka (\(newMessages.count))",
                body: "Přibyly nové příspěvky.",
                threadIdentifier: "noticeboard",
                route: .noticeboard
            ))
        }
        return notifications
    }

    private func processTimetable(_ responses: [TimetableResponse], snapshot: inout NotificationSnapshot, notify: Bool) -> [PendingNotification] {
        let todayKey = Self.dayKey(for: Date())
        let yesterdayKey = Self.dayKey(for: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())

        var latestDays: [String: TimetableDaySnapshot] = [:]
        for response in responses {
            for day in response.days {
                guard let key = Self.normalizedDayKey(day.date), key >= todayKey else { continue }
                latestDays[key] = Self.makeDaySnapshot(day: day, in: response)
            }
        }

        guard let previousDays = snapshot.timetableDays else {
            var initialDays: [String: TimetableDaySnapshot] = [:]
            var changeKeys = snapshot.notifiedChangeKeys
            for (key, daySnap) in latestDays {
                initialDays[key] = daySnap
                for atom in daySnap.atoms where atom.hasChange {
                    changeKeys.insert(Self.changeKey(dayKey: key, atom: atom))
                }
            }
            snapshot.timetableDays = Self.prunedDays(initialDays, minDayKey: yesterdayKey)
            snapshot.notifiedChangeKeys = Self.prunedChangeKeys(changeKeys, minDayKey: yesterdayKey)
            return []
        }

        var mergedDays = previousDays
        var changeKeys = snapshot.notifiedChangeKeys
        var changedNotifications: [(dayKey: String, summary: String)] = []

        for key in latestDays.keys.sorted() {
            guard let newDay = latestDays[key] else { continue }

            if let oldDay = previousDays[key] {
                if oldDay != newDay {
                    for atom in newDay.atoms where atom.hasChange {
                        changeKeys.insert(Self.changeKey(dayKey: key, atom: atom))
                    }
                    let summary = Self.describeTimetableDiff(old: oldDay, new: newDay)
                    changedNotifications.append((key, summary))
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
                    let summary = Self.describeChangedAtoms(unseenChangedAtoms)
                    changedNotifications.append((key, summary))
                }
            }

            mergedDays[key] = newDay
        }

        snapshot.timetableDays = Self.prunedDays(mergedDays, minDayKey: yesterdayKey)
        snapshot.notifiedChangeKeys = Self.prunedChangeKeys(changeKeys, minDayKey: yesterdayKey)

        guard notify, !changedNotifications.isEmpty else { return [] }

        var notifications: [PendingNotification] = []
        if changedNotifications.count <= 3 {
            for item in changedNotifications {
                let dateLabel = Self.formattedDayLabel(forDayKey: item.dayKey)
                notifications.append(PendingNotification(
                    identifier: "baki.timetable.\(item.dayKey).\(Int(Date().timeIntervalSince1970))",
                    title: "Změna rozvrhu",
                    subtitle: dateLabel,
                    body: item.summary,
                    threadIdentifier: "timetable",
                    route: .timetable
                ))
            }
        } else {
            let labels = changedNotifications.prefix(3).map { Self.formattedDayLabel(forDayKey: $0.dayKey) }
            let remaining = changedNotifications.count - labels.count
            var body = labels.joined(separator: ", ")
            if remaining > 0 {
                body += " (+\(remaining))"
            }
            notifications.append(PendingNotification(
                identifier: "baki.timetable.batch.\(Int(Date().timeIntervalSince1970))",
                title: "Změny rozvrhu",
                body: body,
                threadIdentifier: "timetable",
                route: .timetable
            ))
        }
        return notifications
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
        content.threadIdentifier = item.threadIdentifier
        content.userInfo = ["route": item.route.rawValue]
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
            let rawRoute = (content.userInfo["route"] as? String) ?? content.threadIdentifier
            if let route = NotificationRoute(rawValue: rawRoute) {
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        NotificationService.shared.pendingRoute = route
                    }
                } else {
                    Task { @MainActor in
                        NotificationService.shared.pendingRoute = route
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

    private static func dayKey(for date: Date) -> String {
        BakiDate.dayFormatter.string(from: date)
    }

    private static func normalizedDayKey(_ raw: String) -> String? {
        if let prefix = raw.split(separator: "T").first, prefix.count == 10 {
            return String(prefix)
        }
        if let parsed = BakiDate.parse(raw) {
            return BakiDate.dayFormatter.string(from: parsed)
        }
        return nil
    }

    private static func formattedDayLabel(forDayKey key: String) -> String {
        guard let date = BakiDate.dayFormatter.date(from: key) else { return key }
        if Calendar.current.isDateInToday(date) { return "Dnes" }
        if Calendar.current.isDateInTomorrow(date) { return "Zítra" }
        return shortCzechDateFormatter.string(from: date).capitalized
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

    private static func describeChangedAtoms(_ atoms: [TimetableAtomSnapshot]) -> String {
        let lines = atoms.prefix(3).map { atom -> String in
            let prefix = atom.hourCaption.isEmpty ? "" : "\(atom.hourCaption). hod. "
            let desc = [!atom.changeDescription.isEmpty ? atom.changeDescription : nil,
                        !atom.changeTypeName.isEmpty ? atom.changeTypeName : nil,
                        !atom.changeType.isEmpty ? atom.changeType : nil]
                .compactMap { $0 }
                .first
                .map(Change.localizeCzech) ?? ""
            let detail = [atom.subjectName, desc].filter { !$0.isEmpty }.joined(separator: " – ")
            return "\(prefix)\(detail.isEmpty ? "Změna" : detail)"
        }
        var result = lines.joined(separator: "\n")
        if atoms.count > 3 {
            result += "\n+\(atoms.count - 3) další"
        }
        return result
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
        let changedAtoms = new.atoms.filter { !oldSet.contains($0) && $0.hasChange }
        if !changedAtoms.isEmpty {
            return describeChangedAtoms(changedAtoms)
        }

        let addedOrModified = new.atoms.filter { !oldSet.contains($0) }
        if !addedOrModified.isEmpty {
            let lines = addedOrModified.prefix(3).map { atom -> String in
                let prefix = atom.hourCaption.isEmpty ? "" : "\(atom.hourCaption). hod. "
                let subject = atom.subjectName.isEmpty ? "Hodina" : atom.subjectName
                let room = atom.roomName.isEmpty ? "" : " (\(atom.roomName))"
                return "\(prefix)\(subject)\(room)"
            }
            var result = lines.joined(separator: "\n")
            if addedOrModified.count > 3 {
                result += "\n+\(addedOrModified.count - 3) další"
            }
            return result
        }

        let newSet = Set(new.atoms)
        let removed = old.atoms.filter { !newSet.contains($0) }
        if !removed.isEmpty {
            let lines = removed.prefix(3).map { atom -> String in
                let prefix = atom.hourCaption.isEmpty ? "" : "\(atom.hourCaption). hod. "
                let detail = atom.subjectName.isEmpty ? "odebráno" : "\(atom.subjectName) – odebráno"
                return "\(prefix)\(detail)"
            }
            var result = lines.joined(separator: "\n")
            if removed.count > 3 {
                result += "\n+\(removed.count - 3) další"
            }
            return result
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
