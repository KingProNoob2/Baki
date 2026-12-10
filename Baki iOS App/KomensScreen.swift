import SwiftUI
import QuickLook

enum KomensFolder: String, CaseIterable, Identifiable {
    case received
    case sent
    case apology
    case rating
    case concepts

    var id: Self { self }

    var title: String {
        switch self {
        case .received: return "Přijaté"
        case .sent: return "Odeslané"
        case .apology: return "Omluvenky"
        case .rating: return "Hodnocení"
        case .concepts: return "Koncepty"
        }
    }

    var systemImage: String {
        switch self {
        case .received: return "tray.and.arrow.down"
        case .sent: return "paperplane"
        case .apology: return "doc.text"
        case .rating: return "star"
        case .concepts: return "doc.badge.ellipsis"
        }
    }

    var emptyTitle: String {
        switch self {
        case .received: return "Žádné přijaté zprávy"
        case .sent: return "Žádné odeslané zprávy"
        case .apology: return "Žádné omluvenky"
        case .rating: return "Žádná hodnocení"
        case .concepts: return "Žádné koncepty"
        }
    }

    var errorContext: BakiErrorPresentation.Context {
        switch self {
        case .received: return .komensInbox
        case .sent: return .komensSent
        case .apology: return .komensApology
        case .rating: return .komensRating
        case .concepts: return .komensConcepts
        }
    }

    /// The message folder to fetch; nil for concepts, which aren't messages.
    var messageType: BakiClient.MessageType? {
        switch self {
        case .received: return .received
        case .sent: return .sent
        case .apology: return .apology
        case .rating: return .rating
        case .concepts: return nil
        }
    }
}

/// What a message screen lists: a Komens folder or the Nástěnka.
enum MessageSource: Hashable, Identifiable {
    case komens(KomensFolder)
    case noticeboard

    var id: String {
        switch self {
        case .komens(let folder): return folder.rawValue
        case .noticeboard: return "noticeboard"
        }
    }

    var title: String {
        switch self {
        case .komens(.received): return "Komens"
        case .komens(let folder): return folder.title
        case .noticeboard: return "Nástěnka"
        }
    }

    var emptyTitle: String {
        switch self {
        case .komens(let folder): return folder.emptyTitle
        case .noticeboard: return "Na nástěnce nejsou žádné zprávy"
        }
    }

    var emptyIcon: String {
        switch self {
        case .komens(let folder): return folder.systemImage
        case .noticeboard: return "pin"
        }
    }

    var errorContext: BakiErrorPresentation.Context {
        switch self {
        case .komens(let folder): return folder.errorContext
        case .noticeboard: return .noticeboard
        }
    }

    /// The message folder to fetch; nil for concepts.
    var messageType: BakiClient.MessageType? {
        switch self {
        case .komens(let folder): return folder.messageType
        case .noticeboard: return .noticeboard
        }
    }

    /// Komens has folders and compose; the Nástěnka has neither.
    var isKomens: Bool { self != .noticeboard }
    var showsConcepts: Bool { self == .komens(.concepts) }
    var isInbox: Bool { self == .komens(.received) }
}

/// The messages (or concepts) of a message screen, shared by the iOS and Mac screens. Switching the
/// Komens folder shows that folder's cached copy until it loads.
@Observable
final class MessagesStore {
    private(set) var source: MessageSource
    private(set) var messages: [KomensMessage] = []
    private(set) var concepts: [KomensConcept] = []
    private(set) var isLoading = false
    /// True once there is something to show: a cached copy, or a finished load (even a failed one).
    private(set) var hasLoaded = false
    /// Set when a load failed with nothing to show.
    private(set) var loadError: BakiErrorPresentation?
    /// Bumped after every successful load, so views can react to fresh data.
    private(set) var version = 0

    init(source: MessageSource) {
        self.source = source
        showCached()
    }

    /// The shown Komens folder. Setting it switches to that folder (Komens only).
    var folder: KomensFolder {
        get {
            if case .komens(let folder) = source { return folder }
            return .received
        }
        set {
            guard source.isKomens, newValue != folder else { return }
            source = .komens(newValue)
            showCached()
        }
    }

    /// Whether the shown list (messages or concepts) is empty.
    var isEmpty: Bool {
        source.showsConcepts ? concepts.isEmpty : messages.isEmpty
    }

    /// Messages matching the search text in sender (recipient when sent), title or body.
    func messages(matching query: String) -> [KomensMessage] {
        guard let query = query.nonEmptyTrimmed else { return messages }
        return messages.filter { message in
            [message.counterpartName, message.title, message.plainText]
                .contains { $0?.localizedStandardContains(query) == true }
        }
    }

    /// Concepts matching the search text in title or body.
    func concepts(matching query: String) -> [KomensConcept] {
        guard let query = query.nonEmptyTrimmed else { return concepts }
        return concepts.filter { concept in
            [concept.title, concept.plainText]
                .contains { $0?.localizedStandardContains(query) == true }
        }
    }

    /// Whether the shown list has anything matching the search text.
    func hasMatches(_ query: String) -> Bool {
        source.showsConcepts ? !concepts(matching: query).isEmpty : !messages(matching: query).isEmpty
    }

    private func showCached() {
        loadError = nil
        if let type = source.messageType {
            let cached = BakiClient.shared.cachedMessages(type: type)
            messages = cached ?? []
            hasLoaded = cached != nil
        } else {
            let cached = BakiClient.shared.cachedKomensConcepts()
            concepts = cached ?? []
            hasLoaded = cached != nil
        }
    }

    func load() async {
        let target = source
        isLoading = true
        defer { isLoading = false }
        do {
            if let type = target.messageType {
                let fetched = try await BakiClient.shared.fetchMessages(type: type)
                guard !Task.isCancelled, target == source else { return }
                messages = fetched
            } else {
                let fetched = try await BakiClient.shared.fetchKomensConcepts()
                guard !Task.isCancelled, target == source else { return }
                concepts = fetched
            }
            loadError = nil
            hasLoaded = true
            version += 1
        } catch {
            guard !error.isCancellation, !Task.isCancelled, target == source else { return }
            if isEmpty { loadError = .from(error, context: target.errorContext) }
            hasLoaded = true
        }
    }

    /// Marks an inbox message as read right away, and back as unread if the server refuses.
    /// Messages of other folders are left alone.
    func markAsRead(_ message: KomensMessage) async {
        guard source.isInbox,
              message.read == false,
              let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index].read = true
        do {
            try await BakiClient.shared.markMessageAsRead(message)
            NotificationCenter.default.post(name: .bakiKomensReadChanged, object: nil)
        } catch {
            if let index = messages.firstIndex(where: { $0.id == message.id }) {
                messages[index].read = false
            }
        }
    }
}

/// A concept (unsent draft) in a message list.
struct KomensConceptRow: View {
    let concept: KomensConcept

    #if os(macOS)
    private let metaFont = Font.caption
    #else
    private let metaFont = Font.footnote
    #endif

    var body: some View {
        let text = concept.plainText
        VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
            Text(concept.title?.nonEmptyTrimmed ?? "Koncept")
                .font(.headline)
                .lineLimit(1)
            if !text.isEmpty {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                if let date = concept.effectiveDateString {
                    Text(BakiDate.formatDisplayDate(date))
                }
                if concept.recipientsCount > 0 {
                    Text("\(concept.recipientsCount) příjemců")
                }
            }
            .font(metaFont)
            .foregroundStyle(.secondary)
        }
        .bakiListRow()
    }
}

#if os(iOS)
struct MessagesScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var store: MessagesStore
    @State private var showingCompose = false
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var searchBarVisible = false
    @FocusState private var isSearchFieldFocused: Bool
    @State private var selectedMessageID: String?
    @State private var selectedConceptID: String?
    /// The message a tapped notification pushed.
    @State private var notifiedMessageID: String?

    init(source: MessageSource) {
        _store = State(initialValue: MessagesStore(source: source))
    }

    private var source: MessageSource { store.source }

    private var showsComposeButton: Bool {
        source.isKomens && !isSearching
    }

    var body: some View {
        Group {
            if !store.hasLoaded && store.isLoading {
                MessagesSkeleton()
            } else if store.isEmpty, let loadError = store.loadError {
                LoadErrorView(error: loadError) { await store.load() }
            } else if store.isEmpty {
                ContentUnavailableView(source.emptyTitle, systemImage: source.emptyIcon)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .duoFloatingOverlay(isVisible: showsComposeButton) {
                        composeButton
                    }
            } else {
                DuoAdaptiveSplit(primaryRatio: 0.42) {
                    messagesList
                        .overlay {
                            if !store.hasMatches(searchText) {
                                ContentUnavailableView.search(text: searchText)
                            }
                        }
                        .duoFloatingOverlay(isVisible: showsComposeButton) {
                            composeButton
                        }
                } secondary: {
                    detailPane
                }
            }
        }
        .navigationTitle(source.title)
        .duoPrefersTabBarCompression()
        .toolbar {
            if source.isKomens {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Složka", selection: $store.folder) {
                            ForEach(KomensFolder.allCases) { item in
                                Label(item.title, systemImage: item.systemImage).tag(item)
                            }
                        }
                    } label: {
                        Label(store.folder.title, systemImage: store.folder.systemImage)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if searchBarVisible {
                        closeSearch()
                    } else {
                        openSearch()
                    }
                } label: {
                    Label(searchBarVisible ? "Zavřít hledání" : "Hledat", systemImage: searchBarVisible ? "xmark" : "magnifyingglass")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSearching {
                GlassEffectContainer(spacing: 10) {
                    liquidGlassSearchBar
                }
                .opacity(searchBarVisible ? 1 : 0)
                .allowsHitTesting(searchBarVisible)
            }
        }
        .sheet(isPresented: $showingCompose) {
            ComposeMessageView {
                Task { await store.load() }
            }
        }
        .onChange(of: source) {
            selectedMessageID = nil
            selectedConceptID = nil
        }
        .navigationDestination(item: $notifiedMessageID) { id in
            if let message = store.messages.first(where: { $0.id == id }) {
                messageDetail(message)
                    .task { await store.markAsRead(message) }
            }
        }
        .onChange(of: NotificationService.shared.pendingTarget, initial: true) {
            guard let route = notificationRoute,
                  let id = NotificationService.shared.takePendingItem(for: route)?.itemID else { return }
            Task { await openNotifiedMessage(id: id) }
        }
        .task(id: source) {
            await store.load()
        }
    }

    /// The notifications this screen opens: new inbox messages, or new noticeboard posts.
    private var notificationRoute: NotificationRoute? {
        switch source {
        case .komens: return .komens
        case .noticeboard: return .noticeboard
        }
    }

    /// Shows the message of a tapped notification, switching to the inbox and loading it first if
    /// the message is newer than the cache.
    private func openNotifiedMessage(id: String) async {
        if source.isKomens && store.folder != .received {
            store.folder = .received
            await store.load()
        } else if !store.messages.contains(where: { $0.id == id }) {
            await store.load()
        }
        guard store.messages.contains(where: { $0.id == id }) else { return }
        if duoSplit.isActive {
            if isSearching { closeSearch() }
            selectedMessageID = id
        } else {
            notifiedMessageID = id
        }
    }

    private var messagesList: some View {
        GroupedList {
            if source.showsConcepts {
                ForEach(store.concepts(matching: searchText)) { concept in
                    SplitSelectableRow(
                        isSplit: duoSplit.isActive,
                        isSelected: selectedConceptID == concept.id,
                        select: { selectedConceptID = concept.id }
                    ) {
                        ConceptDetailView(concept: concept)
                    } label: {
                        KomensConceptRow(concept: concept)
                    }
                }
            } else {
                ForEach(store.messages(matching: searchText)) { message in
                    SplitSelectableRow(
                        isSplit: duoSplit.isActive,
                        isSelected: selectedMessageID == message.id,
                        select: { selectedMessageID = message.id }
                    ) {
                        messageDetail(message)
                            .task { await store.markAsRead(message) }
                    } label: {
                        messageRow(message)
                    }
                }
            }
        }
        .groupedList()
        // On the list itself, not the screen: the refresh action is inherited through the
        // environment, so it would also make the compose sheet and pushed messages pull-to-refresh.
        .refreshable {
            await store.load()
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if source.showsConcepts {
            if let concept = store.concepts.first(where: { $0.id == selectedConceptID }) {
                ConceptDetailView(concept: concept, isEmbeddedInSplit: true)
                    .id(concept.id)
            } else {
                ContentUnavailableView(
                    "Vyberte koncept",
                    systemImage: "doc.badge.ellipsis",
                    description: Text("Klepnutím na koncept zobrazíte jeho obsah.")
                )
            }
        } else if let message = store.messages.first(where: { $0.id == selectedMessageID }) {
            messageDetail(message, isEmbeddedInSplit: true)
                .id(message.id)
                .task(id: message.id) { await store.markAsRead(message) }
        } else {
            ContentUnavailableView(
                "Vyberte zprávu",
                systemImage: "envelope",
                description: Text("Klepnutím na zprávu zobrazíte její text a přílohy.")
            )
        }
    }

    private func messageDetail(_ message: KomensMessage, isEmbeddedInSplit: Bool = false) -> some View {
        MessageDetailView(message: message, isEmbeddedInSplit: isEmbeddedInSplit) {
            Task { await store.load() }
        }
    }

    private var composeButton: some View {
        Button {
            showingCompose = true
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.title2.weight(.medium))
                .frame(width: 56, height: 56)
                .foregroundStyle(.primary)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel("Nová zpráva")
    }

    private var liquidGlassSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Hledat", text: $searchText)
                .focused($isSearchFieldFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Vymazat text")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Inserts the search bar (focused) and fades it in.
    private func openSearch() {
        searchBarVisible = false
        isSearching = true
        isSearchFieldFocused = true
        withAnimation(.easeOut(duration: 0.2)) {
            searchBarVisible = true
        }
    }

    /// Fades the search bar out, then removes it once the fade is over, unless it was reopened.
    private func closeSearch() {
        isSearchFieldFocused = false
        searchText = ""
        withAnimation(.easeOut(duration: 0.2)) {
            searchBarVisible = false
        }
        Task {
            try? await Task.sleep(for: .milliseconds(210))
            if !searchBarVisible {
                isSearching = false
            }
        }
    }

    private func messageRow(_ message: KomensMessage) -> some View {
        VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
            HStack {
                if let name = message.counterpartName {
                    Text(name)
                        .font(.headline)
                        .lineLimit(1)
                }
                Spacer()
                if message.attachments?.isEmpty == false {
                    Image(systemName: "paperclip")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Obsahuje přílohu")
                }
                if message.isUnread {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 8, height: 8)
                }
            }

            if let title = message.title?.nonEmptyTrimmed {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                if let date = message.effectiveDateString {
                    Text(BakiDate.formatDisplayDate(date))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let status = message.sentReadStatus {
                    SentReadLabel(status: status)
                }
            }
        }
        .bakiRow()
    }
}

struct MessagesSkeleton: View {
    var body: some View {
        GroupedList {
            ForEach(0..<4, id: \.self) { _ in
                VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                    HStack {
                        Text("Mgr. Jan Novák")
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                    }

                    Text("Informace k organizaci výuky ve škole")
                        .font(.subheadline)
                        .lineLimit(1)

                    Text("2026-10-07")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .bakiRow()
            }
        }
        .groupedList()
        .skeletonPulse()
    }
}
#endif

struct MessageDetailView: View {
    let message: KomensMessage
    var isEmbeddedInSplit: Bool = false
    var onConfirmed: (() -> Void)? = nil
    @State private var showingReply = false
    @State private var isConfirming = false
    @State private var isConfirmed = false
    @State private var confirmError = false

    private var canReply: Bool {
        message.canAnswer == true && message.sender?.id.isEmpty == false
    }

    private var title: String { message.title?.nonEmptyTrimmed ?? "Zpráva" }
    /// The recipient of a sent message, else the sender.
    private var counterpart: String? { message.counterpartName }

    var body: some View {
        let plainText = message.plainText

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: 12) {
                    SenderAvatar(name: counterpart)

                    VStack(alignment: .leading, spacing: 2) {
                        if message.isSent {
                            Text("Komu")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        Text(counterpart ?? (message.isSent ? "Neznámý příjemce" : "Neznámý odesílatel"))
                            .font(.headline)
                            .lineLimit(2)
                        if let dateStr = message.effectiveDateString {
                            Text(BakiDate.formatDisplayDate(dateStr))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let status = message.sentReadStatus {
                            SentReadLabel(status: status, font: .subheadline.weight(.medium))
                                .padding(.top, 2)
                        }
                    }
                }

                if message.awaitsConfirmation {
                    if isConfirmed {
                        Label("Přečtení potvrzeno", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.green.opacity(0.14), in: .rect(cornerRadius: 10, style: .continuous))
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Label("Vyžaduje potvrzení přečtení", systemImage: "exclamationmark.circle")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.orange)
                                Spacer(minLength: 8)
                                Button {
                                    Task { await confirmRead() }
                                } label: {
                                    if isConfirming {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Text("Potvrdit")
                                            .font(.footnote.weight(.semibold))
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                                .controlSize(.small)
                                .disabled(isConfirming)
                            }
                            if confirmError {
                                Text("Potvrzení se nepodařilo. Zkuste to prosím znovu.")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.14), in: .rect(cornerRadius: 10, style: .continuous))
                    }
                }

                Divider()

                if !plainText.isEmpty {
                    HTMLBodyText(html: message.text, plainText: plainText)
                } else if message.attachments?.isEmpty ?? true {
                    ContentUnavailableView("Zpráva nemá žádný text", systemImage: "text.alignleft")
                }

                if let attachments = message.attachments, !attachments.isEmpty {
                    AttachmentsSection(attachments: attachments)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .duoDetailNavigationTitle("", isEmbeddedInSplit: isEmbeddedInSplit)
        .toolbar {
            if !plainText.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: "\(title)\n\n\(plainText)")
                }
            }
            if canReply {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Odpovědět", systemImage: "arrowshape.turn.up.left") {
                        showingReply = true
                    }
                }
                .duoHighVisibilityPriority()
            }
        }
        .sheet(isPresented: $showingReply) {
            ReplyView(message: message, recipientName: counterpart)
        }
    }

    private func confirmRead() async {
        isConfirming = true
        confirmError = false
        defer { isConfirming = false }
        do {
            try await BakiClient.shared.confirmMessage(message)
            isConfirmed = true
            onConfirmed?()
        } catch {
            confirmError = true
        }
    }
}

struct ConceptDetailView: View {
    let concept: KomensConcept
    var isEmbeddedInSplit: Bool = false

    private var title: String { concept.title?.nonEmptyTrimmed ?? "Koncept" }

    var body: some View {
        let plainText = concept.plainText

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: 12) {
                    if let dateStr = concept.effectiveDateString {
                        Label(BakiDate.formatDisplayDate(dateStr), systemImage: "calendar")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if concept.recipientsCount > 0 {
                        Label("\(concept.recipientsCount) příjemců", systemImage: "person.2")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if concept.attachmentsCount > 0 {
                        Label("\(concept.attachmentsCount) příloh", systemImage: "paperclip")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                if !plainText.isEmpty {
                    HTMLBodyText(html: concept.text, plainText: plainText)
                } else {
                    ContentUnavailableView("Koncept nemá žádný text", systemImage: "text.alignleft")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .duoDetailNavigationTitle("", isEmbeddedInSplit: isEmbeddedInSplit)
    }
}

/// The body of a message or concept: its HTML as text with working links, or the plain text when
/// that can't be read as Markdown.
private struct HTMLBodyText: View {
    let html: String?
    let plainText: String

    var body: some View {
        Text((try? AttributedString(
            markdown: cleanHTML(html ?? "", preserveLinks: true),
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(plainText))
            .font(.body)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// A message's attachments as cards under their own title.
struct AttachmentsSection: View {
    let attachments: [KomensAttachment]

    static func title(count: Int) -> String {
        count == 1 ? "Příloha" : "Přílohy (\(count))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.title(count: attachments.count))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(attachments) { attachment in
                AttachmentButton(attachment: attachment, isCard: true)
            }
        }
    }
}

/// An attachment that downloads and previews itself when tapped: a card, or a plain list row.
struct AttachmentButton: View {
    let attachment: KomensAttachment
    var isCard = false

    @State private var previewURL: URL?
    @State private var isDownloading = false
    @State private var downloadFailed = false

    var body: some View {
        Button {
            Task { await open() }
        } label: {
            AttachmentRow(attachment: attachment, isDownloading: isDownloading, isCard: isCard)
        }
        .buttonStyle(.plain)
        .disabled(isDownloading)
        .quickLookPreview($previewURL)
        .alert("Přílohu se nepodařilo stáhnout", isPresented: $downloadFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func open() async {
        isDownloading = true
        defer { isDownloading = false }
        do {
            previewURL = try await BakiClient.shared.downloadAttachment(attachment)
        } catch {
            downloadFailed = true
        }
    }
}

private struct AttachmentRow: View {
    let attachment: KomensAttachment
    let isDownloading: Bool
    let isCard: Bool

    private var name: String { attachment.name?.nonEmptyTrimmed ?? "Příloha" }

    private var icon: String {
        let type = attachment.type?.lowercased() ?? ""
        let ext = (name as NSString).pathExtension.lowercased()
        if type.hasPrefix("image/") || ["jpg", "jpeg", "png", "heic", "gif"].contains(ext) { return "photo" }
        if type == "application/pdf" || ext == "pdf" { return "doc.richtext" }
        if type.hasPrefix("video/") { return "film" }
        if type.hasPrefix("audio/") { return "waveform" }
        if ["doc", "docx", "odt", "rtf", "txt"].contains(ext) { return "doc.text" }
        if ["xls", "xlsx", "ods", "csv"].contains(ext) { return "tablecells" }
        if ["ppt", "pptx", "odp"].contains(ext) { return "rectangle.on.rectangle" }
        if ["zip", "rar", "7z"].contains(ext) { return "doc.zipper" }
        return "doc"
    }

    var body: some View {
        Group {
            if isCard {
                content
                    .padding(12)
                    .cardBackground()
            } else {
                content
            }
        }
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Otevře přílohu")
    }

    private var content: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.15), in: .rect(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if let size = attachment.size, size > 0 {
                    Text(Int64(size).formatted(.byteCount(style: .file)))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if isDownloading {
                ProgressView()
            } else {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(.tint)
            }
        }
    }
}

/// Whether the recipients have read a sent message: green once everyone has, else secondary.
struct SentReadLabel: View {
    let status: KomensMessage.SentReadStatus
    var font: Font = .footnote.weight(.medium)

    var body: some View {
        // Plain HStack: a Label inside a List row gets the wide list icon column.
        HStack(spacing: 4) {
            Image(systemName: status.systemImage)
            Text(status.title)
        }
        .font(font)
        .foregroundStyle(status.isFullyRead ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        .accessibilityElement(children: .combine)
    }
}

struct SenderAvatar: View {
    let name: String?

    private var initials: String {
        guard let name else { return "" }
        let words = name
            .split(separator: " ")
            .filter { !$0.hasSuffix(".") && !$0.hasSuffix(",") }
        return words.prefix(2).compactMap(\.first).map { String($0).uppercased() }.joined()
    }

    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor.gradient)
            if initials.isEmpty {
                Image(systemName: "person.fill")
            } else {
                Text(initials)
                    .font(.headline)
            }
        }
        .foregroundStyle(.white)
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }
}

private enum HTMLCleaner {
    static let anchorRegex = try? NSRegularExpression(
        pattern: "<a\\s+[^>]*href=[\"']([^\"']*)[\"'][^>]*>(.*?)</a>",
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    static let replacements: [(regex: NSRegularExpression, template: String)] = [
        ("(?i)<br\\s*/?>", "\n"),
        ("(?i)</p>|</div>|</tr>", "\n\n"),
        ("(?i)<li[^>]*>", "\n• "),
        ("<[^>]+>", "")
    ].compactMap { pattern, template in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
    }

    static let excessNewlines = try? NSRegularExpression(pattern: "\n{3,}")
    static let numericEntity = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);")

    static let entities: [(String, String)] = [
        ("&nbsp;", " "), ("&shy;", ""), ("&lt;", "<"), ("&gt;", ">"),
        ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
        ("&bdquo;", "„"), ("&ldquo;", "“"), ("&rdquo;", "”"),
        ("&lsquo;", "‘"), ("&rsquo;", "’"), ("&laquo;", "«"), ("&raquo;", "»"),
        ("&ndash;", "–"), ("&mdash;", "—"), ("&hellip;", "…"),
        ("&bull;", "•"), ("&copy;", "©"), ("&euro;", "€"),
        ("&amp;", "&")
    ]

    static func replace(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
        guard let regex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var text = input
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        if let regex = numericEntity, text.contains("&#") {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: text),
                      let codeRange = Range(match.range(at: 1), in: text) else { continue }
                let token = text[codeRange]
                let codePoint: UInt32?
                if token.first == "x" || token.first == "X" {
                    codePoint = UInt32(token.dropFirst(), radix: 16)
                } else {
                    codePoint = UInt32(token, radix: 10)
                }
                if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                    text.replaceSubrange(fullRange, with: String(scalar))
                }
            }
        }
        return text
    }

    static func convertAnchors(_ html: String, preserveLinks: Bool) -> (text: String, preservedLinks: [(token: String, markdown: String)]) {
        guard let regex = anchorRegex, html.range(of: "<a", options: .caseInsensitive) != nil else {
            return (html, [])
        }
        var result = html
        var preservedLinks: [(token: String, markdown: String)] = []
        let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let hrefRange = Range(match.range(at: 1), in: result),
                  let bodyRange = Range(match.range(at: 2), in: result) else { continue }
            let rawHref = decodeEntities(String(result[hrefRange])).trimmingCharacters(in: .whitespacesAndNewlines)
            var label = String(result[bodyRange])
            for (tagRegex, template) in replacements {
                label = replace(tagRegex, in: label, with: template)
            }
            label = decodeEntities(label)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if preserveLinks, !rawHref.isEmpty {
                let safeLabel = (label.isEmpty ? rawHref : label)
                    .replacingOccurrences(of: "[", with: "\\[")
                    .replacingOccurrences(of: "]", with: "\\]")
                let token = "\u{E000}BAKILINK_\(preservedLinks.count)\u{E001}"
                preservedLinks.append((token, "[\(safeLabel)](<\(rawHref)>)"))
                result.replaceSubrange(fullRange, with: token)
            } else {
                result.replaceSubrange(fullRange, with: label.isEmpty ? rawHref : label)
            }
        }
        return (result, preservedLinks)
    }
}

func cleanHTML(_ html: String, preserveLinks: Bool = false) -> String {
    guard !html.isEmpty else { return "" }
    let converted = HTMLCleaner.convertAnchors(html, preserveLinks: preserveLinks)
    var text = converted.text

    for (regex, template) in HTMLCleaner.replacements {
        text = HTMLCleaner.replace(regex, in: text, with: template)
    }

    text = HTMLCleaner.decodeEntities(text)
    text = HTMLCleaner.replace(HTMLCleaner.excessNewlines, in: text, with: "\n\n")

    for (token, markdown) in converted.preservedLinks {
        text = text.replacingOccurrences(of: token, with: markdown)
    }

    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

struct ComposeMessageView: View {
    /// Called after the message was sent, e.g. to refresh the sent folder.
    var onSent: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var types: [KomensMessageTypeOption] = []
    @State private var isLoading = true
    @State private var loadFailed = false

    @State private var selectedTypeID: String?
    @State private var selectedRecipientTypeID: String?
    @State private var selectedRecipients: Set<String> = []

    @State private var title = ""
    @State private var text = ""
    @State private var copyForClassTeacher = false
    @State private var copyForParent = false
    @State private var emailNotification = false
    @State private var requireConfirmation = false
    @State private var absenceFrom = Calendar.current.startOfDay(for: Date())
    @State private var absenceTo = Calendar.current.startOfDay(for: Date())

    @State private var isSending = false
    @State private var sendError: String?
    @State private var showingDiscardConfirmation = false

    private var messageType: KomensMessageTypeOption? {
        types.first { $0.id == selectedTypeID }
    }

    private var recipientType: KomensRecipientType? {
        messageType?.recipientsTypes.first { $0.id == selectedRecipientTypeID }
    }

    private var hasTitle: Bool { messageType?.hasTitle ?? true }

    private var isAbsenceExcuse: Bool { messageType?.abbreviation.uppercased() == "OMLUVENKA" }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The chosen recipients that still exist in the current recipient list (it can change when the
    /// message types reload), in the list's order.
    private var validRecipients: [String] {
        guard let recipientType, recipientType.selection != .none else { return [] }
        return recipientType.recipients.map(\.id).filter(selectedRecipients.contains)
    }

    private var hasRecipients: Bool {
        guard let recipientType else { return false }
        return recipientType.selection == .none || !validRecipients.isEmpty
    }

    private var canSend: Bool {
        messageType != nil && hasRecipients && !trimmedText.isEmpty
            && (!hasTitle || !trimmedTitle.isEmpty) && !isSending
    }

    private var isDirty: Bool {
        !trimmedTitle.isEmpty || !trimmedText.isEmpty
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                } else if loadFailed || types.isEmpty {
                    ContentUnavailableView {
                        Label("Nelze načíst příjemce", systemImage: "person.crop.circle.badge.exclamationmark")
                    } description: {
                        Text("Zkontrolujte připojení a zkuste to znovu.")
                    } actions: {
                        Button("Zkusit znovu") {
                            Task { await loadTypes() }
                        }
                    }
                } else {
                    form
                }
            }
            .navigationTitle("Nová zpráva")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zrušit", systemImage: "xmark") {
                        if isDirty {
                            showingDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isSending)
                    .confirmationDialog("Zahodit zprávu?", isPresented: $showingDiscardConfirmation, titleVisibility: .visible) {
                        Button("Zahodit", role: .destructive) { dismiss() }
                        Button("Pokračovat v psaní", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button("Odeslat", systemImage: "arrow.up") {
                            Task { await send() }
                        }
                        .disabled(!canSend)
                    }
                }
            }
            .alert("Zprávu se nepodařilo odeslat", isPresented: isShowing($sendError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(sendError ?? "")
            }
        }
        .interactiveDismissDisabled(isDirty || isSending)
        .duoPrefersToolbarCompression()
        .task { await loadTypes() }
    }

    private var form: some View {
        Form {
            Section {
                Picker(selection: $selectedTypeID) {
                    ForEach(types) { type in
                        Text(type.name).tag(Optional(type.id))
                    }
                } label: {
                    Label("Typ zprávy", systemImage: "tray.full")
                }

                if let messageType {
                    Picker(selection: $selectedRecipientTypeID) {
                        ForEach(messageType.recipientsTypes) { type in
                            Text(type.name.capitalizedFirst).tag(Optional(type.id))
                        }
                    } label: {
                        Label("Typ příjemce", systemImage: "person.2")
                    }
                }

                if let recipientType, recipientType.selection != .none {
                    NavigationLink {
                        RecipientPickerView(
                            recipientType: recipientType,
                            selection: $selectedRecipients
                        )
                    } label: {
                        LabeledContent {
                            Text(recipientSummary(for: recipientType))
                        } label: {
                            Label("Příjemce", systemImage: "paperplane")
                        }
                    }
                }
            }

            if isAbsenceExcuse {
                Section("Omlouvaná absence") {
                    DatePicker("Od", selection: $absenceFrom, displayedComponents: .date)
                    DatePicker("Do", selection: $absenceTo, in: absenceFrom..., displayedComponents: .date)
                }
                .onChange(of: absenceFrom) {
                    if absenceTo < absenceFrom { absenceTo = absenceFrom }
                }
            }

            Section {
                if hasTitle {
                    TextField("Předmět", text: $title)
                }
                TextField("Text zprávy", text: $text, axis: .vertical)
                    .lineLimit(8, reservesSpace: true)
            }

            if let recipientType, let messageType, hasOptions(messageType, recipientType) {
                Section("Možnosti") {
                    if recipientType.showCopyForClassTeacher == true {
                        Toggle("Kopie třídnímu učiteli", isOn: $copyForClassTeacher)
                    }
                    if recipientType.showCopyForParent == true {
                        Toggle("Kopie rodičům", isOn: $copyForParent)
                    }
                    if messageType.showEmailNotification == true {
                        Toggle("Upozornit e-mailem", isOn: $emailNotification)
                    }
                    if messageType.showConfirmation == true {
                        Toggle("Vyžadovat potvrzení", isOn: $requireConfirmation)
                    }
                }
            }
        }
        .disabled(isSending)
        .onChange(of: selectedTypeID) {
            let nextID = messageType?.recipientsTypes.first?.id
            if selectedRecipientTypeID == nextID {
                applyDefaultRecipients()
            } else {
                selectedRecipientTypeID = nextID
            }
        }
        .onChange(of: selectedRecipientTypeID) {
            applyDefaultRecipients()
        }
    }

    private func hasOptions(_ messageType: KomensMessageTypeOption, _ recipientType: KomensRecipientType) -> Bool {
        recipientType.showCopyForClassTeacher == true || recipientType.showCopyForParent == true
            || messageType.showEmailNotification == true || messageType.showConfirmation == true
    }

    private func recipientSummary(for recipientType: KomensRecipientType) -> String {
        let chosen = recipientType.recipients.filter { selectedRecipients.contains($0.id) }
        switch chosen.count {
        case 0: return "Vybrat"
        case 1: return chosen[0].title
        default: return "\(chosen.count) příjemci"
        }
    }

    private func applyDefaultRecipients() {
        guard let recipientType else {
            selectedRecipients = []
            return
        }
        let defaults = recipientType.recipients.filter { $0.isDefault == true }.map(\.id)
        switch recipientType.selection {
        case .none:
            selectedRecipients = []
        case .single:
            selectedRecipients = Set(defaults.prefix(1))
        case .multiple:
            selectedRecipients = Set(defaults)
        }
    }

    private func loadTypes() async {
        if types.isEmpty, let cached = BakiClient.shared.cachedMessageTypes() {
            show(cached.messageTypes)
        }
        isLoading = types.isEmpty
        loadFailed = false
        do {
            show(try await BakiClient.shared.fetchMessageTypes().messageTypes)
        } catch {
            if types.isEmpty {
                loadFailed = true
            }
        }
        isLoading = false
    }

    /// Shows the available message types, preselecting the first one (and its first recipient type)
    /// unless the user already picked one.
    /// A reload keeps the user's choices when they still exist and falls back to the defaults when
    /// the chosen type or recipient type is gone.
    private func show(_ newTypes: [KomensMessageTypeOption]) {
        types = newTypes
        guard let messageType else {
            selectedTypeID = types.first?.id
            selectedRecipientTypeID = types.first?.recipientsTypes.first?.id
            applyDefaultRecipients()
            return
        }
        if recipientType == nil {
            selectedRecipientTypeID = messageType.recipientsTypes.first?.id
            applyDefaultRecipients()
        }
    }

    private func send() async {
        // Re-checked here: a quick double tap can start two sends before the button turns into a spinner.
        guard canSend, let messageType, let recipientType else { return }
        isSending = true
        defer { isSending = false }

        let recipients = validRecipients

        let message = NewKomensMessage(
            messageType: messageType.abbreviation,
            title: hasTitle ? trimmedTitle : "",
            text: trimmedText,
            recipientType: recipientType.code,
            recipients: recipients,
            dateFrom: isAbsenceExcuse ? Self.isoFormatter.string(from: Calendar.current.startOfDay(for: absenceFrom)) : nil,
            dateTo: isAbsenceExcuse ? Self.isoFormatter.string(from: Self.endOfDay(absenceTo)) : nil,
            copyForClassTeacher: recipientType.showCopyForClassTeacher == true && copyForClassTeacher,
            copyForParent: recipientType.showCopyForParent == true && copyForParent,
            emailNotification: messageType.showEmailNotification == true && emailNotification,
            requireConfirmation: messageType.showConfirmation == true && requireConfirmation
        )

        do {
            try await BakiClient.shared.sendMessage(message)
            onSent?()
            dismiss()
        } catch {
            guard !error.isCancellation else { return }
            sendError = KomensSendFailure.message(for: error)
        }
    }
}

/// Explains why sending a Komens message failed.
enum KomensSendFailure {
    static func message(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed:
                return "Nejste připojeni k internetu. Zpráva nebyla odeslána."
            case .timedOut, .networkConnectionLost:
                // The server may have received it before the connection dropped.
                return "Spojení se přerušilo. Zpráva možná přesto odešla – než ji pošlete znovu, zkontrolujte složku Odeslané."
            default:
                break
            }
        }
        if case APIError.serverError(_, let serverMessage?) = error {
            return serverMessage
        }
        if case APIError.unauthorized = error {
            return "Přihlášení vypršelo. Přihlaste se prosím znovu."
        }
        return "Zkuste to prosím znovu."
    }
}

/// Presents an alert while the optional value is set and clears it when dismissed.
private func isShowing<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}

extension ComposeMessageView {
    fileprivate static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return formatter
    }()

    fileprivate static func endOfDay(_ date: Date) -> Date {
        let start = Calendar.current.startOfDay(for: date)
        return Calendar.current.date(byAdding: DateComponents(day: 1, second: -1), to: start) ?? date
    }
}

private struct RecipientPickerView: View {
    let recipientType: KomensRecipientType
    @Binding var selection: Set<String>

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filtered: [KomensRecipient] {
        guard let query = searchText.nonEmptyTrimmed else { return recipientType.recipients }
        return recipientType.recipients.filter { $0.title.localizedStandardContains(query) }
    }

    var body: some View {
        List(filtered) { recipient in
            Button {
                toggle(recipient)
            } label: {
                HStack {
                    Text(recipient.title)
                        .foregroundStyle(.primary)
                    Spacer()
                    if selection.contains(recipient.id) {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .fontWeight(.semibold)
                    }
                }
            }
        }
        .overlay {
            if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, prompt: "Hledat")
        .navigationTitle(recipientType.name.capitalizedFirst)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ recipient: KomensRecipient) {
        switch recipientType.selection {
        case .single:
            selection = [recipient.id]
            dismiss()
        case .multiple:
            if selection.contains(recipient.id) {
                selection.remove(recipient.id)
            } else {
                selection.insert(recipient.id)
            }
        case .none:
            break
        }
    }
}

struct ReplyView: View {
    let message: KomensMessage
    let recipientName: String?

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSending = false
    @State private var sendError: String?
    @State private var showingDiscardConfirmation = false

    private var subject: String {
        guard let original = message.title?.nonEmptyTrimmed else { return "Re: zpráva" }
        return original.lowercased().hasPrefix("re:") ? original : "Re: \(original)"
    }

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Komu", value: recipientName ?? "Odesílatel")
                    LabeledContent("Předmět", value: subject)
                }
                Section {
                    TextField("Text odpovědi", text: $text, axis: .vertical)
                        .lineLimit(8, reservesSpace: true)
                }
            }
            .disabled(isSending)
            .navigationTitle("Odpověď")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zrušit", systemImage: "xmark") {
                        if trimmedText.isEmpty {
                            dismiss()
                        } else {
                            showingDiscardConfirmation = true
                        }
                    }
                    .disabled(isSending)
                    .confirmationDialog("Zahodit odpověď?", isPresented: $showingDiscardConfirmation, titleVisibility: .visible) {
                        Button("Zahodit", role: .destructive) { dismiss() }
                        Button("Pokračovat v psaní", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button("Odeslat", systemImage: "arrow.up") {
                            Task { await send() }
                        }
                        .disabled(trimmedText.isEmpty)
                    }
                }
            }
            .alert("Odpověď se nepodařilo odeslat", isPresented: isShowing($sendError)) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(sendError ?? "")
            }
        }
        .interactiveDismissDisabled(!trimmedText.isEmpty || isSending)
        .duoInnerSheetPlacement(.leading)
        .duoPrefersToolbarCompression()
    }

    private func send() async {
        guard !isSending, !trimmedText.isEmpty, let sender = message.sender, !sender.id.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        let recipientType = (sender.type?.isEmpty == false ? sender.type : nil) ?? "U"
        let reply = NewKomensMessage(
            messageType: "OBECNA",
            title: subject,
            text: trimmedText,
            recipientType: recipientType,
            recipients: [sender.id],
            previousMessageId: message.id
        )
        do {
            try await BakiClient.shared.sendMessage(reply)
            dismiss()
        } catch {
            guard !error.isCancellation else { return }
            sendError = KomensSendFailure.message(for: error)
        }
    }
}
