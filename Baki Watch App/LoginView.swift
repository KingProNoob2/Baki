import SwiftUI
import WidgetKit

struct SchoolSelectScreen: View {
    @State private var selectedSchool: School?
    @State private var baseURL: String = CredentialStorage.baseURL
    @State private var showingSchoolPicker: Bool = false
    @State private var showLogin: Bool = false

    private var effectiveURL: String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("Vyberte školu")
                    .font(.headline)
                    .multilineTextAlignment(.center)

                Button {
                    showingSchoolPicker = true
                } label: {
                    if let selectedSchool {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selectedSchool.name)
                                .font(.footnote)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(selectedSchool.host)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                    } else {
                        Label("Vybrat školu", systemImage: "building.columns")
                    }
                }
                .tint(BakiPalette.blue)
                .buttonBorderShape(selectedSchool == nil ? .capsule : .roundedRectangle(radius: 14))

                TextField("Nebo zadejte URL", text: $baseURL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: baseURL) { _, newValue in
                        if let selectedSchool, newValue != selectedSchool.schoolUrl {
                            self.selectedSchool = nil
                        }
                    }

                Button("Pokračovat") {
                    if !effectiveURL.isEmpty {
                        showLogin = true
                    }
                }
                .tint(BakiPalette.blue)
                .disabled(effectiveURL.isEmpty)

                // The other way in: the iPhone app's accounts, with only the password left to
                // type. First launch tries this by itself; here it can be tried again.
                PhoneImportRows { added in
                    if added > 0 {
                        NotificationCenter.default.post(name: .bakiAccountsImported, object: nil)
                    }
                }
                .padding(.top, 6)
            }
            .padding(.horizontal)
        }
        .sheet(isPresented: $showingSchoolPicker) {
            SchoolPicker { school in
                selectedSchool = school
                baseURL = school.schoolUrl
            }
        }
        .navigationDestination(isPresented: $showLogin) {
            LoginView(schoolURL: effectiveURL)
        }
    }
}

struct LoginView: View {
    let schoolURL: String
    /// Set when signing in again to an account whose saved login stopped working.
    var expiredAccount: Account?
    @State private var username: String
    @State private var password: String = ""
    @State private var isLoggingIn: Bool = false
    @State private var errorMessage: String? = nil

    init(schoolURL: String, initialUsername: String = "", expiredAccount: Account? = nil) {
        self.schoolURL = schoolURL
        self.expiredAccount = expiredAccount
        _username = State(initialValue: initialUsername)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let expiredAccount {
                    VStack(spacing: 2) {
                        HStack(spacing: 6) {
                            AccountDot(account: expiredAccount)
                            Text(expiredAccount.title)
                                .font(.headline)
                                .lineLimit(1)
                        }
                        Text(expiredAccount.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("Pro přihlášení zadejte heslo.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 2)
                }

                TextField("Uživatelské jméno", text: $username)
                    .tint(BakiPalette.blue)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                SecureField("Heslo", text: $password)
                    .tint(BakiPalette.blue)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                if let errorMessage = errorMessage {
                    Text(errorMessage)
                        .font(.caption2)
                        .foregroundStyle(BakiPalette.red)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 2)
                }

                Button {
                    Task {
                        await login()
                    }
                } label: {
                    if isLoggingIn {
                        ProgressView()
                    } else {
                        Text("Přihlásit se")
                    }
                }
                .tint(BakiPalette.blue)
                .disabled(isLoggingIn)
            }
            .padding(.horizontal)
        }
        .screenTitle("Přihlášení")
    }

    private func login() async {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty, !password.isEmpty else {
            errorMessage = "Zadejte jméno a heslo"
            return
        }

        isLoggingIn = true
        errorMessage = nil

        do {
            try await BakiClient.shared.login(schoolURL: schoolURL, username: trimmedUser, password: password)
            WidgetCenter.shared.reloadTimelines(ofKind: "BakiTimetableWidget")
            NotificationCenter.default.post(name: .bakiDidSignIn, object: nil)
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoggingIn = false
    }
}
