import SwiftUI

struct RootView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch store.phase {
            case .starting: ProgressView()
            case .signedOut: SignInView()
            case .signedIn: HomeView()
            }
        }
        .task { await store.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: store.enteredBackground()
            case .active: Task { await store.becameActive() }
            default: break
            }
        }
    }
}
