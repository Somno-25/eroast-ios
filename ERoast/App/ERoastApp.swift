import SwiftUI

@main
struct ERoastApp: App {
    @StateObject private var central: ERoastCentral
    @StateObject private var settings: AppSettings

    init() {
        _central = StateObject(wrappedValue: ERoastCentral.shared)
        _settings = StateObject(wrappedValue: AppSettings.shared)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(central)
                .environmentObject(settings)
        }
    }
}
