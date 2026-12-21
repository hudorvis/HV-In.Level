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
        Group {
            if access.status.allowsMeasurements {
                measurementView
            } else {
                LevelPurchaseView(access: access)
            }
        }
        .task { await access.refresh() }
        .task { await access.loadProducts() }
        .task { await access.observePurchases() }
        .task(id: access.status) { await access.monitorExpiration(for: access.status) }
        .task(id: phase) {
            if phase == .active, access.status != .checking { await access.refresh() }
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
