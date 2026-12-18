# LCAppUpdater

[English](README.md) · [简体中文](README.zh-CN.md) · [Changelog](CHANGELOG.md)

> A personal research / self-use "vibe coding" project. It is not a formal
> release, and no compatibility, stability, or long-term maintenance is promised.

LCAppUpdater is a host-side source manager and updater plugin for
[LiveContainer](https://github.com/LiveContainer/LiveContainer). Inject
`LCAppUpdater.dylib` into LiveContainer **itself** to check installed apps for
updates, browse app sources, manage JSON sources and GitHub repository
sources, manage tweaks, and hand installs off to LiveContainer's native
install flow.

- Latest stable: **1.5.22** · Development: **1.5.23-beta.1**
- Requires: iOS 15+, arm64 · License: MIT

## Features

Four tabs: **Installed / Sources / Tweaks / Settings**. There is no separate
Update tab and no "Update All" — updatable apps are filtered and updated one
by one from the Installed tab.

- **Installed** — all installed apps, with pill filters
  (All / Updatable / Up to date / Unmatched), search, sorting, and
  list / 3-column / 4-column / card layouts. The pill row collapses with an
  animation when you scroll up and returns when you scroll down; search stays
  pinned. Tap an app for details, version history, source binding, reinstall,
  or uninstall.
- **Sources** — browse apps from all JSON and GitHub repository sources.
  Source pills switch between all sources and a single source; layouts and
  sorting (default / recently updated / name A–Z) match the Installed tab,
  including the collapsing pill header. Failed or cached sources are marked.
- **Download-then-confirm installs** — updating or installing first downloads
  the IPA locally (progress, pause/resume/cancel; size and, for GitHub
  sources, SHA-256 verified), then shows a confirmation sheet (icon,
  old → new version, size/date, release notes) before handing the local file
  to LiveContainer. Cancelling keeps the download in the archive, so
  reinstalling or rolling back to a downloaded version needs no re-download.
- **Downloads in Settings** — Settings → Downloads shows the archived IPAs
  (per-app retention 0/1/2/3, default 2; 2 GB total cap), with install and
  swipe-to-delete. Retention 0 auto-deletes only after a confirmed
  successful install.
- **Tweaks** — manage global and per-app tweaks: enable/disable, rename,
  delete, import (`.dylib` / `.deb` / `.framework`, direct link, or GitHub
  repository), per-tweak update sources, update checks, pre-update backups
  with rollback, and re-signing.
- **Settings** — source management, plugin self-update (including the beta
  channel toggle), GitHub authorization, Downloads, floating-button page
  selection, config backup/restore (GitHub token is never exported), and
  diagnostic logs.
- **Floating button** — a compact icon button on LiveContainer's Apps page
  (optionally the Sources page, or both), draggable and edge-snapping, with a
  combined update-count badge. It cannot be hidden; long-pressing
  LiveContainer's tab bar is a fallback entry.
- **Self-update** — checks `RainHuih/LCAppUpdater` (fixed, not editable),
  verifies the downloaded dylib (arm64 Mach-O, size, SHA-256), replaces and
  re-signs it, then prompts to restart LiveContainer.
- **Localization** — Simplified Chinese and English, following the system
  language; other languages fall back to English.

## Install

1. Download `LCAppUpdater.dylib` from
   [Releases](https://github.com/RainHuih/LCAppUpdater/releases)
   (or build it yourself, see below).
2. In LiveContainer, open **Tweaks**, and import the dylib into the **global**
   Tweaks root (not an app subfolder).
3. Tap **Sign** on the Tweaks page to sign it with your LiveContainer
   certificate.
4. Open LiveContainer **Settings**, tap the version number at the bottom
   **5 times** to enter Developer Settings, and enable
   **Load Tweaks to LiveContainer Itself** (`LCLoadTweaksToSelf`).
5. Force-quit LiveContainer and reopen it. The floating button should appear
   on the Apps page; tap it to open the four-tab interface.

Note: with "Load Tweaks to LiveContainer Itself" on, **every** eligible
global tweak loads into LiveContainer's own UI. An incompatible tweak can
prevent LiveContainer from launching; if that happens, use the Files app to
delete or rename (`*.dylib.disabled`) the offending file under
`Documents/Tweaks/` in LiveContainer's container.

## Usage

- **Open the plugin** — tap the floating button (or long-press the tab bar).
  It opens on Installed, switching to the Updatable filter when updates are
  available.
- **Update an app** — in Installed → Updatable, tap Update. The IPA downloads
  first; confirm on the sheet that follows, and LiveContainer performs the
  install (choose "Replace" to keep the app's data container). The badge
  refreshes automatically afterwards.
- **Add a source** — Settings → Source Management → `+` (or from an empty
  Sources tab). Paste a JSON source URL or a GitHub repository; the type is
  detected automatically, with a preview before confirming.
- **Bind a source** — if an installed app is unmatched, bind it to a source
  app or a GitHub repository from its manage page for accurate update checks.
- **GitHub token (optional)** — Settings → GitHub Authorization. A
  fine-grained token (Contents: Read for private repos) avoids the anonymous
  API rate limit. It is stored in LiveContainer's `UserDefaults`, not the
  keychain, and never included in config backups.
- **Update the plugin itself** — Settings → Plugin Update → Check for
  Updates; restart LiveContainer after installing.

## Sources format

Two kinds of app sources are supported:

- **JSON sources** — AltStore-style source JSON, shared with LiveContainer's
  own Sources tab (stored in `LCAltStoreSourceURLs`). Minimal shape:

  ```json
  {
    "name": "My Source",
    "apps": [
      {
        "name": "Example",
        "bundleIdentifier": "com.example.app",
        "versions": [
          {
            "version": "1.0.0",
            "date": "2026-01-01",
            "downloadURL": "https://example.com/Example-1.0.0.ipa",
            "size": 12345678,
            "localizedDescription": "What changed."
          }
        ]
      }
    ]
  }
  ```

  Optional fields such as `subtitle`, `iconURL`, and `developerName` are used
  when present. Download URLs must be http/https (local files only for local
  JSON sources).

- **GitHub repository sources** — add `owner/repo`,
  `https://github.com/owner/repo`, or its `/releases` URL. Releases with
  `.ipa` / `.tipa` assets become installable versions; a release with several
  IPAs lists each one separately. Managed by this plugin only.

Tweak update sources (per tweak, in the Tweaks tab) accept a GitHub
repository (optional asset name), a direct `.dylib` link, or a `.deb` link.

## Beta channel

Settings → Plugin Update → **Receive Beta Updates** (off by default). When
enabled, self-update also offers GitHub prerelease builds (e.g.
`1.5.23-beta.1`); when disabled, only stable releases are offered. Beta
builds are for testing and may be less stable.

## Build

Requires macOS with Xcode (iPhoneOS SDK); the dylib cannot be cross-compiled
on Linux. Alternatively, use GitHub Actions: push to a GitHub repository and
download the `LCAppUpdater-dylib` artifact from the **Build LCAppUpdater
dylib** workflow (pushing a `v*` tag also attaches it to the matching
Release).

```bash
git clone https://github.com/RainHuih/LCAppUpdater.git
cd LCAppUpdater
sh Build/build.sh        # output: dist/LCAppUpdater.dylib
sh Tests/run_tests.sh    # unit tests
```

The built dylib is unsigned; sign it with your LiveContainer certificate
after importing (see Install).

## Changelog

Version history and release notes: [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE). This is a personal project shared for backup and reference;
use at your own risk, and back up your data first.
