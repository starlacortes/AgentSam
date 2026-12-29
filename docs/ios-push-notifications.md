# iPhone notifications (APNs)

The native iPhone app (`AppIOS/`) gets notifications from Ada's server through Apple Push Notification service:

- **Approvals**: "Ada needs your approval", with **Approve** and **Deny** buttons on the notification. Both ask for Face ID or the passcode first. A failed answer (expired, already answered) comes back as a notification of its own.
- **Finished jobs**: a reply that ran a job (`start_task`).
- **Automations**: a scheduled or triggered run ended, including failures.
- **Replies**: Ada answered. Not shown while that chat (or voice mode over it) is open on the iPhone.

Tapping a notification opens its chat. Each iPhone chooses which kinds it wants and whether to show previews (account menu, then Notifications). With previews off, a notification says only "Ada replied" or "Ada needs your approval", so no message text passes through Apple.

## Server

`Server/Sources/AgentSamServer/APNs.swift` signs each request with an APNs auth key (ES256 JWT, reused for 45 minutes) and sends it over HTTP/2 with AsyncHTTPClient. Device tokens live in `<data>/push/apns-devices.json`, per owner, at most 10 per owner. A token Apple reports as gone (410, `BadDeviceToken`, `Unregistered`) is forgotten.

| Variable | Value |
| --- | --- |
| `AGENTSAM_APNS_KEY_ID` | The key's 10-character Key ID |
| `AGENTSAM_APNS_TEAM_ID` | The Apple team ID (`68M5FXET7D`) |
| `AGENTSAM_APNS_KEY` | The whole `.p8` file, pasted. One line with `\n` or with spaces also works |
| `AGENTSAM_APNS_KEY_FILE` | Instead of `AGENTSAM_APNS_KEY`: a path to the `.p8` |
| `AGENTSAM_APNS_TOPIC` | Optional; defaults to `com.starlacortes.ada` |

Without these the server still accepts iPhone registrations and sends nothing; the app's Notifications screen says the server isn't set up yet. With them, the log says `APNs: iPhone notifications are on.` at start.

Routes (signed in): `GET /api/push/apns?token=`, `POST /api/push/apns/register`, `/preferences`, `/unregister`, `/test`.

The app reports `sandbox` for Debug builds and `production` for Release (TestFlight), and the server sends to the matching Apple host.

## Apple setup (by hand, once)

1. **App ID**: developer.apple.com, Certificates, IDs & Profiles, Identifiers, `com.starlacortes.ada`. Tick **Push Notifications** and save. No push certificate is needed.
2. **Key**: Keys, +. Name it "Ada APNs", tick **Apple Push Notifications service (APNs)**, Configure: environment **Sandbox & Production**, restriction **Team Scoped (All Topics)**. Register, then **download the .p8** (Apple lets you download it once) and note the Key ID.
3. **Profiles**: the app's entitlements now include `aps-environment`, so its provisioning profiles must include Push. With manual signing, edit and save the App Store profile for `com.starlacortes.ada` (and the development one if you run on a device from Xcode), then download and double-click them. With automatic signing Xcode refreshes them. Until this is done, archiving the app fails at signing.
4. **Railway**: on the Ada service, add the three variables above and redeploy.
5. **Phone**: install the next TestFlight build, open the account menu, Notifications, turn them on, then **Send a test notification**.
