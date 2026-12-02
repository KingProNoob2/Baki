import SwiftUI

enum SubstitutionsLogic {
    struct DayGroup: Identifiable {
        let id: String
        let title: String
        let date: Date
        let items: [SubstitutionChange]
    }

    /// Changes are listed for two weeks from the chosen day.
    static let periodLength = 14

    private static let dayHeaderFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "cs_CZ")
        f.dateFormat = "EEEE d. M."
        return f
    }()

    static var today: Date { Calendar.current.startOfDay(for: Date()) }

    /// The start of the period `periods` periods before (negative) or after `date`.
    static func period(_ periods: Int, from date: Date) -> Date {
        let shifted = Calendar.current.date(byAdding: .day, value: periods * periodLength, to: date) ?? date
        return Calendar.current.startOfDay(for: shifted)
    }

    static func groupByDay(_ changes: [SubstitutionChange]) -> [DayGroup] {
        let cal = Calendar.current
        var buckets: [Date: [SubstitutionChange]] = [:]
        var fallback: [SubstitutionChange] = []

        for item in changes {
            if let d = item.parsedDay {
                let dayStart = cal.startOfDay(for: d)
                buckets[dayStart, default: []].append(item)
            } else {
                fallback.append(item)
            }
        }

        var groups = buckets.keys.sorted().map { date in
            DayGroup(
                id: BakiDate.string(from: date),
                title: dayHeaderFormatter.string(from: date).capitalized,
                date: date,
                items: buckets[date] ?? []
            )
        }
        if !fallback.isEmpty {
            groups.append(
                DayGroup(
                    id: "unknown",
                    title: "Bez data",
                    date: .distantFuture,
                    items: fallback
                )
            )
        }
        return groups
    }

    static func periodLabel(from: Date, response: SubstitutionsResponse?) -> String {
        let short = TimetableLogic.shortDateFormatter
        if let start = response?.fromDate, let end = response?.toDate {
            return "\(short.string(from: start)) – \(short.string(from: end))"
        }
        let end = Calendar.current.date(byAdding: .day, value: periodLength - 1, to: from) ?? from
        return "\(short.string(from: from)) – \(short.string(from: end))"
    }
}

/// The kind of a timetable change, which sets its color and icon.
private enum SubstitutionKind {
    case cancelled, added, roomChanged, substitution, other

    init(_ change: SubstitutionChange) {
        switch (change.changeType ?? change.typeAbbrev ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "canceled", "cancelled", "removed": self = .cancelled
        case "added": self = .added
        case "roomchanged": self = .roomChanged
        case "substitution": self = .substitution
        default: self = .other
        }
    }

    var color: Color {
        switch self {
        case .cancelled: return .red
        case .added: return .green
        case .roomChanged, .substitution: return .orange
        case .other: return .blue
        }
    }

    var symbol: String {
        switch self {
        case .cancelled: return "xmark.circle"
        case .added: return "plus.circle"
        case .roomChanged: return "door.left.hand.open"
        case .substitution: return "arrow.triangle.2.circlepath"
        case .other: return "info.circle"
        }
    }
}

extension RemoteStore where Value == SubstitutionsResponse? {
    static func substitutions(from date: Date) -> RemoteStore<SubstitutionsResponse?> {
        RemoteStore(cached: BakiClient.shared.cachedSubstitutions(from: date), placeholder: nil, prepare: { $0 }) {
            try await BakiClient.shared.fetchSubstitutions(from: date)
        }
    }
}

/// A change in the list: its kind, subject, description and lesson.
struct SubstitutionRow: View {
    let change: SubstitutionChange

    #if os(macOS)
    private let iconSize: CGFloat = 34
    private let metaFont = Font.caption
    #else
    private let iconSize: CGFloat = 36
    private let metaFont = Font.footnote
    #endif

    var body: some View {
        let kind = SubstitutionKind(change)
        let slotMeta = [change.hours?.nonEmptyTrimmed.map { "\($0). hodina" }, change.time?.nonEmptyTrimmed]
            .compactMap { $0 }
            .joined(separator: " · ")

        HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(kind.color)
                .frame(width: iconSize, height: iconSize)
                .background(kind.color.opacity(0.15), in: Circle())

            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                HStack(spacing: 6) {
                    Text(change.displayTitle)
                        .font(.headline)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    TagCapsule(text: change.localizedChangeType, tint: kind.color)
                }

                Text(change.displayDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if !slotMeta.isEmpty {
                    Text(slotMeta)
                        .font(metaFont)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .bakiListRow()
    }
}

#if os(iOS)
struct SubstitutionsScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var fromDate = SubstitutionsLogic.today
    @State private var substitutions: RemoteStore<SubstitutionsResponse?> = .substitutions(from: SubstitutionsLogic.today)
    @State private var selectedChangeID: String?

    private var changes: [SubstitutionChange] {
        substitutions.value?.changes ?? []
    }

    private var periodSubtitle: String {
        SubstitutionsLogic.periodLabel(from: fromDate, response: substitutions.value)
    }

    var body: some View {
        Group {
            if !substitutions.hasLoaded && substitutions.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if substitutions.value == nil, let error = substitutions.error {
                LoadErrorView(error: .from(error, context: .substitutions)) { await substitutions.load() }
            } else if changes.isEmpty {
                ContentUnavailableView(
                    "Žádné změny v rozvrhu",
                    systemImage: "checkmark.circle",
                    description: Text("Pro období \(periodSubtitle) není evidováno žádné suplování.")
                )
            } else {
                let groups = SubstitutionsLogic.groupByDay(changes)
                let selected = changes.first { $0.id == selectedChangeID } ?? groups.first?.items.first

                DuoAdaptiveSplit(primaryRatio: 0.44) {
                    changesList(groups, selectedID: selected?.id)
                } secondary: {
                    detailPane(selected)
                }
            }
        }
        .navigationTitle("Suplování")
        .duoPrefersTabBarCompression()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Předchozí období", systemImage: "chevron.left") {
                    fromDate = SubstitutionsLogic.period(-1, from: fromDate)
                }
                if !Calendar.current.isDateInToday(fromDate) {
                    Button("Dnes") {
                        fromDate = SubstitutionsLogic.today
                    }
                }
                Button("Další období", systemImage: "chevron.right") {
                    fromDate = SubstitutionsLogic.period(1, from: fromDate)
                }
            }
        }
        .onChange(of: fromDate) {
            selectedChangeID = nil
            substitutions = .substitutions(from: fromDate)
        }
        .task(id: fromDate) {
            await substitutions.load()
        }
        .refreshable {
            await substitutions.load()
        }
    }

    private func changesList(_ groups: [SubstitutionsLogic.DayGroup], selectedID: String?) -> some View {
        GroupedList {
            Section {
                HStack {
                    Label(periodSubtitle, systemImage: "calendar")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(changes.count) změn")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.items) { change in
                        SplitSelectableRow(
                            isSplit: duoSplit.isActive,
                            isSelected: selectedID == change.id,
                            select: { selectedChangeID = change.id }
                        ) {
                            SubstitutionDetailView(change: change)
                        } label: {
                            SubstitutionRow(change: change)
                        }
                    }
                }
            }
        }
        .groupedList()
    }

    @ViewBuilder
    private func detailPane(_ change: SubstitutionChange?) -> some View {
        if let change {
            SubstitutionDetailView(change: change, isEmbeddedInSplit: true)
                .id(change.id)
        } else {
            ContentUnavailableView(
                "Vyberte změnu",
                systemImage: "arrow.triangle.2.circlepath",
                description: Text("Klepnutím na položku zobrazíte detail suplování.")
            )
        }
    }
}
#endif

struct SubstitutionDetailView: View {
    let change: SubstitutionChange
    var isEmbeddedInSplit: Bool = false

    private var tint: Color { SubstitutionKind(change).color }
    private var icon: String { SubstitutionKind(change).symbol }

    var body: some View {
        #if os(macOS)
        MacDetailForm {
            Section {
                MacHero(title: change.displayTitle, subtitle: change.localizedChangeType) {
                    MacTile(tint: tint) {
                        Image(systemName: icon)
                            .font(.system(size: 38, weight: .semibold))
                    }
                }
            }
            sections
        }
        .navigationTitle(change.displayTitle)
        #else
        GroupedList {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 78, height: 78)
                        .background(tint.gradient, in: .rect(cornerRadius: 22, style: .continuous))
                    Text(change.displayTitle)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                    TagCapsule(text: change.localizedChangeType, tint: tint, font: .footnote.weight(.semibold), isProminent: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            sections
        }
        .groupedList()
        .duoDetailNavigationTitle(change.displayTitle, isEmbeddedInSplit: isEmbeddedInSplit)
        #endif
    }

    @ViewBuilder
    private var sections: some View {
        let slots = [
            ("Datum", "calendar", change.day.map { BakiDate.formatCzechDate($0) }?.nonEmptyTrimmed),
            ("Hodina", "number", change.hours?.nonEmptyTrimmed.map { "\($0). hodina" }),
            ("Čas", "clock", change.time?.nonEmptyTrimmed)
        ].compactMap { title, systemImage, value in value.map { (title, systemImage, $0) } }

        if !slots.isEmpty {
            Section("Čas a zařazení") {
                ForEach(slots, id: \.0) { title, systemImage, value in
                    LabeledContent {
                        Text(value)
                    } label: {
                        Label(title, systemImage: systemImage)
                    }
                }
            }
        }

        Section("Popis změny") {
            Text(change.displayDescription)
                .textSelection(.enabled)
        }
    }
}
