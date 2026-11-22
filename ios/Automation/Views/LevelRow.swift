import SwiftUI

/// A titled 0-100 slider. It sends its value when the finger lifts and keeps showing that value
/// until the command has finished.
struct LevelRow: View {
    let title: String
    let systemImage: String
    /// `nil` when unknown.
    let value: Int?
    var step = 1
    var busy = false
    var describe: (Int) -> String = { $0 == 0 ? "Off" : "\($0)%" }
    let onCommit: (Int) async -> Void

    @State private var draft: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                if busy {
                    ProgressView()
                }
                Text(value == nil && draft == nil ? "–" : describe(shown))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(get: { Double(shown) }, set: { draft = $0 }),
                in: 0...100,
                step: Double(step)
            ) { editing in
                guard !editing, let draft else { return }
                Task {
                    await onCommit(Int(draft.rounded()))
                    self.draft = nil
                }
            }
            .accessibilityLabel(title)
        }
    }

    private var shown: Int {
        draft.map { Int($0.rounded()) } ?? value ?? 0
    }
}
