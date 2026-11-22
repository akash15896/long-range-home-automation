import Foundation

/// Fixed settings. The app only talks to our server, never to the ESP32 master or LoRa directly.
nonisolated enum Config {
    static let serverURL = URL(string: "https://automation.akashmahor.me")!
    /// Normal REST calls.
    static let requestTimeout: TimeInterval = 15
    /// `POST /api/v1/commands` waits up to 15 s on the server for the node's LoRa answer.
    static let commandTimeout: TimeInterval = 20
    /// Refresh the access token when it has less than this left.
    static let refreshMargin: TimeInterval = 60
}
