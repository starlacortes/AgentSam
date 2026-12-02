# Ada for iPhone and Mac

Two small native apps, one for iPhone/iPad and one for Mac, that open Ada's web app full screen and ship through **TestFlight**. They are shells: Ada's engine and all her screens stay on the server, so a web release updates the apps with no new build.

What the shells add over a browser tab or the home-screen web app:

- Voice mode with the microphone, and Ada's spoken replies start without an extra tap.
- Files Ada makes download and then open the share sheet (iPhone) or a Save panel (Mac). Attaching files and photos works.
- **Ada in the iPhone share sheet.** In any app (Files, Mail, Photos, Safari, WhatsApp…) tap Share → **Ada**. Ada opens a new chat with the files attached and any text or link in the message box, ready for you to add a question and send. See [Sharing to Ada from other apps](#sharing-to-ada-from-other-apps).
- The page runs under the notch and home bar, using the safe-area CSS the web app already has.
- Links to other sites open in the system browser. Google's sign-in refuses embedded web views, so **Connect Gmail / Google Ads** opens Safari and you come back to the app afterwards.
- A gold logo while Ada first loads, and a thin gold line at the top while a page loads.
- After you sign in to Google in Safari (Connect Gmail / Google Ads), coming back to the app refreshes the page so the new connection shows.
- Dark only, English and Spanish, signed in for 14 days like the web app (the session cookie is kept).

Not in the shells yet: push notifications (Web Push does not run inside an app web view; this needs APNs and a server change). To change the server address: on iPhone, open the Settings app → Ada → Address (or tap "Change server" on the "Can't reach Ada" screen); on Mac, View menu → Change Server…

The old native apps (a full SwiftUI client of the missions API) were retired and are not used here. The shells do not link `AgentSamCore`.

## What is in this folder

```
project.yml          XcodeGen spec: AdaiOS and AdaMac apps, the AdaShare share extension, plus AdaTests (server-address and share-inbox rules)
Config/Base.xcconfig bundle IDs, team, version, server address (no secrets)
Shared/              the web view, setup and error screens, icons (Assets.xcassets), en/es strings
iOS/  macOS/         the two app entry points; iOS/Settings.bundle (the Address field in iOS Settings); iOS/Ada.entitlements (App Group); macOS/Ada.entitlements (sandbox, network, microphone, files)
ShareExtension/      "Ada" in the iPhone share sheet: ShareViewController.swift, en/es strings, AdaShare.entitlements (App Group)
scripts/             build-check.sh (CI), testflight.sh (archive, sign, upload), make-icons.cjs
```

`Ada.xcodeproj` is generated, not committed: `brew install xcodegen && cd Apps && xcodegen generate && open Ada.xcodeproj`.

| | iPhone / iPad | Mac |
|---|---|---|
| Scheme | `AdaiOS` | `AdaMac` |
| Bundle ID | `com.starlacortes.ada` | `com.starlacortes.ada.mac` |
| Share extension | `com.starlacortes.ada.share` | none |
| App Group | `group.com.starlacortes.ada` | none |
| Minimum | iOS 16 | macOS 13 |

To run on your own device from Xcode, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (git ignores it), put your Team ID in it, and run. The app asks for the server address on first launch. To skip that question for everyone, set `ADA_SERVER_URL` (in `Local.xcconfig`, or as the repository variable of the same name for TestFlight builds). In an `.xcconfig`, write it as `https:/$()/ada.example.com`, because `//` starts a comment there.

## Versions and build numbers

- **Version** people see: `MARKETING_VERSION` in `Config/Base.xcconfig` (1.0.0), or the `marketing_version` box when you run the workflow.
- **Build number**: the workflow uses the current UTC time as `YYYYMMDDHHMM`, so every upload is higher than the last and nothing needs bumping by hand.

## Part 1: what you do once in Apple's websites

You need the paid Apple Developer Program account. Everything here is done in a browser; none of it can be done from this repository.

1. **Register the App Group and the three App IDs.** developer.apple.com → Account → Certificates, Identifiers & Profiles → Identifiers.
   - **+** → **App Groups** → description "Ada shared files", identifier `group.com.starlacortes.ada`.
   - **+** → App IDs → App → `com.starlacortes.ada` (platform iOS). Tick **App Groups** under Capabilities, save, then click **Configure** next to App Groups and choose `group.com.starlacortes.ada`.
   - **+** → App IDs → App → `com.starlacortes.ada.share` (platform iOS, description "Ada Share"). Tick **App Groups** the same way and choose the same group. This is the "Ada" entry in other apps' share sheets; it ships inside the iPhone app and needs no app record of its own.
   - **+** → App IDs → App → `com.starlacortes.ada.mac` (platform macOS). No capabilities.

   If you already registered the old `local.agentsam.ios` / `local.agentsam.mac` IDs, you can ignore or delete them; nothing was uploaded with them. *Bundle IDs can never change after the first upload. If you want different ones (a domain you own, say `com.yourname.ada`), change `ADA_BUNDLE_ID_IOS` and `ADA_BUNDLE_ID_MAC` in `Config/Base.xcconfig` first; the share extension and App Group IDs follow the iPhone one.* (Xcode can usually register the extension and group by itself during the upload, because the API key is Admin, but registering them by hand avoids a failed first run.)
2. **Create the two app records.** appstoreconnect.apple.com → Apps → **+** → New App, twice:
   - iOS, bundle ID `com.starlacortes.ada`; macOS, bundle ID `com.starlacortes.ada.mac`.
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

## Sharing to Ada from other apps

On iPhone and iPad, **Ada** appears in the share sheet of other apps for documents (PDF, Word, spreadsheets, any file), photos, text and web links, up to 5 items at a time. If Ada isn't in the row of app icons, scroll the row to the end, tap **More**, and turn Ada on (you can drag her up the list too).

What happens when you tap it:

1. A small Ada sheet says "Sending to Ada…". The extension copies what you shared into a folder only Ada can read (the App Group). Photos become JPEGs of at most 2048 pixels. Files over Ada's 5 MB limit are left out and named on the sheet.
2. It opens Ada. Ada starts a **new chat**: files appear as chips in the composer (photos as photo attachments), and any text or link goes into the message box. Nothing is sent until you tap send, and, as with any new chat, nothing is saved until then.
3. Uploading happens in Ada's page with your normal sign-in, the same as tapping "Attach files". The extension never sees your password or session. If you are signed out, sign in and the chat opens with the files.

If Ada can't be opened from the share sheet (iOS doesn't officially let share extensions open their app; Ada uses the same workaround most apps use), the sheet says "Saved for Ada" and the files wait until you open Ada yourself. Anything not picked up within 3 days is deleted.

Under the hood: `ShareExtension/ShareViewController.swift` writes the share with `Shared/AdaShareInbox.swift`; the app (`AdaModel.deliverShares`) passes it to the page's `window.adaShare.receive`, and the page (`Web/src/lib/appShare.ts`, `CoordinatorPage`) attaches it and replies on the `adaShare` message handler so the app deletes its copy.

## How the pipeline works

- `.github/workflows/apple-apps.yml` builds both apps unsigned and runs `AdaTests` on every pull request that touches `Apps/`. It never uploads anything.
- `.github/workflows/testflight.yml` runs only when you start it. It calls `Apps/scripts/testflight.sh`, which generates the project, archives with `-allowProvisioningUpdates` plus the API key (so Xcode creates and uses cloud-managed certificates and profiles for the app and its share extension; no certificates or profiles are stored in GitHub), checks that the share extension is inside the iPhone app and both carry the App Group, then exports with `destination: upload`, which sends the build to App Store Connect.
- The same script works on your Mac: export the four variables listed at the top of `scripts/testflight.sh` and run `Apps/scripts/testflight.sh ios` (or `macos`). `DRY_RUN=1` archives and exports to `Apps/build/` without uploading.

## If something fails

- *"No profiles for … were found" or "Communication with Apple failed":* the API key is not Admin, an App ID from step 1 is missing (including `com.starlacortes.ada.share`), or the Team ID is wrong.
- *"… is not signed with the App Group":* App Groups isn't ticked on `com.starlacortes.ada` or `com.starlacortes.ada.share`, or they aren't both set to `group.com.starlacortes.ada` (Part 1, step 1).
- *Ada is missing from the share sheet after installing:* open Ada once, then look under **More** at the end of the share sheet's app row. The share sheet only lists Ada for files, photos, text and links, and at most 5 items.
- *"This bundle is invalid" / name or icon errors from App Store Connect:* the message names the field; the icons come from `design/icon/Ada-icon.svg` through `scripts/make-icons.cjs`.
- *Upload works but the build never appears:* check App Store Connect → the app → TestFlight → the build's status, and your email for a message from Apple.
- *Apple raised the minimum Xcode:* the workflows use `latest-stable` Xcode on a `macos-26` runner. If GitHub changes runner names, edit `runs-on` in the two workflow files.
