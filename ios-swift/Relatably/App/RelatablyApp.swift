import SwiftUI

@main
struct RelatablyApp: App {
    #if DEBUG
    private static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || ProcessInfo.processInfo.environment["RELATABLY_OFFLINE_TEST"] == "1"
    #endif

    init() {
        #if DEBUG
        if Self.isTesting { return }
        #endif
        // Fire-and-forget; rendering must never depend on Firebase
        // (2.1(a) history — see FirebaseBootstrap).
        FirebaseBootstrap.configureIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if Self.isTesting {
                Color.clear
            } else {
                RootView()
            }
            #else
            RootView()
            #endif
        }
    }
}
