#if os(macOS)
import SwiftUI

/// Komens and Nástěnka: the message list in the list column, the selected message in the detail
/// column, with search and compose in the window toolbar.
struct MacMessagesView: View {
    @State private var store: MessagesStore
    @State private var reloadToken = 0
    @State private var showingCompose = false
    @State private var searchText = ""
    @State private var selection: String?

    init(source: MessageSource) {
        _store = State(initialValue: MessagesStore(source: source))
    }

    private var source: MessageSource { store.source }

    private var subtitle: String? {
        if source.showsConcepts {
            return store.concepts.isEmpty ? nil : "\(store.concepts.count) konceptů"
        }
        guard !store.messages.isEmpty else { return nil }
        let unread = store.messages.filter(\.isUnread).count
        if source.isInbox, unread > 0 { return "\(unread) nepřečtených" }
        return "\(store.messages.count) zpráv"
    }

    var body: some View {
        Group {
            if !store.hasLoaded || (store.isEmpty && store.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.isEmpty, let loadError = store.loadError {
                LoadErrorView(error: loadError) { reloadToken &+= 1 }
            } else if store.isEmpty {
                ContentUnavailableView(source.emptyTitle, systemImage: source.emptyIcon)
            } else if !store.hasMatches(searchText) {
                ContentUnavailableView.search(text: searchText)
            } else if source.showsConcepts {
                List(store.concepts(matching: searchText), selection: $selection) { concept in
                    KomensConceptRow(concept: concept)
                        .tag(concept.id)
                }
                .macList()
            } else {
                List(store.messages(matching: searchText), selection: $selection) { message in
                    row(message)
                        .tag(message.id)
                }
                .macList()
            }
        }
        .macScreen(title: source.title, subtitle: subtitle)
        .searchable(text: $searchText, prompt: "Hledat")
        .toolbar {
            if source.isKomens {
                ToolbarItem {
                    Picker("Složka", selection: $store.folder) {
                        ForEach(KomensFolder.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Nová zpráva", systemImage: "square.and.pencil") {
                        showingCompose = true
                    }
                }
            }
        }
        .sheet(isPresented: $showingCompose) {
            ComposeMessageView {
                reloadToken &+= 1
            }
            .frame(minWidth: 500, minHeight: 520)
        }
        .onChange(of: source) { selection = nil }
        .onChange(of: selection) {
            if let message = store.messages.first(where: { $0.id == selection }) {
                Task { await store.markAsRead(message) }
            }
        }
        .macDetail(selection: $selection, reloadTrigger: store.version) { id in
            if source.showsConcepts {
                return store.concepts.first { $0.id == id }.map { AnyView(ConceptDetailView(concept: $0)) }
            }
            return store.messages.first { $0.id == id }.map { message in
                AnyView(MessageDetailView(message: message) { reloadToken &+= 1 })
            }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: "\(reloadToken)-\(source.id)") { await store.load() }
    }

    private func row(_ message: KomensMessage) -> some View {
        let name = message.counterpartName

        return HStack(alignment: .top, spacing: 12) {
            SenderAvatar(name: name)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name ?? "")
                        .font(.headline)
                        .fontWeight(message.isUnread ? .bold : .semibold)
                        .lineLimit(1)
                    if message.isUnread {
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 8, height: 8)
                            .accessibilityLabel("Nepřečteno")
                    }
                    Spacer(minLength: 0)
                    if message.attachments?.isEmpty == false {
                        Image(systemName: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Obsahuje přílohu")
                    }
                }
                if let title = message.title?.nonEmptyTrimmed {
                    Text(title)
                        .font(.subheadline)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    if let date = message.effectiveDateString {
                        Text(BakiDate.formatDisplayDate(date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let status = message.sentReadStatus {
                        SentReadLabel(status: status, font: .caption.weight(.medium))
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }
}
#endif
