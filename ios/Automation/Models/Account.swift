import CryptoKit
import Foundation
import Security

nonisolated enum Role: String, Decodable, Sendable {
    case admin, member
}

/// The signed-in person, from `GET /api/v1/me`, the sign-in response, or the socket's `me` message.
nonisolated struct User: Decodable, Equatable, Sendable {
    var email: String
    var name: String?
    var role: Role
}

/// Answer to sign-in and refresh.
nonisolated struct TokenResponse: Decodable, Sendable {
    var accessToken: String
    /// Seconds.
    var expiresIn: Int
    var refreshToken: String
    var user: User
}

nonisolated struct SignInRequest: Encodable, Sendable {
    var idToken: String
    var nonce: String
    /// Apple only gives the name on the very first sign-in.
    var name: String?
    /// A label for this device on the server, max 64 characters.
    var client: String
}

nonisolated struct RefreshRequest: Encodable, Sendable {
    var refreshToken: String
}

/// A one-time random value that ties an ID token to this sign-in attempt.
nonisolated struct Nonce: Sendable {
    /// Sent to our server as-is.
    let raw: String

    /// Given to Apple, which puts it in the ID token.
    var sha256: String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 32 random bytes, base64url without padding.
    init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "No random bytes for the sign-in nonce.")
        raw = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init(raw: String) {
        self.raw = raw
    }
}
