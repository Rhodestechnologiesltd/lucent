import SwiftUI

@main
struct LucentApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Logging first, so everything after it (including a crash at start-up) is recorded.
        AppLog.startSession()
        CrashCapture.install()
    }

    var body: some Scene {
        WindowGroup {
            CameraScreen()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                AppLog.setForeground(true)
                // Expiries, refunds and renewals made elsewhere apply as soon as Lucent is back.
                Task { await SubscriptionManager.shared.refresh() }
            case .background: AppLog.setForeground(false)
            default: break
            }
        }
    }
}
