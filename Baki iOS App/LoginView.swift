import SwiftUI
import WidgetKit

/// One-screen sign-in shared by iOS and macOS: school address, username and password.
struct LoginScreen: View {
    private enum Field { case username, password }

    /// An account whose saved login stopped working: its school and username are filled in.
    let prefill: Account?
    /// Shows a Cancel button.
    let onCancel: (() -> Void)?
    /// Called with the signed-in account instead of opening it, e.g. when adding another account.
    let onSignedIn: ((Account) -> Void)?

    @State private var school: School?
    @State private var showingSchoolPicker = false
    @State private var username: String
    @State private var password = ""
    @State private var isLoggingIn = false
    @State private var errorMessage: String?
    @State private var showingSetup = false
    @FocusState private var focus: Field?

    init(prefill: Account? = nil, onCancel: (() -> Void)? = nil, onSignedIn: ((Account) -> Void)? = nil) {
        self.prefill = prefill
        self.onCancel = onCancel
        self.onSignedIn = onSignedIn
        _school = State(initialValue: prefill.map {
            School(id: $0.baseURL, name: $0.schoolName ?? $0.schoolHost, schoolUrl: $0.baseURL)
        })
        _username = State(initialValue: prefill?.username ?? "")
    }

    private var subtitle: String {
        if let prefill {
            return "Přihlášení k účtu \(prefill.title) vypršelo. Zadejte heslo znovu."
        }
        return onSignedIn == nil ? "Přihlaste se do Bakalářů" : "Přidejte další účet Bakalářů"
    }

    private var canSubmit: Bool {
        school != nil
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var body: some View {
        Group {
            if showingSetup {
                LoginSetupView(onContinue: finishSignIn)
                    .transition(.opacity)
            } else {
                OnboardingScaffold(
                    systemImage: "graduationcap.fill",
                    title: "Baki",
                    subtitle: subtitle
                ) {
                    formControls
                }
            }
        }
        .toolbar {
            if let onCancel, !showingSetup {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zrušit", action: onCancel)
                }
            }
        }
        .onAppear {
            if prefill != nil { focus = .password }
        }
        .sheet(isPresented: $showingSchoolPicker) {
            SchoolPicker { school = $0 }
                .duoInnerSheetPlacement(.center)
        }
    }

    @ViewBuilder
    private var formControls: some View {
        fields
        if let errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
        }
        Button {
            Task { await login() }
        } label: {
            Group {
                if isLoggingIn {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Přihlásit se").fontWeight(.semibold)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!canSubmit || isLoggingIn)

        Text("Neoficiální aplikace pro Bakaláře. Přihlašovací údaje zůstávají v klíčence tohoto zařízení.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    private var fields: some View {
        OnboardingCard {
            Button {
                showingSchoolPicker = true
            } label: {
                OnboardingRow(icon: "building.columns") {
                    if let school {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(school.name)
                                .lineLimit(1)
                            Text(school.host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Vyberte školu")
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(height: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            OnboardingRow(icon: "person") {
                TextField("Uživatelské jméno", text: $username)
                    .focused($focus, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                    #if os(iOS)
                    .textContentType(.username)
                    #endif
            }
            .frame(height: 52)

            OnboardingRow(icon: "lock") {
                SecureField("Heslo", text: $password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { if canSubmit { Task { await login() } } }
                    #if os(iOS)
                    .textContentType(.password)
                    #endif
            }
            .frame(height: 52)
        }
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        .disabled(isLoggingIn)
    }

    private func login() async {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLoggingIn, canSubmit else { return }

        isLoggingIn = true
        errorMessage = nil
        focus = nil

        do {
            let account = try await BakiClient.login(schoolURL: school?.schoolUrl ?? "", username: user, password: password)
            WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
            password = ""
            if let onSignedIn {
                onSignedIn(account)
            } else {
                AccountStore.setActive(account.id)
                // The quick setup is for the very first account only.
                if prefill == nil && AccountStore.accounts.count == 1 {
                    withAnimation {
                        showingSetup = true
                    }
                } else {
                    finishSignIn()
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoggingIn = false
    }

    private func finishSignIn() {
        NotificationCenter.default.post(name: .bakiDidSignIn, object: nil)
    }
}

private struct LoginSetupView: View {
    let onContinue: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    @AppStorage(AccountDefaults.scoped(AppTab.restoreKey)) private var restoreLastTab = false

    private var isDarkMode: Binding<Bool> {
        Binding(
            get: { appearance == .dark || (appearance == .system && colorScheme == .dark) },
            set: { appearance = $0 ? .dark : .light }
        )
    }

    var body: some View {
        OnboardingScaffold(
            systemImage: "slider.horizontal.3",
            title: "Rychlé nastavení",
            subtitle: "Přizpůsobte si aplikaci před začátkem"
        ) {
            OnboardingCard {
                OnboardingRow(icon: isDarkMode.wrappedValue ? "moon.fill" : "sun.max.fill") {
                    Toggle("Tmavý režim", isOn: isDarkMode)
                }
                .padding(.vertical, 12)

                OnboardingRow(icon: "arrow.uturn.backward.circle") {
                    Toggle(isOn: $restoreLastTab) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pamatovat si poslední stav")
                            Text("Otevře poslední záložku a zvolené zobrazení.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 12)
            }

            Button(action: onContinue) {
                Text("Pokračovat")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Text("Všechna nastavení můžete kdykoli změnit v Nastavení.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Account picker

/// Shown at launch when there are several accounts and none is set to open by itself: big avatars
/// in a grid, like the profile picker in Apple's TV app.
struct AccountPickerScreen: View {
    let onSelect: (String) -> Void
    let onAdd: () -> Void

    @State private var accounts = AccountList.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 36) {
                VStack(spacing: 6) {
                    Text("Kdo se přihlašuje?")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                    Text("Vyberte účet, který chcete otevřít.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                CenteredFlowLayout(itemWidth: 136, spacing: 16, rowSpacing: 28) {
                    ForEach(accounts.accounts) { account in
                        Button {
                            onSelect(account.id)
                        } label: {
                            accountTile(account)
                        }
                        .buttonStyle(AvatarTileButtonStyle())
                    }

                    Button(action: onAdd) {
                        addTile
                    }
                    .buttonStyle(AvatarTileButtonStyle())
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.vertical, 48)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { length, _ in length }
        }
        .scrollBounceBehavior(.basedOnSize)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    private func accountTile(_ account: Account) -> some View {
        let isDefault = accounts.launchMode == .defaultAccount && account.id == accounts.defaultID
        return VStack(spacing: 10) {
            AccountAvatar(account: account, size: 96, showsRing: true)
                .padding(AccountAvatar.ringOutset(for: 96))
                .overlay(alignment: .bottomTrailing) {
                    if account.needsSignIn {
                        badge("exclamationmark", tint: .orange)
                    } else if isDefault {
                        badge("star.fill", tint: .yellow)
                    }
                }
            VStack(spacing: 2) {
                Text(account.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(account.needsSignIn ? "Přihlaste se znovu" : account.schoolName ?? account.schoolHost)
                    .font(.caption)
                    .foregroundStyle(account.needsSignIn ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityHint(isDefault ? "Výchozí účet" : "")
    }

    private var addTile: some View {
        VStack(spacing: 10) {
            Circle()
                .fill(.quaternary)
                .frame(width: 96, height: 96)
                .overlay {
                    Image(systemName: "plus")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(AccountAvatar.ringOutset(for: 96))
            Text("Přidat účet")
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func badge(_ systemImage: String, tint: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(tint, in: .circle)
            .overlay(Circle().strokeBorder(.background, lineWidth: 3))
    }
}

/// Equal-width items in rows that wrap, each row centered, so a last row with fewer items doesn't
/// hang to the left.
private struct CenteredFlowLayout: Layout {
    var itemWidth: CGFloat
    var spacing: CGFloat
    var rowSpacing: CGFloat

    private func rows(for width: CGFloat?, count: Int) -> [Range<Int>] {
        let available = width ?? (itemWidth * CGFloat(count) + spacing * CGFloat(max(count - 1, 0)))
        let perRow = max(1, Int((available + spacing) / (itemWidth + spacing)))
        return stride(from: 0, to: count, by: perRow).map { $0..<min($0 + perRow, count) }
    }

    private func rowHeight(_ row: Range<Int>, _ subviews: Subviews) -> CGFloat {
        row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: itemWidth, height: nil)).height }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(for: proposal.width, count: subviews.count)
        let height = rows.map { rowHeight($0, subviews) }.reduce(0, +) + rowSpacing * CGFloat(max(rows.count - 1, 0))
        let widest = rows.map { CGFloat($0.count) * itemWidth + CGFloat($0.count - 1) * spacing }.max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(for: bounds.width, count: subviews.count) {
            let rowWidth = CGFloat(row.count) * itemWidth + CGFloat(row.count - 1) * spacing
            var x = bounds.midX - rowWidth / 2
            for index in row {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: itemWidth, height: nil))
                x += itemWidth + spacing
            }
            y += rowHeight(row, subviews) + rowSpacing
        }
    }
}

/// Shrinks a picker tile a little while it is pressed.
private struct AvatarTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

// MARK: - Onboarding layout

/// Layout of the sign-in and setup pages: an icon, title and subtitle above a column of controls.
/// On iPhone Duo's inner display the header and the controls sit side by side.
private struct OnboardingScaffold<Controls: View>: View {
    let systemImage: String
    let title: String
    let subtitle: String
    @ViewBuilder let controls: Controls

    var body: some View {
        #if os(iOS)
        DuoAdaptiveSplit(primaryRatio: 0.42) {
            if #available(iOS 27.1, *) {
                VerticalBarReader { isVerticalBar in
                    // Tighter on iPhone Duo's compact vertical-bar poses only.
                    stacked(spacing: isVerticalBar ? 20 : 28, verticalPadding: isVerticalBar ? 20 : 40)
                }
            } else {
                stacked(spacing: 28, verticalPadding: 40)
            }
        } primary: {
            VStack {
                Spacer(minLength: 0)
                header
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } secondary: {
            scrollingColumn(spacing: 24, verticalPadding: 32) {
                controls
            }
        }
        #else
        stacked(spacing: 28, verticalPadding: 40)
        #endif
    }

    private func stacked(spacing: CGFloat, verticalPadding: CGFloat) -> some View {
        scrollingColumn(spacing: spacing, verticalPadding: verticalPadding) {
            header
            controls
        }
    }

    private func scrollingColumn<Content: View>(
        spacing: CGFloat,
        verticalPadding: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ScrollView {
            VStack(spacing: spacing) {
                content()
            }
            .frame(maxWidth: 400)
            .padding(.horizontal, 24)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 38))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(Color.accentColor.gradient, in: .rect(cornerRadius: 22, style: .continuous))
            Text(title)
                .font(.largeTitle.bold())
            Text(subtitle)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }
}

/// Rounded card of rows separated by inset dividers.
private struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        Divider().padding(.leading, 44)
                    }
                    row
                }
            }
        }
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16, style: .continuous))
    }
}

/// A card row: an icon, then the content.
private struct OnboardingRow<Content: View>: View {
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            content
        }
        .padding(.horizontal, 16)
    }
}

#if os(iOS)
/// Tells its content whether iPhone Duo's vertical toolbar is showing.
@available(iOS 27.1, *)
private struct VerticalBarReader<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content

    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    var body: some View {
        content(toolbarVerticalEdge != nil)
    }
}
#endif
