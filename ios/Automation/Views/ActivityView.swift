import SwiftUI

/// The server's `log` messages since the socket connected, newest first.
struct ActivityView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(store.log.reversed()) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.text)
                        .foregroundStyle(line.isError ? .red : .primary)
                    Text(line.date, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .overlay {
                if store.log.isEmpty {
                    ContentUnavailableView("No activity yet", systemImage: "list.bullet.rectangle")
                }
            }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }
            }
        }
    }
}
