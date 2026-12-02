#if os(macOS)
import SwiftUI

/// Úkoly: pending homework first, then (optionally) finished ones; the selected task in the detail
/// column.
struct MacHomeworkView: View {
    @State private var store = HomeworkStore()
    @State private var mode: HomeworkMode = SavedMode.load("homework", default: .current)
    @State private var selection: String?
    @State private var reloadToken = 0

    private var subtitle: String? {
        guard !store.homeworks.isEmpty else { return nil }
        switch store.pending.count {
        case 0: return "Vše hotovo"
        case 1: return "1 úkol k odevzdání"
        case 2...4: return "\(store.pending.count) úkoly k odevzdání"
        default: return "\(store.pending.count) úkolů k odevzdání"
        }
    }

    var body: some View {
        Group {
            if !store.hasLoaded && store.homeworks.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.homeworks.isEmpty && store.loadFailed {
                LoadFailedView(title: "Úkoly se nepodařilo načíst") { reloadToken &+= 1 }
            } else if store.homeworks.isEmpty {
                ContentUnavailableView("Žádné úkoly", systemImage: "checklist")
            } else {
                List(selection: $selection) {
                    HomeworkSections(store: store, mode: mode) { homework in
                        HomeworkRow(homework: homework, isToggling: store.togglingIDs.contains(homework.id)) {
                            Task { await store.toggleDone(homework) }
                        }
                        .tag(homework.id)
                    }
                }
                .macList()
            }
        }
        .macScreen(title: "Úkoly", subtitle: subtitle)
        .toolbar {
            ToolbarItem {
                Picker("Zobrazení", selection: $mode) {
                    ForEach(HomeworkMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .onChange(of: mode) { SavedMode.save("homework", mode) }
        // The detail reads the task from the store, so it follows changes without being rebuilt.
        .macDetail(selection: $selection, reloadTrigger: store.version) { id in
            store.homework(id: id).map { _ in HomeworkDetailView(store: store, homeworkID: id) }
        }
        .alert("Úkol se nepodařilo změnit", isPresented: $store.toggleFailed) {
            Button("OK", role: .cancel) {}
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: reloadToken) { await store.load() }
    }
}
#endif
