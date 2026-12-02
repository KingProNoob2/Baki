#if os(macOS)
import SwiftUI

/// Předvídač (Mac): subjects in the list column, the predictor for the selected one in the detail
/// column.
struct MacPredictorView: View {
    @State private var marks: RemoteStore<MarksOverview> = .marks()
    @State private var reloadToken = 0
    @State private var selection: String?

    private var subjects: [SubjectMarks] { marks.value.predictableSubjects }

    var body: some View {
        let subjects = subjects

        Group {
            if !marks.hasLoaded || (subjects.isEmpty && marks.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if subjects.isEmpty && marks.loadFailed {
                ContentUnavailableView {
                    Label("Předvídač se nepodařilo načíst", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Zkusit znovu") { reloadToken &+= 1 }
                }
            } else if subjects.isEmpty {
                ContentUnavailableView(
                    "Předvídač není dostupný",
                    systemImage: "wand.and.sparkles",
                    description: Text("Žádný předmět teď nepodporuje předpověď průměru.")
                )
            } else {
                List(subjects, selection: $selection) { item in
                    SubjectSummaryRow(item: item)
                        .padding(.vertical, 2)
                        .tag(item.id)
                }
                .macList()
            }
        }
        .macScreen(title: "Předvídač", subtitle: "Vyberte předmět a zkuste přidat známky")
        .macDetail(selection: $selection, reloadTrigger: marks.version) { id in
            subjects.first { $0.id == id }.map { MarkPredictorView(item: $0) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await marks.load() }
    }
}
#endif
