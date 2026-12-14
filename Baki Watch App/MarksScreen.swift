import SwiftUI

/// Two pages, one under the other: the newest marks, then every subject. A subject opens its own marks.
struct MarksScreen: View {
    private static let newestCount = 5

    @State private var subjects: [SubjectMarks]
    @State private var recentMarks: [SubjectMark]
    @State private var isLoading: Bool = false
    @State private var loaded: Bool
    @State private var loadFailed: Bool = false

    init() {
        let cached = BakiClient.shared.cachedMarks()?.subjects.map(\.sortedNewestFirst)
        _subjects = State(initialValue: cached ?? [])
        _recentMarks = State(initialValue: Self.newest(from: cached ?? []))
        _loaded = State(initialValue: cached != nil)
    }

    var body: some View {
        Group {
            if subjects.isEmpty && (!loaded || isLoading) {
                SkeletonList()
            } else if subjects.isEmpty && loadFailed {
                WatchErrorView(message: "Známky se nepodařilo načíst") {
                    Task { await loadMarks() }
                }
            } else if subjects.isEmpty {
                StateView(systemImage: WatchSection.marks.systemImage, message: "Žádné známky")
            } else {
                // The Digital Crown scrolls through the newest marks and on into the subjects.
                TabView {
                    if !recentMarks.isEmpty {
                        List {
                            Section {
                                ForEach(recentMarks) { item in
                                    NavigationLink {
                                        MarkDetailView(item: item)
                                    } label: {
                                        MarkRow(item: item, showsSubject: true)
                                    }
                                }
                            } header: {
                                ListHeader("Nejnovější")
                            }
                        }
                        .sectionScreen(.marks)
                    }

                    List {
                        Section {
                            ForEach(subjects) { item in
                                NavigationLink {
                                    SubjectMarksScreen(item: item)
                                } label: {
                                    subjectRow(item)
                                }
                                .disabled(item.marks.isEmpty)
                            }
                        } header: {
                            ListHeader("Předměty")
                        }
                    }
                    .sectionScreen(.marks)
                }
                .tabViewStyle(.verticalPage)
            }
        }
        .sectionScreen(.marks)
        .task {
            await loadMarks()
        }
        .refreshable {
            await loadMarks()
        }
    }

    private func subjectRow(_ item: SubjectMarks) -> some View {
        let hasNewMarks = item.marks.contains { $0.isNew == true }
        let count = item.marks.isEmpty ? "Bez známek" : Self.markCountText(item.marks.count)

        return BakiRow(
            item.subject.displayName,
            subtitle: count,
            dimmed: item.marks.isEmpty,
            trailing: {
                if let average = item.averageText?.nonBlank {
                    AverageBadge(average: average)
                }
            }
        )
        .attention(hasNewMarks ? "Nová známka" : nil)
        // A subject without an abbreviation shows its name, which may need a second line next to the badge.
        .titleLines(2)
    }

    private static func newest(from subjects: [SubjectMarks]) -> [SubjectMark] {
        Array(SubjectMark.recent(from: subjects).prefix(newestCount))
    }

    static func markCountText(_ count: Int) -> String {
        switch count {
        case 1: return "1 známka"
        case 2...4: return "\(count) známky"
        default: return "\(count) známek"
        }
    }

    private func loadMarks() async {
        isLoading = true
        defer {
            isLoading = false
            loaded = true
        }
        do {
            let response = try await BakiClient.shared.fetchMarks()
            subjects = response.subjects.map(\.sortedNewestFirst)
            recentMarks = Self.newest(from: subjects)
            loadFailed = false
        } catch {
            if subjects.isEmpty { loadFailed = true }
        }
    }
}

/// One mark in a list: what it was for, and the grade on the right, in red when the mark is new.
/// In a list across subjects the subject leads instead.
struct MarkRow: View {
    let item: SubjectMark
    var showsSubject = false

    var body: some View {
        let mark = item.mark
        let isNew = mark.isNew == true
        let caption = mark.caption?.nonBlank ?? "Známka"
        let date = mark.markDate.map { BakiDate.formatCzechDate($0) }
        let weight = mark.weight.map { "Váha \($0)" }

        BakiRow(
            showsSubject ? item.subject.displayName : caption,
            subtitle: showsSubject ? caption : [weight, date].compactMap { $0 }.joined(separator: " · "),
            trailing: {
                ValueText(text: mark.displayText, color: isNew ? BakiStatus.attention : .primary)
                    .accessibilityLabel(isNew ? "\(mark.displayText), nová známka" : mark.displayText)
            }
        )
    }
}

/// The colour of a grade or an average, as on the iPhone: green for the best through red for the worst.
enum MarkColor {
    static func forGrade(_ grade: Double) -> Color {
        switch grade {
        case ..<1.5: return BakiPalette.green
        case ..<2.5: return BakiPalette.teal
        case ..<3.5: return BakiPalette.yellow
        case ..<4.5: return BakiPalette.orange
        default: return BakiPalette.red
        }
    }

    /// An average is a grade ("1,50") or, at some schools, a percentage ("87 %").
    static func forAverage(_ text: String) -> Color {
        guard let average = parseAverage(text) else { return .secondary }
        guard text.contains("%") else { return forGrade(average) }
        switch average {
        case 85...: return BakiPalette.green
        case 70..<85: return BakiPalette.teal
        case 50..<70: return BakiPalette.yellow
        case 35..<50: return BakiPalette.orange
        default: return BakiPalette.red
        }
    }

    private static func parseAverage(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if let direct = Double(cleaned) {
            return direct
        }
        if let match = cleaned.range(of: #"[0-9]+(\.[0-9]+)?"#, options: .regularExpression) {
            return Double(cleaned[match])
        }
        return nil
    }
}

/// "Ø 1,50" on a capsule tinted with the average's grade colour, as on the iPhone.
struct AverageBadge: View {
    let average: String

    var body: some View {
        let color = MarkColor.forAverage(average)

        Text("Ø \(average)")
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .accessibilityLabel("Průměr \(average)")
    }
}

/// Every mark of one subject, under its average.
struct SubjectMarksScreen: View {
    let item: SubjectMarks

    var body: some View {
        List {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.subject.fullName)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.marks.isEmpty ? "Bez známek" : MarksScreen.markCountText(item.marks.count))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let average = item.averageText?.nonBlank {
                    AverageBadge(average: average)
                }
            }
            .accessibilityElement(children: .combine)

            ForEach(item.markItems) { markItem in
                NavigationLink {
                    MarkDetailView(item: markItem)
                } label: {
                    MarkRow(item: markItem)
                }
            }

            if let note = item.subjectNote?.nonBlank {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
        }
        .screenTitle(item.subject.displayName)
        .sectionBackground(.marks)
    }
}

struct MarkDetailView: View {
    let item: SubjectMark

    private var tint: Color { WatchSection.marks.tint }

    var body: some View {
        let mark = item.mark
        let isNew = mark.isNew == true

        DetailScroll {
            SubjectTitleHeader(title: item.subject.fullName, abbrev: item.subject.distinctAbbrev, tint: tint)

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(mark.caption?.nonBlank ?? "Známka")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)

                    if isNew {
                        HStack(spacing: 4) {
                            AttentionDot(label: "Nová")
                            Text("Nová známka")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(BakiStatus.attention)
                        }
                        .accessibilityElement(children: .combine)
                    }

                    if let calculated = mark.distinctCalculatedText {
                        Text("Vypočteno: \(calculated)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                ValueText(text: mark.displayText, style: .title, color: tint)
            }
            .heroCard(tint: tint)

            VStack(alignment: .leading, spacing: 8) {
                if let weight = mark.weight {
                    InfoRow(icon: "scalemass", title: "Váha", subtitle: "\(weight)")
                }

                if let dateStr = mark.markDate {
                    InfoRow(icon: "calendar", title: "Datum", subtitle: BakiDate.formatCzechDate(dateStr))
                }

                if let average = item.averageText?.nonBlank {
                    InfoRow(icon: "chart.line.uptrend.xyaxis", title: "Průměr předmětu", subtitle: average)
                }

                if let rank = mark.classRankText?.nonBlank {
                    InfoRow(icon: "person.3", title: "Pořadí ve třídě", subtitle: rank)
                }
            }

            if let theme = mark.theme?.nonBlank {
                DetailTextSection(icon: "text.book.closed", title: "Téma", text: theme)
            }

            if let note = item.subjectNote?.nonBlank {
                DetailTextSection(icon: "info.circle", title: "Poznámka k předmětu", text: note)
            }
        }
        .sectionBackground(.marks)
    }
}
