import Foundation

/// Holds the app's tokens and refreshes them.
///
/// Refresh tokens rotate, and the server signs the device out if a used one is presented again. So
/// refreshing is single-flight: concurrent callers wait for the same refresh instead of each sending
/// the old token. The new refresh token is saved to the Keychain before the new access token is used.
actor TokenStore {
    private let refreshURL: URL
    private let session: URLSession
    private let keychainAccount: String
    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var refreshToken: String?
    private var refreshing: Task<String, any Error>?
    /// Bumped on sign-out, so a refresh that finishes afterwards does not save its tokens.
    private var generation = 0

    init(baseURL: URL, session: URLSession, keychainAccount: String = "refresh_token") {
        refreshURL = baseURL.appending(path: "api/v1/auth/refresh")
        self.session = session
        self.keychainAccount = keychainAccount
        refreshToken = Keychain.read(keychainAccount)
    }

    /// True when someone signed in on this device and has not signed out.
    var isSignedIn: Bool { refreshToken != nil }

    /// Saves the tokens from a sign-in or refresh.
    func save(_ tokens: TokenResponse) {
        Keychain.write(tokens.refreshToken, for: keychainAccount)
        refreshToken = tokens.refreshToken
        accessToken = tokens.accessToken
        accessExpiry = Date().addingTimeInterval(TimeInterval(tokens.expiresIn))
    }

    /// Forgets everything: sign-out, or the server revoked this sign-in.
    func clear() {
        generation += 1
        refreshing = nil
        accessToken = nil
        accessExpiry = .distantPast
        refreshToken = nil
        Keychain.delete(keychainAccount)
    }

    /// An access token for the next request, refreshed first when it has less than a minute left.
    func validAccessToken() async throws -> String {
        if let accessToken, accessExpiry.timeIntervalSinceNow > Config.refreshMargin {
            return accessToken
        }
        return try await refresh()
    }

    /// Call after the server answered `401` to `rejected`. Refreshes, unless another request already did.
    func accessToken(replacing rejected: String) async throws -> String {
        if let accessToken, accessToken != rejected, accessExpiry.timeIntervalSinceNow > Config.refreshMargin {
            return accessToken
        }
        if accessToken == rejected {
            accessExpiry = .distantPast
        }
        return try await refresh()
    }

    private func refresh() async throws -> String {
        if let refreshing {
            return try await refreshing.value
        }
        guard let refreshToken else { throw APIError.signedOut }
        let started = generation
        let task = Task { try await exchange(refreshToken, generation: started) }
        refreshing = task
        defer {
            if generation == started { refreshing = nil }
        }
        return try await task.value
    }

    private func exchange(_ token: String, generation started: Int) async throws -> String {
        var request = URLRequest(url: refreshURL, timeoutInterval: Config.requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder.api.encode(RefreshRequest(refreshToken: token))
        let (data, response) = try await session.data(for: request)
        guard generation == started else { throw APIError.signedOut }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200:
            guard let tokens = try? JSONDecoder.api.decode(TokenResponse.self, from: data) else {
                throw APIError.badResponse
            }
            save(tokens)
            return tokens.accessToken
        case 401, 403:
            // Expired, reused (revoked for safety), or no longer on the allowlist.
            clear()
            throw APIError.signedOut
        default:
            throw APIError.from(status: status, data: data)
        }
    }
}
