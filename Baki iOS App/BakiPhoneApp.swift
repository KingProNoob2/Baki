import SwiftUI

#if os(iOS)
import UIKit

final class BakiAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        NotificationService.shared.configure()
        PushService.shared.registerForPush()
        _ = PhoneLinkManager.shared
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushService.shared.didReceiveDeviceToken(deviceToken)
    }
}
#endif

@main
struct BakiPhoneApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(BakiAppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system

    var body: some Scene {
        WindowGroup {
            Group {
                #if os(macOS)
                RootView { MacMainView() }
                    .frame(minWidth: 980, minHeight: 620)
                #else
                RootView { MainTabView() }
                    .onChange(of: scenePhase) { _, newPhase in
                        switch newPhase {
                        case .background:
                            NotificationService.shared.stopForegroundPolling()
                            NotificationService.shared.scheduleBackgroundRefresh()
                        case .inactive:
                            NotificationService.shared.stopForegroundPolling()
                        case .active:
                            NotificationService.shared.startForegroundPolling()
                            Task {
                                await PushService.shared.syncIfNeeded()
                                await NotificationService.shared.checkOnForegroundIfStale()
                            }
                        default:
                            break
                        }
                    }
                #endif
            }
            .formStyle(.grouped)
            .preferredColorScheme(appearance.colorScheme)
        }
        #if os(macOS)
        .commands { BakiCommands() }
        #endif

        #if os(macOS)
        Settings {
            MacSettingsView()
                .preferredColorScheme(appearance.colorScheme)
        }
        #endif
    }
}
