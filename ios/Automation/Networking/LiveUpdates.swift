import Foundation

/// Keeps the `/ws/ui` socket open and reports what arrives. Reconnects with backoff (1, 2, 5, 10 s),
/// getting a fresh access token first.
final class LiveUpdates {
    enum Event {
        case connected(Bool)
        case state(HomeState)
        case user(User)
        case log(LogLine)
        /// The server revoked this sign-in.
        case signedOut
    }

    private static let backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(5), .seconds(10)]
    /// Keeps the Cloudflare tunnel from closing a quiet socket.
    private static let pingEvery = Duration.seconds(30)

    private let api: APIClient
    private let onEvent: (Event) -> Void
    private var loop: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    init(api: APIClient, onEvent: @escaping (Event) -> Void) {
        self.api = api
        self.onEvent = onEvent
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { await run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        onEvent(.connected(false))
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            do {
                try await listen { failures = 0 }
            } catch APIError.signedOut {
                onEvent(.signedOut)
                return
            } catch {
                // Closed or failed: try again below.
            }
            guard !Task.isCancelled else { return }
            onEvent(.connected(false))
            try? await Task.sleep(for: Self.backoff[min(failures, Self.backoff.count - 1)])
            failures += 1
        }
    }

    /// Opens one socket and reads from it until it closes (always ends by throwing).
    private func listen(onFirstMessage: () -> Void) async throws {
        let token = try await api.tokens.validAccessToken()
        try Task.checkCancellation()
        var request = URLRequest(url: api.liveURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = api.session.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
        let pinger = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pingEvery)
                socket.sendPing { _ in }
            }
        }
        defer {
            pinger.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }

        var connected = false
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await socket.receive()
            } catch {
                if (socket.response as? HTTPURLResponse)?.statusCode == 401 {
                    // The access token was refused: refresh before the next try (throws if signed out).
                    _ = try await api.tokens.accessToken(replacing: token)
                }
                throw error
            }
            if !connected {
                connected = true
                onFirstMessage()
                onEvent(.connected(true))
            }
            handle(message)
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        guard case .string(let text) = message else { return }
        let data = Data(text.utf8)
        let decoder = JSONDecoder.api
        guard let kind = try? decoder.decode(MessageKind.self, from: data) else { return }
        switch kind.type {
        case "state":
            if let state = try? decoder.decode(HomeState.self, from: data) { onEvent(.state(state)) }
        case "me":
            if let user = try? decoder.decode(User.self, from: data) { onEvent(.user(user)) }
        case "log":
            if let line = try? decoder.decode(LogLine.self, from: data) { onEvent(.log(line)) }
        default:
            break
        }
    }

    private nonisolated struct MessageKind: Decodable {
        var type: String
    }
}
