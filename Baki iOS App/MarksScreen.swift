import SwiftUI

/// A mark together with the subject it belongs to.
struct SubjectMark: Identifiable {
    var id: String { mark.id }
    let mark: Mark
    let subject: Subject
    let averageText: String?
    let subjectNote: String?

    init(mark: Mark, in item: SubjectMarks) {
        self.mark = mark
        self.subject = item.subject
        self.averageText = item.averageText
        self.subjectNote = item.subjectNote
    }
}

/// Marks prepared for display: every subject's marks newest first, and all marks newest first.
struct MarksOverview {
    let subjects: [SubjectMarks]
    let recent: [SubjectMark]

    static let empty = MarksOverview(subjects: [])

    init(_ response: MarksResponse) {
        self.init(subjects: response.subjects.map { MarksLogic.sortedNewestFirst($0) })
    }

    private init(subjects: [SubjectMarks]) {
        self.subjects = subjects
        self.recent = MarksLogic.makeRecentMarks(from: subjects)
    }
}

extension RemoteStore where Value == MarksOverview {
    static func marks() -> RemoteStore<MarksOverview> {
        RemoteStore(cached: BakiClient.shared.cachedMarks(), placeholder: .empty, prepare: { MarksOverview($0) }) {
            try await BakiClient.shared.fetchMarks()
        }
    }
}

extension RemoteStore where Value == [PedagogicalMeasure] {
    static func measures() -> RemoteStore<[PedagogicalMeasure]> {
        RemoteStore(cached: BakiClient.shared.cachedPedagogicalMeasures(), placeholder: [], prepare: { $0 }) {
            try await BakiClient.shared.fetchPedagogicalMeasures()
        }
    }
}

/// View modes of the Známky screen. The raw values are persisted by `SavedMode`.
enum MarksMode: String, CaseIterable, Identifiable {
    case subjects = "Předměty"
    case recent = "Nejnovější"
    case measures = "Opatření"

    var id: Self { self }

    var systemImage: String {
        switch self {
        case .subjects: return "square.stack"
        case .recent: return "clock"
        case .measures: return "rosette"
        }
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
                    (item: SubjectMark(mark: mark, in: subject), date: mark.parsedDate ?? Date.distantPast)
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

    struct MeasureGroup: Identifiable {
        let id: String
        let title: String
        let items: [PedagogicalMeasure]
    }

    static func groupMeasures(_ items: [PedagogicalMeasure]) -> [MeasureGroup] {
        let sorted = items.sorted {
            let d1 = $0.parsedDate ?? .distantPast
            let d2 = $1.parsedDate ?? .distantPast
            if d1 != d2 { return d1 > d2 }
            return $0.id > $1.id
        }
        var order: [String] = []
        var grouped: [String: [PedagogicalMeasure]] = [:]
        for item in sorted {
            let key = item.schoolYear?.nonEmptyTrimmed ?? "Ostatní"
            if grouped[key] == nil {
                order.append(key)
            }
            grouped[key, default: []].append(item)
        }
        return order.map { key in
            MeasureGroup(id: key, title: key, items: grouped[key] ?? [])
        }
    }
}

extension PedagogicalMeasure {
    var displayTitle: String { typeLabel?.nonEmptyTrimmed ?? "Výchovné opatření" }
    var tint: Color { isPraise ? .green : .orange }
    var systemImage: String { isPraise ? "rosette" : "exclamationmark.triangle" }
}

#if os(iOS)
struct MarksScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var marks: RemoteStore<MarksOverview> = .marks()
    @State private var measures: RemoteStore<[PedagogicalMeasure]> = .measures()
    @State private var mode: MarksMode = SavedMode.load("marks", default: .subjects)
    @State private var selectedSubjectID: String?
    @State private var selectedMarkID: String?
    @State private var selectedMeasureID: String?
    /// The mark a tapped notification pushed.
    @State private var notifiedMarkID: String?

    private var subjects: [SubjectMarks] { marks.value.subjects }
    private var recentMarks: [SubjectMark] { marks.value.recent }
    private var groupedMeasures: [MarksLogic.MeasureGroup] { MarksLogic.groupMeasures(measures.value) }

    private var selectedSubject: SubjectMarks? {
        subjects.first { $0.id == selectedSubjectID } ?? subjects.first
    }

    private var selectedMark: SubjectMark? {
        recentMarks.first { $0.id == selectedMarkID } ?? recentMarks.first
    }

    private var selectedMeasure: PedagogicalMeasure? {
        measures.value.first { $0.id == selectedMeasureID } ?? groupedMeasures.first?.items.first
    }

    var body: some View {
        Group {
            if mode == .measures {
                measuresContent
            } else {
                marksContent
            }
        }
        .navigationTitle("Známky")
        .duoPrefersTabBarCompression()
        .onChange(of: mode) { SavedMode.save("marks", mode) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Zobrazení", selection: $mode) {
                        ForEach(MarksMode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                } label: {
                    Label("Zobrazení", systemImage: mode.systemImage)
                }
            }
        }
        .navigationDestination(item: $notifiedMarkID) { id in
            if let entry = recentMarks.first(where: { $0.id == id }) {
                MarkDetailView(entry: entry)
            }
        }
        .onChange(of: NotificationService.shared.pendingTarget, initial: true) {
            guard let id = NotificationService.shared.takePendingItem(for: .marks)?.itemID else { return }
            Task { await openNotifiedMark(id: id) }
        }
        .task { await marks.load() }
        .task(id: mode == .measures) {
            if mode == .measures { await measures.load() }
        }
        .refreshable {
            if mode == .measures {
                await measures.load()
            } else {
                await marks.load()
            }
        }
    }

    /// Shows the mark of a tapped notification, loading the marks first if it is newer than the cache.
    private func openNotifiedMark(id: String) async {
        if !recentMarks.contains(where: { $0.id == id }) {
            await marks.load()
        }
        guard let entry = recentMarks.first(where: { $0.id == id }) else { return }
        if duoSplit.isActive {
            if mode == .measures { mode = .recent }
            selectedMarkID = id
            selectedSubjectID = entry.subject.id
        } else {
            notifiedMarkID = id
        }
    }

    @ViewBuilder
    private var marksContent: some View {
        if !marks.hasLoaded && marks.isLoading {
            MarksSkeleton()
        } else if subjects.isEmpty && marks.loadFailed {
            ContentUnavailableView {
                Label("Známky se nepodařilo načíst", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("Zkusit znovu") { Task { await marks.load() } }
            }
        } else if subjects.isEmpty {
            ContentUnavailableView("Žádné známky", systemImage: "list.number")
        } else {
            splitLayout
        }
    }

    @ViewBuilder
    private var measuresContent: some View {
        if !measures.hasLoaded && measures.isLoading {
            MarksSkeleton()
        } else if measures.value.isEmpty, let error = measures.error {
            LoadErrorView(error: .from(error, context: .measures)) { await measures.load() }
        } else if measures.value.isEmpty {
            ContentUnavailableView("Žádná výchovná opatření", systemImage: "rosette")
        } else {
            splitLayout
        }
    }

    private var splitLayout: some View {
        DuoAdaptiveSplit(primaryRatio: 0.45) {
            marksList
        } secondary: {
            detailPane
        }
    }

    private var marksList: some View {
        GroupedList {
            switch mode {
            case .subjects:
                Section { subjectRows }
            case .recent:
                Section { recentRows }
            case .measures:
                measureSections
            }
        }
        .groupedList()
    }

    @ViewBuilder
    private var detailPane: some View {
        switch mode {
        case .subjects:
            if let subject = selectedSubject {
                SubjectMarksView(item: subject, isEmbeddedInSplit: true)
                    .id(subject.id)
            } else {
                ContentUnavailableView("Vyberte předmět", systemImage: "list.number")
            }
        case .recent:
            if let entry = selectedMark {
                MarkDetailView(entry: entry, isEmbeddedInSplit: true)
            } else {
                ContentUnavailableView(
                    "Vyberte známku",
                    systemImage: "list.number",
                    description: Text("Klepnutím na známku zobrazíte její podrobnosti.")
                )
            }
        case .measures:
            if let measure = selectedMeasure {
                PedagogicalMeasureDetailView(measure: measure, isEmbeddedInSplit: true)
                    .id(measure.id)
            } else {
                ContentUnavailableView(
                    "Vyberte opatření",
                    systemImage: "rosette",
                    description: Text("Klepnutím na opatření zobrazíte jeho znění.")
                )
            }
        }
    }

    private var subjectRows: some View {
        ForEach(subjects) { item in
            let hasDetails = !item.marks.isEmpty || item.subjectNote?.nonEmptyTrimmed != nil
            if duoSplit.isActive || hasDetails {
                SplitSelectableRow(
                    isSplit: duoSplit.isActive,
                    isSelected: selectedSubject?.id == item.id,
                    select: { selectedSubjectID = item.id }
                ) {
                    SubjectMarksView(item: item)
                } label: {
                    SubjectSummaryRow(item: item, showsNewMarkDot: true)
                }
            } else {
                SubjectSummaryRow(item: item, showsNewMarkDot: true)
            }
        }
    }

    private var recentRows: some View {
        ForEach(recentMarks) { entry in
            SplitSelectableRow(
                isSplit: duoSplit.isActive,
                isSelected: selectedMark?.id == entry.id,
                select: { selectedMarkID = entry.id }
            ) {
                MarkDetailView(entry: entry)
            } label: {
                MarkRow(mark: entry.mark, style: .recent(subjectName: entry.subject.displayName))
            }
        }
    }

    private var measureSections: some View {
        ForEach(groupedMeasures) { group in
            Section(group.title) {
                ForEach(group.items) { measure in
                    SplitSelectableRow(
                        isSplit: duoSplit.isActive,
                        isSelected: selectedMeasure?.id == measure.id,
                        select: { selectedMeasureID = measure.id }
                    ) {
                        PedagogicalMeasureDetailView(measure: measure)
                    } label: {
                        PedagogicalMeasureRow(measure: measure)
                    }
                }
            }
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
                        VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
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
                    .bakiRow()
                }
            }
        }
        .groupedList()
        .skeletonPulse()
    }
}

/// A subject's average, how many marks it has and its note, above its marks.
struct SubjectMarksView: View {
    let item: SubjectMarks
    var isEmbeddedInSplit: Bool = false

    var body: some View {
        let subjectNote = item.subjectNote?.nonEmptyTrimmed
        let hasAverage = item.averageText?.nonEmptyTrimmed != nil

        GroupedList {
            if isEmbeddedInSplit || hasAverage || subjectNote != nil {
                Section {
                    if isEmbeddedInSplit || hasAverage {
                        SubjectSummaryRow(item: item, title: isEmbeddedInSplit ? item.subject.fullName : "Průměr předmětu")
                    }

                    if let subjectNote {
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
                            MarkDetailView(entry: SubjectMark(mark: mark, in: item))
                        } label: {
                            MarkRow(mark: mark)
                        }
                    }
                }
            }
        }
        .groupedList()
        .duoDetailNavigationTitle(item.subject.fullName, isEmbeddedInSplit: isEmbeddedInSplit, inline: true)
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

    /// Text color on top of a grade color: black on yellow, white otherwise.
    static func foreground(for color: Color) -> Color {
        color == .yellow ? .black : .white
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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let font: Font = .title3.weight(.bold).monospacedDigit()

        if let display = text.nonEmptyTrimmed {
            let color = MarkColor.forMark(display)
            Text(display)
                .font(font)
                .foregroundStyle(MarkColor.foreground(for: color))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 44, height: 44)
                .background(color.gradient, in: shape)
        } else {
            Text("–")
                .font(font)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .background(Color.secondary.opacity(0.12), in: shape)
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

/// "Ø 1,50" in the average's grade color.
struct AverageCapsule: View {
    let average: String
    /// Liquid Glass capsule (Mac list headers) instead of a tinted fill.
    var isGlass = false

    var body: some View {
        let color = MarkColor.forAverage(average)
        let text = Text("Ø \(average)")
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)

        Group {
            if isGlass {
                text
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .glassEffect(.regular.tint(color.opacity(0.25)), in: .capsule)
            } else {
                text
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(color.opacity(0.18), in: Capsule())
            }
        }
        .accessibilityLabel("Průměr \(average)")
    }
}

/// A subject with how many marks it has and its average.
struct SubjectSummaryRow: View {
    let item: SubjectMarks
    /// Replaces the one-line subject name, e.g. "Průměr předmětu" above a subject's marks.
    var title: String? = nil
    var showsNewMarkDot = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                HStack(spacing: 6) {
                    Text(title ?? item.subject.fullName)
                        .font(.headline)
                        .lineLimit(title == nil ? 1 : nil)
                    if showsNewMarkDot && item.marks.contains(where: { $0.isNew == true }) {
                        NewMarkDot()
                    }
                }
                Text(item.marks.isEmpty ? "Bez známek" : MarksLogic.markCountText(item.marks.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if let average = item.averageText?.nonEmptyTrimmed {
                AverageCapsule(average: average)
            }
        }
        .bakiRow()
        .accessibilityElement(children: .combine)
    }
}

/// A mark with its grade badge, title, a secondary line and its date.
struct MarkRow: View {
    enum Style {
        /// Caption with the theme below (a subject's marks).
        case subject
        /// Subject with the caption below (newest marks across subjects).
        case recent(subjectName: String)
        /// Like `subject`, plus the weight next to the date and the calculated mark on the right.
        case predictor
    }

    let mark: Mark
    var style: Style = .subject

    private var caption: String? { mark.caption?.nonEmptyTrimmed }

    private var isPredictor: Bool {
        if case .predictor = style { return true }
        return false
    }

    private var footnote: String? {
        let date = mark.markDate.map { BakiDate.formatCzechDate($0) }
        let weight = isPredictor ? mark.weight.map { "Váha \($0)" } : nil
        return [date, weight].compactMap { $0 }.joined(separator: " · ").nonEmptyTrimmed
    }

    var body: some View {
        HStack(spacing: Self.isMac && !isPredictor ? 14 : 12) {
            MarkBadge(text: mark.displayText)

            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                HStack(spacing: 6) {
                    title
                    if mark.isNew == true {
                        NewMarkDot()
                    }
                }

                switch style {
                case .recent:
                    Text(caption ?? "Známka")
                        .font(.subheadline)
                        .lineLimit(1)
                case .subject, .predictor:
                    if let theme = mark.theme?.nonEmptyTrimmed, theme != caption {
                        Text(theme)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if let footnote {
                    Text(footnote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if isPredictor {
                Spacer(minLength: 4)

                if let calc = mark.calculatedMarkText?.nonEmptyTrimmed, calc != mark.displayText {
                    Text(calc)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
        }
        .modifier(MarkRowPadding(isPredictor: isPredictor))
    }

    @ViewBuilder
    private var title: some View {
        switch style {
        case .recent(let subjectName):
            Text(subjectName)
                .font(.headline)
                .lineLimit(1)
        case .subject:
            Text(caption ?? "Známka")
                .font(Self.isMac ? .body.weight(.medium) : .headline)
                .lineLimit(2)
        case .predictor:
            Text(caption ?? "Známka")
                .font(.body.weight(.medium))
                .lineLimit(1)
        }
    }

    private static var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }
}

/// Standard list row padding, or the tighter padding of the predictor's rows.
private struct MarkRowPadding: ViewModifier {
    let isPredictor: Bool

    func body(content: Content) -> some View {
        if isPredictor {
            content.padding(.vertical, 2)
        } else {
            #if os(macOS)
            content.padding(.vertical, 6)
            #else
            content.bakiRow()
            #endif
        }
    }
}

/// A praise or reprimand with its text and date.
struct PedagogicalMeasureRow: View {
    let measure: PedagogicalMeasure

    var body: some View {
        #if os(macOS)
        let iconSize: CGFloat = 36
        #else
        let iconSize: CGFloat = 40
        #endif
        let text = measure.plainText

        HStack(alignment: .top, spacing: 12) {
            Image(systemName: measure.systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(measure.tint)
                .frame(width: iconSize, height: iconSize)
                .background(measure.tint.opacity(0.16), in: Circle())

            VStack(alignment: .leading, spacing: BakiRowStyle.lineSpacing) {
                Text(measure.displayTitle)
                    .font(.headline)
                    .lineLimit(2)

                if !text.isEmpty {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let date = measure.date {
                    let formatted = BakiDate.formatCzechDate(date)
                    let semester = measure.semester?.nonEmptyTrimmed
                    Text(semester.map { "\(formatted) · \($0). pololetí" } ?? formatted)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        #if os(macOS)
        .padding(.vertical, 6)
        #else
        .bakiRow()
        #endif
    }
}

/// One mark: a large grade tile, then its details, theme and the subject's note.
struct MarkDetailView: View {
    let entry: SubjectMark
    var isEmbeddedInSplit: Bool = false

    private var mark: Mark { entry.mark }
    private var caption: String? { mark.caption?.nonEmptyTrimmed }
    private var subjectName: String { entry.subject.fullName }
    private var color: Color { MarkColor.forMark(mark.displayText) }

    var body: some View {
        #if os(macOS)
        MacDetailForm {
            Section {
                MacHero(title: caption ?? "Známka", subtitle: subjectName) {
                    MacTile(tint: color) {
                        Text(mark.displayText)
                            .font(.system(size: 48, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(MarkColor.foreground(for: color))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                }
                if mark.isNew == true {
                    Label("Nová známka", systemImage: "sparkle")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.blue)
                        .frame(maxWidth: .infinity)
                        .macPlainRow()
                }
            }

            detailSections
        }
        .navigationTitle(subjectName)
        #else
        GroupedList {
            Section {
                VStack(spacing: 12) {
                    Text(mark.displayText)
                        .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(MarkColor.foreground(for: color))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .frame(width: 88, height: 88)
                        .background(color.gradient, in: .rect(cornerRadius: 24, style: .continuous))

                    VStack(spacing: 4) {
                        Text(caption ?? "Známka")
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

            detailSections
        }
        .groupedList()
        .duoDetailNavigationTitle(subjectName, isEmbeddedInSplit: isEmbeddedInSplit)
        #endif
    }

    @ViewBuilder
    private var detailSections: some View {
        Section("Podrobnosti") {
            if let date = mark.markDate {
                LabeledContent {
                    Text(BakiDate.formatCzechDate(date))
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

            if let calc = mark.calculatedMarkText?.nonEmptyTrimmed, calc != mark.displayText {
                LabeledContent {
                    Text(calc)
                } label: {
                    Label("Vypočteno", systemImage: "function")
                }
            }

            if let average = entry.averageText?.nonEmptyTrimmed {
                LabeledContent {
                    Text("Ø \(average)")
                        .foregroundStyle(MarkColor.forAverage(average))
                        .fontWeight(.semibold)
                } label: {
                    Label("Průměr předmětu", systemImage: "chart.line.uptrend.xyaxis")
                }
            }

            if let rank = mark.classRankText?.nonEmptyTrimmed {
                LabeledContent {
                    Text(rank)
                } label: {
                    Label("Pořadí ve třídě", systemImage: "person.3")
                }
            }
        }

        if let theme = mark.theme?.nonEmptyTrimmed, theme != caption {
            Section("Téma") {
                Text(theme)
                    .textSelection(.enabled)
            }
        }

        if let note = entry.subjectNote?.nonEmptyTrimmed {
            Section("Poznámka k předmětu") {
                Text(note)
                    .textSelection(.enabled)
            }
        }
    }
}

struct PedagogicalMeasureDetailView: View {
    let measure: PedagogicalMeasure
    var isEmbeddedInSplit: Bool = false

    var body: some View {
        #if os(macOS)
        MacDetailForm {
            Section {
                MacHero(title: measure.displayTitle, subtitle: measure.date.map { BakiDate.formatCzechDate($0) }) {
                    MacTile(tint: measure.tint) {
                        Image(systemName: measure.systemImage)
                            .font(.system(size: 40, weight: .semibold))
                    }
                }
            }

            detailsSection
            textSection
        }
        .navigationTitle(measure.displayTitle)
        #else
        GroupedList {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: measure.systemImage)
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 84, height: 84)
                        .background(measure.tint.gradient, in: .rect(cornerRadius: 24, style: .continuous))

                    VStack(spacing: 4) {
                        Text(measure.displayTitle)
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        if let date = measure.date {
                            Text(BakiDate.formatCzechDate(date))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            detailsSection
            textSection
        }
        .groupedList()
        .duoDetailNavigationTitle(measure.displayTitle, isEmbeddedInSplit: isEmbeddedInSplit)
        #endif
    }

    @ViewBuilder
    private var detailsSection: some View {
        let year = measure.schoolYear?.nonEmptyTrimmed
        let semester = measure.semester?.nonEmptyTrimmed
        if measure.date != nil || year != nil || semester != nil {
            Section("Podrobnosti") {
                if let date = measure.date {
                    LabeledContent {
                        Text(BakiDate.formatCzechDate(date))
                    } label: {
                        Label("Datum", systemImage: "calendar")
                    }
                }
                if let year {
                    LabeledContent {
                        Text(year)
                    } label: {
                        Label("Školní rok", systemImage: "calendar.badge.clock")
                    }
                }
                if let semester {
                    LabeledContent {
                        Text("\(semester). pololetí")
                    } label: {
                        Label("Pololetí", systemImage: "graduationcap")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var textSection: some View {
        let text = measure.plainText
        if !text.isEmpty {
            Section("Znění") {
                Text(text)
                    .textSelection(.enabled)
            }
        }
    }
}
