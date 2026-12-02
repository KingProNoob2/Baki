#if os(macOS)
import SwiftUI

/// Témata (Mac): list of subjects in the middle column, lesson themes in the detail column.
struct MacThemesView: View {
    @State private var store: RemoteStore<[SubjectInfo]> = .subjects()
    @State private var reloadToken = 0
    @State private var selection: String?
    @State private var searchText = ""

    private var subjects: [SubjectInfo] { store.value }

    private var subtitle: String? {
        guard !subjects.isEmpty else { return nil }
        return ThemesFormat.subjectCountText(subjects.count)
    }

    var body: some View {
        let filteredSubjects = ThemesFormat.filtered(subjects, query: searchText)

        Group {
            if !store.hasLoaded || (subjects.isEmpty && store.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if subjects.isEmpty && store.loadFailed {
                ContentUnavailableView {
                    Label("Předměty se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { reloadToken &+= 1 }
                }
            } else if subjects.isEmpty {
                ContentUnavailableView(
                    "Žádné předměty",
                    systemImage: "book.pages",
                    description: Text("Škola zatím nezveřejnila žádné předměty.")
                )
            } else if filteredSubjects.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                List(filteredSubjects, selection: $selection) { subject in
                    subjectRow(subject)
                        .tag(subject.id)
                }
                .macList()
            }
        }
        .macScreen(title: "Témata", subtitle: subtitle)
        .searchable(text: $searchText, prompt: "Hledat předmět")
        .macDetail(
            selection: $selection,
            reloadTrigger: store.version,
            selectAfterReload: subjects.first?.id
        ) { id in
            subjects.first { $0.id == id }.map { MacSubjectThemesDetailView(subject: $0) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await store.load() }
    }

    private func subjectRow(_ subject: SubjectInfo) -> some View {
        HStack(spacing: 12) {
            SubjectAbbrevBadge(text: subject.displayAbbrev, size: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(subject.displayName)
                    .font(.headline)
                    .lineLimit(1)

                if let teacher = subject.teacherName {
                    Text(teacher)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// Detail column showing lesson themes for a single subject.
struct MacSubjectThemesDetailView: View {
    let subject: SubjectInfo

    @State private var store: RemoteStore<SubjectThemesResponse?>
    @State private var sortOrder: ThemeSortOrder = SavedMode.load("themesSort", default: .newest)

    init(subject: SubjectInfo) {
        self.subject = subject
        _store = State(initialValue: .themes(of: subject))
    }

    private var themes: [SubjectTheme] { store.value?.themes ?? [] }

    var body: some View {
        Group {
            if !store.hasLoaded || (themes.isEmpty && store.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if themes.isEmpty && store.loadFailed {
                ContentUnavailableView {
                    Label("Témata se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { Task { await store.load() } }
                }
            } else {
                MacDetailForm {
                    MacHero(title: ThemesFormat.title(of: subject, in: store.value), subtitle: subject.teacherName) {
                        MacTile(tint: .blue) {
                            Text(subject.displayAbbrev)
                                .font(.system(size: subject.displayAbbrev.count > 4 ? 14 : 18, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .padding(.horizontal, 6)
                        }
                    }

                    Section("Přehled") {
                        if let teacher = subject.teacherName {
                            LabeledContent("Vyučující", value: teacher)
                        }
                        LabeledContent("Zapsaných hodin", value: ThemesFormat.lessonCountText(themes.count))
                    }

                    if themes.isEmpty {
                        Section("Probrané učivo") {
                            Text("V tomto předmětu zatím nejsou zapsána žádná témata hodin.")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        let displayedThemes = ThemesFormat.identified(ThemesFormat.sortedThemes(themes, order: sortOrder))
                        Section {
                            ForEach(displayedThemes) { entry in
                                SubjectThemeRow(item: entry.theme)
                            }
                        } header: {
                            HStack {
                                Text("Probrané učivo (\(displayedThemes.count))")
                                Spacer()
                                Picker("Řazení", selection: $sortOrder) {
                                    ForEach(ThemeSortOrder.allCases) { order in
                                        Text(order.rawValue).tag(order)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .fixedSize()
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: sortOrder) { SavedMode.save("themesSort", sortOrder) }
        .task(id: subject.subjectID) { await store.load() }
    }
}
#endif
