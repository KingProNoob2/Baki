#if os(macOS)
import SwiftUI

// MARK: - Detail column plumbing

/// What the window's detail column shows. Screens in the middle column call `show` when a row is
/// selected; the shell clears it when the sidebar selection changes.
@Observable
final class MacDetailModel {
    var selectedID: String?
    var content: AnyView?
    /// Changes with every selection so the detail column starts a fresh navigation stack.
    var token = UUID()

    func show(id: String, content: some View) {
        selectedID = id
        self.content = AnyView(content)
        token = UUID()
    }

    func reset() {
        selectedID = nil
        content = nil
        token = UUID()
    }
}

extension View {
    /// Shows the list column's selected item in the detail column.
    ///
    /// `detail` builds the detail for a selected ID, or returns nil when no item has that ID. The detail
    /// follows `selection`, and is rebuilt whenever `reloadTrigger` changes (e.g. a store's `version`
    /// after a reload). When nothing is selected after a reload, or the selected item is gone, the
    /// selection moves to `selectAfterReload` (nil clears the detail).
    ///
    /// Use it instead of calling `MacDetailModel.show`/`reset` by hand:
    /// ```
    /// .macDetail(selection: $selection, reloadTrigger: store.version) { id in
    ///     items.first { $0.id == id }.map { ItemDetail(item: $0) }
    /// }
    /// ```
    func macDetail<Detail: View>(
        selection: Binding<String?>,
        reloadTrigger: some Equatable,
        selectAfterReload: String? = nil,
        detail: @escaping (String) -> Detail?
    ) -> some View {
        modifier(MacDetailSync(
            selection: selection,
            reloadTrigger: reloadTrigger,
            fallbackID: selectAfterReload,
            detail: detail
        ))
    }
}

private struct MacDetailSync<Detail: View, Trigger: Equatable>: ViewModifier {
    @Environment(MacDetailModel.self) private var model
    @Binding var selection: String?
    let reloadTrigger: Trigger
    let fallbackID: String?
    let detail: (String) -> Detail?

    func body(content: Content) -> some View {
        content
            .onChange(of: selection) { showSelection() }
            .onChange(of: reloadTrigger) {
                if let id = selection, detail(id) != nil {
                    // Rebuild the detail with the reloaded item.
                    showSelection()
                } else {
                    // Nothing or a vanished item is selected; the change above updates the detail.
                    selection = fallbackID
                }
            }
    }

    private func showSelection() {
        guard let id = selection, let view = detail(id) else {
            model.reset()
            return
        }
        model.show(id: id, content: view)
    }
}

/// The detail column: the selected item, or a placeholder.
struct MacDetailPane: View {
    let model: MacDetailModel

    var body: some View {
        Group {
            if let content = model.content {
                NavigationStack {
                    content
                }
                .id(model.token)
            } else {
                ContentUnavailableView("Vyberte položku", systemImage: "sidebar.right")
            }
        }
        // A toolbar item in this column makes the window toolbar split at the list/detail divider,
        // so spacers in the list column's toolbar centre its controls within that column only.
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

// MARK: - List column header

/// Large title, optional subtitle and a row of controls, pinned above a list.
private struct MacScreenHeader<Controls: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let controls: Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.largeTitle.bold())
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            controls
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Pins a `MacScreenHeader` with the title, subtitle and controls above a scrolling list, with
    /// the list fading softly under it. The window's own title is hidden because the header already
    /// shows it.
    func macScreen<Controls: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder controls: () -> Controls
    ) -> some View {
        // safeAreaBar keeps the header readable: the list blurs and fades under it.
        safeAreaBar(edge: .top, spacing: 0) {
            MacScreenHeader(title: title, subtitle: subtitle, controls: controls)
        }
        .navigationTitle(title)
        .toolbar(removing: .title)
    }

    func macScreen(title: String, subtitle: String? = nil) -> some View {
        macScreen(title: title, subtitle: subtitle) { EmptyView() }
    }

    /// Inset list for the list column, with a neutral (not saturated blue) selection.
    func macList() -> some View {
        listStyle(.inset)
            .tint(.gray)
    }

    /// A row that sits directly on the page: no grouped-form box and no separator.
    func macPlainRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

// MARK: - Detail column building blocks

/// Grouped form used by every detail pane: system section styling, spacing and separators.
struct MacDetailForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

/// Centered tile with a title and subtitle at the top of a detail pane.
struct MacHero<Tile: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var tile: Tile

    var body: some View {
        VStack(spacing: 12) {
            tile
            VStack(spacing: 4) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .macPlainRow()
    }
}

/// Large rounded tile with a gradient, e.g. the grade or the lesson number.
struct MacTile<Content: View>: View {
    let tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        content
            .foregroundStyle(.white)
            .frame(width: 96, height: 96)
            .background(tint.gradient, in: .rect(cornerRadius: 26, style: .continuous))
    }
}
#endif
