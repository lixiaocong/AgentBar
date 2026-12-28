# AgentBar

AgentBar keeps coding-agent quota visible from the macOS menu bar, Windows system tray, or a browser connected to a Linux server. See remaining quota, usage windows, reset times, and multiple accounts without opening each provider's dashboard.

[Download the latest release](https://github.com/lixiaocong/AgentBar/releases/latest)

## Preview

### Menu bar window

Click AgentBar in the menu bar to see every active quota window for the selected accounts. Providers stay in separate columns, and each account keeps its own plan and reset information.

<img src="Resources/Screenshots/main-window.png" alt="AgentBar menu bar window" width="820">

### Settings

Settings lets you add accounts, stop sampling, choose what appears in the menu bar, change the refresh interval, and manage quota history.

<img src="Resources/Screenshots/settings.png" alt="AgentBar settings window" width="460">

## Features

- Shows remaining quota, used quota, and reset times for every available usage window.
- Supports multiple accounts for the same provider.
- Displays dynamically returned model and plan quotas instead of a fixed list.
- Keeps up to three selected accounts visible in the macOS menu bar.
- Records local quota history on macOS and Linux so usage and resets are easy to review.
- Runs a Linux Web dashboard with browser sign-in and continuous background collection for multiple accounts.
- Includes a configurable medium-sized macOS desktop widget for one account.

## Supported Services

| Service | What is shown | macOS | Windows |
| --- | --- | --- | --- |
| Codex | Usage windows, reset times, plan, and available reset credits | Yes | Yes |
| GitHub Copilot | Monthly quota and reset time | Yes | Yes |
| Gemini Code Assist | Dynamic per-model quotas and reset times | Yes | Yes |
| Claude Code | Session and weekly usage windows, per-model limits, reset times, and plan | Yes | Yes |
| Z.ai Coding Plan | Coding Plan quota windows and reset times | Yes | Not yet |
| Junie by JetBrains | Available monthly quota when provided by Junie | Yes | Yes |

## Install

### macOS

AgentBar requires macOS 14 or later.

1. Open the [latest release](https://github.com/lixiaocong/AgentBar/releases/latest).
2. Download `AgentBar-Mac.zip` and unzip it.
3. Move `AgentBar.app` to the Applications folder.
4. Open AgentBar. Its status appears on the right side of the menu bar.

AgentBar is a menu bar app, so it does not open a normal Dock window. If macOS asks for confirmation the first time, open the app from Finder using **Right-click > Open**.

### Windows

1. Open the [latest release](https://github.com/lixiaocong/AgentBar/releases/latest).
2. Download and run `AgentBar.exe`.
3. Use the AgentBar icon in the system tray to open usage or Settings.

## Add Accounts

For Linux, see the [Linux Web guide](Linux/README.md). Run `python3 -m agentbar` from `Linux/`, or install its systemd user service with `bash Linux/install-service.sh`. Use **Add Account** in the Web dashboard to sign in to each account.

Open **Settings...** from AgentBar:

- Use **Sign In with Browser...** for Codex, GitHub Copilot, Gemini Code Assist, and Claude Code.
- Use **Add Coding Plan...** for a Z.ai Coding Plan account on macOS.
- Use **Add Junie Token...** for Junie by JetBrains.

You can add more than one account, then choose which accounts are represented in the menu bar or system tray.

## Public holidays on macOS and Linux Web

Turn on **Exclude public holidays** in **Working Hours** and select a country or region. The setting is off by default. Each browser and Mac uses its own selection and local time zone. Holiday hours count toward neither the total nor the remaining working time in a quota window. Actual balances, reset times and sampling remain unchanged.

Mainland China uses [holiday-cn](https://github.com/NateScarlet/holiday-cn) for announced breaks and make-up days. **Include make-up workdays** uses the first nonempty Monday–Friday schedule. Turn it off to keep your usual weekly schedule on those dates. The US uses [OPM observed federal holidays](https://www.opm.gov/policy-data-oversight/pay-leave/federal-holidays/). Other regions use nationwide public holidays from [Nager.Holidays](https://nagerholidays.com/api). Local and employer-specific closures can differ.

The Mac app and Linux server fetch calendar data independently and cache it for a day. The Mac widget receives the resolved schedule from the app. If a calendar cannot be refreshed, AgentBar keeps the last valid copy or falls back to weekly hours for missing dates. New calendars are downloaded without an app update.

## Quota History on macOS and Linux Web

**Stop Sampling** hides an account from the overview and preserves its saved login and history. Use Settings on macOS or the account card on Linux Web.

To delete one account’s history, select it in **History** and click the trash button. Review the account, sample count, and quota window count before confirming. This permanently deletes all dates for that account, including hidden windows. It preserves the login and sampling settings. Active accounts start a new history on the next successful refresh.

On macOS, you can also right-click an account in the History sidebar. Settings lets you turn off history recording, remove older records, or clear all history.

## Desktop Widget on macOS

1. Right-click the desktop and choose **Edit Widgets...**.
2. Search for **Agent Bar**.
3. Add the medium widget.
4. Edit the widget to choose the account it should display.

Open AgentBar at least once after installation so macOS can discover the widget and its accounts.

## Privacy

AgentBar keeps sign-in credentials in protected local system storage. Quota history also stays on the computer and is not synced or uploaded by AgentBar.
