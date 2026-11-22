import Foundation

/// Everything the server knows about the house: `GET /api/v1/state` and the `state` messages on `/ws/ui`.
nonisolated struct HomeState: Decodable, Equatable, Sendable {
    var masterOnline: Bool
    /// The ESP32 master's test LED. `nil` until the master reports it.
    var led: Bool?
    var nodes: [Node]

    /// Shows a command's result at once. The live socket sends the server's full state right after.
    mutating func apply(_ result: CommandResult) {
        guard result.ok == true, let id = result.node,
              let index = nodes.firstIndex(where: { $0.id == id })
        else { return }
        nodes[index].apply(result)
    }
}

/// One LoRa node. A curtain node has `curtain`, a dimmer node has `dimmer` (its `fan` is the dimmer's
/// channel 2), and anything else is a relay node (4 relays, optional fan regulator).
nonisolated struct Node: Decodable, Equatable, Identifiable, Sendable {
    enum Kind: Sendable { case relay, curtain, dimmer }

    /// 1-4 hex digits, e.g. `E26D`.
    let id: String
    /// The name an admin gave the node (`PUT /api/v1/nodes/{id}/name`), `nil` when it has none.
    var name: String?
    var reachable: Bool
    var rssi: Int?
    var snr: Double?
    var relays: [Bool]
    /// Fan level 0-100, `nil` when the node has no fan.
    var fan: Int?
    var fanHoming: Bool
    var curtain: Curtain?
    var dimmer: Dimmer?

    var kind: Kind {
        if curtain != nil { return .curtain }
        if dimmer != nil { return .dimmer }
        return .relay
    }

    /// What the app calls the node: its name, or its kind and ID (`Curtain E26D`) when it has none.
    var title: String {
        name ?? "\(kind.title) \(id)"
    }

    /// Same merge as the server does with the master's result (`server/src/main.rs`).
    mutating func apply(_ result: CommandResult) {
        reachable = true
        rssi = result.rssi
        snr = result.snr
        if let curtain = result.curtain {
            self.curtain = curtain
            return
        }
        curtain = nil
        dimmer = result.dimmer
        if let relays = result.relays {
            self.relays = relays
        }
        fan = result.fan?.level
        fanHoming = result.fan?.homing ?? false
    }
}

nonisolated extension Node.Kind {
    var title: String {
        switch self {
        case .relay: "Relays"
        case .curtain: "Curtain"
        case .dimmer: "Dimmer"
        }
    }
}

nonisolated struct Curtain: Decodable, Equatable, Sendable {
    /// 0 = closed, 100 = open. `nil` while the node does not know where it is.
    var position: Int?
    var moving: Bool?
    var learning: Bool?
    var learned: Bool?
    /// The OPEN / CLOSED limit switch is pressed.
    var open: Bool?
    var closed: Bool?
    var fault: Bool?
}

nonisolated struct Dimmer: Decodable, Equatable, Sendable {
    /// Light (channel 1), 0-100.
    var level: Int?
    /// False when the dimmer sees no mains zero-crossings.
    var mains: Bool?
    var fading: Bool?
}

/// A `log` message on the live socket.
nonisolated struct LogLine: Decodable, Identifiable, Sendable {
    let id = UUID()
    let date = Date()
    let level: String
    let text: String

    var isError: Bool { level == "error" }

    private enum CodingKeys: String, CodingKey {
        case level, text
    }
}
