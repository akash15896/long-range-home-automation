import SwiftUI

@main
struct AutomationApp: App {
    @State private var store: HomeStore = {
        #if DEBUG
        // Sample data without signing in: Xcode → Edit Scheme → Run → Arguments → `--demo`.
        if CommandLine.arguments.contains("--demo") { return .demo() }
        #endif
        return HomeStore()
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
        }
    }
}
