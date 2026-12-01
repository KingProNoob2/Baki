import SwiftUI

struct SubjectMark: Identifiable, Equatable {
    var id: String { mark.id }
    let mark: Mark
    let subject: Subject
    let averageText: String?
    let subjectNote: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mark.id == rhs.mark.id && lhs.subject.id == rhs.subject.id
    }
}

enum MarksLogic {
    static func isNewer(_ a: (mark: Mark, date: Date), _ b: (mark: Mark, date: Date)) -> Bool {
        if a.date != b.date { return a.date > b.date }
        let new1 = a.mark.isNew == true
        let new2 = b.mark.isNew == true
        if new1 != new2 { return new1 }
        return a.mark.id > b.mark.id
    }

    static func sortedNewestFirst(_ item: SubjectMarks) -> SubjectMarks {
        let sorted = item.marks
            .map { (mark: $0, date: $0.parsedDate ?? .distantPast) }
            .sorted { isNewer($0, $1) }
            .map(\.mark)

        return SubjectMarks(
            marks: sorted,
            subject: item.subject,
            averageText: item.averageText,
            subjectNote: item.subjectNote,
            pointsOnly: item.pointsOnly,
            markPredictionEnabled: item.markPredictionEnabled
        )
    }

    static func makeRecentMarks(from subjects: [SubjectMarks]) -> [SubjectMark] {
        subjects
            .flatMap { subject in
                subject.marks.map { mark in
                    (
                        item: SubjectMark(
                            mark: mark,
                            subject: subject.subject,
                            averageText: subject.averageText,
                            subjectNote: subject.subjectNote
                        ),
                        date: mark.parsedDate ?? Date.distantPast
                    )
                }
            }
            .sorted { isNewer(($0.item.mark, $0.date), ($1.item.mark, $1.date)) }
            .map(\.item)
    }

    static func markCountText(_ count: Int) -> String {
        switch count {
        case 1: return "1 známka"
        case 2...4: return "\(count) známky"
        default: return "\(count) známek"
        }
    }
}

#if os(iOS)
struct MarksScreen: View {
    private enum Mode: String, CaseIterable, Identifiable {
        case subjects = "Předměty"
        case recent = "Nejnovější"

        var id: Self { self }

        var systemImage: String {
            switch self {
            case .subjects: return "square.stack"
            case .recent: return "clock"
            }
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.allowsDuoSplit) private var allowsDuoSplit

    @State private var subjects: [SubjectMarks]
    @State private var recentMarks: [SubjectMark]
    @State private var isLoading: Bool = false
    @State private var hasLoaded: Bool
    @State private var loadFailed: Bool = false
    @State private var mode: Mode = SavedMode.load("marks", default: .subjects)
    @State private var selectedSubjectID: String?
    @State private var selectedMark: SubjectMark?

    init() {
        if let cached = BakiClient.shared.cachedMarks() {
            let sorted = cached.subjects.map { MarksLogic.sortedNewestFirst($0) }
            _subjects = State(initialValue: sorted)
            _recentMarks = State(initialValue: MarksLogic.makeRecentMarks(from: sorted))
            _hasLoaded = State(initialValue: true)
        } else {
            _subjects = State(initialValue: [])
            _recentMarks = State(initialValue: [])
            _hasLoaded = State(initialValue: false)
        }
    }

    private var usesDuoSplit: Bool {
        allowsDuoSplit && DuoEnvironment.isSplitAvailable(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass
        )
    }

    private var resolvedSelectedSubject: SubjectMarks? {
        if let selectedSubjectID,
           let current = subjects.first(where: { $0.id == selectedSubjectID }) {
            return current
        }
        return subjects.first
    }

    private var resolvedSelectedMark: SubjectMark? {
        if let selectedMark,
           let current = recentMarks.first(where: { $0 == selectedMark }) {
            return current
        }
        return mode == .recent ? recentMarks.first : nil
    }

    var body: some View {
        Group {
            if !hasLoaded && isLoading {
                MarksSkeleton()
            } else if subjects.isEmpty && loadFailed {
                ContentUnavailableView {
                    Label("Známky se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { Task { await loadMarks() } }
                }
            } else if subjects.isEmpty {
                ContentUnavailableView("Žádné známky", systemImage: "list.number")
            } else {
                DuoAdaptiveSplit(primaryRatio: 0.45) {
                    marksList
                } primary: {
                    marksList
                } secondary: {
                    detailPane
                }
            }
        }
        .navigationTitle("Známky")
        .duoPrefersTabBarCompression()
        .onChange(of: mode) { SavedMode.save("marks", mode) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Zobrazení", selection: $mode) {
                        ForEach(Mode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                } label: {
                    Label("Zobrazení", systemImage: mode.systemImage)
                }
            }
        }
        .task {
            await loadMarks()
        }
        .refreshable {
            await loadMarks()
        }
    }

    private var marksList: some View {
        GroupedList {
            switch mode {
            case .subjects:
                Section {
                    subjectRows
                }
            case .recent:
                Section {
                    recentRows
                }
            }
        }
        .groupedList()
    }

    @ViewBuilder
    private var detailPane: some View {
        switch mode {
        case .subjects:
            if let subject = resolvedSelectedSubject {
                SubjectMarksView(item: subject, isEmbeddedInSplit: true)
                    .id(subject.id)
            } else {
                ContentUnavailableView("Vyberte předmět", systemImage: "list.number")
            }
        case .recent:
            if let item = resolvedSelectedMark {
                MarkDetailView(
                    mark: item.mark,
                    subject: item.subject,
                    averageText: item.averageText,
                    subjectNote: item.subjectNote,
                    isEmbeddedInSplit: true
                )
            } else {
                ContentUnavailableView(
                    "Vyberte známku",
                    systemImage: "list.number",
                    description: Text("Klepnutím na známku zobrazíte její podrobnosti.")
                )
            }
        }
    }

    private var subjectRows: some View {
        ForEach(subjects) { item in
            if usesDuoSplit {
                let isSelected = resolvedSelectedSubject?.id == item.id
                Button {
                    selectedSubjectID = item.id
                } label: {
                    subjectLabel(item)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(isSelected ? Color.accentColor.opacity(0.14) : nil)
            } else {
                let hasDetails = !item.marks.isEmpty
                    || !(item.subjectNote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if hasDetails {
                    NavigationLink {
                        SubjectMarksView(item: item)
                    } label: {
                        subjectLabel(item)
                    }
                } else {
                    subjectLabel(item)
                }
            }
        }
    }

    @ViewBuilder
    private func markLink<RowContent: View>(
        entry: SubjectMark,
        @ViewBuilder label: () -> RowContent
    ) -> some View {
        if usesDuoSplit {
            let isSelected = resolvedSelectedMark == entry
            Button {
                selectedMark = entry
            } label: {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(isSelected ? Color.accentColor.opacity(0.14) : nil)
        } else {
            NavigationLink {
                MarkDetailView(
                    mark: entry.mark,
                    subject: entry.subject,
                    averageText: entry.averageText,
                    subjectNote: entry.subjectNote
                )
            } label: {
                label()
            }
        }
    }

    private func subjectLabel(_ item: SubjectMarks) -> some View {
        let hasNewMarks = item.marks.contains { $0.isNew == true }
        let average = item.averageText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = item.subject.name.isEmpty ? item.subject.abbrev : item.subject.name

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if hasNewMarks {
                        NewMarkDot()
                    }
                }

                Text(item.marks.isEmpty ? "Bez známek" : MarksLogic.markCountText(item.marks.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if !average.isEmpty {
                Text("Ø \(average)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(MarkColor.forAverage(average))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(MarkColor.forAverage(average).opacity(0.18), in: Capsule())
                    .accessibilityLabel("Průměr \(average)")
            }
        }
        .padding(.vertical, 4)
    }

    private var recentRows: some View {
        ForEach(recentMarks) { item in
            markLink(entry: item) {
                recentRow(item)
            }
        }
    }

    private func recentRow(_ item: SubjectMark) -> some View {
        let caption = item.mark.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return HStack(spacing: 12) {
            MarkBadge(text: item.mark.displayText)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.subject.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    if item.mark.isNew == true {
                        NewMarkDot()
                    }
                }

                Text(caption.isEmpty ? "Známka" : caption)
                    .font(.subheadline)
                    .lineLimit(1)

                if let dateStr = item.mark.markDate {
                    Text(BakiDate.formatCzechDate(dateStr))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func loadMarks() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await BakiClient.shared.fetchMarks()
            guard !Task.isCancelled else { return }
            subjects = response.subjects.map { MarksLogic.sortedNewestFirst($0) }
            recentMarks = MarksLogic.makeRecentMarks(from: subjects)
            loadFailed = false
            hasLoaded = true
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if subjects.isEmpty { loadFailed = true }
            hasLoaded = true
        }
    }
}

struct MarksSkeleton: View {
    static let subjects = ["Matematika", "Český jazyk", "Anglický jazyk", "Fyzika", "Chemie"]

    var body: some View {
        GroupedList {
            Section {
                ForEach(Self.subjects, id: \.self) { subject in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(subject)
                                .font(.headline)
                            Text("5 známek")
                                .font(.subheadline)
                        }
                        Spacer()
                        Text("Ø 1.50")
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .groupedList()
        .skeletonPulse()
    }
}
#endif

enum MarkColor {
    static func forGrade(_ grade: Double) -> Color {
        switch grade {
        case ..<1.5: return .green
        case ..<2.5: return .teal
        case ..<3.5: return .yellow
        case ..<4.5: return .orange
        default: return .red
        }
    }

    static func forMark(_ text: String) -> Color {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first,
              let digit = first.wholeNumberValue, (1...5).contains(digit) else {
            return .gray
        }
        if trimmed.count == 1 {
            return forGrade(Double(digit))
        }
        if trimmed.count == 2, let suffix = trimmed.last, "-+*!".contains(suffix) {
            return forGrade(Double(digit))
        }
        return .gray
    }

    static func foreground(for color: Color) -> Color {
        [Color.yellow, .mint].contains(color) ? .black : .white
    }

    static func parseAverage(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if let direct = Double(cleaned) {
            return direct
        }
        let pattern = #"[0-9]+(\.[0-9]+)?"#
        if let match = cleaned.range(of: pattern, options: .regularExpression) {
            return Double(cleaned[match])
        }
        return nil
    }

    static func forAverage(_ text: String) -> Color {
        guard let avg = parseAverage(text) else { return .secondary }
        if text.contains("%") {
            switch avg {
            case 85...: return .green
            case 70..<85: return .teal
            case 50..<70: return .yellow
            case 35..<50: return .orange
            default: return .red
            }
        }
        return forGrade(avg)
    }
}

struct MarkBadge: View {
    let text: String
    var size: CGFloat = 44

    var body: some View {
        let display = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cornerRadius: CGFloat = size <= 38 ? 10 : 12
        let font: Font = size <= 38
            ? .headline.weight(.bold).monospacedDigit()
            : .title3.weight(.bold).monospacedDigit()

        if display.isEmpty {
            Text("–")
                .font(font)
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(Color.secondary.opacity(0.12), in: .rect(cornerRadius: cornerRadius, style: .continuous))
        } else {
            let color = MarkColor.forMark(display)
            Text(display)
                .font(font)
                .foregroundStyle(MarkColor.foreground(for: color))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: size, height: size)
                .background(color.gradient, in: .rect(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

struct NewMarkDot: View {
    var body: some View {
        Circle()
            .fill(Color.blue)
            .frame(width: 8, height: 8)
            .accessibilityLabel("Nová známka")
    }
}

#if os(iOS)
struct MarkDetailView: View {
    let mark: Mark
    let subject: Subject
    let averageText: String?
    let subjectNote: String?
    var isEmbeddedInSplit: Bool = false

    private var caption: String {
        mark.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var subjectName: String {
        let name = subject.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? subject.abbrev : name
    }

    var body: some View {
        GroupedList {
            Section {
                VStack(spacing: 12) {
                    Text(mark.displayText)
                        .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(MarkColor.foreground(for: MarkColor.forMark(mark.displayText)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(width: 88, height: 88)
                        .background(
                            MarkColor.forMark(mark.displayText).gradient,
                            in: .rect(cornerRadius: 24, style: .continuous)
                        )

                    VStack(spacing: 4) {
                        Text(caption.isEmpty ? "Známka" : caption)
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text(subjectName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if mark.isNew == true {
                        Label("Nová známka", systemImage: "sparkle")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.blue.opacity(0.15), in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            Section("Podrobnosti") {
                if let dateStr = mark.markDate {
                    LabeledContent {
                        Text(BakiDate.formatCzechDate(dateStr))
                    } label: {
                        Label("Datum", systemImage: "calendar")
                    }
                }

                if let weight = mark.weight {
                    LabeledContent {
                        Text("\(weight)")
                    } label: {
                        Label("Váha", systemImage: "scalemass")
                    }
                }

                if let calc = mark.calculatedMarkText?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !calc.isEmpty, calc != mark.displayText {
                    LabeledContent {
                        Text(calc)
                    } label: {
                        Label("Vypočteno", systemImage: "function")
                    }
                }

                if let avg = averageText?.trimmingCharacters(in: .whitespacesAndNewlines), !avg.isEmpty {
                    LabeledContent {
                        Text("Ø \(avg)")
                            .foregroundStyle(MarkColor.forAverage(avg))
                            .fontWeight(.semibold)
                    } label: {
                        Label("Průměr předmětu", systemImage: "chart.line.uptrend.xyaxis")
                    }
                }

                if let rank = mark.classRankText?.trimmingCharacters(in: .whitespacesAndNewlines), !rank.isEmpty {
                    LabeledContent {
                        Text(rank)
                    } label: {
                        Label("Pořadí ve třídě", systemImage: "person.3")
                    }
                }
            }

            if let theme = mark.theme?.trimmingCharacters(in: .whitespacesAndNewlines),
               !theme.isEmpty, theme != caption {
                Section("Téma") {
                    Text(theme)
                        .textSelection(.enabled)
                }
            }

            if let note = subjectNote?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                Section("Poznámka k předmětu") {
                    Text(note)
                        .textSelection(.enabled)
                }
            }
        }
        .groupedList()
        .duoDetailNavigationTitle(subjectName, isEmbeddedInSplit: isEmbeddedInSplit)
    }
}

struct SubjectMarksView: View {
    let item: SubjectMarks
    var isEmbeddedInSplit: Bool = false

    private var subjectName: String {
        let name = item.subject.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? item.subject.abbrev : name
    }

    private var average: String {
        item.averageText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var subjectNote: String {
        item.subjectNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var body: some View {
        GroupedList {
            if isEmbeddedInSplit || !average.isEmpty || !subjectNote.isEmpty {
                Section {
                    if isEmbeddedInSplit || !average.isEmpty {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(isEmbeddedInSplit ? subjectName : "Průměr předmětu")
                                    .font(.headline)
                                Text(item.marks.isEmpty ? "Bez známek" : MarksLogic.markCountText(item.marks.count))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if !average.isEmpty {
                                Text("Ø \(average)")
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(MarkColor.forAverage(average))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(MarkColor.forAverage(average).opacity(0.18), in: Capsule())
                                    .accessibilityLabel("Průměr \(average)")
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if !subjectNote.isEmpty {
                        Text(subjectNote)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Známky") {
                if item.marks.isEmpty {
                    Text("Bez známek")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(item.marks) { mark in
                        NavigationLink {
                            MarkDetailView(
                                mark: mark,
                                subject: item.subject,
                                averageText: item.averageText,
                                subjectNote: item.subjectNote
                            )
                        } label: {
                            SubjectMarkRow(mark: mark)
                        }
                    }
                }
            }
        }
        .groupedList()
        .duoDetailNavigationTitle(subjectName, isEmbeddedInSplit: isEmbeddedInSplit, inline: true)
    }
}

private struct SubjectMarkRow: View {
    let mark: Mark

    var body: some View {
        let caption = mark.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let theme = mark.theme?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        HStack(spacing: 12) {
            MarkBadge(text: mark.displayText)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(caption.isEmpty ? "Známka" : caption)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                    if mark.isNew == true {
                        NewMarkDot()
                    }
                }
                if !theme.isEmpty && theme != caption {
                    Text(theme)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let dateStr = mark.markDate {
                    Text(BakiDate.formatCzechDate(dateStr))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
#endif
