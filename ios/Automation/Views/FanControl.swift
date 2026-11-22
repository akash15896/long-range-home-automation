import SwiftUI

struct FanControl: View {
    @Environment(HomeStore.self) private var store
    let node: Node
    /// A relay node turns the fan's knob with a stepper that can be re-homed; a dimmer's fan channel cannot.
    let canHome: Bool

    var body: some View {
        LevelRow(title: "Ceiling fan", systemImage: "fan", value: node.fan, busy: store.isBusy(.fan(node.id, level: 0))) { level in
            await store.send(.fan(node.id, level: level))
        }
        HStack {
            Button("Off") { store.trigger(.fan(node.id, level: 0)) }
            Button("50%") { store.trigger(.fan(node.id, level: 50)) }
            Button("Full") { store.trigger(.fan(node.id, level: 100)) }
            if canHome, store.isAdmin {
                Spacer()
                Button("Re-home") { store.trigger(.fanHome(node.id)) }
            }
        }
        .buttonStyle(.bordered)
        if node.fanHoming {
            Text("Finding the knob's OFF position first…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
