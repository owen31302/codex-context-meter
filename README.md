# Codex Meter

Codex Meter is a native English-language menu bar app for macOS 14 and later. It shows the latest usable context reading for the most recently used local Codex desktop conversation, with three conversations in the panel. Open the gauge icon in the menu bar for settings, account limits and Usage History.

![Codex Meter menu bar with a context percentage and five-hour usage](Screenshots/menu-bar.png)

## Install, update and open at login

1. Download **Codex Meter 1.0.1 Universal.dmg** from [GitHub Releases](https://github.com/owen31302/codex-meter/releases/latest), mount the image and drag **Codex Meter.app** onto the **Applications** shortcut.
2. Open Codex Meter from Applications. Its gauge appears in the menu bar. **Quit** is in the gauge panel.
3. To update, quit Codex Meter, replace the app in Applications and open the replacement. The app's bundle identifier stays the same so the app can reuse its preferences and history.
4. To open it at login, use **System Settings → General → Login Items & Extensions → Open at Login**. Click **+** and select **Codex Meter.app** in Applications. [Apple's Login Items guide](https://support.apple.com/en-ie/guide/mac-help/mtusr003/mac)

This local build is ad hoc signed and unnotarized. On another Mac, Gatekeeper may block a downloaded copy. If you trust your local build, first attempt to open it, then use **System Settings → Privacy & Security → Open Anyway** when macOS offers the option. Managed Macs can restrict exceptions. [Apple's Gatekeeper guide](https://support.apple.com/en-us/102445)

## Context, thresholds and compact

- The status item has ten cells and the percentage of context **used**. Hover over a row's gauge to see the exact token count and limit. A dash in the menu bar or **No data** in the panel means there is no usable reading. Positions follow the desktop chat recency index, including idle chats.
- **Settings** (gear) accepts whole percentages from 1 to 100. Orange must be below red. Defaults are 60% and 85%. **Save** updates the menu bar and all rows immediately and stores the values in local preferences.
- **Open to Compact** opens that row's technical Chat ID through the macOS `codex://threads/<id>` link and copies `/compact`. Paste it into the Codex composer and send it yourself. Once Codex writes the new token sample, the next refresh reads it. Run `/status` in that same chat to compare. [Desktop commands and links](https://learn.chatgpt.com/docs/app/commands)
- The percentage is the complement of the remaining percentage rounded to a whole number. The number of filled cells is the used ratio rounded to the nearest tenth. Very small nonzero readings can show zero filled cells and a positive percentage.

## Data and account limits

The observed installation was ChatGPT Desktop **26.1215.41732**, with bundled Codex CLI **0.179.0-alpha.5.1**. Codex Meter opens the local `~/.codex/state_5.sqlite` read-only. It selects top-level, nonarchived desktop chats using the observed `vscode` source and `Codex Desktop` originator, ordered by `recency_at_ms`. Titles are held in memory during display. Context comes from the latest complete usable rollout `token_count` sample's `last_token_usage.total_tokens` and accompanying `model_context_window`. A compact marker invalidates the previous sample until a fresh one is available. The app normally checks every five seconds, on panel open and on wake. The state database and rollout formats are implementation details that can change with Codex updates.

The app runs the locally installed Codex CLI's app-server over stdio and calls `account/rateLimits/read`. The CLI uses its existing sign-in. Codex Meter never reads credential files, initiates sign-in, or calls a compact RPC. In testing, the personal account returned 5-hour and weekly percentage limits with reset times and no monthly monetary allowance. The menu bar prioritizes the five-hour percentage and labels it `5h`. Both periods are visible in the account panel. Percentages describe allowance rather than a fixed message or token count. Business and enterprise account plan values are excluded. [App-server overview](https://developers.openai.com/blog/codex-as-a-platform), [Codex usage limits](https://help.openai.com/en/articles/20001516-managing-usage-with-gpt-6-astra-in-chatgpt-and-codex)

Account refresh runs on launch, every five minutes, on wake and from either **Refresh** button. A failed refresh keeps the last successful reading with its timestamp. Account availability is independent of context and token history. Charges and credits use the unit explicitly returned by the CLI. Dollar estimates are never derived from tokens or rate limits.

**Usage History** imports numeric token deltas from local `sessions` and `archived_sessions` rollouts, including existing records. The 7, 30 and 90 day chart uses the Mac's time zone. It stacks cached input, uncached input and output. Missing or inconsistent breakdowns are classified as **Unclassified**. These numbers reflect local records and can differ from account totals across clients. The importer advances its SQLite cursor only after newline-terminated records are processed, and commits counters, events and the cursor together. Temporary read errors are retried.

If the account returns an explicit USD cumulative counter, **Today’s spend** uses the last comparable sample in the 10 minutes before local midnight, or the first sample today as a labeled fallback. A second comparable sample is needed to show a difference. A UTC calendar month reset enables **Month-to-date spend** over the actual sampled date range. A finite USD cap for that period enables **Projected EOM**, calculated from the current cumulative amount divided by the current UTC day of the month and multiplied by the number of days in that UTC month. The projection is at least the cumulative spend. The supplied screenshots show these sections using illustrative data.

Preferences are kept in UserDefaults. SQLite is stored at `~/Library/Application Support/Codex Meter/Usage.sqlite`. It holds parsed numeric usage, timestamps, sampling periods and import progress, including session IDs used for deduplication. The app reads rollout files in place and stores no message content, copied rollouts or credentials. It has no upload service or telemetry.

## Build and verify

Use a Mac with Xcode Command Line Tools and a recent macOS SDK.

```bash
./build.sh
./check.sh
open "build/Codex Meter.app"
./build.sh --dmg
```

Both builds target macOS 14.0. The build compiles `arm64` and `x86_64` and combines them with `lipo`. It uses ad hoc signing unless `CODE_SIGN_IDENTITY` is set. The optional DMG command needs access to macOS disk image services. To render the three fixture views to PNG without reading local data, run the capture mode from a GUI login.

```bash
open -n "$PWD/build/Codex Meter.app" --args --capture-demo "$PWD/Screenshots"
```

**Fixture screenshots**

All screenshots use synthetic conversations and usage data.

| Recent conversations | Usage History |
| --- | --- |
| <img src="Screenshots/recent-conversations.png" alt="Recent conversations with three context meters" width="340"> | <img src="Screenshots/usage-history.png" alt="Usage History showing stacked daily token totals and sample spend charts" width="520"> |

## Validation on the development Mac

- Launched the menu bar app on Apple silicon. The on-screen panel fit inside the current display's visible frame. Compared the three displayed IDs with the desktop recency query.
- Compared context with desktop `/status` before and after manual compaction in the same test chat. The action opened the matching chat and copied the compact command.
- Verified both offline states with live local context data. An empty account database showed no account data. An existing database retained the last successful snapshot.
- `check.sh` covers exact context and rounding, the compact boundary, partial and duplicate import, threshold validation and preference reload, spend baselines and projection, and SQLite snapshot persistence.
- Mounted the final DMG and checked the Applications shortcut, version 1.0.1 (build 2), macOS 14.0 deployment target, both architecture slices, and ad hoc signature. Intel execution, macOS 14 execution, sleep/wake and Login Items were not exercised. The monetary UI was exercised with fixtures because the personal account returned no monetary allowance.
