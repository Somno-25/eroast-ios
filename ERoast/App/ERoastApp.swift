import SwiftUI

@main
struct ERoastApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(OrientationAppDelegate.self) private var appDelegate
    #endif

    @StateObject private var central: ERoastCentral
    @StateObject private var settings: AppSettings
    @StateObject private var roasts: RoastStore
    @StateObject private var curves: CurveStore

    init() {
        _central = StateObject(wrappedValue: ERoastCentral.shared)
        _settings = StateObject(wrappedValue: AppSettings.shared)
        _roasts = StateObject(wrappedValue: RoastStore.shared)
        _curves = StateObject(wrappedValue: CurveStore.shared)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(central)
                .environmentObject(settings)
                .environmentObject(roasts)
                .environmentObject(curves)
        }
    }
}
