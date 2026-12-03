# Alexa skill (private Smart Home skill)

Voice control for the light, fan and curtain. Working since 2026-11-29.

```
Echo -> Alexa cloud -> Smart Home skill -> AWS Lambda (lambda/index.mjs, eu-west-1)
     -> HTTPS POST /api/v1/commands, GET /api/v1/state  (Bearer = the user's Login with Amazon token)
     -> automation server (checks the token with Amazon, then the allowlist) -> ESP32 master -> LoRa node
```

The Lambda only translates between Alexa directives and the server's REST API. It holds no secrets:
the server checks every Amazon token itself (`server/src/amazon.rs`, setting `AMAZON_CLIENT_ID`).

## Devices

| Alexa device | endpointId | Node | Server command |
|---|---|---|---|
| Light | `light-e29e` | E29E | `dim` on / off / set level |
| Fan | `fan-e29e` | E29E | `fan` level; Alexa speed 1-5 = 20-100 %, "turn on" = 60 % |
| Curtain | `curtain-e26d` | E26D | `curtain` open / close / goto % (no voice "stop") |

To add or change a device, edit `DEVICES` in `lambda/index.mjs`, deploy, then say "Alexa, discover devices".

## Setup (all in development stage; never submit for certification)

1. **Login with Amazon security profile** (developer.amazon.com/loginwithamazon/console): any name without
   "Alexa"/"Amazon"/"AWS". Note the Client ID; it goes in the server's `AMAZON_CLIENT_ID`.
2. **Skill** (developer.amazon.com/alexa/console/ask): Smart Home, payload v3, "Provision your own".
   Its locale must match the Echo's language.
3. **Lambda** in **eu-west-1** for the Europe/India region (Alexa rejects other regions such as ap-south-1):
   Node.js 22.x, arm64, handler `index.handler`, env `SERVER_URL=https://<server host>`.
   **Set the timeout to 8 s** (Configuration → General configuration). The default of 3 s is too short: a command
   waits for the LoRa ACK, and the first one also waits for the Amazon token check. Alexa then says
   "not quite sure what went wrong" and CloudWatch shows `Status: timeout` at `Duration: 3000.00 ms`.
   Trigger: **Alexa Smart Home** (not "Alexa Skills Kit") with the skill ID.
   Paste `lambda/index.mjs` as `index.mjs` and Deploy.
4. **Skill → Smart Home:** the Lambda ARN in "Default endpoint" and "Europe and India". Clear other regions.
5. **Skill → Account Linking:** Auth Code Grant, `https://www.amazon.com/ap/oa`,
   `https://api.amazon.com/auth/o2/token`, client ID + secret of the security profile, HTTP Basic, scope `profile`.
   Copy the three Alexa Redirect URLs into the security profile's **Allowed Return URLs**.
6. **Alexa app:** More → Skills & Games → Your Skills → Dev → enable, sign in, Discover devices.
7. The Amazon account's email must be in `AUTOMATION_ADMINS` or `AUTOMATION_MEMBERS` on the server.

## Testing and troubleshooting

- Lambda console test event (fake token, proves Lambda -> server works; expect `INVALID_AUTHORIZATION_CREDENTIAL`
  "the Amazon token is invalid or expired", and an "Amazon token refused" line in the server log):
  ```json
  {"directive":{"header":{"namespace":"Alexa.PowerController","name":"TurnOn","payloadVersion":"3","messageId":"t2","correlationToken":"c"},
   "endpoint":{"endpointId":"light-e29e","scope":{"type":"BearerToken","token":"Atza|fake-test"}},"payload":{}}}
  ```
- Logs: CloudWatch → `/aws/lambda/alexa-home-lora` (Ireland), newest log stream first. Lambda → Monitor shows
  whether Alexa called it at all.
- "Device is unresponsive" in the app after earlier failures: try a command (viewing the list does not call the
  Lambda); if it persists, disable and re-enable the skill, then discover devices.
- Errors map: server 401 → `INVALID_AUTHORIZATION_CREDENTIAL`, 403 (email not allowed) → `INTERNAL_ERROR` with the
  message, 503 → `BRIDGE_UNREACHABLE`, 502/504 (node did not answer) → `ENDPOINT_UNREACHABLE`.
