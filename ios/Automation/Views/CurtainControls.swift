import SwiftUI

struct CurtainControls: View {
    @Environment(HomeStore.self) private var store
    let node: Node
    @State private var confirmingLearn = false

    var body: some View {
        let curtain = node.curtain ?? Curtain()
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Curtain", systemImage: (curtain.position ?? 0) > 0 ? "curtains.open" : "curtains.closed")
                Spacer()
                if store.isBusy(.curtain(node.id, .stop)) {
                    ProgressView()
                }
                Text(curtain.position.map { "\($0)% open" } ?? "Position unknown")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let position = curtain.position {
                ProgressView(value: Double(position), total: 100)
            } else {
                Text("Press Open to re-home it.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if curtain.learning == true {
                Chip(text: "Learning travel…", color: .blue)
            } else if curtain.moving == true {
                Chip(text: "Moving…", color: .blue)
            }
            if curtain.fault == true {
                Chip(text: "Fault: check the node's USB serial \"info\"", color: .red)
            }
            if curtain.learned == false {
                Chip(text: "Travel not learned", color: .orange)
            }
        }

        HStack {
            Button("Open") { store.trigger(.curtain(node.id, .open)) }
            Button("Stop") { store.trigger(.curtain(node.id, .stop)) }
            Button("Close") { store.trigger(.curtain(node.id, .close)) }
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity)

        LevelRow(
            title: "Go to",
            systemImage: "arrow.left.and.right",
            value: curtain.position,
            step: 5,
            describe: { "\($0)% open" }
        ) { position in
            await store.send(.curtain(node.id, goTo: position))
        }
        .disabled(curtain.position == nil || curtain.learned == false)

        if store.isAdmin {
            Button("Learn travel…") { confirmingLearn = true }
                .confirmationDialog("Learn the curtain's travel?", isPresented: $confirmingLearn, titleVisibility: .visible) {
                    Button("Learn travel") { store.trigger(.curtain(node.id, .learn)) }
                } message: {
                    Text("The curtain runs fully closed, then fully open, to measure its travel.")
                }
        }
    }
}

/// A small coloured status label.
struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
    }
}
