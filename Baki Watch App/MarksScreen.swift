import SwiftUI

struct MarksScreen: View {
    private enum Mode: String {
        case subjects = "Předměty"
        case recent = "Nejnovější"

        var systemImage: String {
            switch self {
            case .subjects: return "square.stack"
            case .recent: return "clock"
            }
        }
    }

    @State private var subjects: [SubjectMarks]
    @State private var recentMarks: [SubjectMark]
    @State private var isLoading: Bool = false
    @State private var loaded: Bool
    @State private var loadFailed: Bool = false
    @State private var expandedSubjects: Set<String> = []
    @AppStorage("savedMode_marks") private var storedMode: String = Mode.subjects.rawValue

    init() {
        let cached = BakiClient.shared.cachedMarks()?.subjects.map(\.sortedNewestFirst)
        _subjects = State(initialValue: cached ?? [])
        _recentMarks = State(initialValue: SubjectMark.recent(from: cached ?? []))
        _loaded = State(initialValue: cached != nil)
    }

    private var mode: Mode {
        Mode(rawValue: storedMode) ?? .subjects
    }

    var body: some View {
        Group {
            if subjects.isEmpty && (!loaded || isLoading) {
                MarksSkeleton()
            } else if subjects.isEmpty && loadFailed {
                WatchErrorView(message: "Známky se nepodařilo načíst") {
                    Task { await loadMarks() }
                }
            } else if subjects.isEmpty {
                Text("Žádné známky")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                List {
                    switch mode {
                    case .subjects:
                        ForEach(subjects) { item in
                            subjectRow(item)

                            if expandedSubjects.contains(item.id) {
                                markRows(for: item)
                            }
                        }
                    case .recent:
                        if recentMarks.isEmpty {
                            Text("Žádné známky")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Section("Nejnovější") {
                                ForEach(recentMarks) { item in
                                    NavigationLink {
                                        MarkDetailView(item: item)
                                    } label: {
                                        recentRow(item)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.top, 60)
            }
        }
        .bakiHeader("Známky")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    withAnimation {
                        storedMode = (mode == .subjects ? Mode.recent : Mode.subjects).rawValue
                    }
                } label: {
                    Image(systemName: mode == .subjects ? Mode.recent.systemImage : Mode.subjects.systemImage)
                }
                .accessibilityLabel(mode == .subjects ? "Zobrazit nejnovější známky" : "Zobrazit podle předmětů")
            }
        }
        .task {
            await loadMarks()
        }
        .refreshable {
            await loadMarks()
        }
    }

    private func subjectRow(_ item: SubjectMarks) -> some View {
        let isExpanded = expandedSubjects.contains(item.id)
        let hasNewMarks = item.marks.contains { $0.isNew == true }
        let average = item.averageText?.nonBlank

        return Button {
            withAnimation(.easeInOut(duration: 0.25)) {
                if isExpanded {
                    expandedSubjects.remove(item.id)
                } else {
                    expandedSubjects.insert(item.id)
                }
            }
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(item.subject.fullName)
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if hasNewMarks {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                                .accessibilityLabel("Nová známka")
                        }
                    }

                    HStack {
                        Text(item.marks.isEmpty ? "Bez známek" : Self.markCountText(item.marks.count))
                        Spacer(minLength: 0)
                        if let average {
                            Text("Ø \(average)")
                                .accessibilityLabel("Průměr \(average)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                if !item.marks.isEmpty {
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.gray)
                    .opacity(isExpanded ? 0.4 : 0.22)
                    .animation(.easeInOut(duration: 0.25), value: isExpanded)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(item.marks.isEmpty)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .accessibilityHint(isExpanded ? "Skryje známky" : "Zobrazí známky")
    }

    @ViewBuilder
    private func markRows(for item: SubjectMarks) -> some View {
        ForEach(item.markItems) { markItem in
            let mark = markItem.mark
            NavigationLink {
                MarkDetailView(item: markItem)
            } label: {
                markRow(mark)
            }
            .padding(.leading, 12)
            .listRowBackground(
                HStack(spacing: 4) {
                    Capsule()
                        .fill(mark.isNew == true ? Color.red : Color.gray)
                        .frame(width: 3)
                        .padding(.vertical, 6)
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.gray.opacity(0.1))
                }
                .padding(.leading, 6)
            )
        }
    }

    private static func markCountText(_ count: Int) -> String {
        switch count {
        case 1: return "1 známka"
        case 2...4: return "\(count) známky"
        default: return "\(count) známek"
        }
    }

    @ViewBuilder
    private func recentRow(_ item: SubjectMark) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(item.subject.fullName)
                        .font(.headline)
                        .lineLimit(1)
                    if item.mark.isNew == true {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Nová známka")
                    }
                }

                Text(item.mark.caption?.nonBlank ?? "Známka")
                    .font(.caption)
                    .lineLimit(1)

                if let dateStr = item.mark.markDate {
                    Text(BakiDate.formatCzechDate(dateStr))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Text(item.mark.displayText)
                .bold()
                .font(.system(size: 25))
                .foregroundStyle(item.mark.isNew == true ? .red : .primary)
        }
    }

    @ViewBuilder
    private func markRow(_ mark: Mark) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let caption = mark.caption?.nonBlank {
                    Text(caption)
                        .bold()
                        .lineLimit(1)
                }
                if let theme = mark.theme?.nonBlank {
                    Text(theme)
                        .font(.caption2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer()
            Text(mark.displayText)
                .bold()
                .font(.system(size: 25))
                .foregroundStyle(mark.isNew == true ? .red : .primary)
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
            recentMarks = SubjectMark.recent(from: subjects)
            loadFailed = false
        } catch {
            if subjects.isEmpty { loadFailed = true }
        }
    }
}

struct MarksSkeleton: View {
    var body: some View {
        List {
            ForEach(["Matematika", "Český jazyk", "Anglický jazyk", "Fyzika", "Chemie"], id: \.self) { subject in
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(subject)
                            .font(.headline)
                        HStack {
                            Text("5 známek")
                            Spacer(minLength: 0)
                            Text("Ø 1,50")
                        }
                        .font(.caption2)
                    }
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.gray.opacity(0.2))
                )
            }
        }
        .padding(.top, 60)
        .skeletonPulse()
    }
}

struct MarkCardView: View {
    let mark: Mark

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let caption = mark.caption?.nonBlank {
                    Text(caption)
                        .font(.subheadline)
                        .bold()
                        .lineLimit(1)
                        .foregroundStyle(.blue)
                } else {
                    Text("Známka")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if mark.isNew == true {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                        Text("Nová známka")
                            .font(.caption2)
                            .bold()
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    }
                }

                if let calc = mark.distinctCalculatedText {
                    Text("Vypočteno: \(calc)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Text(mark.displayText)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.blue)
                .padding(.trailing, 2)
        }
        .padding(8)
        .background(Color.blue.opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct MarkDetailView: View {
    let item: SubjectMark

    var body: some View {
        let mark = item.mark
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SubjectTitleHeader(title: item.subject.fullName, abbrev: item.subject.distinctAbbrev, tint: .blue)

                MarkCardView(mark: mark)

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    if let weight = mark.weight {
                        InfoRow(
                            icon: "scalemass.fill",
                            iconColor: .purple,
                            title: "Váha",
                            subtitle: "\(weight)"
                        )
                    }

                    if let dateStr = mark.markDate {
                        InfoRow(
                            icon: "calendar",
                            iconColor: .orange,
                            title: "Datum",
                            subtitle: BakiDate.formatCzechDate(dateStr)
                        )
                    }

                    if let average = item.averageText?.nonBlank {
                        InfoRow(
                            icon: "chart.line.uptrend.xyaxis",
                            iconColor: .green,
                            title: "Průměr předmětu",
                            subtitle: average
                        )
                    }

                    if let rank = mark.classRankText?.nonBlank {
                        InfoRow(
                            icon: "person.3.fill",
                            iconColor: .cyan,
                            title: "Pořadí ve třídě",
                            subtitle: rank
                        )
                    }
                }

                if let theme = mark.theme?.nonBlank {
                    DetailTextSection(icon: "text.book.closed.fill", title: "Téma", text: theme)
                }

                if let note = item.subjectNote?.nonBlank {
                    DetailTextSection(icon: "info.circle.fill", title: "Poznámka k předmětu", text: note)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
    }
}
