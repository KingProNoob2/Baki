import SwiftUI
import WidgetKit

/// One-screen sign-in shared by iOS and macOS: school address, username and password.
struct LoginScreen: View {
    private enum Field { case username, password }

    @State private var school: School?
    @State private var showingSchoolPicker = false
    @State private var username = ""
    @State private var password = ""
    @State private var isLoggingIn = false
    @State private var errorMessage: String?
    @State private var showingSetup = false
    @FocusState private var focus: Field?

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
                    subtitle: "Přihlaste se do Bakalářů"
                ) {
                    formControls
                }
            }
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
            try await BakiClient.shared.login(schoolURL: school?.schoolUrl ?? "", username: user, password: password)
            WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
            password = ""
            withAnimation {
                showingSetup = true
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
    @AppStorage(AppTab.restoreKey) private var restoreLastTab = false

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
