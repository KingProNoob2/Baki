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
                #if os(iOS)
                DuoAdaptiveSplit(primaryRatio: 0.42) {
                    compactBody
                } primary: {
                    VStack {
                        Spacer(minLength: 0)
                        header
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } secondary: {
                    ScrollView {
                        VStack(spacing: 24) {
                            formControls
                        }
                        .frame(maxWidth: 400)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 32)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                #else
                compactBody
                #endif
            }
        }
        .sheet(isPresented: $showingSchoolPicker) {
            SchoolPicker { school = $0 }
                .duoInnerSheetPlacement(.center)
        }
    }

    private var compactBody: some View {
        #if os(iOS)
        Group {
            if #available(iOS 27.1, *) {
                LoginCompactBody27_1(header: header, formControls: formControls)
            } else {
                standardCompactBody
            }
        }
        #else
        standardCompactBody
        #endif
    }

    private var standardCompactBody: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                formControls
            }
            .frame(maxWidth: 400)
            .padding(.horizontal, 24)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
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

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "graduationcap.fill")
                .font(.system(size: 38))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(Color.accentColor.gradient, in: .rect(cornerRadius: 22, style: .continuous))
            Text("Baki")
                .font(.largeTitle.bold())
            Text("Přihlaste se do Bakalářů")
                .foregroundStyle(.secondary)
        }
    }

    private var fields: some View {
        VStack(spacing: 0) {
            Button {
                showingSchoolPicker = true
            } label: {
                field(icon: "building.columns") {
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider().padding(.leading, 44)
            field(icon: "person") {
                TextField("Uživatelské jméno", text: $username)
                    .focused($focus, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                    #if os(iOS)
                    .textContentType(.username)
                    #endif
            }
            Divider().padding(.leading, 44)
            field(icon: "lock") {
                SecureField("Heslo", text: $password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { if canSubmit { Task { await login() } } }
                    #if os(iOS)
                    .textContentType(.password)
                    #endif
            }
        }
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16, style: .continuous))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .disabled(isLoggingIn)
    }

    private func field<Content: View>(icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            content()
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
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
        #if os(iOS)
        DuoAdaptiveSplit(primaryRatio: 0.42) {
            compactBody
        } primary: {
            VStack {
                Spacer(minLength: 0)
                header
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } secondary: {
            ScrollView {
                VStack(spacing: 24) {
                    setupControls
                }
                .frame(maxWidth: 400)
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        #else
        compactBody
        #endif
    }

    private var compactBody: some View {
        #if os(iOS)
        Group {
            if #available(iOS 27.1, *) {
                LoginCompactBody27_1(header: header, formControls: setupControls)
            } else {
                standardCompactBody
            }
        }
        #else
        standardCompactBody
        #endif
    }

    private var standardCompactBody: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                setupControls
            }
            .frame(maxWidth: 400)
            .padding(.horizontal, 24)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 38))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(Color.accentColor.gradient, in: .rect(cornerRadius: 22, style: .continuous))
            Text("Rychlé nastavení")
                .font(.largeTitle.bold())
            Text("Přizpůsobte si aplikaci před začátkem")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private var setupControls: some View {
        VStack(spacing: 0) {
            setupRow(icon: isDarkMode.wrappedValue ? "moon.fill" : "sun.max.fill") {
                Toggle("Tmavý režim", isOn: isDarkMode)
            }
            Divider().padding(.leading, 44)
            setupRow(icon: "arrow.uturn.backward.circle") {
                Toggle(isOn: $restoreLastTab) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pamatovat si poslední stav")
                        Text("Otevře poslední záložku a zvolené zobrazení.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 16, style: .continuous))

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

    private func setupRow<Content: View>(icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            content()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

#if os(iOS)
@available(iOS 27.1, *)
private struct LoginCompactBody27_1<Header: View, FormControls: View>: View {
    let header: Header
    let formControls: FormControls

    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    /// Tighten spacing only on iPhone Duo's compact vertical-bar poses (outer display / Split View),
    /// keeping every other iPhone 100% identical to before.
    private var isDuoVerticalBar: Bool { toolbarVerticalEdge != nil }

    var body: some View {
        ScrollView {
            VStack(spacing: isDuoVerticalBar ? 20 : 28) {
                header
                formControls
            }
            .frame(maxWidth: 400)
            .padding(.horizontal, 24)
            .padding(.vertical, isDuoVerticalBar ? 20 : 40)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
#endif
