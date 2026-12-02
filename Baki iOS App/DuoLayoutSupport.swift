import SwiftUI

extension EnvironmentValues {
    /// Controls whether screens render two-pane split layouts on iPhone Duo's inner display.
    /// Set to `false` inside a parent split's secondary pane (such as `MoreScreen`) to avoid nested splits.
    @Entry var allowsDuoSplit: Bool = true
}

#if os(iOS)
/// Environment check that is `true` only on iPhone Duo's expanded inner display (or regular/regular),
/// and never `true` on any other iPhone in portrait or landscape.
struct DuoEnvironment {
    static func isInnerDisplay(
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?
    ) -> Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    static func isSplitAvailable(
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?
    ) -> Bool {
        if #available(iOS 27.1, *) {
            return isInnerDisplay(
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass
            )
        }
        return false
    }
}

/// Whether the current view shows a two-pane Duo split: on iPhone Duo's expanded inner display, unless
/// a parent split turned it off with `allowsDuoSplit`. Declare it as a property of a view
/// (`private var duoSplit = DuoSplitState()`) and read `duoSplit.isActive`.
struct DuoSplitState: DynamicProperty {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.allowsDuoSplit) private var allowsDuoSplit

    var isActive: Bool {
        allowsDuoSplit && DuoEnvironment.isSplitAvailable(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass
        )
    }
}

/// Renders a split `ArrangementView` when iPhone Duo's inner display is expanded and `allowsDuoSplit` is enabled.
/// On all non-Duo iPhones and Duo's compact outer display / Split View, `compact` is returned unchanged.
struct DuoAdaptiveSplit<Compact: View, Primary: View, Secondary: View>: View {
    var primaryRatio: CGFloat = 0.42
    @ViewBuilder let compact: () -> Compact
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary

    private var duoSplit = DuoSplitState()

    var body: some View {
        if duoSplit.isActive, #available(iOS 27.1, *) {
            ArrangementView {
                DuoSplitPane(role: .primary) {
                    primary()
                }
                .splitArrangementLayoutRatio(primaryRatio)
            } secondary: {
                DuoSplitPane(role: .secondary) {
                    secondary()
                }
            }
            .arrangementViewStyle(.split)
        } else {
            compact()
        }
    }
}

extension DuoAdaptiveSplit where Compact == Primary {
    /// For screens whose compact layout is the primary pane on its own (usually the list).
    init(
        primaryRatio: CGFloat = 0.42,
        @ViewBuilder primary: @escaping () -> Primary,
        @ViewBuilder secondary: @escaping () -> Secondary
    ) {
        self.init(primaryRatio: primaryRatio, compact: primary, primary: primary, secondary: secondary)
    }
}

@available(iOS 27.1, *)
private struct DuoSplitPane<Content: View>: View {
    enum Role {
        case primary
        case secondary
    }

    let role: Role
    @ViewBuilder let content: () -> Content

    @Environment(\.splitArrangementAxis) private var axis

    private var seamEdge: Edge.Set {
        switch (axis ?? .horizontal, role) {
        case (.horizontal, .primary): .trailing
        case (.horizontal, .secondary): .leading
        case (.vertical, .primary): .bottom
        case (.vertical, .secondary): .top
        }
    }

    var body: some View {
        content()
            .safeAreaPadding(seamEdge, 10)
    }
}

/// Positions a floating control in the bottom corner on standard iPhones identically to before,
/// and adapts its edge, spacing, and position for vertical bars and reserved regions (fold/camera) on iPhone Duo.
struct DuoFloatingOverlayModifier<FloatingContent: View>: ViewModifier {
    let isVisible: Bool
    @ViewBuilder let floatingContent: () -> FloatingContent

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isInnerDisplay: Bool {
        DuoEnvironment.isInnerDisplay(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass
        )
    }

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            DuoFloatingOverlay27_1(
                isInnerDisplay: isInnerDisplay,
                isVisible: isVisible,
                content: content,
                floatingContent: floatingContent
            )
        } else {
            content.overlay(alignment: .bottomTrailing) {
                if isVisible {
                    floatingContent().standardFloatingPadding()
                }
            }
        }
    }
}

private extension View {
    /// Where a floating button sits on every iPhone outside the Duo poses: inset from the bottom-trailing corner.
    func standardFloatingPadding() -> some View {
        padding(.trailing, 20).padding(.bottom, 12)
    }
}

@available(iOS 27.1, *)
private struct DuoFloatingOverlay27_1<BaseContent: View, FloatingContent: View>: View {
    let isInnerDisplay: Bool
    let isVisible: Bool
    let content: BaseContent
    let floatingContent: () -> FloatingContent

    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    /// Only true on iPhone Duo poses (vertical bar active or inner display expanded).
    private var isDuoContext: Bool {
        toolbarVerticalEdge != nil || isInnerDisplay
    }

    private var alignment: Alignment {
        if toolbarVerticalEdge == .leading {
            return .bottomLeading
        }
        return .bottomTrailing
    }

    var body: some View {
        content.overlay {
            if isVisible {
                if isDuoContext {
                    GeometryReader { proxy in
                        let reserved = proxy.reservedRegions(kind: .occlusion)
                            + proxy.reservedRegions(kind: .division)
                        let edgeOffset = adjustedOffsets(in: proxy.size, reserved: reserved)

                        floatingContent()
                            .padding(toolbarVerticalEdge == .leading ? .leading : .trailing, edgeOffset.horizontal)
                            .padding(.bottom, edgeOffset.bottom)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    }
                } else {
                    floatingContent()
                        .standardFloatingPadding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
        }
    }

    private func adjustedOffsets(in size: CGSize, reserved: [ReservedRegion]) -> (horizontal: CGFloat, bottom: CGFloat) {
        let baseHorizontal: CGFloat = toolbarVerticalEdge != nil ? 12 : 20
        let baseBottom: CGFloat = toolbarVerticalEdge != nil ? 10 : 12
        let buttonDiameter: CGFloat = 56
        let clearance: CGFloat = 8

        var horizontal = baseHorizontal
        var bottom = baseBottom

        let isLeading = toolbarVerticalEdge == .leading
        var buttonRect = CGRect(
            x: isLeading ? horizontal : size.width - horizontal - buttonDiameter,
            y: size.height - bottom - buttonDiameter,
            width: buttonDiameter,
            height: buttonDiameter
        )

        for region in reserved where region.frame.intersects(buttonRect) {
            let upwardShift = max(0, buttonRect.maxY - region.frame.minY + clearance)
            let inwardShift: CGFloat = isLeading
                ? max(0, region.frame.maxX - buttonRect.minX + clearance)
                : max(0, buttonRect.maxX - region.frame.minX + clearance)

            if upwardShift > 0 && upwardShift <= inwardShift {
                bottom += upwardShift
                buttonRect.origin.y -= upwardShift
            } else if inwardShift > 0 {
                horizontal += inwardShift
                buttonRect.origin.x += isLeading ? inwardShift : -inwardShift
            }
        }

        return (horizontal, bottom)
    }
}
#endif

extension View {
    #if os(iOS)
    /// Positions a floating action button in `.bottomTrailing` on standard iPhones without any change,
    /// while adapting for vertical bars and reserved regions on iPhone Duo.
    @ViewBuilder
    func duoFloatingOverlay<FloatingContent: View>(
        isVisible: Bool = true,
        @ViewBuilder content: @escaping () -> FloatingContent
    ) -> some View {
        modifier(DuoFloatingOverlayModifier(isVisible: isVisible, floatingContent: content))
    }

    /// Clips a nested horizontal pager to its safe-area layout bounds on iPhone Duo so adjacent
    /// pages never bleed underneath the vertical toolbar/tab bar or across a split divider.
    /// Leaves all non-Duo iPhones completely untouched.
    @ViewBuilder
    func duoClipHorizontalPager() -> some View {
        if #available(iOS 27.1, *) {
            modifier(DuoHorizontalPagerClipModifier27_1())
        } else {
            self
        }
    }

    /// Prefers keeping the tab bar visible on iPhone Duo's vertical bar when vertical space is constrained.
    @ViewBuilder
    func duoPrefersTabBarCompression() -> some View {
        if #available(iOS 27.1, *) {
            self.toolbarVerticalCompressionBehavior(.prefersTabBar)
        } else {
            self
        }
    }
    #endif

    /// Prefers keeping toolbar actions visible on iPhone Duo's vertical bar for task-focused screens.
    @ViewBuilder
    func duoPrefersToolbarCompression() -> some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            self.toolbarVerticalCompressionBehavior(.prefersToolbarItems)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Places a sheet along a preferred edge only when expanded on iPhone Duo's inner display.
    @ViewBuilder
    func duoInnerSheetPlacement(_ placement: DuoSheetPlacement) -> some View {
        #if os(iOS)
        modifier(DuoSheetPlacementModifier(placement: placement))
        #else
        self
        #endif
    }

    /// Applies `.navigationTitle` and display mode only when shown pushed (not embedded in a Duo split detail pane).
    @ViewBuilder
    func duoDetailNavigationTitle(_ title: String, isEmbeddedInSplit: Bool, inline: Bool = true) -> some View {
        if isEmbeddedInSplit {
            self
        } else {
            self
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(inline ? .inline : .large)
        }
    }
}

enum DuoSheetPlacement {
    case leading, center, trailing
}

/// A list row that opens its detail: in a Duo split it selects the row (highlighted) so the detail
/// shows in the secondary pane; otherwise it's a `NavigationLink` that pushes the detail.
struct SplitSelectableRow<RowLabel: View, Destination: View>: View {
    let isSplit: Bool
    let isSelected: Bool
    let select: () -> Void
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let label: () -> RowLabel

    var body: some View {
        if isSplit {
            Button(action: select) {
                label()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(isSelected ? Color.accentColor.opacity(0.14) : nil)
        } else {
            NavigationLink(destination: destination, label: label)
        }
    }
}

#if os(iOS)
private struct DuoConditionalRectClipShape: Shape {
    let isActive: Bool

    func path(in rect: CGRect) -> Path {
        Path(isActive ? rect : rect.insetBy(dx: -10_000, dy: -10_000))
    }
}

@available(iOS 27.1, *)
private struct DuoHorizontalPagerClipModifier27_1: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isDuoContext: Bool {
        toolbarVerticalEdge != nil || DuoEnvironment.isInnerDisplay(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass
        )
    }

    func body(content: Content) -> some View {
        content
            .scrollClipDisabled(false)
            .clipShape(DuoConditionalRectClipShape(isActive: isDuoContext))
    }
}

private struct DuoSheetPlacementModifier: ViewModifier {
    let placement: DuoSheetPlacement

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            let isInner = DuoEnvironment.isInnerDisplay(
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass
            )
            content.presentationPlacement(isInner ? swiftUIPlacement : .automatic)
        } else {
            content
        }
    }

    @available(iOS 27.0, *)
    private var swiftUIPlacement: PresentationPlacement {
        switch placement {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
#endif

extension ToolbarContent {
    /// Sets high visibility priority on iOS 27+ so essential toolbar controls stay out of the overflow menu longer.
    @ToolbarContentBuilder
    func duoHighVisibilityPriority() -> some ToolbarContent {
        #if os(iOS)
        if #available(iOS 27.0, *) {
            self.visibilityPriority(.high)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
