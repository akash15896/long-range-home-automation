import SwiftUI

struct DimmerControls: View {
    @Environment(HomeStore.self) private var store
    let node: Node

    var body: some View {
        let dimmer = node.dimmer ?? Dimmer()
        LevelRow(
            title: dimmer.fading == true ? "Light (fading)" : "Light",
            systemImage: "lightbulb",
            value: dimmer.level,
            busy: store.isBusy(.dimmer(node.id, .on))
        ) { level in
            await store.send(.dimmer(node.id, level: level))
        }
        if dimmer.mains == false {
            Label("No mains at the dimmer", systemImage: "bolt.slash")
                .foregroundStyle(.orange)
        }
        HStack {
            Button("On") { store.trigger(.dimmer(node.id, .on)) }
            Button("Off") { store.trigger(.dimmer(node.id, .off)) }
            Button("Next level") { store.trigger(.dimmer(node.id, .next)) }
        }
        .buttonStyle(.bordered)
    }
}
