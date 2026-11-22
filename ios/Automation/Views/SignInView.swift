import AuthenticationServices
import SwiftUI

struct SignInView: View {
    @Environment(HomeStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme
    /// A new nonce for every attempt.
    @State private var nonce: Nonce?

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Home Automation")
                .font(.largeTitle.bold())
            Text("Lights, fan and curtains over LoRa.")
                .foregroundStyle(.secondary)
            Spacer()

            if let message = store.signInError {
                Text(message)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            if store.isSigningIn {
                ProgressView()
            }

            SignInWithAppleButton(.signIn) { request in
                let nonce = Nonce()
                self.nonce = nonce
                request.requestedScopes = [.fullName, .email]
                request.nonce = nonce.sha256
            } onCompletion: { result in
                Task { await store.signInWithApple(result, nonce: nonce) }
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: 50)
            .disabled(store.isSigningIn)

            Text("On the Apple sheet, choose **Share My Email**. A hidden relay address is not on the allowed list.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}

#Preview {
    SignInView()
        .environment(HomeStore())
}
