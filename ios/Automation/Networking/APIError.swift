import Foundation

nonisolated enum APIError: LocalizedError, Equatable {
    /// The saved sign-in is gone, expired or was revoked: show the sign-in screen.
    case signedOut
    /// The server refused the request. `message` comes from its `{"error": ...}` body when there is one.
    case server(status: Int, message: String)
    /// The answer was not what the API promises.
    case badResponse

    var errorDescription: String? {
        switch self {
        case .signedOut: "You were signed out. Please sign in again."
        case .server(_, let message): message
        case .badResponse: "The server sent an answer the app does not understand."
        }
    }

    /// The error for a response that was not a success.
    static func from(status: Int, data: Data) -> APIError {
        .server(status: status, message: ErrorBody.message(in: data) ?? defaultMessage(for: status))
    }

    private static func defaultMessage(for status: Int) -> String {
        switch status {
        case 403: "Not allowed."
        case 429: "Too many attempts. Wait a minute."
        case 502: "The node did not answer."
        case 503: "The ESP32 master is offline."
        case 504: "No answer from the master in time."
        default: "Server error \(status)."
        }
    }
}

/// `{"error": "..."}`, or a failed command's `{"result": {"error": "..."}}`.
private nonisolated struct ErrorBody: Decodable {
    var error: String?
    var result: CommandResult?

    static func message(in data: Data) -> String? {
        guard let body = try? JSONDecoder.api.decode(ErrorBody.self, from: data) else { return nil }
        if let error = body.error { return error }
        if let result = body.result, let error = result.error {
            return result.node.map { "Node \($0): \(error)." } ?? error
        }
        return nil
    }
}
