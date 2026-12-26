import SwiftUI
import UIKit

@main
struct InLevelApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var motion = MotionLevelManager()
    @StateObject private var access = LevelAccess()

    var body: some Scene {
        WindowGroup {
            Group {
#if targetEnvironment(simulator) && DEBUG
                if MotionLevelManager.screenshotScene != nil {
                    measurementView
                } else {
                    storeView
                }
#else
                storeView
#endif
            }
            .preferredColorScheme(.dark)
        }
    }

    private var storeView: some View {
        // Keep the observer alive when the purchase screen switches to the instrument.
        ZStack {
            if access.status.allowsMeasurements {
                measurementView
            } else {
                LevelPurchaseView(access: access)
            }
        }
        .task { await access.observePurchases() }
        .task(id: access.status) { await access.monitorExpiration(for: access.status) }
        .onChange(of: phase, initial: true) { _, next in
            if next == .active { access.becameActive() }
        }
    }

    private var measurementView: some View {
        ContentView()
            .environmentObject(motion)
            .onChange(of: phase, initial: true) { _, phase in
                UIApplication.shared.isIdleTimerDisabled = phase == .active
                if phase == .active { motion.start() } else { motion.stop() }
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                motion.stop()
            }
    }
}
