# Codex Context Meter

See how much context your latest Codex desktop conversation has used, directly in the macOS menu bar. Open the panel to check your three most recent local conversations, the five-hour account limit, and when it resets.

![Codex Context Meter showing conversation context and five-hour quota in the menu bar](Screenshots/menu-bar.png)

## Download and install

**Requires macOS 14 or later, an Apple silicon or Intel Mac, and the Codex desktop app.** Sign in to Codex with your personal ChatGPT account to see account limits.

1. Open the [latest GitHub Release](https://github.com/owen31302/codex-context-meter/releases/latest). Under **Assets**, download **Codex-Context-Meter-1.0.6-Universal.dmg**.
2. Open the DMG and drag **Codex Context Meter.app** onto the **Applications** shortcut.
3. Open **Codex Context Meter** from Applications. Look for the gauge in the menu bar.

The app is ad hoc signed and unnotarized. If macOS blocks the first launch and you trust the download, go to **System Settings → Privacy & Security** after attempting to open it and select **Open Anyway** when available. [Apple’s Gatekeeper guide](https://support.apple.com/en-us/102445)

To **update** from v1.0.2 or earlier, quit **Codex Meter** first. Install **Codex Context Meter.app** and remove the old **Codex Meter.app** from Applications. Your settings and local usage history carry over. If you added the old app to Login Items, select the new app there.

To **open at login**, add Codex Context Meter in **System Settings → General → Login Items & Extensions → Open at Login**. [Apple’s Login Items guide](https://support.apple.com/en-ie/guide/mac-help/mtusr003/mac)

## Use Codex Context Meter

- **Context.** The ten cells and percentage show how much of the chat’s context window is used. The panel lists the three most recently used local desktop conversations, including idle chats. Hover over a row’s meter for exact token counts.
- **Five-hour account limit.** The menu bar shows the percentage used, labeled `5h`. Hover over the menu bar item to see when it resets. The panel shows a live reset countdown such as `Resets in 1h 24m`. Hover over it for seconds and the exact local reset time. The weekly limit is also visible in the panel when reported.
- **Thresholds.** Open the gear to set yellow and red context thresholds. The defaults are 75% and 90%. Enter whole numbers from 1 to 100 with yellow below red, then click **Save**.
- **Open to Compact.** Open a specific conversation and copy `/compact`. Paste it into the Codex composer and send it. The context meter updates after Codex writes the new reading. [Codex commands and links](https://learn.chatgpt.com/docs/app/commands)
- **Usage History.** Follow the percentage of your five-hour quota used. The chart shows observed samples, with separate lines across resets. See 7, 30 or 90 days of local tokens by cached input, uncached input, output and unclassified usage. Spend and projection appear only when the account provides the applicable monetary data.

**Fixture screenshots**

All screenshots use synthetic conversations and usage data.

| Recent conversations | Usage History |
| --- | --- |
| <img src="Screenshots/recent-conversations.png" alt="Recent conversations, five-hour countdown and weekly limit" width="340"> | <img src="Screenshots/usage-history.png" alt="Daily local token totals and sample spend charts" width="520"> |

## Data and privacy

Codex Context Meter reads local Codex desktop metadata and token records in place. Context uses the latest complete context reading for each conversation. Daily token history uses numeric deltas from local session records. Local Codex formats can change with app updates.

Account usage comes from the installed Codex CLI’s app-server and uses its existing sign-in. Available limits depend on the personal plan. If a refresh fails, the panel shows the last successful reading and its timestamp. [Codex app-server overview](https://developers.openai.com/blog/codex-as-a-platform)

Preferences and numeric usage history stay on this Mac. Codex Context Meter stores import progress in `~/Library/Application Support/Codex Meter/Usage.sqlite`. It stores no conversation messages or credentials and has no telemetry.
