import SwiftUI

struct WatchErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
            Button("Zkusit znovu", action: retry)
                .tint(.blue)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct InfoRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption)
                    .bold()

                if let subtitle = subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct BakiHeaderModifier: ViewModifier {
    let title: String
    var blurred: Bool = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                Text(title)
                    .font(.title3)
                    .bold()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
                    .padding(.bottom, 8)
                    .background(blurred ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(.clear))
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea(edges: .top)
            ._statusBarHidden(true)
    }
}

extension View {
    func bakiHeader(_ title: String, blurred: Bool = false) -> some View {
        modifier(BakiHeaderModifier(title: title, blurred: blurred))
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

/// Orange "changed lesson" line: a warning triangle and the change description.
struct ChangeLabel: View {
    let change: Change
    var iconSize: CGFloat = 9
    var spacing: CGFloat = 3

    var body: some View {
        HStack(spacing: spacing) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: iconSize))
            Text(change.displayDescription)
                .font(.caption2)
        }
        .foregroundStyle(.orange)
        .lineLimit(1)
    }
}

/// Subject name with its abbreviation as a tinted chip, used at the top of detail screens.
struct SubjectTitleHeader: View {
    let title: String
    let abbrev: String?
    let tint: Color

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(title)
                .font(.headline)
                .bold()
                .fixedSize(horizontal: false, vertical: true)

            if let abbrev {
                Text(abbrev)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(tint.opacity(0.25))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(tint.opacity(0.5), lineWidth: 0.5)
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A divider followed by a small captioned block of free text ("Téma", "Poznámka", ...).
struct DetailTextSection: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.caption2)
                        .bold()
                        .foregroundStyle(.secondary)
                }

                Text(text)
                    .font(.body)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
