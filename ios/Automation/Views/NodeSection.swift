import SwiftUI

/// One node as a list section: header with its name (or ID) and signal, then the controls for its kind.
struct NodeSection: View {
    let node: Node
    /// False while the ESP32 master is offline.
    let enabled: Bool
    /// Opens the rename alert. `nil` for members.
    var rename: (() -> Void)?

    var body: some View {
        Section {
            Group {
                switch node.kind {
                case .relay:
                    RelayControls(node: node)
                    if node.fan != nil {
                        FanControl(node: node, canHome: true)
                    }
                case .curtain:
                    CurtainControls(node: node)
                case .dimmer:
                    // Channel 1 is the light, channel 2 the fan.
                    DimmerControls(node: node)
                    if node.fan != nil {
                        FanControl(node: node, canHome: false)
                    }
                }
            }
            .disabled(!enabled)
        } header: {
            HStack {
                Text(node.title)
                if node.name != nil {
                    Text(node.id)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if !node.reachable {
                    Text("Not answering")
                        .foregroundStyle(.red)
                } else if let rssi = node.rssi {
                    Text("\(rssi) dBm")
                }
                // Names are stored on the server, so renaming works while the master is offline.
                if let rename {
                    Button("Rename \(node.title)", systemImage: "pencil", action: rename)
                        .labelStyle(.iconOnly)
                }
            }
            .textCase(nil)
        }
    }
}
