import SwiftUI

enum EventsLogic {
    struct MonthGroup: Identifiable {
        let id: String
        let title: String
        let events: [BakiEvent]
    }

    private static let timeOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func groupByMonth(_ events: [BakiEvent]) -> [MonthGroup] {
        let sorted = events.sorted {
            let d1 = $0.primaryStartDate ?? .distantFuture
            let d2 = $1.primaryStartDate ?? .distantFuture
            if d1 != d2 { return d1 < d2 }
            return $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
        }

        let cal = Calendar.current
        var order: [String] = []
        var titles: [String: String] = [:]
        var grouped: [String: [BakiEvent]] = [:]

        for event in sorted {
            let key: String
            let title: String
            if let date = event.primaryStartDate {
                let comps = cal.dateComponents([.year, .month], from: date)
                key = String(format: "%04d-%02d", comps.year ?? 0, comps.month ?? 0)
                title = BakiDate.czechMonth(date)
            } else {
                key = "none"
                title = "Bez data"
            }
            if grouped[key] == nil {
                order.append(key)
                titles[key] = title
            }
            grouped[key, default: []].append(event)
        }

        return order.map { key in
            MonthGroup(id: key, title: titles[key] ?? "Akce", events: grouped[key] ?? [])
        }
    }

    static func formatTimeRange(_ slot: BakiEventTime) -> String? {
        let start = BakiDate.parse(slot.startTime)
        let end = BakiDate.parse(slot.endTime)
        let cal = Calendar.current

        if let start {
            if slot.wholeDay == true {
                if let end, !cal.isDate(start, inSameDayAs: end) {
                    return "\(BakiDate.czechDate( start)) – \(BakiDate.czechDate( end)) (celý den)"
                }
                return "\(BakiDate.czechDate( start)) · celý den"
            }
            if let end {
                if cal.isDate(start, inSameDayAs: end) {
                    return "\(BakiDate.czechDate( start)) · \(timeOnlyFormatter.string(from: start))–\(timeOnlyFormatter.string(from: end))"
                }
                return "\(BakiDate.czechDateTime( start)) – \(BakiDate.czechDateTime( end))"
            }
            return BakiDate.czechDateTime( start)
        }

        if let end {
            return BakiDate.czechDateTime( end)
        }
        return nil
    }

    static func timeSummary(for event: BakiEvent) -> String? {
        guard let first = event.times?.first else { return nil }
        return formatTimeRange(first)
    }

    static func entityNames(_ entities: [BakiEventEntity]?) -> String {
        (entities ?? [])
            .compactMap(\.displayName)
            .joined(separator: ", ")
    }

    static func filter(_ events: [BakiEvent], query: String) -> [BakiEvent] {
        guard let trimmed = query.nonEmptyTrimmed else { return events }
        return events.filter { event in
            var haystacks: [String] = [event.displayTitle, event.plainDescription]
            if let typeLabel = event.typeLabel { haystacks.append(typeLabel) }
            if let note = event.note { haystacks.append(note) }
            haystacks.append(contentsOf: (event.teachers ?? []).compactMap(\.displayName))
            haystacks.append(contentsOf: (event.rooms ?? []).compactMap(\.displayName))
            haystacks.append(contentsOf: (event.classes ?? []).compactMap(\.displayName))
            return haystacks.contains { $0.localizedStandardContains(trimmed) }
        }
    }
}

extension RemoteStore where Value == [BakiEvent] {
    static func events(scope: BakiClient.EventScope) -> RemoteStore<[BakiEvent]> {
        RemoteStore(cached: BakiClient.shared.cachedEvents(scope: scope), placeholder: [], prepare: { $0 }) {
            try await BakiClient.shared.fetchEvents(scope: scope)
        }
    }
}

/// An event in the list: title, type, first date and where it takes place.
struct EventRow: View {
    let event: BakiEvent

    #if os(macOS)
    private let metaFont = Font.caption
    #else
    private let metaFont = Font.footnote
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
            HStack(spacing: 8) {
                Text(event.displayTitle)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if let typeLabel = event.typeLabel {
                    TagCapsule(text: typeLabel, font: .caption.weight(.medium))
                }
            }

            if let timeSummary = EventsLogic.timeSummary(for: event) {
                Text(timeSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            let meta = [EventsLogic.entityNames(event.rooms), EventsLogic.entityNames(event.teachers)]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            if !meta.isEmpty {
                Text(meta)
                    .font(metaFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .bakiListRow()
    }
}

#if os(iOS)
struct EventsScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var scope: BakiClient.EventScope
    @State private var events: RemoteStore<[BakiEvent]>
    @State private var searchText = ""
    @State private var selectedEventID: String?

    init() {
        let scope: BakiClient.EventScope = SavedMode.load("events_scope", default: .my)
        _scope = State(initialValue: scope)
        _events = State(initialValue: .events(scope: scope))
    }

    var body: some View {
        Group {
            if !events.hasLoaded && events.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if events.value.isEmpty, let error = events.error {
                LoadErrorView(error: .from(error, context: .events)) { await events.load() }
            } else if events.value.isEmpty {
                ContentUnavailableView("Žádné akce", systemImage: "sparkles")
            } else {
                let filtered = EventsLogic.filter(events.value, query: searchText)
                let groups = EventsLogic.groupByMonth(filtered)
                let selected = filtered.first { $0.id == selectedEventID } ?? groups.first?.events.first

                DuoAdaptiveSplit(primaryRatio: 0.44) {
                    eventsList(groups, selectedID: selected?.id)
                        .overlay {
                            if filtered.isEmpty {
                                ContentUnavailableView.search(text: searchText)
                            }
                        }
                } secondary: {
                    detailPane(selected)
                }
            }
        }
        .navigationTitle("Plán akcí")
        .duoPrefersTabBarCompression()
        .searchable(text: $searchText, prompt: "Hledat akce")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Rozsah", selection: $scope) {
                        ForEach(BakiClient.EventScope.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                } label: {
                    Label(scope.title, systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .onChange(of: scope) {
            SavedMode.save("events_scope", scope)
            selectedEventID = nil
            events = .events(scope: scope)
        }
        .task(id: scope) {
            await events.load()
        }
        .refreshable {
            await events.load()
        }
    }

    private func eventsList(_ groups: [EventsLogic.MonthGroup], selectedID: String?) -> some View {
        GroupedList {
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.events) { event in
                        SplitSelectableRow(
                            isSplit: duoSplit.isActive,
                            isSelected: selectedID == event.id,
                            select: { selectedEventID = event.id }
                        ) {
                            EventDetailView(event: event)
                        } label: {
                            EventRow(event: event)
                        }
                    }
                }
            }
        }
        .groupedList()
    }

    @ViewBuilder
    private func detailPane(_ event: BakiEvent?) -> some View {
        if let event {
            EventDetailView(event: event, isEmbeddedInSplit: true)
                .id(event.id)
        } else {
            ContentUnavailableView(
                "Vyberte akci",
                systemImage: "sparkles",
                description: Text("Klepnutím na akci zobrazíte její podrobnosti.")
            )
        }
    }
}
#endif

struct EventDetailView: View {
    let event: BakiEvent
    var isEmbeddedInSplit: Bool = false

    private var formattedTimes: [String] {
        (event.times ?? []).compactMap { EventsLogic.formatTimeRange($0) }
    }

    var body: some View {
        #if os(macOS)
        MacDetailForm {
            Section {
                MacHero(title: event.displayTitle, subtitle: event.typeLabel) {
                    MacTile(tint: .indigo) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 38, weight: .semibold))
                    }
                }
            }
            sections
        }
        .navigationTitle(event.displayTitle)
        #else
        GroupedList {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    if let typeLabel = event.typeLabel {
                        TagCapsule(text: typeLabel, tint: .indigo, isProminent: true)
                    }
                    Text(event.displayTitle)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }
            sections
        }
        .groupedList()
        .duoDetailNavigationTitle(event.displayTitle, isEmbeddedInSplit: isEmbeddedInSplit)
        #endif
    }

    @ViewBuilder
    private var sections: some View {
        if !formattedTimes.isEmpty {
            Section("Termín") {
                ForEach(Array(formattedTimes.enumerated()), id: \.offset) { _, range in
                    Label(range, systemImage: "calendar")
                }
            }
        }

        let participants = [
            ("Třídy", "person.3", EventsLogic.entityNames(event.classes)),
            ("Učitelé", "person", EventsLogic.entityNames(event.teachers)),
            ("Místnosti", "mappin.and.ellipse", EventsLogic.entityNames(event.rooms)),
            ("Žáci", "person.2", EventsLogic.entityNames(event.students))
        ].filter { !$0.2.isEmpty }

        if !participants.isEmpty {
            Section("Účastníci a místo") {
                ForEach(participants, id: \.0) { title, systemImage, names in
                    LabeledContent {
                        Text(names)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Label(title, systemImage: systemImage)
                    }
                }
            }
        }

        let desc = event.plainDescription
        if !desc.isEmpty {
            Section("Popis") {
                Text(desc)
                    .textSelection(.enabled)
            }
        }

        if let note = event.note?.nonEmptyTrimmed {
            Section("Poznámka") {
                Text(note)
                    .textSelection(.enabled)
            }
        }
    }
}
