#if os(macOS)
import SwiftUI

/// Známky: marks grouped by subject or newest first in the list column, the selected mark in the
/// detail column.
struct MacMarksView: View {
    @State private var marks: RemoteStore<MarksOverview> = .marks()
    @State private var measures: RemoteStore<[PedagogicalMeasure]> = .measures()
    @State private var reloadToken = 0
    @State private var mode: MarksMode = SavedMode.load("marks", default: .subjects)
    @State private var selection: String?

    private var subjects: [SubjectMarks] { marks.value.subjects }

    private var subtitle: String? {
        if mode == .measures {
            return measures.value.isEmpty ? nil : "\(measures.value.count) opatření"
        }
        guard !subjects.isEmpty else { return nil }
        let total = subjects.reduce(0) { $0 + $1.marks.count }
        let new = subjects.reduce(0) { $0 + $1.marks.filter { $0.isNew == true }.count }
        let count = MarksLogic.markCountText(total)
        return new > 0 ? "\(count) · \(new) nových" : count
    }

    var body: some View {
        Group {
            if mode == .measures {
                if !measures.hasLoaded && measures.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if measures.value.isEmpty, let error = measures.error {
                    LoadErrorView(error: .from(error, context: .measures)) { reloadToken &+= 1 }
                } else if measures.value.isEmpty {
                    ContentUnavailableView("Žádná výchovná opatření", systemImage: "rosette")
                } else {
                    list
                }
            } else if !marks.hasLoaded || (subjects.isEmpty && marks.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if subjects.isEmpty && marks.loadFailed {
                ContentUnavailableView {
                    Label("Známky se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { reloadToken &+= 1 }
                }
            } else if subjects.isEmpty {
                ContentUnavailableView("Žádné známky", systemImage: "list.number")
            } else {
                list
            }
        }
        .macScreen(title: "Známky", subtitle: subtitle)
        .toolbar {
            ToolbarItem {
                Picker("Zobrazení", selection: $mode) {
                    ForEach(MarksMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .onChange(of: mode) {
            SavedMode.save("marks", mode)
            selection = nil
        }
        .macDetail(selection: $selection, reloadTrigger: [marks.version, measures.version]) { id in
            if mode == .measures {
                return measures.value.first { $0.id == id }.map { AnyView(PedagogicalMeasureDetailView(measure: $0)) }
            }
            // Every mark is in the newest-first list, whichever mode lists it.
            return marks.value.recent.first { $0.id == id }.map { AnyView(MarkDetailView(entry: $0)) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await marks.load() }
        // Measures load when their mode is shown, and again on reload while it is.
        .task(id: mode == .measures ? reloadToken : nil) {
            if mode == .measures { await measures.load() }
        }
    }

    private var list: some View {
        List(selection: $selection) {
            switch mode {
            case .subjects:
                ForEach(subjects) { item in
                    Section {
                        if item.marks.isEmpty {
                            Text("Bez známek")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                        }
                        ForEach(item.marks) { mark in
                            MarkRow(mark: mark)
                                .tag(mark.id)
                        }
                    } header: {
                        subjectHeader(item)
                    }
                }
            case .recent:
                if marks.value.recent.isEmpty {
                    ContentUnavailableView("Žádné známky", systemImage: "list.number")
                } else {
                    ForEach(marks.value.recent) { entry in
                        MarkRow(mark: entry.mark, style: .recent(subjectName: entry.subject.displayName))
                            .tag(entry.id)
                    }
                }
            case .measures:
                ForEach(MarksLogic.groupMeasures(measures.value)) { group in
                    Section(group.title) {
                        ForEach(group.items) { measure in
                            PedagogicalMeasureRow(measure: measure)
                                .tag(measure.id)
                        }
                    }
                }
            }
        }
        .macList()
    }

    private func subjectHeader(_ item: SubjectMarks) -> some View {
        HStack(spacing: 8) {
            Text(item.subject.fullName)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let average = item.averageText?.nonEmptyTrimmed {
                AverageCapsule(average: average, isGlass: true)
            }
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }
}
#endif
