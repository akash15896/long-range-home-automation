import AuthenticationServices
import Observation
import UIKit

/// The app's single source of truth: who is signed in, the latest house state, and commands in flight.
/// Views render purely from `home`, which the live socket keeps up to date.
@Observable
final class HomeStore {
    enum Phase { case starting, signedOut, signedIn }

    private(set) var phase = Phase.starting
    private(set) var user: User?
    private(set) var home: HomeState?
    private(set) var isLive = false
    private(set) var isLoading = false
    private(set) var isSigningIn = false
    private(set) var signInError: String?
    private(set) var log: [LogLine] = []
    /// Commands waiting for an answer, per control (`Command.control`).
    private(set) var pending: [String: Int] = [:]
    /// Shown in an alert; the alert clears it.
    var error: String?

    private let api: APIClient
    @ObservationIgnored private var live: LiveUpdates?
    @ObservationIgnored private var inBackground = false
    #if DEBUG
    @ObservationIgnored private var isDemo = false
    #endif

    init(api: APIClient = APIClient()) {
        self.api = api
    }

    var isAdmin: Bool { user?.role == .admin }

    func isBusy(_ command: Command) -> Bool {
        pending[command.control, default: 0] > 0
    }

    // MARK: Session

    /// On launch: carries on with the saved sign-in, if there is one.
    func start() async {
        guard phase == .starting else { return }
        guard await api.tokens.isSignedIn else {
            phase = .signedOut
            return
        }
        phase = .signedIn
        await reload()
        if phase == .signedIn { connect() }
    }

    /// Handles the result of the Sign in with Apple button.
    func signInWithApple(_ result: Result<ASAuthorization, any Error>, nonce: Nonce?) async {
        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                signInError = error.localizedDescription
            }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8),
                  let nonce
            else {
                signInError = "Apple did not return an ID token. Try again."
                return
            }
            let name = credential.fullName
                .map { PersonNameComponentsFormatter().string(from: $0) }
                .flatMap { $0.isEmpty ? nil : $0 }
            isSigningIn = true
            defer { isSigningIn = false }
            do {
                let user = try await api.signInWithApple(idToken: idToken, nonce: nonce, name: name, client: clientName)
                await didSignIn(user)
            } catch {
                signInFailed(error)
            }
        }
    }

    func signOut() async {
        live?.stop()
        await api.signOut()
        resetToSignedOut()
    }

    private func didSignIn(_ user: User) async {
        self.user = user
        signInError = nil
        phase = .signedIn
        await reload()
        if phase == .signedIn { connect() }
    }

    private func signInFailed(_ error: any Error) {
        if case APIError.server(status: 403, let message) = error {
            signInError = "\(message) Ask the admin to add your email."
        } else {
            signInError = error.localizedDescription
        }
    }

    /// Shown to the server as this device's label.
    private var clientName: String {
        "\(UIDevice.current.name) (iOS app)"
    }

    private func resetToSignedOut() {
        live?.stop()
        live = nil
        user = nil
        home = nil
        log = []
        pending = [:]
        isLive = false
        phase = .signedOut
    }

    // MARK: State

    /// Launch, pull-to-refresh and coming back from the background: fetch the user and state over REST.
    func reload() async {
        let api = api
        isLoading = true
        defer { isLoading = false }
        do {
            async let me = api.me()
            async let state = api.state()
            (user, home) = try await (me, state)
        } catch {
            show(error)
        }
    }

    /// Sends a command; the control shows a spinner until the node answers.
    func send(_ command: Command) async {
        guard !command.needsAdmin || isAdmin else {
            error = "Only an admin can do that."
            return
        }
        #if DEBUG
        if isDemo { return }
        #endif
        let control = command.control
        pending[control, default: 0] += 1
        defer {
            pending[control, default: 1] -= 1
            if pending[control] == 0 { pending[control] = nil }
        }
        do {
            if let result = try await api.run(command) {
                home?.apply(result)
            }
            if !isLive, command.node == "all" || command == .scan {
                // No socket to bring the results: fetch them a little later.
                try? await Task.sleep(for: .seconds(3))
                await reload()
            }
        } catch {
            show(error, node: command.node)
        }
    }

    /// Names a node (admin only). An empty name shows its ID again.
    func rename(_ node: Node, to name: String) async {
        guard isAdmin else {
            error = "Only an admin can rename nodes."
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? nil : trimmed
        guard name != node.name else { return }
        #if DEBUG
        if isDemo {
            setName(name, of: node.id)
            return
        }
        #endif
        do {
            try await api.rename(node: node.id, to: name)
            // The live socket brings the same change; this shows it at once.
            setName(name, of: node.id)
        } catch {
            show(error)
        }
    }

    private func setName(_ name: String?, of id: String) {
        guard let index = home?.nodes.firstIndex(where: { $0.id == id }) else { return }
        home?.nodes[index].name = name
    }

    /// `send` for button actions.
    func trigger(_ command: Command) {
        Task { await send(command) }
    }

    /// Shows an error in the alert. `node`: the node a failed command was for.
    private func show(_ error: any Error, node: String? = nil) {
        switch error {
        case APIError.signedOut:
            resetToSignedOut()
            signInError = APIError.signedOut.localizedDescription
        case is CancellationError:
            break
        case let error as URLError where error.code == .cancelled:
            break
        default:
            var message = error.localizedDescription
            // Command errors say "Node E26D: …"; use the node's name when it has one.
            if let node, let named = home?.nodes.first(where: { $0.id == node }), named.name != nil {
                message = message.replacingOccurrences(of: "Node \(node)", with: named.title)
            }
            self.error = message
        }
    }

    // MARK: Live updates

    func enteredBackground() {
        guard phase == .signedIn else { return }
        inBackground = true
        live?.stop()
    }

    func becameActive() async {
        guard inBackground, phase == .signedIn else { return }
        inBackground = false
        await reload()
        if phase == .signedIn { connect() }
    }

    private func connect() {
        if live == nil {
            live = LiveUpdates(api: api) { [weak self] event in
                self?.apply(event)
            }
        }
        live?.start()
    }

    private func apply(_ event: LiveUpdates.Event) {
        switch event {
        case .connected(let connected):
            isLive = connected
        case .state(let state):
            home = state
        case .user(let user):
            self.user = user
        case .log(let line):
            log.append(line)
            if log.count > 200 { log.removeFirst(log.count - 200) }
        case .signedOut:
            resetToSignedOut()
            signInError = APIError.signedOut.localizedDescription
        }
    }
}

#if DEBUG
extension HomeStore {
    /// A sample house for SwiftUI previews and `--demo` launches. Commands are not sent.
    static func demo() -> HomeStore {
        let store = HomeStore()
        store.isDemo = true
        store.phase = .signedIn
        store.isLive = true
        store.user = User(email: "admin@example.com", name: "Admin", role: .admin)
        store.home = HomeState(masterOnline: true, led: false, nodes: [
            Node(id: "E26D", name: "Living room curtain", reachable: true, rssi: -40, snr: 9.5, relays: [false, false, false, false], fanHoming: false,
                 curtain: Curtain(position: 60, moving: false, learning: false, learned: true, open: false, closed: false, fault: false)),
            Node(id: "E29E", name: "Bedroom light and fan", reachable: true, rssi: -55, snr: 8, relays: [false, false, false, false], fan: 40, fanHoming: false,
                 dimmer: Dimmer(level: 70, mains: true, fading: false)),
            Node(id: "77CA", reachable: false, relays: [true, false, true, false], fanHoming: false),
        ])
        return store
    }
}
#endif
