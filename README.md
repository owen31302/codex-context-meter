# Codex Context Meter

Track Codex Desktop context usage and account limits in the macOS menu bar or Pop!_OS COSMIC panel.

Open the panel to check your three most recent local conversations, the five-hour account limit, and when it resets.

| macOS menu bar | Pop!_OS COSMIC top panel |
| --- | --- |
| <img src="Screenshots/menu-bar.png" alt="macOS context meter and five-hour usage"> | <img src="Screenshots/cosmic-panel.png" alt="Context Meter running on the COSMIC top panel"> |

## Use Codex Context Meter

- **Context.** The ten cells and percentage show how much of the chat’s context window is used. The panel lists the three most recently used local desktop conversations, including idle chats. On macOS, hover over a row’s meter for exact token counts. On COSMIC, the counts appear under each meter.
- **Five-hour account limit.** On COSMIC 0.1.2, the `5h` badge shows the percentage left. The current macOS DMG (1.0.6) still shows the percentage used. On macOS, hover over the menu bar item to see when it resets. The panel shows a live reset countdown such as `Resets in 1h 24m`. On macOS, hover over it for seconds and the exact local reset time. The weekly limit is also visible in the panel when reported.
- **Thresholds.** Open the gear on macOS or **Settings** on COSMIC to set yellow and red context thresholds. The defaults are 75% and 90%. Enter whole numbers from 1 to 100 with yellow below red, then click **Save**.
- **Open to Compact.** Open a specific conversation and copy `/compact`. Paste it into the Codex composer and send it. The context meter updates after Codex writes the new reading. [Codex commands and links](https://learn.chatgpt.com/docs/app/commands)
- **Usage History.** Follow the percentage of your five-hour quota used. The chart shows observed samples, with separate lines across resets. See 7, 30 or 90 days of local tokens by cached input, uncached input, output and unclassified usage. Spend and projection appear only when the account provides the applicable monetary data.

**macOS fixture screenshots**

The macOS screenshots use synthetic data. The COSMIC top-panel image above is a capture from a running Pop!_OS session.

| Recent conversations | Usage History |
| --- | --- |
| <img src="Screenshots/recent-conversations.png" alt="Recent conversations, five-hour countdown and weekly limit" width="340"> | <img src="Screenshots/usage-history.png" alt="Daily local token totals and sample spend charts" width="520"> |

## Install on macOS

**Requires macOS 14 or later, an Apple silicon or Intel Mac, and the Codex desktop app.** Sign in to Codex with your personal ChatGPT account to see account limits.

1. Open the [latest GitHub Release](https://github.com/owen31302/codex-context-meter/releases/latest). Under **Assets**, download **Codex-Context-Meter-1.0.6-Universal.dmg**.
2. Open the DMG and drag **Codex Context Meter.app** onto the **Applications** shortcut.
3. Open **Codex Context Meter** from Applications. Look for the gauge in the menu bar.

The app is ad hoc signed and unnotarized. If macOS blocks the first launch and you trust the download, go to **System Settings → Privacy & Security** after attempting to open it and select **Open Anyway** when available. [Apple’s Gatekeeper guide](https://support.apple.com/en-us/102445)

To **update** from v1.0.2 or earlier, quit **Codex Meter** first. Install **Codex Context Meter.app** and remove the old **Codex Meter.app** from Applications. Your settings and local usage history carry over. If you added the old app to Login Items, select the new app there.

To control whether Codex Context Meter opens at login, add or remove it in **System Settings → General → Login Items & Extensions → Open at Login**. [Apple’s Login Items guide](https://support.apple.com/en-ie/guide/mac-help/mtusr003/mac)

## Install on Pop!_OS

**Requires Pop!_OS 24.04 with the COSMIC desktop on an Intel or AMD 64-bit
system for the prebuilt package.** Install and sign in to Codex Desktop and
the Codex CLI before opening the meter. The launcher can find the CLI in
`~/.local/bin` or on the desktop session's `PATH`.

1. Download [the Linux .deb](https://github.com/owen31302/codex-context-meter/releases/download/linux-v0.1.3/codex-context-meter_0.1.3_amd64.deb)
   from the [Linux release](https://github.com/owen31302/codex-context-meter/releases/tag/linux-v0.1.3).
2. From the directory containing the downloaded package, install it with:

   ```sh
   sudo apt install ./codex-context-meter_0.1.3_amd64.deb
   ```

3. Open **COSMIC Settings → Desktop → Panel → Configure panel applets** and
   add **Codex Context Meter**. Click its gauge to open the dropdown.

### Start at login on Pop!_OS

The applet starts at login when it is on the COSMIC panel. To turn this
off, click the gauge, open **Settings**, and uncheck **Start at login**.
The applet is removed from the panel immediately.

To turn it back on, open **COSMIC Settings → Desktop → Panel →
Configure panel applets** and add **Codex Context Meter** again.

If you previously used `linux/install-panel.sh`, remove the old per-user
desktop entry before adding the packaged applet. That entry takes precedence
over the system package:

```sh
rm -f "${XDG_DATA_HOME:-$HOME/.local/share}/applications/io.github.owen31302.CodexContextMeter.Panel.desktop"
```

If COSMIC still shows the old applet after this step, remove it from the panel
and add it again. Remove the applet in COSMIC Settings to hide it, or use
`sudo apt remove codex-context-meter` to uninstall the package.

<details>
<summary>Build from source</summary>

Build the package with the system compiler and Wayland development tools:

```sh
sudo apt install build-essential libwayland-dev libwayland-bin
git clone https://github.com/owen31302/codex-context-meter.git
cd codex-context-meter
bash linux/build-deb.sh 0.1.2 /tmp/codex-context-meter-build
```

Install the resulting package with `sudo apt install /path/to/package.deb`.

</details>

## Data and privacy

Codex Context Meter reads local Codex desktop metadata and token records in place. Context uses the latest complete context reading for each conversation. Daily token history uses numeric deltas from local session records. Local Codex formats can change with app updates.

Account usage comes from the installed Codex CLI’s app-server and uses its existing sign-in. Available limits depend on the personal plan. If a refresh fails, the panel shows the last successful reading and its timestamp. [Codex app-server overview](https://developers.openai.com/blog/codex-as-a-platform)

Preferences and numeric usage history stay on the device. macOS stores import
progress in `~/Library/Application Support/Codex Meter/Usage.sqlite`. The
COSMIC version stores preferences in
`${XDG_CONFIG_HOME:-~/.config}/codex-context-meter.json` and quota samples in
`${XDG_STATE_HOME:-~/.local/state}/codex-context-meter/usage.sqlite3`. On COSMIC,
daily token totals are calculated from local logs when the history window opens.
The meter stores no conversation messages or credentials and has no telemetry.

## Repository layout

- [`macos/`](macos/) contains the Swift app, integration checks, and DMG release
  tools. On macOS, run `bash macos/check.sh` for checks or
  `bash macos/build.sh --dmg` to build a DMG.
- [`linux/`](linux/) contains the COSMIC applet and Debian packaging scripts.
- [`Screenshots/`](Screenshots/) contains screenshots for both platforms.
