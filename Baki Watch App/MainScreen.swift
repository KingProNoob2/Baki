import SwiftUI

struct RootView: View {
    enum AuthState {
        case checking
        case authenticated
        case unauthenticated
    }

    @State private var authState: AuthState = .checking

    var body: some View {
        Group {
            NavigationStack {
                switch authState {
                case .checking:
                    OverviewSkeleton()
                        .task {
                            await checkAuth()
                        }

                case .authenticated:
                    Overview()
                        .navigationDestination(for: WatchScreen.self) { $0.view }

                case .unauthenticated:
                    SchoolSelectScreen()
                }
            }
            .id(authState)
        }
        .onReceive(NotificationCenter.default.publisher(for: .bakiDidSignOut)) { _ in
            authState = .unauthenticated
        }
        .onReceive(NotificationCenter.default.publisher(for: .bakiDidSignIn)) { _ in
            authState = .authenticated
        }
    }

    private func checkAuth() async {
        guard CredentialStorage.hasValidSession else {
            authState = .unauthenticated
            return
        }

        await BakiClient.shared.ensureFreshSession()
        authState = CredentialStorage.hasValidSession ? .authenticated : .unauthenticated
    }
}

/// The watch's full screens, opened by value. A `NavigationLink` with a destination closure builds
/// its screen — which reads and decodes its cache — every time the linking view redraws; opening by
/// value builds a screen only when it is actually pushed.
enum WatchScreen: Hashable {
    case menu, marks, timetable, komens, homework

    @ViewBuilder
    var view: some View {
        switch self {
        case .menu: MainScreen()
        case .marks: MarksScreen()
        case .timetable: TimetableScreen()
        case .komens: KomensScreen()
        case .homework: HomeworkScreen()
        }
    }
}

struct MainScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showingSignOutConfirmation = false

    private let columns = [GridItem(.adaptive(minimum: 120))]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 5) {
                NavigationLink("Známky", value: WatchScreen.marks)
                    .tint(.blue)
                NavigationLink("Rozvrh", value: WatchScreen.timetable)
                    .tint(.orange)
                NavigationLink("Komens", value: WatchScreen.komens)
                    .tint(.red)
                NavigationLink("Úkoly", value: WatchScreen.homework)
                    .tint(.green)
            }
            .padding(.top, 60)

            Button(role: .destructive) {
                showingSignOutConfirmation = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                    Text("Odhlásit se")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
        }
        .bakiHeader("Menu")
        .confirmationDialog(
            "Odhlásit se?",
            isPresented: $showingSignOutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Odhlásit se", role: .destructive) {
                signOut()
            }
            Button("Zrušit", role: .cancel) {}
        }
    }

    private func signOut() {
        CredentialStorage.signOut()
        dismiss()
    }
}

#Preview {
    NavigationStack {
        MainScreen()
            .navigationDestination(for: WatchScreen.self) { $0.view }
    }
}
