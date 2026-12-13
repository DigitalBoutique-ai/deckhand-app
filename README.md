# Deckhand

**A touch deck for your Mac.** Public beta, v0.9 · MIT licensed · by [INTLO Labs](https://intlo.com)

Deckhand lives in the macOS menu bar and turns any screen with a browser (an old iPad, an
Android phone, a spare tablet) into a deck of glass buttons and live tiles for your Mac, and a
console for your Claude Code and Codex sessions. Nothing is installed on the tablet: open the
address Deckhand shows, pair once with a PIN or QR code, and tap.

Product page: <https://intlo.com/p/deckhand> · Help: <https://intlo.com/p/deckhand/help>

> **Beta.** Deckhand is used every day in our studio, but it is a beta: expect rough edges, and
> please [open an issue](https://github.com/DigitalBoutique-ai/deckhand-app/issues) when you hit one.
> The app is ad-hoc signed and not notarized, so you build it yourself (below).

## What it does

- **Mac controls:** mute, mic mute, volume, play/pause, next/previous, keep awake, dark mode,
  lock screen, area screenshot, open or focus an app. Changes made on the Mac (the mute key,
  Control Center) show up on every deck at once.
- **Your own buttons:** shell commands, AppleScript, Shortcuts, URLs and webhooks (n8n), grouped
  into folders and pages, plus live tiles for the clock, weather and command output.
- **Agent console:** a live card for each Claude Code and Codex CLI session running in tmux: its
  state, the last 12 lines, Approve / Deny / Interrupt / Continue, prompts with snippets, and new
  sessions. State comes from the agents' own hooks; nothing is ever approved automatically.
- **Usage meters:** how much of each Claude and Codex account's 5-hour and weekly limit is used,
  read with that account's own login on the Mac.

## Safe by default

- Shell actions are off until you turn them on, and the Mac asks you to approve each command once.
- Agent control is off until you turn it on; Approve and Deny only work while a session is asking.
- Tablets pair with a PIN or QR code; Deckhand stores only a hash of each device's token, and you
  can rename or remove any device from the menu bar.
- Login tokens stay on the Mac. They are never printed, logged or sent to a deck.

## Install the beta

Requires macOS 15 or later and the Swift 6 toolchain (the Command Line Tools are enough; Xcode
isn't needed).

```sh
git clone https://github.com/DigitalBoutique-ai/deckhand-app.git
cd deckhand-app
scripts/package.sh          # checks + universal Release build + dist/Deckhand-<v>-universal.zip
open build/Deckhand.app
```

On first launch:

1. **Allow local network access** when macOS asks. Until you do, tablets can't connect, even
   though everything works on `127.0.0.1`. If you dismissed the prompt, go to System Settings ›
   Privacy & Security › Local Network › Deckhand.
2. In the menu bar, choose **Start pairing**, then scan the QR code with the tablet (or open the
   address shown and type the PIN). Pairing closes after 2 minutes or after one device pairs.
3. Optional: in Settings › Agents, install the Claude Code hooks and Codex notify, and turn on
   **Allow agent control**. Turn on **Allow shell actions** under Security to use shell buttons.

macOS asks for **Accessibility** (media keys), **Automation › System Events** (dark mode) and
**Screen Recording** (area screenshot) the first time each is used. Because the app is ad-hoc
signed, macOS may ask again after each rebuild.

## Android over USB

Deckhand can serve an Android phone over its USB cable, with no Wi-Fi involved.

1. On the phone: Settings › About phone › tap **Build number** 7 times, then Developer options ›
   turn on **USB debugging** (and **Stay awake** if you want the screen on while charging).
2. Plug the phone into the Mac running Deckhand and tap **Allow** on the USB debugging prompt.
   Deckhand runs `adb reverse tcp:7799 tcp:7799` by itself (Settings › Android shows the status;
   it needs `adb`: `brew install android-platform-tools`).
3. Install the app: `cd android && ./gradlew installDebug` (JDK 17+ and the Android SDK; set
   `sdk.dir` in `android/local.properties`). Or skip the app and open `http://localhost:7799/` in
   Chrome on the phone.
4. Open pairing in the menu-bar popover and type the PIN on the phone.

The app shows the deck full screen and keeps the screen on. Long-press the top-left corner to
point it at a Wi-Fi address instead.

## Develop

Requires macOS 15+ and the Swift 6 toolchain. The Command Line Tools are enough; Xcode isn't needed.
With the macOS 27 Command Line Tools, build the app against the 26.5 SDK:
`export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`.

```sh
swift build && DECKHAND_DEV=1 .build/debug/Deckhand   # serves Resources/client live from disk
swift run DeckhandChecks                              # self-checks
scripts/es5-check.sh                                  # client is pure ES5; no CSS grid/vars; no purple
scripts/build-app.sh --native                         # quick single-arch .app (DECKHAND_SIGN_IDENTITY=<cert> keeps permission grants across builds)
swift scripts/make-icon.swift build/icon              # regenerate icon art
```

Dev-only environment flags: `DECKHAND_OPEN_PAIRING=1` (open pairing at launch and print the PIN)
and `DECKHAND_TRACE=1` (log connections).

With Xcode installed you can also use XcodeGen:

```sh
xcodegen generate
xcodebuild -project Deckhand.xcodeproj -scheme Deckhand -configuration Release build
```

Headless launch at login: `/Applications/Deckhand.app/Contents/MacOS/Deckhand --launch-at-login on` (or `off`).

Headless hook setup: `build/Deckhand.app/Contents/MacOS/Deckhand --install-hooks` (or
`--uninstall-hooks`). Both config files are backed up first.

## Files

| Path | What |
| --- | --- |
| `~/Library/Application Support/Deckhand/config.json` | Pages and buttons. Edit by hand or in the Button Editor; hot-reloads to every tablet. |
| `~/Library/Application Support/Deckhand/devices.json` | Paired devices (SHA-256 of each token, never the token). |
| `~/Library/Application Support/Deckhand/bin/deckhand-notify` | Hook helper used by Claude Code and Codex. |
| `~/Library/Logs/Deckhand/actions.log` | Every action, pairing and agent key-send, with device and IP. |

## Config example

```json
{
  "id": "deploy",
  "label": "Deploy",
  "icon": "bolt",
  "size": "1x1",
  "action": { "type": "shell", "command": "cd ~/Code/site && ./deploy.sh", "showOutput": true, "timeout": 120 }
}
```

Action types: `builtin` (`name`: `mute.toggle`, `mic.toggle`, `volume.set`, `media.playpause`,
`media.next`, `media.prev`, `awake.toggle`, `darkmode.toggle`, `screen.lock`, `screenshot.area`,
`app.launch`/`app.focus` with `bundleId`), `shell`, `applescript` (`script`), `shortcut`
(`shortcut`), `url`, `webhook` (`url`, `body`), `page` (`page`), `clock`, `weather`, `command`
(`command`, `interval`), `agents.summary`, `agents.new`. Sizes: `1x1`, `2x1`, `2x2`. Icons are SF
Symbol names; the editor's icon menu lists the ones the tablet can draw.

The approve, deny and interrupt keys for each agent live under `agents.keys` in config, so they're
easy to fix if the CLIs change.

## License

MIT. See [LICENSE](LICENSE). © 2026 Digital Boutique, LLC (INTLO Labs).

## Source & origin

- **Repo:** https://github.com/DigitalBoutique-ai/deckhand-app (public, MIT). Published from a private working repo.
- **Origin machine:** AIs-Mac-Studio (2). Also worked from: the INTLO Labs laptop.
- **Local path:** `~/Code/deckhand` (private working copy).
- **Deploy:** none. Built locally with `scripts/build-app.sh` / `scripts/package.sh`; the Android app with Gradle.
- **Local-only setup:** `~/Library/Application Support/Deckhand/` (config.json, devices.json), a code-signing identity named by `DECKHAND_SIGN_IDENTITY` (optional), Claude Code / Codex logins for usage meters.
- **Updated:** 2026-12-13, Claude Code, AIs-Mac-Studio (2).
