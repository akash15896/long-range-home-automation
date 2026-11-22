import Foundation

/// The body of `POST /api/v1/commands` (see `server/API.md`). Build one with the static helpers.
nonisolated struct Command: Encodable, Equatable, Sendable {
    enum Power: String, Sendable { case on, off, toggle }
    enum CurtainMove: String, Sendable { case open, close, stop, learn }
    enum DimmerStep: String, Sendable { case on, off, next }

    var action: String
    var node: String?
    var relay: Int?
    var state: String?
    var level: Int?

    /// `relay` is 1-4, or 0 for all four.
    static func relay(_ node: String, _ relay: Int, _ power: Power) -> Command {
        Command(action: "relay", node: node, relay: relay, state: power.rawValue)
    }

    static func fan(_ node: String, level: Int) -> Command {
        Command(action: "fan", node: node, level: level)
    }

    /// Turns the fan knob to OFF to find its zero, then back to the current level. Admin only.
    static func fanHome(_ node: String) -> Command {
        Command(action: "fan", node: node, state: "home")
    }

    /// `learn` is admin only.
    static func curtain(_ node: String, _ move: CurtainMove) -> Command {
        Command(action: "curtain", node: node, state: move.rawValue)
    }

    static func curtain(_ node: String, goTo position: Int) -> Command {
        Command(action: "curtain", node: node, state: "goto", level: position)
    }

    static func dimmer(_ node: String, _ step: DimmerStep) -> Command {
        Command(action: "dim", node: node, state: step.rawValue)
    }

    static func dimmer(_ node: String, level: Int) -> Command {
        Command(action: "dim", node: node, state: "set", level: level)
    }

    /// `node` may be `"all"`.
    static func status(_ node: String) -> Command {
        Command(action: "status", node: node)
    }

    /// The ESP32 master's test LED. Admin only.
    static func led(_ on: Bool) -> Command {
        Command(action: "led", state: on ? "on" : "off")
    }

    /// Looks for nodes. Admin only.
    static let scan = Command(action: "scan")

    /// Mirrors `api::required_role` on the server. The server enforces it; the app only hides buttons.
    var needsAdmin: Bool {
        switch action {
        case "led", "scan": true
        case "curtain": state == "learn"
        case "fan": state == "home"
        default: false
        }
    }

    /// Commands for the same control share this key, so the UI shows one spinner per control.
    var control: String {
        [node ?? "", action, relay.map(String.init) ?? ""].joined(separator: "/")
    }
}

/// The master's answer to a command: `result` in the `200` / `502` body.
nonisolated struct CommandResult: Decodable, Sendable {
    nonisolated struct Fan: Decodable, Sendable {
        var level: Int?
        var homing: Bool?
    }

    var ok: Bool?
    var node: String?
    var error: String?
    var relays: [Bool]?
    var fan: Fan?
    var curtain: Curtain?
    var dimmer: Dimmer?
    var rssi: Int?
    var snr: Double?
}
