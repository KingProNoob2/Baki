import SwiftUI

// MARK: - Sections and colours

/// The app's colours: the system's, a shade darker so they sit quieter on the watch's black.
enum BakiPalette {
    /// How much black is mixed into each colour.
    private static let shade = 0.2

    static let lavender = Color(red: 0.66, green: 0.58, blue: 0.93).mix(with: .black, by: shade)
    static let blue = Color.blue.mix(with: .black, by: shade)
    static let red = Color.red.mix(with: .black, by: shade)
    static let green = Color.green.mix(with: .black, by: shade)
    static let orange = Color.orange.mix(with: .black, by: shade)
    static let teal = Color.teal.mix(with: .black, by: shade)
    static let yellow = Color.yellow.mix(with: .black, by: shade)
}

/// The app's four sections. A section's colour names it: its icon on home, its screen's background
/// and the card that leads its detail screens. Rows inside a screen report states with `BakiStatus`.
enum WatchSection: String, CaseIterable, Identifiable {
    case timetable
    case marks
    case messages
    case homeworks

    var id: Self { self }

    var title: String {
        switch self {
        case .timetable: return "Rozvrh"
        case .marks: return "Známky"
        case .messages: return "Komens"
        case .homeworks: return "Úkoly"
        }
    }

    var systemImage: String {
        switch self {
        case .timetable: return "calendar"
        case .marks: return "list.number"
        case .messages: return "envelope"
        case .homeworks: return "checklist"
        }
    }

    var tint: Color {
        switch self {
        case .timetable: return BakiPalette.lavender
        case .marks: return BakiPalette.blue
        case .messages: return BakiPalette.red
        case .homeworks: return BakiPalette.green
        }
    }

    var screen: WatchScreen {
        switch self {
        case .timetable: return .timetable
        case .marks: return .marks
        case .messages: return .komens
        case .homeworks: return .homework
        }
    }
}

/// What a colour reports, wherever it appears.
enum BakiStatus {
    /// Happening now, or done.
    static let now = BakiPalette.green
    /// Changed, or due soon.
    static let changed = BakiPalette.orange
    /// Needs attention: new, unread or overdue.
    static let attention = BakiPalette.red
}

enum BakiMetrics {
    static let cornerRadius: CGFloat = 12
    static let tintOpacity = 0.2
}

extension View {
    /// A section's list screen: the system title and the section's colour as a soft background.
    func sectionScreen(_ section: WatchSection) -> some View {
        screenTitle(section.title)
            .navigationBarTitleDisplayMode(.large)
            .sectionBackground(section)
    }

    /// The screen's title, in white.
    func screenTitle(_ title: String) -> some View {
        navigationTitle {
            Text(title)
                .foregroundStyle(Color.white)
        }
    }

    /// The section's colour behind a screen, for screens that set their own title.
    func sectionBackground(_ section: WatchSection) -> some View {
        containerBackground(section.tint.gradient.opacity(0.3), for: .navigation)
    }

    /// A tinted card, for the block that leads a detail screen.
    func heroCard(tint: Color) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(BakiMetrics.tintOpacity), in: BakiMetrics.cardShape)
    }

    /// A list row filled with a colour, for a row that is in a state (the current lesson);
    /// nil keeps the system's row.
    func tintedRow(_ color: Color?) -> some View {
        listRowBackground(color.map { BakiMetrics.cardShape.fill($0.opacity(BakiMetrics.tintOpacity)) })
    }

    /// A list row on a plain grey card: the timetable card on home. It stays grey; the timetable's
    /// own screens carry the section's colour.
    func greyRow() -> some View {
        listRowBackground(BakiMetrics.cardShape.fill(Color.white.opacity(0.12)))
    }
}

extension BakiMetrics {
    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}

// MARK: - Rows

/// The app's list row: a headline, up to two secondary lines, and optional leading and trailing views.
struct BakiRow<Leading: View, Trailing: View>: View {
    private let title: String
    private let subtitle: String?
    private let detail: String?
    private let subtitleColor: Color?
    private let dimmed: Bool
    private let struck: Bool
    private let leading: Leading
    private let trailing: Trailing
    private var titleLineLimit = 1
    private var attentionLabel: String?

    /// - Parameters:
    ///   - subtitleColor: A status colour for the first secondary line; nil keeps it secondary.
    ///   - dimmed: Shows the headline in the secondary colour, for rows that are over.
    ///   - struck: Strikes the headline through, for a cancelled lesson.
    init(
        _ title: String,
        subtitle: String? = nil,
        detail: String? = nil,
        subtitleColor: Color? = nil,
        dimmed: Bool = false,
        struck: Bool = false,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.subtitleColor = subtitleColor
        self.dimmed = dimmed
        self.struck = struck
        self.leading = leading()
        self.trailing = trailing()
    }

    /// Lets a long headline wrap, for a row that gives up width to a badge.
    func titleLines(_ limit: Int) -> Self {
        var row = self
        row.titleLineLimit = limit
        return row
    }

    /// Puts the red dot right after the headline, as the iPhone does for a new mark; nil shows none.
    func attention(_ label: String?) -> Self {
        var row = self
        row.attentionLabel = label
        return row
    }

    var body: some View {
        HStack(spacing: 8) {
            leading

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.headline)
                        .strikethrough(struck)
                        .foregroundStyle(dimmed ? .secondary : .primary)
                        .lineLimit(titleLineLimit)

                    if let attentionLabel {
                        AttentionDot(label: attentionLabel)
                    }
                }

                if let subtitle = subtitle?.nonBlank {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(subtitleColor ?? .secondary)
                        .lineLimit(1)
                }

                if let detail = detail?.nonBlank {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailing
        }
    }
}

extension BakiRow where Leading == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        detail: String? = nil,
        subtitleColor: Color? = nil,
        dimmed: Bool = false,
        struck: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title, subtitle: subtitle, detail: detail, subtitleColor: subtitleColor, dimmed: dimmed, struck: struck,
            leading: { EmptyView() }, trailing: trailing
        )
    }
}

extension BakiRow where Trailing == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        detail: String? = nil,
        subtitleColor: Color? = nil,
        dimmed: Bool = false,
        struck: Bool = false,
        @ViewBuilder leading: () -> Leading
    ) {
        self.init(
            title, subtitle: subtitle, detail: detail, subtitleColor: subtitleColor, dimmed: dimmed, struck: struck,
            leading: leading, trailing: { EmptyView() }
        )
    }
}

extension BakiRow where Leading == EmptyView, Trailing == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        detail: String? = nil,
        subtitleColor: Color? = nil,
        dimmed: Bool = false,
        struck: Bool = false
    ) {
        self.init(
            title, subtitle: subtitle, detail: detail, subtitleColor: subtitleColor, dimmed: dimmed, struck: struck,
            leading: { EmptyView() }, trailing: { EmptyView() }
        )
    }
}

/// The heading of a list section, in white instead of the system's grey.
struct ListHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .foregroundStyle(Color.white)
            .textCase(nil)
    }
}

/// A grade or a lesson's hour, set large in rounded type that follows the text size setting.
struct ValueText: View {
    let text: String
    var style: Font.TextStyle = .title3
    var color: Color = .primary

    var body: some View {
        Text(text)
            .font(.system(style, design: .rounded, weight: .bold))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

/// A short label on a capsule: a room, "Teď", a subject's abbreviation.
struct StatusChip: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(BakiMetrics.tintOpacity), in: Capsule())
    }
}

/// A count of things that need attention; draws nothing for zero.
struct CountBadge: View {
    let count: Int
    let label: String

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.caption2.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(minWidth: 22, minHeight: 22)
                .background(BakiStatus.attention, in: Capsule())
                .accessibilityLabel("\(count) \(label)")
        }
    }
}

/// The dot on something new or unread.
struct AttentionDot: View {
    let label: String

    var body: some View {
        Circle()
            .fill(BakiStatus.attention)
            .frame(width: 7, height: 7)
            .accessibilityLabel(label)
    }
}

/// A section's symbol on a disc in the section's colour.
struct SectionIcon: View {
    let section: WatchSection

    var body: some View {
        Image(systemName: section.systemImage)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(section.tint)
            .frame(width: 28, height: 28)
            .background(section.tint.opacity(BakiMetrics.tintOpacity), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Orange "changed lesson" line: a warning triangle and the change description.
struct ChangeLabel: View {
    let change: Change

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(change.displayDescription)
        }
        .font(.caption2)
        .foregroundStyle(BakiStatus.changed)
        .lineLimit(1)
    }
}

// MARK: - Paging

/// A page-style TabView that shows a static copy of one page until `isSettled`.
/// watchOS page TabViews don't land on a non-first selection during their first layout,
/// so callers keep the pager hidden until it has moved to the wanted page.
struct SettlingPager<ID: Hashable, Page: View>: View {
    let ids: [ID]
    @Binding var selection: ID
    let isSettled: Bool
    /// The page shown while not settled; nil shows nothing over the hidden pager.
    let placeholder: ID?
    @ViewBuilder let page: (ID) -> Page

    var body: some View {
        ZStack {
            TabView(selection: $selection) {
                ForEach(ids, id: \.self) { id in
                    page(id).tag(id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .opacity(isSettled ? 1 : 0)

            if !isSettled, let placeholder {
                page(placeholder)
            }
        }
    }
}

// MARK: - States

/// What a screen shows instead of its list: nothing to show, nothing found, or a failed load.
struct StateView: View {
    let systemImage: String
    let message: String
    var tint: Color = .secondary
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(tint)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WatchErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        StateView(systemImage: "wifi.exclamationmark", message: message, actionTitle: "Zkusit znovu", action: retry)
    }
}

struct SkeletonPulseModifier: ViewModifier {
    @State private var isPulsing = false

    func body(content: Content) -> some View {
        content
            .redacted(reason: .placeholder)
            .opacity(isPulsing ? 0.45 : 0.95)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            }
    }
}

extension View {
    func skeletonPulse() -> some View {
        modifier(SkeletonPulseModifier())
    }
}

/// A list of placeholder rows, shown while a section's first load is running.
struct SkeletonList: View {
    var rows = 4

    var body: some View {
        List {
            ForEach(0..<rows, id: \.self) { _ in
                BakiRow("Matematika", subtitle: "Čtvrtletní práce", trailing: { ValueText(text: "1") })
            }
        }
        .skeletonPulse()
        .allowsHitTesting(false)
    }
}

// MARK: - Detail screens

/// The scrolling column every detail screen is laid out in.
struct DetailScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                content()
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
    }
}

/// Subject name with its abbreviation as a chip, used at the top of detail screens.
struct SubjectTitleHeader: View {
    let title: String
    let abbrev: String?
    let tint: Color

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            if let abbrev {
                StatusChip(text: abbrev, color: tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One fact on a detail screen: what it is, and its value below.
struct InfoRow: View {
    let icon: String
    let title: String
    let subtitle: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let subtitle = subtitle?.nonBlank {
                    Text(subtitle)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A captioned block of free text ("Téma", "Poznámka", ...).
struct DetailTextSection: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(text)
                .font(.body)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
