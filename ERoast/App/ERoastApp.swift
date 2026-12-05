import SwiftUI

@main
struct ERoastApp: App {
    @StateObject private var central: ERoastCentral

    init() {
        _central = StateObject(wrappedValue: ERoastCentral.shared)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(central)
        }
    }
}
