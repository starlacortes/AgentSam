# Ada for iPhone and Mac

Two small native apps, one for iPhone/iPad and one for Mac, that open Ada's web app full screen and ship through **TestFlight**. They are shells: Ada's engine and all her screens stay on the server, so a web release updates the apps with no new build.

What the shells add over a browser tab or the home-screen web app:

- Voice mode with the microphone, and Ada's spoken replies start without an extra tap.
- Files Ada makes download and then open the share sheet (iPhone) or a Save panel (Mac). Attaching files and photos works.
- The page runs under the notch and home bar, using the safe-area CSS the web app already has.
- Links to other sites open in the system browser. Google's sign-in refuses embedded web views, so **Connect Gmail / Google Ads** opens Safari and you come back to the app afterwards.
- A gold logo while Ada first loads, and a thin gold line at the top while a page loads.
- After you sign in to Google in Safari (Connect Gmail / Google Ads), coming back to the app refreshes the page so the new connection shows.
- Dark only, English and Spanish, signed in for 14 days like the web app (the session cookie is kept).

Not in the shells yet: push notifications (Web Push does not run inside an app web view; this needs APNs and a server change). To change the server address: on iPhone, open the Settings app → Ada → Address (or tap "Change server" on the "Can't reach Ada" screen); on Mac, View menu → Change Server…

The old native apps (a full SwiftUI client of the missions API) were retired and are not used here. The shells do not link `AgentSamCore`.

## What is in this folder

```
project.yml          XcodeGen spec: AdaiOS and AdaMac apps, plus AdaTests (server-address rules)
Config/Base.xcconfig bundle IDs, team, version, server address (no secrets)
Shared/              the web view, setup and error screens, icons (Assets.xcassets), en/es strings
iOS/  macOS/         the two app entry points; iOS/Settings.bundle (the Address field in iOS Settings); macOS/Ada.entitlements (sandbox, network, microphone, files)
scripts/             build-check.sh (CI), testflight.sh (archive, sign, upload), make-icons.cjs
```

`Ada.xcodeproj` is generated, not committed: `brew install xcodegen && cd Apps && xcodegen generate && open Ada.xcodeproj`.

| | iPhone / iPad | Mac |
|---|---|---|
| Scheme | `AdaiOS` | `AdaMac` |
| Bundle ID | `local.agentsam.ios` | `local.agentsam.mac` |
| Minimum | iOS 16 | macOS 13 |

To run on your own device from Xcode, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (git ignores it), put your Team ID in it, and run. The app asks for the server address on first launch. To skip that question for everyone, set `ADA_SERVER_URL` (in `Local.xcconfig`, or as the repository variable of the same name for TestFlight builds). In an `.xcconfig`, write it as `https:/$()/ada.example.com`, because `//` starts a comment there.

## Versions and build numbers

- **Version** people see: `MARKETING_VERSION` in `Config/Base.xcconfig` (1.0.0), or the `marketing_version` box when you run the workflow.
- **Build number**: the workflow uses the current UTC time as `YYYYMMDDHHMM`, so every upload is higher than the last and nothing needs bumping by hand.

## Part 1: what you do once in Apple's websites

You need the paid Apple Developer Program account. Everything here is done in a browser; none of it can be done from this repository.

1. **Register the two App IDs.** developer.apple.com → Account → Certificates, Identifiers & Profiles → Identifiers → **+** → App IDs → App. Add `local.agentsam.ios` (platform iOS) and `local.agentsam.mac` (platform macOS). No capabilities need turning on. *Bundle IDs can never change after the first upload. If you want different ones (a domain you own, say `com.yourname.ada`), change them in `Config/Base.xcconfig` first.*
2. **Create the two app records.** appstoreconnect.apple.com → Apps → **+** → New App, twice:
   - iOS, bundle ID `local.agentsam.ios`; macOS, bundle ID `local.agentsam.mac`.
   - **Name:** it must be unique in the whole App Store, and plain "Ada" is probably taken. Use something like "Ada Assistant". It is only the store name; the icon label on your devices stays "Ada".
   - SKU: anything (`ada-ios`, `ada-mac`). Primary language: English. User access: Full access.
3. **Make an App Store Connect API key.** App Store Connect → Users and Access → Integrations → App Store Connect API → **Team Keys** → **+**. Name it "Ada CI", access **Admin** (Apple needs Admin for it to create signing certificates for you). Download the `.p8` file (Apple shows it once) and note the **Key ID** and the **Issuer ID** at the top of the page.
4. **Find your Team ID.** developer.apple.com → Account → Membership details → Team ID (10 characters).
5. **Add the secrets to GitHub.** In this repository: Settings → Environments → New environment named **`testflight`** (optionally tick "Required reviewers" and add yourself to approve every upload). In it, add these **secrets**:
   - `APPLE_TEAM_ID`: the Team ID.
   - `ASC_KEY_ID`: the Key ID.
   - `ASC_ISSUER_ID`: the Issuer ID.
   - `ASC_KEY_P8`: open the `.p8` file in a text editor and paste everything, including the `-----BEGIN PRIVATE KEY-----` and `-----END PRIVATE KEY-----` lines.

   Optional: Settings → Secrets and variables → Actions → Variables → `ADA_SERVER_URL` = `https://your-ada-host`, so the apps never ask for an address. Never commit the `.p8` file (git ignores `*.p8`) and never paste it in a chat.
6. **Upload the first builds.** GitHub → Actions → **TestFlight** → Run workflow → platform `both`. It takes about 10 to 20 minutes per app. Then wait for Apple's processing email (5 to 30 minutes more).

## Part 2: TestFlight, on your side

1. App Store Connect → Users and Access → add each tester who is not you (Role: App Manager, or Customer Support, is enough). Internal testers must be members of your team, up to 100 people, and need no Apple review.
2. Open each app → **TestFlight** → Internal Testing → **+** → create a group (for example "Team"), add the testers, and add the build. Turn on automatic distribution so new builds reach them without extra steps.
3. **iPhone:** install the **TestFlight** app from the App Store, sign in with the same Apple ID, accept the invitation, tap Install. **Mac:** the TestFlight app on macOS 12 or newer works the same way.
4. Later uploads need only step 6 of Part 1 again. Builds expire in TestFlight after 90 days.

## How the pipeline works

- `.github/workflows/apple-apps.yml` builds both apps unsigned and runs `AdaTests` on every pull request that touches `Apps/`. It never uploads anything.
- `.github/workflows/testflight.yml` runs only when you start it. It calls `Apps/scripts/testflight.sh`, which generates the project, archives with `-allowProvisioningUpdates` plus the API key (so Xcode creates and uses cloud-managed certificates and profiles; no certificates or profiles are stored in GitHub), then exports with `destination: upload`, which sends the build to App Store Connect.
- The same script works on your Mac: export the four variables listed at the top of `scripts/testflight.sh` and run `Apps/scripts/testflight.sh ios` (or `macos`). `DRY_RUN=1` archives and exports to `Apps/build/` without uploading.

## If something fails

- *"No profiles for … were found" or "Communication with Apple failed":* the API key is not Admin, the App ID from step 1 is missing, or the Team ID is wrong.
- *"This bundle is invalid" / name or icon errors from App Store Connect:* the message names the field; the icons come from `design/icon/Ada-icon.svg` through `scripts/make-icons.cjs`.
- *Upload works but the build never appears:* check App Store Connect → the app → TestFlight → the build's status, and your email for a message from Apple.
- *Apple raised the minimum Xcode:* the workflows use `latest-stable` Xcode on a `macos-26` runner. If GitHub changes runner names, edit `runs-on` in the two workflow files.
