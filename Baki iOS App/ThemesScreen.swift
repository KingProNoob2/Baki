import SwiftUI

enum ThemeSortOrder: String, CaseIterable, Identifiable {
    case newest = "Nejnovější"
    case oldest = "Od začátku"

    var id: Self { self }

    var systemImage: String {
        switch self {
        case .newest: return "arrow.down"
        case .oldest: return "arrow.up"
        }
    }
}

struct SubjectAbbrevBadge: View {
    let text: String
    var size: CGFloat = 42

    var body: some View {
        let display = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Text(display.isEmpty ? "–" : display)
            .font(.system(size: display.count > 4 ? 11 : (display.count > 3 ? 12 : 14), weight: .bold, design: .rounded))
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 4)
            .frame(width: size, height: size)
            .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 10, style: .continuous))
    }
}

struct SubjectThemeRow: View {
    let item: SubjectTheme

    private var formattedDate: String {
        let formatted = BakiDate.formatCzechDate(item.date)
        return formatted.isEmpty ? item.date : formatted
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                if item.theme.isEmpty {
                    Text("Bez zadaného tématu")
                        .font(.body)
                        .foregroundStyle(.secondary)
                } else {
                    Text(item.theme)
                        .font(.body)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !item.note.isEmpty {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "note.text")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                        Text(item.note)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if !formattedDate.isEmpty || !item.hourCaption.isEmpty {
                    HStack(spacing: 6) {
                        if !formattedDate.isEmpty {
                            Text(formattedDate)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        if !item.hourCaption.isEmpty {
                            if !formattedDate.isEmpty {
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(item.hourCaption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            if !item.lessonLabel.isEmpty {
                Text("č. \(item.lessonLabel)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .fixedSize()
            }
        }
        .bakiRow()
        .accessibilityElement(children: .combine)
    }
}

/// A theme with an ID that stays unique even when the school lists the same lesson twice.
struct IdentifiedTheme: Identifiable {
    let id: String
    let theme: SubjectTheme
}

enum ThemesFormat {
    static func lessonCountText(_ count: Int) -> String {
        switch count {
        case 1: return "1 hodina"
        case 2...4: return "\(count) hodiny"
        default: return "\(count) hodin"
        }
    }

    static func subjectCountText(_ count: Int) -> String {
        switch count {
        case 1: return "1 předmět"
        case 2...4: return "\(count) předměty"
        default: return "\(count) předmětů"
        }
    }

    static func sortedByName(_ subjects: [SubjectInfo]) -> [SubjectInfo] {
        subjects.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Subjects whose name, abbreviation or teacher contains `query`; all of them for a blank query.
    static func filtered(_ subjects: [SubjectInfo], query: String) -> [SubjectInfo] {
        guard let query = query.nonEmptyTrimmed else { return subjects }
        return subjects.filter {
            $0.subjectName.localizedCaseInsensitiveContains(query)
            || $0.subjectAbbrev.localizedCaseInsensitiveContains(query)
            || ($0.teacherName?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    static func sortedThemes(_ themes: [SubjectTheme], order: ThemeSortOrder) -> [SubjectTheme] {
        let indexed = themes.enumerated().sorted { lhs, rhs in
            let d1 = lhs.element.parsedDate ?? .distantPast
            let d2 = rhs.element.parsedDate ?? .distantPast
            if d1 != d2 {
                return order == .newest ? d1 > d2 : d1 < d2
            }
            let l1 = Int(lhs.element.lessonLabel) ?? 0
            let l2 = Int(rhs.element.lessonLabel) ?? 0
            if l1 != l2 {
                return order == .newest ? l1 > l2 : l1 < l2
            }
            return order == .newest ? lhs.offset > rhs.offset : lhs.offset < rhs.offset
        }
        return indexed.map(\.element)
    }

    /// The subject's full name from its themes response, falling back to the listed name.
    static func title(of subject: SubjectInfo, in response: SubjectThemesResponse?) -> String {
        response?.subject?.name.nonEmptyTrimmed ?? subject.displayName
    }

    /// Gives every theme a stable ID; identical entries get a running number.
    static func identified(_ themes: [SubjectTheme]) -> [IdentifiedTheme] {
        var seenCounts: [String: Int] = [:]
        return themes.map { item in
            let base = "\(item.date)|\(item.hourCaption)|\(item.lessonLabel)|\(item.theme)|\(item.note)"
            let count = seenCounts[base, default: 0]
            seenCounts[base] = count + 1
            return IdentifiedTheme(id: "\(base)#\(count)", theme: item)
        }
    }
}

extension RemoteStore where Value == [SubjectInfo] {
    /// All subjects, sorted by name.
    static func subjects() -> RemoteStore<[SubjectInfo]> {
        RemoteStore(
            cached: BakiClient.shared.cachedSubjects(),
            placeholder: [],
            prepare: { ThemesFormat.sortedByName($0) }
        ) {
            try await BakiClient.shared.fetchSubjects()
        }
    }
}

extension RemoteStore where Value == SubjectThemesResponse? {
    /// The lesson themes written for one subject.
    static func themes(of subject: SubjectInfo) -> RemoteStore<SubjectThemesResponse?> {
        RemoteStore(
            cached: BakiClient.shared.cachedSubjectThemes(subjectId: subject.subjectID),
            placeholder: nil,
            prepare: { $0 }
        ) {
            try await BakiClient.shared.fetchSubjectThemes(subjectId: subject.subjectID)
        }
    }
}


#if os(iOS)
struct ThemesScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var store: RemoteStore<[SubjectInfo]> = .subjects()
    @State private var selectedSubjectID: SubjectInfo.ID?
    @State private var searchText = ""

    private var filteredSubjects: [SubjectInfo] {
        ThemesFormat.filtered(store.value, query: searchText)
    }

    var body: some View {
        let subjects = filteredSubjects

        Group {
            if !store.hasLoaded && store.isLoading {
                ThemesListSkeleton()
            } else if store.value.isEmpty && store.loadFailed {
                ContentUnavailableView {
                    Label("Předměty se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { Task { await store.load() } }
                }
            } else if store.value.isEmpty {
                ContentUnavailableView(
                    "Žádné předměty",
                    systemImage: "book.pages",
                    description: Text("Škola zatím nezveřejnila žádné předměty.")
                )
            } else if subjects.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                let selected = subjects.first { $0.id == selectedSubjectID } ?? subjects.first

                DuoAdaptiveSplit(primaryRatio: 0.40) {
                    subjectsList(subjects, selected: selected)
                } secondary: {
                    if let selected {
                        SubjectThemesDetailScreen(subject: selected, isEmbeddedInSplit: true)
                            .id(selected.subjectID)
                    } else {
                        ContentUnavailableView("Vyberte předmět", systemImage: "book.pages")
                    }
                }
            }
        }
        .navigationTitle("Témata")
        .searchable(text: $searchText, prompt: "Hledat předmět")
        // System Liquid Glass search in the top bar: a bottom bar would sit under the tab bar.
        .searchToolbarBehavior(.minimize)
        .toolbar {
            DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
        }
        .task { await store.load() }
        .refreshable { await store.load() }
    }

    private func subjectsList(_ subjects: [SubjectInfo], selected: SubjectInfo?) -> some View {
        GroupedList {
            Section {
                ForEach(subjects) { subject in
                    SplitSelectableRow(
                        isSplit: duoSplit.isActive,
                        isSelected: selected?.id == subject.id,
                        select: { selectedSubjectID = subject.id }
                    ) {
                        SubjectThemesDetailScreen(subject: subject)
                    } label: {
                        subjectRow(subject)
                    }
                }
            } header: {
                Text("Předměty (\(subjects.count))")
            }
        }
        .groupedList()
    }

    private func subjectRow(_ subject: SubjectInfo) -> some View {
        HStack(spacing: 12) {
            SubjectAbbrevBadge(text: subject.displayAbbrev)

            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                Text(subject.displayName)
                    .font(.headline)
                    .lineLimit(2)

                if let teacher = subject.teacherName {
                    Text(teacher)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)
        }
        .bakiRow()
    }
}

struct SubjectThemesDetailScreen: View {
    let subject: SubjectInfo
    var isEmbeddedInSplit: Bool = false

    @State private var store: RemoteStore<SubjectThemesResponse?>
    @State private var searchText = ""
    @State private var sortOrder: ThemeSortOrder = SavedMode.load("themesSort", default: .newest)

    init(subject: SubjectInfo, isEmbeddedInSplit: Bool = false) {
        self.subject = subject
        self.isEmbeddedInSplit = isEmbeddedInSplit
        _store = State(initialValue: .themes(of: subject))
    }

    private var themes: [SubjectTheme] { store.value?.themes ?? [] }
    private var title: String { ThemesFormat.title(of: subject, in: store.value) }

    private var displayedThemes: [IdentifiedTheme] {
        let sorted = ThemesFormat.sortedThemes(themes, order: sortOrder)
        guard let query = searchText.nonEmptyTrimmed else { return ThemesFormat.identified(sorted) }
        return ThemesFormat.identified(sorted.filter {
            $0.theme.localizedCaseInsensitiveContains(query)
            || $0.note.localizedCaseInsensitiveContains(query)
            || $0.lessonLabel.localizedCaseInsensitiveContains(query)
        })
    }

    var body: some View {
        let displayedThemes = displayedThemes

        let content = Group {
            if !store.hasLoaded && store.isLoading {
                ThemesDetailSkeleton()
            } else if themes.isEmpty && store.loadFailed {
                ContentUnavailableView {
                    Label("Témata se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { Task { await store.load() } }
                }
            } else if themes.isEmpty {
                ContentUnavailableView(
                    "Žádná témata",
                    systemImage: "book.pages",
                    description: Text("V tomto předmětu zatím nejsou zapsána žádná témata hodin.")
                )
            } else if displayedThemes.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                GroupedList {
                    if isEmbeddedInSplit {
                        Section {
                            HStack(spacing: 12) {
                                Text(title)
                                    .font(.headline)
                                Spacer(minLength: 8)
                                sortMenu
                            }
                        }
                    }

                    Section {
                        if let teacher = subject.teacherName {
                            LabeledContent {
                                Text(teacher)
                            } label: {
                                Label("Vyučující", systemImage: "person")
                            }
                        }
                        LabeledContent {
                            Text(ThemesFormat.lessonCountText(themes.count))
                        } label: {
                            Label("Zapsaných hodin", systemImage: "book.pages")
                        }
                    }

                    Section {
                        ForEach(displayedThemes) { entry in
                            SubjectThemeRow(item: entry.theme)
                        }
                    } header: {
                        Text("Probrané učivo (\(displayedThemes.count))")
                    }
                }
                .groupedList()
            }
        }
        .onChange(of: sortOrder) { SavedMode.save("themesSort", sortOrder) }
        .task(id: subject.subjectID) { await store.load() }
        .refreshable { await store.load() }

        if isEmbeddedInSplit {
            content
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $searchText, prompt: "Hledat v tématech")
                // System Liquid Glass search in the top bar: a bottom bar would sit under the tab bar.
                .searchToolbarBehavior(.minimize)
                .toolbar {
                    DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) {
                        sortMenu
                    }
                }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Řazení", selection: $sortOrder) {
                ForEach(ThemeSortOrder.allCases) { order in
                    Label(order.rawValue, systemImage: order.systemImage).tag(order)
                }
            }
        } label: {
            Label("Řazení", systemImage: sortOrder.systemImage)
        }
    }
}

private struct ThemesListSkeleton: View {
    var body: some View {
        GroupedList {
            Section {
                ForEach(0..<8, id: \.self) { _ in
                    HStack(spacing: 12) {
                        SubjectAbbrevBadge(text: "ČJL")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Český jazyk a literatura")
                                .font(.body.weight(.medium))
                            Text("Mgr. Jana Nováková")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .groupedList()
        .skeletonPulse()
    }
}

private struct ThemesDetailSkeleton: View {
    var body: some View {
        GroupedList {
            Section {
                ForEach(0..<6, id: \.self) { _ in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Opakování a procvičování učiva z předchozí hodiny")
                                .font(.body)
                            Text("12. 11. 2026 · 3. hod")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text("č. 30")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.2), in: Capsule())
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .groupedList()
        .skeletonPulse()
    }
}
#endif
