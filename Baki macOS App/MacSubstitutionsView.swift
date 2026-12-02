#if os(macOS)
import SwiftUI

/// Suplování: two weeks of timetable changes by day in the list column, the selected change in the
/// detail column.
struct MacSubstitutionsView: View {
    @State private var fromDate = SubstitutionsLogic.today
    @State private var substitutions: RemoteStore<SubstitutionsResponse?> = .substitutions(from: SubstitutionsLogic.today)
    @State private var reloadToken = 0
    @State private var selection: String?

    private var changes: [SubstitutionChange] {
        substitutions.value?.changes ?? []
    }

    private var periodSubtitle: String {
        SubstitutionsLogic.periodLabel(from: fromDate, response: substitutions.value)
    }

    var body: some View {
        Group {
            if !substitutions.hasLoaded || (substitutions.value == nil && substitutions.isLoading) {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if substitutions.value == nil, let error = substitutions.error {
                LoadErrorView(error: .from(error, context: .substitutions)) { reloadToken &+= 1 }
            } else if changes.isEmpty {
                ContentUnavailableView(
                    "Žádné změny v rozvrhu",
                    systemImage: "checkmark.circle",
                    description: Text("Pro období \(periodSubtitle) není evidováno žádné suplování.")
                )
            } else {
                List(selection: $selection) {
                    ForEach(SubstitutionsLogic.groupByDay(changes)) { group in
                        Section(group.title) {
                            ForEach(group.items) { change in
                                SubstitutionRow(change: change)
                                    .tag(change.id)
                            }
                        }
                    }
                }
                .macList()
            }
        }
        .macScreen(
            title: "Suplování",
            subtitle: changes.isEmpty ? periodSubtitle : "\(periodSubtitle) · \(changes.count) změn"
        ) {
            if !Calendar.current.isDateInToday(fromDate) {
                Button("Dnes", systemImage: "arrow.uturn.backward") {
                    fromDate = SubstitutionsLogic.today
                }
                .buttonStyle(.glass)
                .controlSize(.regular)
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Předchozí období", systemImage: "chevron.left") {
                    fromDate = SubstitutionsLogic.period(-1, from: fromDate)
                }
                Button("Další období", systemImage: "chevron.right") {
                    fromDate = SubstitutionsLogic.period(1, from: fromDate)
                }
            }
        }
        .onChange(of: fromDate) {
            selection = nil
            substitutions = .substitutions(from: fromDate)
        }
        .macDetail(selection: $selection, reloadTrigger: substitutions.version) { id in
            changes.first { $0.id == id }.map { SubstitutionDetailView(change: $0) }
        }
        .focusedSceneValue(\.refreshAction, RefreshAction { reloadToken &+= 1 })
        .task(id: "\(reloadToken)-\(BakiDate.string(from: fromDate))") { await substitutions.load() }
    }
}
#endif
