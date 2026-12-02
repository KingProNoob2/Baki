#if os(macOS)
import SwiftUI

/// Plán akcí: events grouped by month in the list column, the selected event in the detail column.
struct MacEventsView: View {
    @State private var scope: BakiClient.EventScope
    @State private var events: RemoteStore<[BakiEvent]>
    @State private var reloadToken = 0
    @State private var searchText = ""
    @State private var selection: String?

    init() {
        let scope: BakiClient.EventScope = SavedMode.load("events_scope", default: .my)
        _scope = State(initialValue: scope)
        _events = State(initialValue: .events(scope: scope))
    }

    var body: some View {
        Group {
            let filtered = EventsLogic.filter(events.value, query: searchText)

            if !events.hasLoaded || (events.value.isEmpty && events.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if events.value.isEmpty, let error = events.error {
                LoadErrorView(error: .from(error, context: .events)) { reloadToken &+= 1 }
            } else if events.value.isEmpty {
                ContentUnavailableView("Žádné akce", systemImage: "sparkles")
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                List(selection: $selection) {
                    ForEach(EventsLogic.groupByMonth(filtered)) { group in
                        Section(group.title) {
                            ForEach(group.events) { event in
                                EventRow(event: event)
                                    .tag(event.id)
                            }
                        }
                    }
                }
                .macList()
            }
        }
        .macScreen(title: "Plán akcí", subtitle: events.value.isEmpty ? nil : "\(events.value.count) akcí")
        .searchable(text: $searchText, prompt: "Hledat akce")
        .toolbar {
            ToolbarItem {
                Picker("Rozsah", selection: $scope) {
                    ForEach(BakiClient.EventScope.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .onChange(of: scope) {
            SavedMode.save("events_scope", scope)
            selection = nil
            events = .events(scope: scope)
        }
        .macDetail(selection: $selection, reloadTrigger: events.version) { id in
            events.value.first { $0.id == id }.map { EventDetailView(event: $0) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: "\(reloadToken)-\(scope.rawValue)") { await events.load() }
    }
}
#endif
