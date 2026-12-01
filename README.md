# Power Level

A Dragon Ball Z–themed macOS menu bar app. Your Mac's CPU load is its **power level**, shown scouter-style in the menu bar.

Native Swift/SwiftUI, no third-party dependencies, no root. Needs macOS 14+.

## What it shows

| Scouter reading | What it means on the Mac |
|---|---|
| Power level | CPU % × 120 (100% CPU = 12,000) |
| "It's over 9000!" | Spoken out loud when CPU passes 75% (off by default; turn it on in Settings; at most once every 2 minutes) |
| Ki | CPU usage |
| Stamina | RAM used / total (Activity Monitor's formula) |
| Ki Heat | macOS thermal state (Calm → Warm → Overheating → Meltdown) |
| Ki Flow | Network speed, download and upload, in the popover and (optionally) the menu bar |
| Enemies detected | Top 6 processes by CPU, each with its own power level |
| Blast / Force | Quit a process (SIGTERM) / force kill it (SIGKILL, after a second click) |

### Forms

| Power level | CPU | Form |
|---|---|---|
| 0 – 999 | < 8% | Base Form |
| 1,000 – 1,999 | 8–17% | Kaioken |
| 2,000 – 3,499 | 17–29% | Super Saiyan |
| 3,500 – 4,999 | 29–42% | Super Saiyan 2 |
| 5,000 – 6,499 | 42–54% | Super Saiyan 3 |
| 6,500 – 7,799 | 54–65% | Super Saiyan God |
| 7,800 – 9,000 | 65–75% | Super Saiyan Blue |
| 9,001+ | > 75% | **Ultra Instinct** ("IT'S OVER 9000!") |

Each form has its own menu bar icon, and the popover shows an original 8-bit mascot, drawn in code, whose pose, face, hair and aura change with the form.

## Install

```bash
brew install --cask stalin-uchiha7/powerlevel/powerlevel
```

To update: `brew upgrade --cask stalin-uchiha7/powerlevel/powerlevel`. If Homebrew says the tap is untrusted, run `brew trust --cask stalin-uchiha7/powerlevel/powerlevel` once.

**Direct download:** get `PowerLevel-X.Y.Z.zip` from [Releases](https://github.com/Stalin-uchiha7/PowerLevel/releases/latest), unzip it, and move `PowerLevel.app` to Applications.

Power Level is free and not notarized by Apple (notarization needs a paid Apple Developer account), so macOS blocks the first launch. To allow it:

1. Open Power Level once.
2. Go to System Settings → Privacy & Security, find "PowerLevel was blocked…", and click **Open Anyway**.

Apple Silicon only, macOS 14 or later.

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`).

```bash
swift run                      # quick dev run
./scripts/build-app.sh         # builds build/PowerLevel.app (ad-hoc signed)
open build/PowerLevel.app
```

The popover's **Settings** button opens the options: refresh rate (1, 2 or 5 seconds), how many enemies to list, whether the number and the network speed show in the menu bar, the over-9000 voice, and start at login. **About** shows the version, author and links.

To start it at login, turn on **Start at login** in Settings, or add `PowerLevel.app` in **System Settings → General → Login Items**.

## How it works

Everything comes from public macOS APIs, so the app never asks for a password:

- CPU: `host_statistics(HOST_CPU_LOAD_INFO)`
- RAM: `host_statistics64(HOST_VM_INFO64)`
- Per-process CPU and memory: `proc_listallpids` + `proc_pid_rusage` (your own processes only)
- Heat: `ProcessInfo.thermalState`
- Voice: `AVSpeechSynthesizer`

Blast and Force only work on your own processes. The app refuses to signal core macOS processes, and re-checks the process start time before a kill so a reused PID is never hit.

## Releasing

Bump `version.txt`, commit, then push a matching tag (`git tag v0.2.0 && git push origin v0.2.0`). The Release workflow builds the app, creates the GitHub Release with the zip, and updates the Homebrew tap when the `HOMEBREW_TAP_TOKEN` repo secret is set (a fine-grained token with Contents read/write on `Stalin-uchiha7/homebrew-powerlevel`).

## Roadmap

- Hyperbolic Time Chamber: a focus timer that earns "training XP"
- Senzu beans: battery shown as beans, with an alert on the last one
- Battle log: daily "strongest enemy" history
- Sound effects and original sprite art

## Credits

Inspired by [MacLens](https://github.com/amrakshay/maclens).

This is an unofficial fan project. It is not affiliated with or endorsed by the owners of Dragon Ball. It ships no official artwork, audio or characters: only text, colours and SF Symbols.

## License

[MIT](LICENSE)
