# QuotaLeft

[中文说明](README.zh-CN.md) · [GitHub](https://github.com/joinclear/QuotaLeft)

A native macOS menu bar app showing your remaining **5-hour** and **weekly** quota for Codex and Gemini in Antigravity. Built with Swift and AppKit, with no third-party libraries or Dock icon.

## Version 1.1.4 (build 6)

- Read Gemini quota through `agy usage --json`; the Antigravity desktop app can be closed.

## Version 1.1.3 (build 5)

- Added compatibility with Antigravity 2.41.1's local HTTP service while preserving certificate-pinned HTTPS for older versions.

## Version 1.1.2 (build 4)

- Fixed Gemini quota detection when Antigravity runs multiple helper processes.

## Version 1.1.1 (build 3)

- Renamed CodexLeft to QuotaLeft, including the app bundle and build scripts.
- Added Gemini quota from the running Antigravity app, with Codex-only, Gemini-only, and combined display options.
- Combined both services into one menu bar item, separated by a single space, with separate quota and error details in the menu.
- Preserved display preferences when upgrading from CodexLeft; existing QuotaLeft preferences take priority.

## Requirements

- macOS 13 or later.
- For Codex: sign in with a ChatGPT account.
- For Gemini: install Antigravity CLI 1.5.22 or later and sign in. The desktop app does not need to be running.
- Xcode Command Line Tools to build from source.

## Build and Run

```bash
./scripts/build.sh
open build/QuotaLeft.app
```

When upgrading, quit the running CodexLeft or QuotaLeft app before opening the new build.

## Verification

```bash
./scripts/test.sh
```

Tests use simulated data without reading credentials or making quota requests. Run them in a logged-in macOS desktop session because menu tests require the window server. The build script also verifies the app's ad hoc signature; it does not notarize the app.

## Usage

Click “显示方式” (Display Mode) to switch modes. Your choice is saved. Menus are in Chinese.

Use “显示服务” (Services) to show Codex only (default), Gemini only, or both. Both services share one menu bar item with a single space between them. Both preferences are saved automatically.

```text
Quota only:          ⚡ 5h77% W80%
Quota + reset times: ⚡ 5h77% 13:16 W80% 10/20
Both services:      ⚡ 5h77% W80% ✦ 5h100% W100%
```

Enabled services sync on launch and every 60 seconds. Click “立即同步” (Sync Now) to refresh the enabled services. Enabling a service syncs it immediately; changing the display mode does not make a request.

Times use your local time zone; hover for full reset timestamps. Unavailable quota is shown as `--%`, with errors listed in the menu.

## Uninstall

Run from the project directory:

```bash
pkill -x QuotaLeft || true
rm -rf build/QuotaLeft.app
defaults delete com.joinclear.quotaleft 2>/dev/null || true
```

If you moved the app elsewhere, delete it from that location.

## Data and Privacy

Codex reads `~/.codex/auth.json` without modifying it and queries `https://chatgpt.com/backend-api/wham/usage`.

Gemini runs `agy usage --json` and reads the CLI's structured quota response. Antigravity CLI 1.5.22 or later must be installed and signed in; the desktop app can be closed. This command is unavailable when signed in with a Gemini API key.

Credentials and usage history are not saved; tokens and responses are not logged. A failed sync clears only the affected service's values.

## License

[MIT](LICENSE)
