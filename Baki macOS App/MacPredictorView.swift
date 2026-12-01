#if os(macOS)
import SwiftUI

/// Předvídač (Mac): subjects in the list column, the predictor for the selected one in the detail
/// column.
struct MacPredictorView: View {
    @Environment(MacDetailModel.self) private var detail
    @State private var subjects: [SubjectMarks]
    @State private var isLoading = false
    @State private var loaded: Bool
    @State private var loadFailed = false
    @State private var reloadToken = 0
    @State private var selection: String?

    init() {
        if let cached = BakiClient.shared.cachedMarks() {
            _subjects = State(initialValue: cached.subjects.filter(\.canPredict))
            _loaded = State(initialValue: true)
        } else {
            _subjects = State(initialValue: [])
            _loaded = State(initialValue: false)
        }
    }

    var body: some View {
        Group {
            if !loaded || (subjects.isEmpty && isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if subjects.isEmpty && loadFailed {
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
                    PredictorSubjectRow(item: item)
                        .padding(.vertical, 2)
                        .tag(item.id)
                }
                .macList()
            }
        }
        .macScreen(title: "Předvídač") {
            MacScreenHeader(title: "Předvídač", subtitle: "Vyberte předmět a zkuste přidat známky")
        }
        .onChange(of: selection) {
            guard let item = subjects.first(where: { $0.id == selection }) else {
                detail.reset()
                return
            }
            detail.show(id: item.id, content: AnyView(MarkPredictorView(item: item)))
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await BakiClient.shared.fetchMarks()
            guard !Task.isCancelled else { return }
            subjects = response.subjects.filter(\.canPredict)
            loadFailed = false
            loaded = true
            if let selection {
                if let existing = subjects.first(where: { $0.id == selection }) {
                    detail.show(id: existing.id, content: AnyView(MarkPredictorView(item: existing)))
                } else {
                    self.selection = nil
                }
            }
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if subjects.isEmpty { loadFailed = true }
            loaded = true
        }
    }
}
#endif
