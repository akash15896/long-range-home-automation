# iOS app

SwiftUI app for the automation server (server v0.2.0). The server contract is in
[`../server/API.md`](../server/API.md): read it first. The app talks only to our server, never to the ESP32 or LoRa.

## Status (2026-11-18)

Started. Builds with no warnings (Swift 6 language mode, strict concurrency), 11 unit tests pass, and both screens were
checked in the iOS 26.5 simulator. Installed on an iPhone 16 from Xcode (2026-11-18); **sign-in against the real server
not confirmed yet.**

| Done | Not yet |
|---|---|
| Sign in with Apple → our tokens, refresh token in the Keychain | Google sign-in (needs the Google iOS OAuth client first, see below) |
| Single-flight token refresh (`TokenStore` actor), retry once after a `401` | App icon (App Store Connect needs one before TestFlight upload) |
| Live state over `/ws/ui` with backoff + pings; REST reload on launch / foreground / pull-to-refresh | Account deletion (`DELETE /api/v1/me` does not exist on the server yet) |
| Relays, fan, curtain (open/stop/close, go to %, learn), dimmer (level, on/off/next) | Widgets, App Intents / Siri, Live Activity |
| Admin-only menu items and buttons hidden for members (scan, LED, learn, re-home, rename) | |
| Activity sheet with the server's log messages | |
| Node names: shown instead of the ID; admins rename with the pencil in a node's header | |

## Project layout

`Automation.xcodeproj` uses *synchronized folders*: any file put in `Automation/` or `AutomationTests/` is part of
the target, so adding a Swift file needs no project edit. Default actor isolation is `MainActor`; model and
networking types are marked `nonisolated`.

| Path | What |
|---|---|
| `Automation/Config.swift` | Server URL, timeouts |
| `Automation/Models/` | `HomeState` / `Node` / `Curtain` / `Dimmer` (state JSON), `Command` (+ `needsAdmin`, mirrors `api::required_role`), `CommandResult`, `User`, tokens, `Nonce` |
| `Automation/Networking/APIClient.swift` | REST calls; `authorized()` adds the Bearer token and retries once after a `401` |
| `Automation/Networking/TokenStore.swift` | Actor holding the tokens; single-flight refresh, Keychain save before use |
| `Automation/Networking/LiveUpdates.swift` | `/ws/ui` socket: reconnect with backoff 1, 2, 5, 10 s, ping every 30 s |
| `Automation/Store/HomeStore.swift` | `@Observable` app state: sign-in, reload, `send(command)`, live events, demo data |
| `Automation/Views/` | Sign-in screen, home list, one control view per node kind, `LevelRow` slider |
| `AutomationTests/` | Swift Testing: JSON decoding, command encoding, admin rules, nonce, token refresh with a stubbed network |

## Build, test, run

Xcode 26 or newer (the project was made with Xcode 27.2). Open `Automation.xcodeproj`, or from the terminal:

```bash
cd ios
xcodebuild -scheme Automation -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -scheme Automation -destination 'platform=iOS Simulator,name=iPhone 17' test
```

- **Demo mode (Debug builds only):** launch with the argument `--demo` (Xcode → Product → Scheme → Edit Scheme →
  Run → Arguments) to see the home screen with sample nodes without signing in. Commands are not sent. The SwiftUI
  previews use the same data.
- **On a phone / Sign in with Apple:** the app target is signed with team `5HRQX6VYD2` (automatic signing). Under
  another Apple account, pick your team in *Automation* target → *Signing & Capabilities*. The App ID `me.akashmahor.automation` already has Sign in with Apple, and
  the entitlement is in `Automation/Automation.entitlements`. Sign in with Apple also works in the simulator when it is
  signed in to an Apple Account.
- The app goes straight to the live server (`Config.serverURL`). Commands from the simulator move real hardware.

## What the app does

- Sign in with Apple or Google, then talk only to our server (never to the ESP32 or LoRa directly).
- Show every node live: relays, fan level, curtain position/moving, dimmer level, master online/offline.
- Control: relays on/off/toggle, fan level, curtain open/close/stop/go-to %, dimmer level / next / on / off.
- Admin-only extras (hide for members, the server refuses them anyway): scan, curtain learn, fan re-home, master LED.
- Nice later: Home Screen widgets, Siri / Shortcuts via App Intents, a Live Activity while a curtain moves.

## Identifiers (already registered)

| What | Value | Where |
|---|---|---|
| Bundle ID (App ID with *Sign in with Apple*) | `me.akashmahor.automation` | developer.apple.com → Identifiers. Server: `APPLE_BUNDLE_IDS` ✅ |
| Services ID (web sign-in only, not used by the app) | `me.akashmahor.automation.web` | Server: `APPLE_SERVICES_ID` ✅ |
| Google **iOS** OAuth client | **not created yet** | console.cloud.google.com → Credentials → OAuth client ID → *iOS*, bundle ID above. Add its client ID to `GOOGLE_APP_CLIENT_IDS` in the Pi's env file and restart the server |
| Server base URL | `https://automation.akashmahor.me` | |

## Stack

- SwiftUI, iOS 17+ (Observation framework, `async`/`await`). No third-party packages yet.
- `AuthenticationServices` for Sign in with Apple (capability already in the entitlements file).
- `URLSession` for REST, `URLSessionWebSocketTask` for live updates, Keychain for the refresh token.

### Adding Google sign-in (next step)

1. console.cloud.google.com → Credentials → OAuth client ID → *iOS*, bundle ID `me.akashmahor.automation`.
2. Add its client ID to `GOOGLE_APP_CLIENT_IDS` in the Pi's env file and restart the server (ask first).
3. Add [GoogleSignIn-iOS](https://github.com/google/GoogleSignIn-iOS) via Swift Package Manager. Add an
   `Automation/Info.plist` with `GIDClientID` = the iOS client ID and a URL type whose scheme is the *reversed*
   client ID (`com.googleusercontent.apps.…`), set `INFOPLIST_FILE` to it, and add a membership exception for it
   (Xcode does this when you add the file through the project navigator).
4. `APIClient.signInWithGoogle` (copy of the Apple one, path `api/v1/auth/google`) and a button on `SignInView`.
   Call `GIDSignIn.sharedInstance.signOut()` in `HomeStore.signOut()`.

## Sign-in flow

1. Generate a random **raw nonce** (32 bytes, base64url) for every attempt.
2. **Apple:** `ASAuthorizationAppleIDProvider().createRequest()`, `requestedScopes = [.fullName, .email]`,
   `request.nonce = sha256Hex(rawNonce)`. From the credential: `identityToken` (UTF-8 string) and, on the
   **first sign-in only**, `fullName`.
   `POST /api/v1/auth/apple {"id_token", "nonce": rawNonce, "name": "First Last", "client": UIDevice.current.name}`
3. **Google:** `GIDSignIn.sharedInstance.signIn(withPresenting:hint:additionalScopes:nonce:)` with the raw nonce,
   then `result.user.idToken?.tokenString`.
   `POST /api/v1/auth/google {"id_token", "nonce": rawNonce, "client": ...}`
4. Response: `access_token` (15 min), `refresh_token` (60 days), `user {email, name, role}`. The app keeps the
   refresh token in the Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and the access token in
   memory (a fresh one is fetched on launch), and uses `role` to show/hide admin controls.
5. Errors: `403` = email not on the allowlist (show "Ask the admin to add <email>"). `401` = token/nonce problem
   (retry sign-in). `429` = wait a minute.
6. Tell users to pick **Share My Email** on the Apple sheet: "Hide My Email" gives an
   `@privaterelay.appleid.com` address that is not on the allowlist unless the admin adds it.

## Calling the API

- Every request: `Authorization: Bearer <access_token>`.
- On `401`: refresh once (`POST /api/v1/auth/refresh`), retry the request once, else go to the sign-in screen.
- **Refresh must be single-flight.** Refresh tokens rotate, and presenting an already-used one signs the device
  out for safety. Put refreshing in one `actor` so concurrent requests wait for the same refresh instead of
  each sending the old token. Save the new refresh token to the Keychain *before* using the new access token.
- Refresh proactively when the access token has < 1 minute left (`expires_in` is in seconds).
- Commands: `POST /api/v1/commands` waits up to 15 s for the LoRa result. Use a 20 s request timeout and show a
  spinner on the control. `200` = done (use `result` to update the UI right away); `502` = the node did not answer
  or refused (`result.error`); `503` = master offline; `504` = no answer in time; `202` for `scan` / node `"all"`.
- Sign out: `POST /api/v1/auth/logout`, then delete the Keychain items and call `GIDSignIn.sharedInstance.signOut()`.

## Live updates

- `URLRequest(url: wss://automation.akashmahor.me/ws/ui)` with the `Authorization` header →
  `URLSession.shared.webSocketTask(with: request)`.
- Messages: `{"type":"me"}` once, then `{"type":"state", ...}` on every change (same shape as
  `GET /api/v1/state`), and `{"type":"log", level, text}`. Render purely from the latest `state`.
- The server closes the socket within a minute if the login is revoked. Reconnect with backoff (1, 2, 5, 10 s),
  refreshing the access token first. Disconnect when the app goes to the background; on foreground, call
  `GET /api/v1/state` and reconnect.

## Data model

`Automation/Models/HomeState.swift` (`HomeState`, `Node`, `Curtain`, `Dimmer`), decoded with `.convertFromSnakeCase`
(`JSONDecoder.api`). `Node.title` is the node's `name`, or its kind and ID (`Curtain E26D`) when it has none.
A node is a curtain node if `curtain != nil`, a dimmer
node if `dimmer != nil` (then its `fan` is the dimmer's channel 2), otherwise a relay node (4 relays, optional fan).
Curtain `position` is `null` while unknown: show "Position unknown, press Open to re-home".

## Distribution / App Review

- For family use, **TestFlight internal testing** (up to 100 people on your developer team) or ad-hoc
  is simplest; no public App Store listing needed.
- If it goes to the App Store: offering Google sign-in requires also offering Sign in with Apple (done). Apps
  that create accounts must let users delete them in the app (guideline 5.1.1(v)). The server has no
  delete-account endpoint yet (see "Server work").
- No `.p8` key is needed: the server checks Apple's ID tokens itself and never stores Apple refresh tokens.

## Server work the app may want (not built yet)

- `DELETE /api/v1/me`: delete the account and sign out everywhere (App Store account deletion rule).
- User approval screen / endpoints: people not on the allowlist request access, an admin approves in the app.
- Apple server-to-server notifications (`/auth/apple/notifications`): sign users out when they revoke Apple
  sign-in. The App ID's *Server-to-Server Notification Endpoint* was left empty for now.
- Push notifications (curtain fault, master offline) would need APNs: a `.p8` key and a device-token endpoint.
