import SwiftUI

struct RelayControls: View {
    @Environment(HomeStore.self) private var store
    let node: Node
    /// What the user just asked for, per relay number, shown until the command finishes.
    @State private var requested: [Int: Bool] = [:]

    var body: some View {
        ForEach(Array(node.relays.enumerated()), id: \.offset) { index, on in
            let number = index + 1
            let shown = requested[number] ?? on
            Toggle(isOn: Binding(get: { shown }, set: { setRelay(number, $0) })) {
                HStack {
                    Label("Relay \(number)", systemImage: shown ? "lightswitch.on" : "lightswitch.off")
                    if store.isBusy(.relay(node.id, number, .on)) {
                        ProgressView()
                    }
                }
            }
        }
        HStack {
            Button("All on") { store.trigger(.relay(node.id, 0, .on)) }
            Button("All off") { store.trigger(.relay(node.id, 0, .off)) }
            Spacer()
            if store.isBusy(.relay(node.id, 0, .on)) {
                ProgressView()
            }
        }
        .buttonStyle(.bordered)
    }

    private func setRelay(_ number: Int, _ on: Bool) {
        requested[number] = on
        Task {
            await store.send(.relay(node.id, number, on ? .on : .off))
            requested[number] = nil
        }
    }
}
