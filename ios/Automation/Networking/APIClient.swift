import Foundation

/// The automation server's REST API (`server/API.md`). Every call except sign-in sends the access
/// token; a `401` triggers one refresh and one retry.
nonisolated final class APIClient: Sendable {
    let tokens: TokenStore
    let session: URLSession
    private let baseURL: URL

    init(baseURL: URL = Config.serverURL) {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = Config.requestTimeout
        // Bearer tokens only: the web page's session cookie is not for the app.
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        self.baseURL = baseURL
        self.session = session
        tokens = TokenStore(baseURL: baseURL, session: session)
    }

    /// `wss://…/ws/ui`
    var liveURL: URL {
        var components = URLComponents(url: baseURL.appending(path: "ws/ui"), resolvingAgainstBaseURL: false)!
        components.scheme = baseURL.scheme == "http" ? "ws" : "wss"
        return components.url!
    }

    // MARK: Sign-in

    /// Trades Apple's ID token for our tokens and saves them.
    func signInWithApple(idToken: String, nonce: Nonce, name: String?, client: String) async throws -> User {
        let body = SignInRequest(idToken: idToken, nonce: nonce.raw, name: name, client: String(client.prefix(64)))
        let (data, status) = try await perform(post("api/v1/auth/apple", body: body))
        guard status == 200 else { throw APIError.from(status: status, data: data) }
        let response = try decode(TokenResponse.self, from: data)
        await tokens.save(response)
        return response.user
    }

    /// Revokes this device's tokens on the server (best effort) and forgets them here.
    func signOut() async {
        if await tokens.isSignedIn {
            var request = URLRequest(url: baseURL.appending(path: "api/v1/auth/logout"))
            request.httpMethod = "POST"
            _ = try? await authorized(request)
        }
        await tokens.clear()
    }

    // MARK: Data

    func me() async throws -> User {
        try await get("api/v1/me")
    }

    func state() async throws -> HomeState {
        try await get("api/v1/state")
    }

    /// Runs one command and returns the node's answer. The server waits up to 15 s for it. `scan` and
    /// node `"all"` return at once (`nil`); their results arrive as state updates.
    func run(_ command: Command) async throws -> CommandResult? {
        var request = try post("api/v1/commands", body: command)
        request.timeoutInterval = Config.commandTimeout
        let (data, status) = try await authorized(request)
        switch status {
        case 200: return try decode(CommandReply.self, from: data).result
        case 202: return nil
        default: throw APIError.from(status: status, data: data)
        }
    }

    /// Names a node, or removes its name (`nil`). Admin only; the server sends the new state to every device.
    func rename(node: String, to name: String?) async throws {
        var request = try post("api/v1/nodes/\(node)/name", body: NodeName(name: name))
        request.httpMethod = "PUT"
        let (data, status) = try await authorized(request)
        guard status == 200 else { throw APIError.from(status: status, data: data) }
    }

    // MARK: Plumbing

    private struct CommandReply: Decodable {
        var result: CommandResult?
    }

    private struct NodeName: Encodable {
        var name: String?
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let (data, status) = try await authorized(URLRequest(url: baseURL.appending(path: path)))
        guard status == 200 else { throw APIError.from(status: status, data: data) }
        return try decode(T.self, from: data)
    }

    private func post(_ path: String, body: some Encodable) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.api.encode(body)
        return request
    }

    /// Sends `request` with the access token. After a `401`, refreshes once and retries once.
    private func authorized(_ request: URLRequest) async throws -> (Data, Int) {
        let token = try await tokens.validAccessToken()
        let first = try await perform(request, token: token)
        guard first.1 == 401 else { return first }
        let renewed = try await tokens.accessToken(replacing: token)
        let second = try await perform(request, token: renewed)
        if second.1 == 401 {
            await tokens.clear()
            throw APIError.signedOut
        }
        return second
    }

    private func perform(_ request: URLRequest, token: String? = nil) async throws -> (Data, Int) {
        var request = request
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        return (data, http.statusCode)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder.api.decode(type, from: data)
        } catch {
            throw APIError.badResponse
        }
    }
}
