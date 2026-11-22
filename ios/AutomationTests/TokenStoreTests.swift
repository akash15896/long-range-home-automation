import Foundation
import Testing
@testable import Automation

/// Uses a stubbed network and its own Keychain item, so it never touches the real server or sign-in.
@Suite(.serialized)
struct TokenStoreTests {
    private static let user = User(email: "test@example.com", name: "Test", role: .member)

    private func makeStore(account: String) -> TokenStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return TokenStore(
            baseURL: URL(string: "https://automation.test")!,
            session: URLSession(configuration: configuration),
            keychainAccount: account
        )
    }

    private func expired(_ refreshToken: String) -> TokenResponse {
        TokenResponse(accessToken: "at_old", expiresIn: 0, refreshToken: refreshToken, user: Self.user)
    }

    @Test func concurrentCallersShareOneRefresh() async throws {
        let store = makeStore(account: "test_refresh_single_flight")
        StubProtocol.reset { _ in
            Thread.sleep(forTimeInterval: 0.2)
            let body = #"{"access_token":"at_new","token_type":"Bearer","expires_in":900,"refresh_token":"rt_new","user":{"email":"test@example.com","name":"Test","role":"member"}}"#
            return (200, Data(body.utf8))
        }
        await store.save(expired("rt_old"))

        async let a = store.validAccessToken()
        async let b = store.validAccessToken()
        async let c = store.validAccessToken()
        async let d = store.validAccessToken()
        let tokens = try await [a, b, c, d]

        #expect(tokens == Array(repeating: "at_new", count: 4))
        #expect(StubProtocol.requestCount == 1)
        #expect(try await store.validAccessToken() == "at_new")
        #expect(StubProtocol.requestCount == 1)
        await store.clear()
    }

    @Test func rejectedRefreshSignsOut() async throws {
        let store = makeStore(account: "test_refresh_rejected")
        StubProtocol.reset { _ in (401, Data(#"{"error":"This sign-in was revoked for safety. Sign in again."}"#.utf8)) }
        await store.save(expired("rt_reused"))

        await #expect(throws: APIError.signedOut) {
            try await store.validAccessToken()
        }
        #expect(await !store.isSignedIn)
        #expect(Keychain.read("test_refresh_rejected") == nil)
    }

    @Test func serverErrorKeepsTheSignIn() async throws {
        let store = makeStore(account: "test_refresh_rate_limited")
        StubProtocol.reset { _ in (429, Data(#"{"error":"Too many sign-in attempts. Wait a minute."}"#.utf8)) }
        await store.save(expired("rt_ok"))

        await #expect(throws: APIError.server(status: 429, message: "Too many sign-in attempts. Wait a minute.")) {
            try await store.validAccessToken()
        }
        #expect(await store.isSignedIn)
        await store.clear()
    }
}

/// Answers every request with `handler` and counts them.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) private static var count = 0

    static var requestCount: Int {
        lock.withLock { count }
    }

    static func reset(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        lock.withLock {
            self.handler = handler
            count = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.lock.withLock {
            Self.count += 1
            return Self.handler
        }
        let (status, data) = handler?(request) ?? (500, Data())
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
