# Ada iPhone: Milestones 1–2 Implementation Specification

**Status:** Milestones 1–2 implemented; Milestone 2 verification in progress  
**Scope:** Foundation, connection, conversation list, core chat, live reply updates, and stop  
**Product name:** Ada  
**Internal compatibility name:** AgentSam / `AgentSamiOS`  
**Primary platform:** Native iPhone, SwiftUI, iOS 17+

## 1. Product direction

Build a new, thin native client for the current Ada server. Do not restore the retired team-centric iPhone product or move the agent engine onto the device.

The first vertical slice must let a person:

1. Connect to an Ada server with a personal app token.
2. See existing conversations grouped by project.
3. Create or open a conversation.
4. Send a text message to Ada.
5. Watch the reply and helper progress update.
6. Stop a running reply.
7. Read the completed response, including common Markdown formatting.

The server remains authoritative for authentication, conversations, messages, helper activity, missions, permissions, credentials, and files.

## 2. Milestone boundaries

### Milestone 1 — Foundation

- Native Xcode project and `AgentSamiOS` target
- Minimal Ada design system
- Mobile API models and decoding fixtures
- Keychain-backed personal-token storage
- Testable asynchronous API client
- Connection and account validation flow
- Application-level connection state
- Unit tests for storage, requests, responses, and errors

### Milestone 2 — Core chat

- Conversation list grouped by project
- Create and open conversations
- Chat history and native Markdown presentation
- Message composer and send flow
- Running state, helper activity, and visible progress steps
- Foreground-only polling with stale-response protection
- Stop a running reply
- Empty, loading, offline, and server-error states
- Unit, integration, and representative UI tests

### Explicitly outside Milestones 1–2

Do not add these while completing the first vertical slice:

- Photos, voice, approvals, or mission detail screens
- Push notifications
- Archiving, restore, search, schedules, or triggers
- Provider, connector, team, template, or people administration
- On-device agent execution or provider API keys
- Offline sending or a persistent local message database
- HTML workspace previews or Ada's remote-browser viewer
- Siri, App Intents, widgets, or share extensions
- iPad and macOS-specific layouts

## 3. Technical decisions

### 3.1 Project layout

Create the native source in the repository without changing the existing engine, server, or web application.

```text
AgentSam.xcodeproj
AppIOS/
  AdaIOSApp.swift
  AppModel.swift

  Configuration/
    ServerConnection.swift
    AppLanguage.swift

  Networking/
    AdaAPIClient.swift
    AdaAPIError.swift
    HTTPClient.swift

  Models/
    Authentication.swift
    Conversation.swift
    ConversationActivity.swift

  Security/
    TokenStore.swift
    KeychainTokenStore.swift

  Features/
    Connect/
      ConnectView.swift
      ConnectModel.swift
    Conversations/
      ConversationListView.swift
      ConversationListModel.swift
    Chat/
      ConversationView.swift
      ConversationModel.swift
      ComposerView.swift
      MessageView.swift
      MarkdownBlocks.swift
      WorkProgressView.swift

  DesignSystem/
    AdaTheme.swift
    Components.swift

  Resources/
    Assets.xcassets

AppIOSTests/
  Fixtures/
  NetworkingTests.swift
  TokenStoreTests.swift
  ConversationModelTests.swift
  MarkdownTests.swift

AppIOSUITests/
  ConnectionUITests.swift
  ConversationUITests.swift
  ChatUITests.swift
```

Preserve existing shared schemes and configuration files where possible. The user-facing target and app display name are **Ada**; retain `AgentSamiOS` and existing `AGENTSAM_*` compatibility identifiers where required by the repository.

### 3.2 Dependencies and language

- SwiftUI for views and navigation
- `Observation` / `@Observable` for observable models
- `async` / `await` and structured `Task` cancellation
- `URLSession` for HTTP
- Security framework for Keychain storage
- XCTest for unit and UI tests
- No third-party package is required for Milestones 1–2

Use an ephemeral in-memory `URLSessionConfiguration` for authenticated API traffic. Do not add persistent response caching for conversations.

### 3.3 Keep the engine out of the app

Do not import `AgentSamCore` into the iPhone target. Although the package supports iOS, it also contains the engine, connectors, persistence, and server-side tools.

Define only the wire models the app consumes. Unknown JSON fields must remain forward-compatible through normal `Codable` decoding behavior. Extract a shared contracts package later only if real contract drift demonstrates a need.

### 3.4 State ownership

Use focused models rather than one global model for every screen.

```text
AppModel
  Owns: server URL, authentication state, current account
  Publishes: connect / loading / connected / failed

ConversationListModel
  Owns: summaries, loading state, list errors
  Handles: refresh and conversation creation

ConversationModel
  Owns: one selected conversation and its polling lifecycle
  Handles: load, send, stop, refresh, foreground recovery

AdaAPIClient
  Owns: request construction, decoding, and typed API errors
  Does not own: view state or navigation

TokenStore
  Owns: personal-token persistence abstraction
  Production implementation: Keychain
```

Observable view models should be main-actor isolated. Networking and token persistence should be testable independently of SwiftUI.

## 4. Authentication and connection

### 4.1 Credential choice

Use a **personal app token** (`asam_…`), not the shared `AGENTSAM_TOKEN`.

Reasons:

- The token acts as the individual user with their existing role.
- It can be revoked without affecting the server or other devices.
- Existing `/api/*` routes already accept it as a bearer token.
- Cookie-session and CSRF handling are unnecessary for the native first release.

The first release may instruct the user to create the token in Ada's web Account page. Native email/password enrollment can be considered later; it is not required for Milestones 1–2.

### 4.2 Storage

- Store the token in Keychain with this-device-only, when-unlocked accessibility.
- Store the normalized server base URL in `UserDefaults`; it is configuration, not a secret.
- Save new credentials permanently only after `/api/auth/me` validates them.
- Preserve the previous working connection if a connection change fails.
- Signing out removes the token from Keychain and clears in-memory conversation data.
- Signing out does not revoke the token server-side; show where the user can revoke it.

Never write tokens, authorization headers, message contents, or server responses to logs.

### 4.3 Server URL rules

- Trim whitespace and remove trailing slashes.
- Add `https://` when the user enters a host without a scheme.
- Require a valid host and reject embedded credentials, query strings, and fragments.
- Production builds use HTTPS.
- Plain HTTP is permitted only for explicit local development destinations such as loopback.
- Do not add a broad App Transport Security exception.

### 4.4 Launch and connection states

```swift
enum ConnectionState: Equatable {
    case disconnected
    case validating
    case connected(accountName: String, role: String)
    case failed(message: String, canEditCredentials: Bool)
}
```

Launch flow:

1. Load the saved URL and token.
2. If either is absent, show Connect.
3. Otherwise validate with `GET /api/auth/me`.
4. On success, show Conversations and refresh the list.
5. On `401`, return to Connect with a revoked/invalid-token explanation.
6. On network failure, offer Retry and Edit connection; do not delete credentials automatically.

## 5. API contract for Milestones 1–2

All paths are relative to the normalized server base URL.

| Method | Path | Purpose | Success |
|---|---|---|---|
| GET | `/api/auth/me` | Validate token and obtain identity/role | 200 |
| GET | `/api/conversations` | List active conversations for the token owner | 200 |
| POST | `/api/conversations` | Create a conversation | 201 |
| GET | `/api/conversations/:id` | Load or refresh one complete conversation | 200 |
| POST | `/api/conversations/:id/messages` | Start Ada's reply | 202 |
| POST | `/api/conversations/:id/stop` | Stop the active reply and linked task | 202 |

### 5.1 Standard request headers

```http
Authorization: Bearer <personal-app-token>
Accept: application/json
Accept-Language: en
Content-Type: application/json
```

Use `Accept-Language: es` when Spanish output is selected. `Content-Type` is required only when a JSON body is present.

The CSRF header is for cookie-authenticated writes. Bearer-token requests do not depend on browser cookies.

### 5.2 Error payloads

Decode server errors from:

```json
{
  "reason": "Human-readable explanation"
}
```

Map errors into these categories:

- Invalid or expired credentials (`401`)
- Permission denied (`403`)
- Conversation missing (`404`)
- Reply already running or stale action (`409`)
- Request rejected, including no provider or empty message (`400`)
- Server failure (`5xx`)
- Transport failure or timeout
- Invalid response or decoding failure

Show the server's `reason` when available. Do not automatically retry message sends or stop requests.

### 5.3 Codable models

Use `UUID` for identifiers and an ISO-8601 date decoding strategy matching the server. Keep fields not needed by these milestones out of the mobile models.

Required conversation summary fields:

```text
id: UUID
title: String
projectName: String
updatedAt: Date
running: Bool
archivedAt: Date? (decode if present; no archive UI yet)
```

Required conversation fields:

```text
id: UUID
title: String
projectName: String
updatedAt: Date
running: Bool
ownerID: String
createdAt: Date
messages: [ConversationMessage]
```

Required message fields:

```text
id: UUID
role: user | assistant
text: String
createdAt: Date
status: running | complete | failed
missionIDs: [UUID]
teamIDs: [UUID]
activity: [AgentActivity]
steps: [MessageStep]?
quickReplies: [String]?
completedAt: Date?
```

Required activity fields:

```text
id: UUID
agentID: UUID
agentName: String
summary: String
state: String
updatedAt: Date
teamID: UUID?
teamName: String?
```

Required progress-step fields:

```text
id: UUID
label: String
state: working | done | failed
startedAt: Date
finishedAt: Date?
```

Treat unknown activity state strings as a generic waiting/unknown presentation rather than failing to decode the entire conversation.

### 5.4 Request bodies

Create conversation:

```json
{
  "projectName": "Personal"
}
```

Send message:

```json
{
  "text": "Summarize my research notes",
  "language": "en",
  "timeZone": "America/New_York"
}
```

Use `TimeZone.current.identifier`. The app UI remains English; `language` controls Ada's task output and may be `en` or `es`.

## 6. Screen specifications

### 6.1 Connect

Content:

- Ada wordmark and a short explanation that the app connects to the user's Ada server
- Server URL field
- Personal app token secure field
- Link/instructions for creating a token in the web Account page
- Connect button
- Inline progress and error presentation

Behavior:

- Disable Connect while validation is running.
- Do not show a blank generic error when the server supplies a useful reason.
- On success, replace Connect with Conversations; do not leave Connect in the navigation stack.
- Support VoiceOver labels, Dynamic Type, and software-keyboard avoidance.

### 6.2 Conversation list

Use a `NavigationStack` as the root authenticated interface.

Content:

- Navigation title: **Ada**
- New conversation toolbar button
- Manual refresh
- Conversations grouped by `projectName`
- Conversation title, relative update time, and running indicator
- Loading, empty, offline, and error states

Behavior:

- Preserve the server's conversation order within each project unless the product later specifies another sort.
- Default new conversations to **Personal** in this milestone.
- Creating a conversation immediately opens it.
- Tapping a conversation opens its complete current state.
- Refresh the list after a reply completes so titles, timestamps, and running indicators catch up.
- Empty state action: **Start a conversation**.

Do not add swipe actions or archive affordances yet.

### 6.3 Conversation detail

Content, top to bottom:

1. Navigation title with conversation title and project subtitle
2. Message history
3. Contextual helper/progress presentation for the latest running reply
4. Composer

Message presentation:

- User and assistant messages must be visually distinct without relying on color alone.
- Show the user's text exactly as sent.
- Hide assistant response text while its status is `running`; show progress instead.
- Show completed and failed response states distinctly.
- Enable text selection for completed replies.
- Keep the latest message visible when sending, unless the user has deliberately scrolled upward.
- Provide quick replies when present; selecting one sends it through the same guarded send path.

Progress presentation:

- Prefer the latest progress step whose state is `working`.
- Otherwise show Ada's current activity summary.
- When helpers are present, show their names and concise status without exposing internal prompts or credentials.
- Do not reproduce the retired multi-team dashboard.

### 6.4 Composer

- Multiline text field with a clear placeholder
- Send button disabled for empty/whitespace-only text
- Send button disabled while a send request is active or the conversation is running
- Stop button replaces or accompanies Send while a reply is running
- Clear the draft only after the server accepts the message
- Preserve the draft after a network or server error
- Show an inline error without discarding current conversation content

### 6.5 Markdown rendering

Implement a small native block renderer; do not use a web view.

Milestone 2 support:

- Paragraphs and line breaks
- Headings
- Bullet and numbered lists
- Block quotes
- Fenced code blocks with monospaced text and horizontal scrolling
- Inline bold, italic, code, and links through `AttributedString`
- Markdown tables preserved as readable monospaced/preformatted blocks
- Copy for code blocks

Do not execute or render raw HTML. Unknown constructs fall back to readable plain text rather than disappearing.

## 7. Chat lifecycle and synchronization

### 7.1 Open conversation

1. Cancel polling for any previously viewed conversation.
2. Increment a conversation-generation identifier.
3. Load `GET /api/conversations/:id` once.
4. Ignore any response whose conversation ID or generation no longer matches the visible screen.
5. If a message is running, start the polling loop.

### 7.2 Send message

1. Trim the draft for validation; do not send an empty message.
2. Guard against concurrent sends and an already-running conversation.
3. If no conversation exists yet, create one and use its returned ID.
4. POST the message body.
5. Replace local state with the complete returned `202` conversation.
6. Clear the draft only after acceptance.
7. Start polling if the assistant message is running.
8. On `409`, reload the conversation and show that Ada is already working.
9. Never automatically repeat the POST after a timeout or ambiguous transport failure; reload and let the user decide.

### 7.3 Polling

The server provides live conversation updates through repeated conversation GETs, not a conversation WebSocket.

```text
No running message:
  no polling

Running assistant message with no streamed text:
  poll after 900 ms

Running assistant message with streamed text present:
  poll after 250 ms
```

Rules:

- Only the visible conversation polls.
- Only poll while the app is active/foregrounded.
- Use a cancellable structured task; never use an untracked repeating timer.
- Permit only one outstanding refresh per conversation.
- Recompute the next delay from the latest response.
- Stop polling when no message remains running.
- On a transient refresh error, retain current content and use a bounded backoff; do not tight-loop.
- On `401`, stop polling and return to connection handling.
- On foreground return, perform one immediate refresh rather than waiting for the old delay.
- On completion, refresh the conversation list once.

### 7.4 Stop reply

1. Require an explicit tap on Stop.
2. Disable duplicate Stop taps while the request is in flight.
3. POST `/api/conversations/:id/stop` once.
4. Reload the conversation after acceptance.
5. If the server still reports running, continue normal polling while stopping is pending.
6. Surface a failed stop without discarding the conversation.

Stopping is server behavior; the app must not mark a reply stopped locally before the server confirms the current state.

## 8. Accessibility, localization, and privacy

### Accessibility

- Dynamic Type for all primary content and controls
- VoiceOver labels and traits for Send, Stop, New conversation, Retry, and running state
- Minimum comfortable touch targets for composer and toolbar controls
- Sufficient contrast in light and dark appearance
- Running/completed/failed states conveyed with text or symbols, not color alone
- Keyboard remains fully usable when the keyboard appears and dismisses

### Language boundary

- Native app chrome is English for this milestone.
- Ada responses may be English or Spanish.
- Do not translate or rewrite server-authored message content in the app.
- Keep output-language selection separate from the app's interface language.

### Privacy

- No analytics or third-party telemetry in these milestones.
- No persistent local conversation cache.
- No secrets in source, fixtures, logs, test names, or screenshots.
- Test fixtures use fictional IDs and content.
- API errors shown to users may include the server's safe reason but not raw headers or request bodies.

## 9. Test plan

### 9.1 Milestone 1 unit tests

- URL trimming, HTTPS defaulting, and invalid URL rejection
- Loopback-only development HTTP behavior
- Keychain save, read, replace, and delete through a fake store
- Failed validation leaves the previous working connection intact
- Bearer authorization and language headers are correct
- JSON request bodies match the server contract
- `/auth/me`, conversation, message, activity, and step fixtures decode
- Missing optional fields decode successfully
- Unknown activity state does not fail conversation decoding
- Server `reason` becomes the typed error message
- `401`, `403`, `409`, `5xx`, transport, and decoding errors remain distinguishable
- Tokens and authorization headers never appear in error descriptions

### 9.2 Milestone 2 unit tests

- Conversations group by project without losing server order
- Creating a conversation selects the returned conversation
- Empty and whitespace-only drafts cannot send
- Concurrent Send taps produce one request
- Draft clears on acceptance and survives failure
- Running-state detection matches the latest conversation
- Poll delay is 250 ms while streaming and 900 ms otherwise
- No polling occurs for a completed conversation
- Leaving the screen cancels pending polling
- Backgrounding stops polling; foregrounding triggers one refresh
- Slow responses cannot replace a newer conversation
- A refresh cannot overlap another refresh for the same model
- `409` send response reloads rather than retrying the message
- Stop sends once and reloads current state
- Markdown fixtures preserve text, links, lists, code, tables, and unknown blocks

### 9.3 Local integration test

Run the existing server locally using the repository's documented command:

```bash
cd Server && AGENTSAM_TOKEN=dev AGENTSAM_INSECURE_COOKIES=1 swift run
```

Create a local account and a personal app token through the existing web flow. Use that personal token in the app. Do not use the development server token as the app's normal credential and do not commit any credential.

Verify against the real server:

1. Valid connection returns the expected account and role.
2. Existing conversations appear with the correct owner scope.
3. A newly created conversation appears on the server and in the web app.
4. Sending from iPhone creates the user message and running assistant reply.
5. Progress and final response match the web representation.
6. Stop is reflected by the server and visible in the web app.
7. Revoking the personal token causes the next validation/request to require reconnection.
8. A member token cannot access another owner's conversations.

### 9.4 Representative UI tests

- Connect failure, correction, and success
- Empty conversation list to new conversation
- Open existing conversation and read history
- Send a message and observe running then complete states
- Stop a running reply
- Preserve a draft after a simulated request failure
- VoiceOver labels and Dynamic Type smoke checks on Connect, Conversations, and Chat

Record which checks ran in the simulator, which ran against the local server, and which remain unverified. Do not describe a build or test as successful unless it actually ran.

## 10. Ordered implementation checklist

### Milestone 1 — Foundation

- [x] **M1.1 Project preservation:** inspect the existing Xcode container and shared schemes; preserve user changes and compatibility identifiers.
- [x] **M1.2 Target:** create the `AgentSamiOS` native target with Ada as the display name and iOS 17+ deployment target.
- [x] **M1.3 App shell:** add `AdaIOSApp`, root connection-state routing, and minimal light/dark design tokens.
- [x] **M1.4 Wire models:** implement only the authentication and conversation models required by Milestones 1–2.
- [x] **M1.5 Fixtures:** add sanitized representative JSON fixtures captured from or aligned with current server responses.
- [x] **M1.6 Token storage:** implement `TokenStore`, Keychain production storage, and an in-memory test double.
- [x] **M1.7 HTTP abstraction:** add a testable async HTTP boundary, typed errors, ISO-8601 decoding, and ephemeral session configuration.
- [x] **M1.8 API client:** implement `/auth/me` and the five conversation endpoints with exact headers and bodies.
- [x] **M1.9 Connection model:** implement launch restoration, validation, previous-connection preservation, and sign-out.
- [x] **M1.10 Connect UI:** implement URL/token entry, progress, safe errors, retry, accessibility, and keyboard behavior.
- [x] **M1.11 Foundation verification:** run the native unit tests and a generic simulator build; document environment limitations if Xcode or a simulator is unavailable.

**Milestone 1 exit gate:** A user can enter a server URL and personal token, validate the account, relaunch without re-entering credentials, and sign out. Invalid, revoked, and unreachable-server states are understandable. No chat UI is required yet.

### Milestone 1 verification record — 2026-12-21

- `xcodebuild -list -project AgentSam.xcodeproj` resolved the `AgentSamiOS` scheme and both app and test targets.
- The app compiled successfully with Xcode 27.3 for the iOS 27.2 simulator. The built metadata identifies **Ada**, bundle ID `local.ada`, version `1.0`, and iOS 17.0 minimum deployment.
- `xcodebuild test -project AgentSam.xcodeproj -scheme AgentSamiOS -destination 'id=C64C2928-043F-4201-93F7-B618E6692699' -derivedDataPath .ios-build/derived-data -resultBundlePath .ios-build/evidence/m1-tests.xcresult` passed **17 of 17 tests**. Tests used isolated in-memory stores and an HTTP test transport, not a real server.
- The verified simulator build installed and launched successfully on the task-owned iPhone simulator. The initial Connect screen was visually inspected with no obvious clipping or hierarchy defects.
- A blank-token attempt with a server URL is unit-tested to show `Enter a personal app token.` without making a network request.
- `plutil -lint AgentSam.xcodeproj/project.pbxproj` and `git diff --check` passed.

**Not yet verified:** a real Keychain save/read cycle, live account/server authentication, restored-session behavior against a real server, physical-device behavior, App Store signing, VoiceOver, or Dynamic Type. The remote browser could not open an automation host; native UI automation then timed out creating its simulator session, so an actual tap, keyboard appearance, and visible blank-token error remain unverified. A read-only browser preview was started, but this is not evidence that input works.

### Milestone 2 — Core chat

- [x] **M2.1 Conversation list model:** implement initial load, manual refresh, project grouping, and create conversation.
- [x] **M2.2 Conversation list UI:** implement navigation, loading/empty/error states, running indicators, and New conversation.
- [x] **M2.3 Conversation model:** implement one-conversation loading, generation identity, replace semantics, and lifecycle cancellation.
- [x] **M2.4 Message presentation:** implement user/assistant rows, status presentation, selection, and safe auto-scroll behavior.
- [x] **M2.5 Markdown:** implement the bounded native block renderer and fixture-backed tests.
- [x] **M2.6 Work progress:** implement latest-step selection, Ada activity, helper summaries, and quick replies.
- [x] **M2.7 Composer and send:** implement validation, send locking, draft preservation, `202` replacement, and `409` recovery.
- [x] **M2.8 Polling:** implement foreground-only adaptive polling, no overlap, bounded error backoff, and foreground catch-up.
- [x] **M2.9 Stop:** implement explicit stop, duplicate-tap prevention, reload, and failure presentation.
- [x] **M2.10 List reconciliation:** refresh summaries after completion and when returning from a conversation.
- [ ] **M2.11 Accessibility pass:** verify Dynamic Type, VoiceOver, contrast, touch targets, and keyboard avoidance on the three primary screens.
- [ ] **M2.12 Automated verification:** run native unit/UI tests plus the existing affected server tests if any server behavior is touched.
- [ ] **M2.13 Real-server acceptance:** complete and record the local integration flow with a personal token and a real Ada reply.
- [x] **M2.14 Vertical-slice review:** compare behavior with the current web chat; confirm no old team/mission-control concepts were introduced.

**Milestone 2 exit gate:** On a real local server, a user can connect, create or open a chat, send a message, watch progress through completion, stop a reply, and recover from foreground/network transitions without duplicate sends or stale content.

## 11. Definition of done for the first vertical slice

The slice is complete only when all of the following are true:

- [ ] The app builds from the repository's native project without modifying server behavior.
- [ ] Personal tokens are stored only in Keychain and never logged.
- [ ] All Milestones 1–2 unit tests pass, or any unavailable environment/check is explicitly reported.
- [ ] The real-server send/progress/complete flow has been observed.
- [ ] Stop has been observed against the real server.
- [ ] Foreground return and reconnect cannot issue duplicate message sends.
- [ ] A response from a previously selected conversation cannot overwrite the visible one.
- [ ] Core Markdown remains readable and raw HTML is not executed.
- [ ] VoiceOver and Dynamic Type checks cover Connect, Conversations, and Chat.
- [ ] The implementation report lists exact commands, test results, and remaining gaps.

## 12. Recommended implementation sequence

Use two vertical slices rather than building every layer in isolation:

1. **Connection slice:** project → token store → API client → `/auth/me` → Connect UI → tests.
2. **Chat slice:** list → open → send → poll → progress/Markdown → stop → real-server acceptance.

Keep each slice runnable. Do not begin photos, approvals, voice, or push until Milestone 2's exit gate has passed.
