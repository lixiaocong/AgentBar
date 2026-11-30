# AGENTS.md — AgentBar

Minimal macOS menu-bar app that tracks coding-agent quota usage.
Written in Swift 6 / SwiftUI, targeting macOS 14+.

Codex, GitHub Copilot, Gemini, and Claude are displayed **simultaneously** after AgentBar-owned browser sign-in. Tokens are stored in macOS Keychain entries owned by AgentBar, so CLI or IDE profile changes do not silently switch the accounts shown in AgentBar.

---

## UI parity

Any user-facing UI change must be evaluated for both platforms:

- macOS SwiftUI: `Sources/AgentBar/Views/`
- Windows WPF: `Windows/src/AgentBar.Windows/`

If a UI change intentionally applies to only one platform, document the reason in the change summary. Otherwise, keep the macOS and Windows popover/settings structures aligned.

---

## Project layout

```
Sources/AgentBar/
├── AgentBarApp.swift          Entry point and app-delegate controller wiring
├── AppModel.swift             @Observable view-model, multi-provider refresh loop
├── AgentBarHistoryWindowController.swift  Singleton, multi-display History window lifecycle
├── History/
│   ├── QuotaHistoryStore.swift      SQLite schema, sampling, reset classification, queries
│   ├── QuotaHistoryManager.swift    Shared recording preference, stats, maintenance state
│   ├── QuotaHistoryModels.swift     History records, ranges, event types, downsampling
│   └── QuotaHistoryViewModel.swift  Account/window selection and range loading
└── Views/
    ├── MenuBarView.swift       Provider quota gauges and History/Settings actions
    ├── QuotaHistoryView.swift  Account sidebar and per-window Swift Charts
    └── SettingsView.swift      Credentials plus history recording and cleanup controls
Sources/AgentBarCore/
├── Models/AgentQuotaModels.swift        Shared provider, snapshot, and metric models
├── Codex/CodexQuotaService.swift        ChatGPT Codex quota API
├── GitHubCopilot/GitHubCopilotQuotaService.swift  Copilot quota API
├── Gemini/GeminiQuotaService.swift      Code Assist quota API
└── Widget/
    ├── AgentWidgetState.swift            Shared state model + AgentWidgetStateStore (App Group container)
    └── AgentAccountSnapshotLoader.swift  Loads each provider's snapshot for the widget timeline
Sources/AgentBarWidgetExtension/
└── AgentBarWidgetExtension.swift  Widget, timeline provider, view, and WidgetConfigurationIntent
Tests/AgentBarTests/
├── CodexQuotaServiceTests.swift
├── GitHubCopilotQuotaServiceTests.swift
├── GeminiQuotaServiceTests.swift
└── QuotaHistoryStoreTests.swift
```

---

## Providers

All providers are fetched **concurrently** on the configured update interval, defaulting to 10 seconds. Each provider section appears independently in the menu-bar popover — if one fails, the others still display.

### Codex (`AgentProviderKind.codex`)

| Property | Value |
|---|---|
| API endpoint | `GET https://chatgpt.com/backend-api/wham/usage` |
| Auth headers | `Authorization: Bearer <access_token>` `ChatGPT-Account-Id: <account_id>` |
| Credentials source | AgentBar browser login stored in macOS Keychain |
| Displayed metrics | 5-hour usage window, weekly usage window |

The service loads the AgentBar-stored access token and ChatGPT account id from Keychain, refreshes the token when needed, then makes the HTTP request. AgentBar does not read `~/.codex/auth.json`.

### GitHub Copilot (`AgentProviderKind.githubCopilot`)

| Property | Value |
|---|---|
| API endpoint | `GET https://api.github.com/copilot_internal/user` |
| Auth headers | `Authorization: Bearer <oauth_token>` |
| Credentials source | AgentBar GitHub browser login stored in macOS Keychain |
| Displayed metric | Monthly premium-request usage vs. plan allowance |

The app uses GitHub's browser/device authorization flow and stores the resulting OAuth token in AgentBar's Keychain service. AgentBar does not read `~/.config/github-copilot/apps.json` or IDE Copilot keychain entries by default.

The `copilot_internal/user` endpoint returns `quota_snapshots.premium_interactions` with:
- `remaining` — requests remaining this cycle
- `entitlement` — total included requests
- `percent_remaining` — float 0–100
- `unlimited` — true for plans with no cap (e.g. Business)
- `quota_reset_date_utc` — ISO8601 reset timestamp
- `login` — GitHub username
- `copilot_plan` — plan name (e.g. `"pro"`, `"business"`)

### Gemini Code Assist (`AgentProviderKind.gemini`)

| Property | Value |
|---|---|
| API endpoints | `POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` (get project ID + tier) → `POST https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota` (get per-model quota buckets) |
| Auth headers | `Authorization: Bearer <access_token>` |
| Token refresh | `POST https://oauth2.googleapis.com/token` with `refresh_token` + Gemini CLI OAuth client metadata loaded at runtime |
| Credentials source | AgentBar Google browser login stored in macOS Keychain |
| Account label | Read from the Google OAuth userinfo response |
| Displayed metrics | Per-model request quota (e.g. Gemini 2.5 Flash, Gemini 3 Flash Preview) |

**Shared quota**: Gemini CLI and Antigravity IDE use the same Google account and Cloud Code Assist quota. The Gemini provider covers both tools.

The service:
1. Loads AgentBar-stored `access_token`, `refresh_token`, and expiry from Keychain
2. Loads the Gemini OAuth client ID/secret from the installed Gemini CLI JavaScript bundle at runtime. Do not commit those values.
3. Refreshes the token via Google OAuth if expired
4. Calls `loadCodeAssist` to get the project ID and user tier (Free, Legacy, Standard)
5. Calls `retrieveUserQuota` to get per-model quota buckets
6. Filters out unavailable models (those with `remainingFraction: 0` and epoch reset time)
7. Builds one `AgentQuotaMetric` per available model

Supported tiers:

| Tier ID | Display name |
|---|---|
| `free-tier` | Free |
| `legacy-tier` | Legacy |
| `standard-tier` | Standard |

### Claude Code (`AgentProviderKind.claude`)

| Property | Value |
|---|---|
| API endpoints | `GET https://api.anthropic.com/api/oauth/usage` (rate-limit windows) and `GET https://api.anthropic.com/api/oauth/profile` (account + plan) |
| Auth headers | `Authorization: Bearer <access_token>` |
| Authorize / token | `https://platform.claude.com/oauth/authorize` → `POST https://platform.claude.com/v1/oauth/token` (PKCE S256, **JSON** body, not form-encoded) |
| Credentials source | AgentBar browser login stored in macOS Keychain |
| Displayed metrics | Every usage window the API returns, currently `five_hour`, `seven_day`, `seven_day_opus`, `seven_day_sonnet` |

Claude Code is a public OAuth client — PKCE, no client secret — so its client ID lives in
`ClaudeOAuthConfiguration` (Swift) and `ClaudeQuotaService` (C#). The callback listens on port
54546/54547 rather than Claude Code's own 54545, so a concurrent `claude login` cannot capture
AgentBar's callback.

Usage windows are keyed by name at the top level of the response, each carrying `utilization`
(0–100) and `resets_at`. Anthropic adds windows over time, so both platforms accept **any**
top-level object with a `utilization` value instead of matching a fixed key list, skip windows
reporting `is_enabled: false`, and humanize unknown keys for display. When adding rounding logic
here, note that Swift rounds halves away from zero while .NET rounds to even — the C# side pins
`MidpointRounding.AwayFromZero` so both platforms render the same labels.

AgentBar does not read Claude Code's own `auth.json` or `.credentials.json`. Browser sign-in is the
only way to add a Claude account, matching Codex, GitHub Copilot, and Gemini.

### Z.ai Coding Plan (`AgentProviderKind.zai`)

| Property | Value |
|---|---|
| API endpoint | `GET https://api.z.ai/api/monitor/usage/quota/limit` |
| Auth headers | `Authorization: Bearer <coding_plan_token>` with raw-token retry for compatibility |
| Credentials source | AgentBar Z.ai Coding Plan credential stored in macOS Keychain |
| Displayed metrics | Dynamic `limits[]` list returned by the usage monitor API, including 5-hour token, weekly token, and MCP/monthly limits when present |

Only the international Z.ai host is supported. The service uses `https://api.z.ai` for monitor data and the settings link opens `https://z.ai/manage-apikey/coding-plan/personal/usage`. Do not call the general pay-as-you-go endpoint for quota data.

---

## Data model

```
AgentQuotaSnapshot
  provider       AgentProviderKind
  accountLabel   String           displayed in header (e.g. "@username")
  planType       String?          e.g. "Pro"
  modelName      String?          (Codex – not currently populated)
  sourceSummary  String           e.g. "GitHub Copilot API"
  metrics        [AgentQuotaMetric]
  updatedAt      Date

AgentQuotaMetric
  id             String           stable identifier for ForEach
  title          String           e.g. "Premium requests / month"
  usedPercent    Double           0–100
  usedLabel      String           e.g. "42/300 used"
  remainingLabel String           e.g. "258 left"
  resetsAt       Date?
```

`highlightMetric` — the participating metric with the highest `usedPercent` across providers — drives the menu-bar title and icon.

On macOS, omit the Codex weekly GPT Reserve from live and historical displays, including cached widget snapshots. Other reserve windows do not participate in overall status. For configured accounts, History shows a 5-hour chart only when the account's last successful snapshot reported that window. Archived accounts retain their recorded history.

---

## Persistence

Credentials are stored by AgentBar in macOS Keychain. Non-secret account markers live under:
- Codex: `~/Library/Application Support/AgentBar/CodexAccounts`
- GitHub Copilot: `~/Library/Application Support/AgentBar/GitHubCopilotAccounts`
- Gemini: `~/Library/Application Support/AgentBar/GeminiAccounts`
- Claude: `~/Library/Application Support/AgentBar/ClaudeAccounts`
- Z.ai: `~/Library/Application Support/AgentBar/ZAIAccounts`
- Junie: `~/Library/Application Support/AgentBar/JunieAccounts`

The installed `com.agentbar.menu` app uses the `AgentBar Auth v3` Keychain service. Ad-hoc `swift run` builds use `AgentBar Auth Debug v2`; never make them share a service because an unsigned debug build's designated requirement is cdhash-based and changes after rebuilding. The installed app migrates `AgentBar Auth v2` and then the legacy `AgentBar Auth` vault, leaving old items intact after migration. `scripts/install-app.sh` must prefer an Apple Development identity with a stable Team ID so Keychain authorization survives local rebuilds.

Quota history is stored separately at `~/Library/Application Support/AgentBar/quota-history.sqlite3` using SQLite WAL mode. The database contains normalized account/window metadata and quota samples, never credentials or complete API responses.

On macOS, `quotaWorkingHours` stores a Monday-first `weeklyHours` array with seven independent sets of local hours. Decode legacy `hours` and `startHour`/`endHour` preferences as Monday-Friday schedules with empty weekends. `AgentQuotaBaseline` must use each day's selected hours, including selected weekends, for both quota gauges and history bands. The Settings 7x24 grid uses native accessible buttons, previews a rectangular selection during dragging, and persists once on mouse-up. Keep the same schedule in widget snapshots; do not restore a hard-coded weekday filter. Windows and web scheduling are separate implementations.

Scheduled quota colors compare usage with the baseline in selected working hours, not wall-clock hours. Use five symmetric bands at -3h, -1h, +1h, and +3h: more than 3 hours behind is dark green, 1-3 behind is medium green, within 1 hour is green, 1-3 ahead is yellow, and more than 3 ahead is red. Subtract/add these fixed durations from the baseline's remaining working time within the quota cycle, then convert to a percentage and clamp to 0...100. Lunch, nights, and unselected days must not move any threshold when the balance is unchanged. Exact equality stays in the band closer to the baseline. Exhausted quotas are always red. History bands use the same values and include working-interval boundaries and 0%/100% clipping points for accurate interpolation. Keep the percentage-only fallback for unknown or expired reset schedules. This shared Swift logic serves the macOS menu, popover, widget, and History; Windows has a separate schedule implementation.

Quota data colors must use the same opaque sRGB values from `AgentQuotaDisplayColor`: labels, percentages, bars, History regions, and legend swatches. Do not introduce opacity, pale/dark variants, or theme-based substitutions for those data marks. Keep the macOS popover's original decorative styling: subtle tinted card backgrounds, low-opacity borders, and filled subscription badges. Those surfaces intentionally soften the same status tint; replacing them with white cards and opaque outlines made the window visually harsh and was rejected. Do not propagate this popover-only decoration change to History or the widget. Provider logos and system control accents retain their own meanings. Render the status icon into a tagged sRGB bitmap instead of `NSImage.lockFocus`; only its neutral track and baseline marker may follow the button's effective appearance. Use one reference time for icon colors and baseline markers. Earlier fixes left foreground text saturated while changing data-fill opacity, and then depended on app/button appearance, both of which violated the requested exact data-color consistency. Pixel tests must compare the fixed palette with History regions/legends/percentages, the native status label/fill, the popover bar, and widget percentages/bars across light/dark and menu-bar appearances. `AGENTBAR_RENDER_CHECK_DIR` exports synthetic render fixtures for visual inspection without account data.

For status-icon rendering, normalize the button's effective appearance to a standard non-vibrant Aqua/Dark Aqua appearance (including high-contrast variants). Scope both font measurement and bitmap drawing with `performAsCurrentDrawingAppearance`; do not leave `labelWidth` outside the scope or pass private status-button appearances directly to text rendering. Four installed-app crashes after appearance notifications ended in `NSString.size(withAttributes:)` / CoreText `ApplyFont` with an uncaught nil-object dictionary exception. Skip appearance notifications that resolve to the already-rendered appearance. Verify repeated drawing across autorelease pools and task turns, then keep the installed Release app running through focus/window changes; a one-shot image test does not cover this lifecycle.

Finite History ranges are centered on the query's reference time: `1h` means `now - 1h ... min(now + 1h, nextReset)`. Use the same reference time for every chart and its sample query. Only current, known future resets cap the axis; missing reset data must not invent a deadline. Keep observed usage at or before now and clip future budget bands to the visible range. `All` retains all recorded history and the current cycle's reset horizon.

Settings, the menu popover, and the menu-bar quota bars must all use `AppModel.providerOrder` followed by each provider's persisted `configuredAccountDirectories` order. `providerOrder` preserves any existing `providerDisplayOrder` preference; providers themselves are not draggable. Menu-bar account selection controls membership only: filter the ordered accounts by the selected IDs, never display them in checkbox-selection order. Settings uses one native `List`, one `Section` per provider, and `ForEach.onMove` for its account rows. Keep those rows directly inside the list section so the system can provide row reordering; do not replace it with drag icons and custom payloads on a `ScrollView`/`VStack`. Account moves update the persisted array without refreshing quota APIs or altering credentials. Model tests alone do not verify that dragging actually reaches the reorder callback.

History rules:

- Record the first successful snapshot for every `provider + account + metric.id`.
- Record meaningful changes immediately: at least 0.1 percentage point, changed labels, a reset schedule outside the five-minute equivalence tolerance, or Unlimited state changes.
- Treat any meaningful balance recovery as a candidate and record the next successful snapshot even when otherwise unchanged. The query path keeps the recovery only when that sample still shows an improved balance on an equivalent reset schedule; otherwise it removes the transient point, including legacy rows already in SQLite.
- Treat a sudden transition from a non-exhausted value to exactly 0% remaining as a terminal-exhaustion candidate. Keep it only when the next successful sample is also exhausted on an equivalent reset schedule. Ordinary usage increases still record immediately.
- After recording a reset schedule candidate, also record the next successful snapshot even when otherwise unchanged so the query path can confirm or reject the candidate.
- Record an unchanged heartbeat after 15 minutes since the last sample.
- Persist reset schedule changes as candidates, then derive reset events at query time only after the following successful sample confirms the new schedule. Treat deadlines within five minutes, or rolling deadlines with equivalent horizons, as the same schedule. A confirmed later schedule is a reset only after the old deadline is reached or the used balance falls by at least 0.1 percentage point; a confirmed deadline disappearing after it expires is also a reset. Never classify `nil` to a future deadline as a reset. Derived reset events are drawn as dashed vertical lines in the chart.
- Keep disappeared dynamic metrics and removed accounts until the user clears their history.
- History errors are additive and must never replace or fail the live provider snapshot.
- Keep history macOS-only for v1; do not add it to the widget state or Windows project without a dedicated parity change.

### History window sidebar architecture

The History window is an AppKit-managed singleton auxiliary window, so its sidebar must also use the native AppKit controller hierarchy. Keep `AgentBarHistoryWindowController` configured as follows:

- The window's `contentViewController` is an `NSSplitViewController` with one `NSSplitViewItem(sidebarWithViewController:)` and one non-collapsible detail item.
- SwiftUI remains responsible only for the sidebar and detail content through separate `NSHostingController` instances. Keep both hosting controllers' `sizingOptions` empty so intrinsic SwiftUI widths cannot override the split view during an animation.
- Keep the sidebar's `collapseBehavior` set to `.preferResizingSiblingsWithFixedSplitView`; the window remains fixed while the detail pane resizes continuously.
- Keep the split view autosave name so the user's divider position and collapsed state are restored by AppKit.
- The toolbar button uses the custom `AgentBarHistoryToggleSidebar` item identifier, the `sidebar.left` system symbol, and the native `NSSplitViewController.toggleSidebar(_:)` action. It must remain the first toolbar item and stay at the leading edge in both expanded and collapsed states.

Do not replace this with a hand-animated `HStack`, width state, or offset animation. Earlier custom implementations animated only the declared sidebar width while SwiftUI resolved the detail pane's minimum/intrinsic width at the end, producing a smooth first half followed by a jump.

Do not put `NavigationSplitView` back inside the manually created History `NSWindow`. In this hosting arrangement, its reveal animation can translate the detail before completing the width reflow, and SwiftUI owns an automatically placed sidebar toggle that moves to the detail's trailing edge after collapse.

Do not use `NSToolbarItem.Identifier.toggleSidebar` for this window. AppKit treats that identifier as a special sidebar-relative item and places it at the sidebar's trailing boundary; when the sidebar is hidden, the button can end up at the far right of the toolbar. The custom identifier fixes placement while retaining the system split-controller action and animation.

When changing this window, verify both directions on the installed Release app: collapse must resize the detail continuously, expand must do the same without a final width jump, and the toolbar button must keep the same leading position in both states.

AgentBar does not read local CLI login files for any provider. Every account is added through AgentBar's own sign-in and stored in the Keychain.

---

## Security rules

Never commit secrets or user tokens. This includes OAuth client secrets, API keys, access tokens, refresh tokens, private keys, `.env` files, `auth.json`, local Keychain exports, and copied CLI credential JSON.

Runtime credentials must stay in macOS Keychain or user-local config paths. Public constants such as OAuth client IDs may exist only when they are truly public and not paired with a client secret. Gemini OAuth client metadata is loaded from the installed Gemini CLI bundle at runtime; do not paste the client ID/secret into source, tests, docs, or fixtures.

Before pushing, run:

```bash
swift test
rg -n --hidden --pcre2 \
  --glob '!/.git/**' --glob '!/.build/**' --glob '!/build/**' --glob '!/.xcodebuild/**' \
  'GOCSPX-[A-Za-z0-9_-]{20,}|AIza[0-9A-Za-z_-]{30,}|sk-[A-Za-z0-9_-]{20,}|(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA |DSA |EC |OPENSSH |)?PRIVATE KEY-----|ya29\\.[A-Za-z0-9_-]{20,}' .
```

If a secret is committed by mistake, remove it, amend or rewrite the offending commit, then run:

```bash
git reflog expire --expire=now --expire-unreachable=now --all
git gc --prune=now
```

Do not unblock GitHub push protection for a real secret. Rotate any secret that ever appeared in terminal output, logs, screenshots, or rejected push messages.

---

## Logging

All log output uses two `os.Logger` instances (subsystem `com.agentbar`):

| Logger | Category | Used for |
|---|---|---|
| `quotaLog` | `quota` | Provider selection, snapshot results, high-level errors |
| `networkLog` | `network` | HTTP request URLs, status codes, error bodies, raw response bodies (debug level) |

Helper functions in `AppLogger.swift`:

| Function | Levels written | Visible in terminal? |
|---|---|---|
| `logError(_:log:)` | `.error` (os) + `stderr` | ✅ yes — `[AgentBar ERROR] …` |
| `logInfo(_:log:)` | `.info` (os) + `stdout` | ✅ yes — `[AgentBar] …` |
| `logDebug(_:log:)` | `.debug` (os only) | ❌ no — use Console.app with debug level enabled |

Raw HTTP response bodies are emitted at `.debug` level only (not printed to the terminal by default, to avoid leaking data in logs).

---

## Build & Install

Build a standalone `.app` bundle you can drag to `/Applications`:

```bash
./scripts/build-app.sh
```

This produces `build/AgentBar.app`. To install:

```bash
cp -R build/AgentBar.app /Applications/
```

Or drag `build/AgentBar.app` into your Applications folder in Finder.

The app runs as a menu-bar-only accessory (`LSUIElement = true`) — no Dock icon.

---

## Run (development)

```bash
swift run AgentBar
```

This development executable uses a separate debug Keychain vault. Use `./scripts/install-app.sh` to test existing installed-app accounts and widget behavior.

Errors and key events print directly to the terminal. Example output:

```
[AgentBar] Refreshing all providers…
[AgentBar] Codex → GET https://chatgpt.com/backend-api/wham/usage (account: abcd...efgh)
[AgentBar] Codex ← HTTP 200
[AgentBar] GitHub Copilot → GET https://api.github.com/copilot_internal/user
[AgentBar] GitHub Copilot ← HTTP 200
[AgentBar] Gemini → POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist
[AgentBar] Gemini ← loadCodeAssist HTTP 200
[AgentBar] Gemini → POST https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota
[AgentBar] Gemini ← retrieveUserQuota HTTP 200
[AgentBar] Codex snapshot loaded — 86% remaining
[AgentBar] GitHub Copilot snapshot loaded — 81% remaining
[AgentBar] Gemini snapshot loaded — 100% remaining
```

On error:

```
[AgentBar ERROR] Gemini loadCodeAssist error 401: ...
[AgentBar ERROR] [AppModel] Gemini refresh failed: Gemini API request failed with HTTP 401: …
```

---

## Test

```bash
swift test --scratch-path .build
```

Test targets:

| Test | What it covers |
|---|---|
| `decodesCodexCloudUsagePayload` | Happy-path JSON → `AgentQuotaSnapshot` for Codex |
| `rejectsUsagePayloadWithoutQuotaWindows` | Missing `rate_limit` throws `noQuotaInResponse` |
| `codexPrefersHumanReadableAccountLabelFromIDToken` | Extracts email/name from JWT id_token |
| `decodesGitHubCopilotUsagePayload` | Happy-path JSON → `AgentQuotaSnapshot` for GitHub Copilot |
| `copilotShowsUnlimitedWhenNoQuotaLimit` | `unlimited: true` → "Unlimited" labels, 0% used |
| `copilotUsageWhenFullyConsumed` | `remaining: 0` → 100% used, 0 left |
| `decodesGeminiQuotaPayload` | Happy-path JSON → `AgentQuotaSnapshot` for Gemini with per-model metrics |
| `geminiQuotaDefaultsToEmptyWhenNoBuckets` | Empty `buckets` → 0 metrics, snapshot still produced |
| `geminiFiltersOutUnavailableModels` | Models with epoch reset + 0 remaining are excluded |
| `decodesClaudeUsageWindowsFromOAuthResponse` | Happy-path `/api/oauth/usage` JSON → windows, ordering, and disabled-window filtering |
| `claudeUsageAcceptsWindowsAddedByAnthropicLater` | Unknown window keys are humanized and non-window fields ignored |
| `claudeProfileDecodesNestedAccountAndPlan` | Nested account/organization profile → label and `claude_max` → `Claude Max` |
| `claudeLoginAuthorizeURLCarriesPKCEAndState` | Authorize URL host, path, PKCE challenge method, scope, and state |
| `quotaHistoryRecordsInitialChangesAndFifteenMinuteHeartbeat` | Sampling threshold, deduplication, and label carry-forward |
| `quotaHistoryConfirmsScheduleBeforeDerivingReset` | Schedule candidates require a repeated state before a reset is derived |
| `quotaHistoryNormalizesLegacyRollingScheduleEvents` | Legacy rolling countdown changes are filtered while confirmed real schedule advances remain resets |
| `quotaHistoryRejectsAlternatingStaleSchedules` | Alternating stale/current provider responses remove transient balance recoveries and do not create reset markers |
| `quotaHistoryKeepsConfirmedBalanceRecoveryWhenUsageResumes` | A real reset remains visible when the next sample still has improved balance and usage has resumed |
| `quotaHistoryHidesUnconfirmedTrailingBalanceRecovery` | A final balance recovery is hidden until another successful sample confirms it |
| `quotaHistoryRejectsTransientZeroRemainingSpike` | A lone 0% remaining response between matching stable values is removed from existing history |
| `quotaHistoryConfirmsRealTerminalExhaustion` | A 0% remaining value is hidden until the next successful sample confirms exhaustion |
| `quotaHistoryIgnoresScheduleJitterAndIdleWindowActivation` | Small deadline drift and a newly activated idle quota window are not resets |
| `quotaHistoryRecognizesConfirmedDeadlineToNilReset` | An expired deadline that stably disappears is recognized as a reset |
| `quotaHistoryRangeUsesPrecedingSampleForResetContext` | Range queries use the previous sample to classify events at the boundary |
| `quotaHistoryDownsamplingPreservesEndpointsAndExtremes` | Downsampling keeps first/last/extreme points and reset events within bucket count |
| `quotaHistoryHandlesUnlimitedAndDeletesByCutoff` | Unlimited state and explicit retention cleanup |
| `historyWindowUsesNativeSidebarSplitView` | Native split items, fixed-window collapse behavior, and toolbar configuration |

---

## Widget extension

The macOS desktop widget (`Sources/AgentBarWidgetExtension/AgentBarWidgetExtension.swift`) shows **one** agent account per widget instance. The list of available accounts is materialized into a shared `AgentWidgetState` blob written by the host app into an App Group container, and read back by the widget timeline provider through `AgentWidgetStateStore`.

Both `AgentBar.entitlements` and `AgentBarWidget.entitlements` must include `CP22VZ6846.com.agentbar.menu.shared`. Keep the Team ID prefix: unlike a `group.` identifier, this macOS-only form is authorized by the signing Team ID and does not require an embedded provisioning profile. A manually signed build that claims an unprovisioned `group.` container triggers macOS's App Data permission prompt. Share widget state through JSON files in that App Group; do not add a duplicate `UserDefaults(suiteName:)` channel or call `synchronize()`, because synchronous App Group preference access can block launch in `cfprefsd`. Before resolving the App Group container, verify the current process actually carries the entitlement with `SecTaskCopyValueForEntitlement`; unsigned tests and `swift run` builds must fall back to their own Application Support directory. The host app may otherwise write only to its own Application Support directory. Never write directly into `~/Library/Containers/com.agentbar.menu.widget/Data`: macOS treats the extension container as another app's protected data, which causes an App Data permission prompt on launch and can block file writes. The extension-local paths in `widgetLocalSnapshotURLs` are read-only legacy fallbacks. Do not reuse the retired `group.com.agentbar.shared` or `group.com.agentbar.menu.shared` identifiers: those containers may belong to older or unprovisioned builds and can themselves trigger the same permission prompt.

Each widget instance is configured via a `WidgetConfigurationIntent`:

```swift
struct AgentBarWidgetConfigurationIntent: WidgetConfigurationIntent {
    @Parameter(
        title: "Agent",
        description: "The AgentBar account to show in this widget.",
        optionsProvider: AgentBarWidgetAgentOptionsProvider()
    )
    var agentID: String?
}
```

The parameter is the **stable account identifier string** (`AgentWidgetProviderState.id`, of the form `"<provider>::<directory.path>"`). The options for the Edit screen come from a `DynamicOptionsProvider` that reads the current shared state:

```swift
struct AgentBarWidgetAgentOptionsProvider: DynamicOptionsProvider {
    func results() async throws -> [String] {
        (AgentWidgetStateStore().loadIfPresent()?.sortedProviders ?? [])
            .map(\.id)
    }
}
```

In the timeline provider, `configuration.agentID` is trimmed and used to look up the matching `AgentWidgetProviderState`. If the configured ID is missing or no longer present in the latest shared state, the widget falls back to the first provider in `AgentProviderKind.sortOrder` (codex → copilot → gemini → claude). The same ID also drives the debug `Edit Agent` / `Resolved` pills.

### Why this matters: AppEntity parameters don't persist on ad‑hoc builds

The widget previously declared its parameter as an `AppEntity` (`AgentWidgetSelection`) backed by an `EntityQuery`. On macOS WidgetKit, that pattern only round‑trips reliably when the app is signed with a real Apple Developer identity. AgentBar is built ad‑hoc (`CODE_SIGNING_ALLOWED: NO` in `project.yml`), so `configuration.agent` always came back as `nil` after a timeline reload — every widget instance silently fell through to `providers.first?.id` and therefore showed the **same** account (whichever sorted first), regardless of what the user picked in the Edit screen. The sibling project `computer-bar` documents the same limitation in `SelectComputerBarHostIntent`.

### The fix

Mirror the working `computer-bar` pattern: replace the `AppEntity` parameter with a plain `String?` parameter backed by a `DynamicOptionsProvider`. Plain‑value parameters (`String`, `Int`, `Bool`, …) are persisted directly by WidgetKit per widget instance and survive timeline reloads even without a Developer ID signing certificate, because there is no entity round‑trip that can fail.

What changed in `AgentBarWidgetExtension.swift`:

- Removed `AgentWidgetSelection: AppEntity` and `AgentWidgetSelectionQuery: EntityQuery`.
- Added `AgentBarWidgetAgentOptionsProvider: DynamicOptionsProvider` returning `[String]` IDs from the shared state.
- Replaced `@Parameter var agent: AgentWidgetSelection?` with `@Parameter var agentID: String?`, wired to the new options provider; updated `parameterSummary` to `Show \(\.$agentID)`.
- Reworked the timeline provider so `loadEntry` reads `configuration.agentID` and `resolvedConfiguredAgentID` returns the trimmed non‑empty raw string (no more `configuration.agent?.id`). `resolvedAgentID` keeps the “first provider” fallback only when the configured ID is missing or no longer present in the latest shared state.

Existing widget instances configured under the old `AppEntity` parameter land on the fallback until the user re‑edits each widget and picks the desired agent — that is the same behaviour as a fresh install and is unavoidable when the parameter type changes.

If richer per‑instance Edit UI (with subtitles, multiple copies on the desktop, etc.) is ever needed, the alternative is the interactive‑intent + file‑based persistence pattern documented in `computer-bar`'s `SelectComputerBarHostIntent` comment. Do not reintroduce an `AppEntity`‑typed configuration parameter as long as the build remains ad‑hoc signed.

---

## Adding a new provider

1. Add a case to `AgentProviderKind` in `AgentQuotaModels.swift` and fill in `title`, `subtitle`, `menuBarTitlePrefix`.
2. Create a `<Provider>QuotaService.swift` in a new subdirectory under `Sources/AgentBar/`.  Implement `func loadSnapshot() async throws -> AgentQuotaSnapshot`.
3. Add a `<provider>Snapshot` / `<provider>Error` property pair to `AppModel` and call the new service in `refreshNow()`.
4. Add a `providerSection()` call in `MenuBarView` and a `GroupBox` in `SettingsView`.
5. Add unit tests in `Tests/AgentBarTests/`.
