import SwiftUI

extension MarksOverview {
    /// Subjects the server can predict an average for.
    var predictableSubjects: [SubjectMarks] { subjects.filter(\.canPredict) }
}

#if os(iOS)
/// Předvídač (iOS): pick a subject, then play with hypothetical marks for it.
struct PredictorScreen: View {
    private var duoSplit = DuoSplitState()

    @State private var marks: RemoteStore<MarksOverview> = .marks()
    @State private var selectedSubjectID: SubjectMarks.ID?

    private var subjects: [SubjectMarks] { marks.value.predictableSubjects }

    private var selectedSubject: SubjectMarks? {
        subjects.first { $0.id == selectedSubjectID } ?? subjects.first
    }

    var body: some View {
        let subjects = subjects

        Group {
            if !marks.hasLoaded || (subjects.isEmpty && marks.isLoading) {
                ProgressView()
            } else if subjects.isEmpty && marks.loadFailed {
                ContentUnavailableView {
                    Label("Předvídač se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { Task { await marks.load() } }
                }
            } else if subjects.isEmpty {
                ContentUnavailableView(
                    "Předvídač není dostupný",
                    systemImage: "wand.and.sparkles",
                    description: Text("Žádný předmět teď nepodporuje předpověď průměru.")
                )
            } else {
                DuoAdaptiveSplit(primaryRatio: 0.40) {
                    subjectsList(subjects)
                } secondary: {
                    if let selected = selectedSubject {
                        MarkPredictorView(item: selected, isEmbeddedInSplit: true)
                            .id(selected.id)
                    } else {
                        ContentUnavailableView("Vyberte předmět", systemImage: "wand.and.sparkles")
                    }
                }
            }
        }
        .navigationTitle("Předvídač")
        .task { await marks.load() }
        .refreshable { await marks.load() }
    }

    private func subjectsList(_ subjects: [SubjectMarks]) -> some View {
        GroupedList {
            Section {
                ForEach(subjects) { item in
                    SplitSelectableRow(
                        isSplit: duoSplit.isActive,
                        isSelected: selectedSubject?.id == item.id,
                        select: { selectedSubjectID = item.id }
                    ) {
                        MarkPredictorView(item: item)
                    } label: {
                        SubjectSummaryRow(item: item)
                    }
                }
            } header: {
                Text("Předmět")
            } footer: {
                Text("Vyberte předmět a zkuste přidat známky, které byste mohli dostat. Orientační vážený průměr se spočítá přímo v aplikaci.")
            }
        }
        .groupedList()
    }
}
#endif
