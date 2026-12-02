import SwiftUI

extension RemoteStore where Value == [CertificateTerm] {
    /// All certificate terms, newest first.
    static func certificate() -> RemoteStore<[CertificateTerm]> {
        RemoteStore(
            cached: BakiClient.shared.cachedFinalMarks(),
            placeholder: [],
            prepare: { CertificateTerm.sortedNewestFirst($0) }
        ) {
            try await BakiClient.shared.fetchFinalMarks()
        }
    }
}

extension CertificateTerm {
    /// How the overall result ("prospěl s vyznamenáním", "neprospěl", …) is highlighted.
    enum AchievementKind {
        case honors, failed, unclassified, passed

        var color: Color {
            switch self {
            case .honors: return .orange
            case .failed: return .red
            case .unclassified: return .secondary
            case .passed: return .green
            }
        }

        var systemImage: String {
            switch self {
            case .honors: return "star.fill"
            case .failed: return "xmark.seal.fill"
            case .unclassified: return "questionmark.circle.fill"
            case .passed: return "checkmark.seal.fill"
            }
        }
    }

    /// The overall result, or nil when the school left it empty.
    var achievement: (text: String, kind: AchievementKind)? {
        guard let text = achievementText?.nonEmptyTrimmed else { return nil }
        let kind: AchievementKind
        if text.localizedCaseInsensitiveContains("vyznamen") {
            kind = .honors
        } else if text.localizedCaseInsensitiveContains("neprosp") {
            kind = .failed
        } else if text.localizedCaseInsensitiveContains("neklasif") || text.localizedCaseInsensitiveContains("nehodno") {
            kind = .unclassified
        } else {
            kind = .passed
        }
        return (text.capitalizedFirst, kind)
    }

    var averageText: String? {
        marksAverage.map { $0.formatted(.number.precision(.fractionLength(2))) }
    }
}

#if os(iOS)
/// Vysvědčení (iOS): zobrazuje závěrečné známky ze všech pololetí studia.
struct CertificateScreen: View {
    @State private var store: RemoteStore<[CertificateTerm]> = .certificate()
    @State private var selectedTermId: String?

    private var terms: [CertificateTerm] { store.value }

    private var selectedTerm: CertificateTerm? {
        terms.first { $0.id == selectedTermId } ?? terms.first
    }

    var body: some View {
        Group {
            if !store.hasLoaded || (terms.isEmpty && store.isLoading) {
                ProgressView()
            } else if terms.isEmpty && store.loadFailed {
                ContentUnavailableView {
                    Label("Vysvědčení se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { Task { await store.load() } }
                }
            } else if terms.isEmpty {
                ContentUnavailableView(
                    "Žádné vysvědčení",
                    systemImage: "graduationcap",
                    description: Text("Škola zatím nezveřejnila žádné vysvědčení.")
                )
            } else {
                DuoAdaptiveSplit(primaryRatio: 0.42) {
                    compactList
                } primary: {
                    summaryColumn
                } secondary: {
                    marksColumn
                }
            }
        }
        .navigationTitle("Vysvědčení")
        .task { await store.load() }
        .refreshable { await store.load() }
    }

    private var compactList: some View {
        List {
            if terms.count > 1 {
                termPickerSection
            }

            if let term = selectedTerm {
                summarySection(term)
                marksSection(term)
            }
        }
        .listStyle(.insetGrouped)
    }

    private var summaryColumn: some View {
        List {
            if terms.count > 1 {
                termPickerSection
            }

            if let term = selectedTerm {
                summarySection(term)
            }
        }
        .listStyle(.insetGrouped)
    }

    private var marksColumn: some View {
        List {
            if let term = selectedTerm {
                marksSection(term)
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Sections

    /// Terms grouped by school year, keeping the order of `terms`.
    private var termsBySchoolYear: [(year: String, terms: [CertificateTerm])] {
        var groups: [(year: String, terms: [CertificateTerm])] = []
        for term in terms {
            if let index = groups.firstIndex(where: { $0.year == term.schoolYear }) {
                groups[index].terms.append(term)
            } else {
                groups.append((term.schoolYear, [term]))
            }
        }
        return groups
    }

    private var termPickerSection: some View {
        Section {
            LabeledContent("Pololetí") {
                Menu {
                    ForEach(termsBySchoolYear, id: \.year) { group in
                        Section(group.terms.first?.gradeSubtitle ?? group.year) {
                            Picker("Pololetí", selection: Binding(
                                get: { selectedTerm?.id },
                                set: { selectedTermId = $0 }
                            )) {
                                ForEach(group.terms) { term in
                                    Text(term.semesterTitle).tag(Optional(term.id))
                                }
                            }
                            .pickerStyle(.inline)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(selectedTerm.map { term in
                            [term.gradeSubtitle ?? term.schoolYear, term.semesterTitle].joined(separator: " · ")
                        } ?? "–")
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
            }
        } header: {
            Text("Výběr období")
        }
    }

    private func summarySection(_ term: CertificateTerm) -> some View {
        Section {
            VStack(spacing: 12) {
                VStack(spacing: 4) {
                    Text(term.displayTitle)
                        .font(.headline)
                    if let subtitle = term.gradeSubtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if let avg = term.marksAverage, let avgStr = term.averageText {
                    VStack(spacing: 2) {
                        Text("Celkový průměr")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("Ø \(avgStr)")
                            .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(MarkColor.forGrade(avg))
                    }
                    .padding(.vertical, 2)
                }

                if let achievement = term.achievement {
                    HStack(spacing: 6) {
                        Image(systemName: achievement.kind.systemImage)
                        Text(achievement.text)
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(achievement.kind.color)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(achievement.kind.color.opacity(0.14), in: Capsule())
                }

                Divider()
                    .padding(.vertical, 2)

                HStack(alignment: .top, spacing: 12) {
                    if let absent = term.absentHours {
                        VStack(spacing: 2) {
                            Text("Absence")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(absent) h")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                            if let notExcused = term.notExcusedHours, notExcused > 0 {
                                Text("\(notExcused) neoml.")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.red)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }

                    if let certDate = term.certificateDate {
                        let formatted = BakiDate.formatCzechDate(certDate)
                        if !formatted.isEmpty {
                            VStack(spacing: 2) {
                                Text("Datum vydání")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(formatted)
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }

                    if let closed = term.closed {
                        VStack(spacing: 2) {
                            Text("Stav")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(closed ? "Uzavřeno" : "Neuzavřeno")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(closed ? Color.secondary : Color.orange)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
    }

    private func marksSection(_ term: CertificateTerm) -> some View {
        Section {
            if term.finalMarks.isEmpty {
                Text("Žádné známky v tomto pololetí")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(term.finalMarks) { mark in
                    let subject = term.subjectDisplay(for: mark)

                    HStack(spacing: 12) {
                        MarkBadge(text: mark.markText)

                        VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                            Text(subject.name)
                                .font(.headline)
                                .lineLimit(2)

                            if let abbrev = subject.abbrev {
                                Text(abbrev)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        if let dateStr = mark.markDate {
                            let formatted = BakiDate.formatCzechDate(dateStr)
                            if !formatted.isEmpty {
                                Text(formatted)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .bakiRow()
                }
            }
        } header: {
            Text("Závěrečné známky (\(term.finalMarks.count))")
        }
    }
}
#endif
