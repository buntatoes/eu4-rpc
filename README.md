<div align="center">
  <img src="assets/icon.png" alt="EU4 RPC" width="120" />

  # EU4 Rich Presence for Discord

  Show your **Europa Universalis IV** country, ruler title, current year, historical Age, live wars, and game version on your Discord profile automatically — including live mid-game nation switches, formable tags, and custom nations. Free, open-source, **100% pure Zig** native tool for **Windows (`.exe` installer)** and **Linux**, licensed under **EPL-2.0**.

  <p>
    <a href="https://github.com/buntatoes/eu4-rpc/releases/latest"><img src="https://img.shields.io/badge/release-v0.1.2-blue" alt="Latest Release" /></a>
    <a href="https://github.com/buntatoes/eu4-rpc/actions/workflows/ci.yml"><img src="https://github.com/buntatoes/eu4-rpc/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI" /></a>
    <a href="#building--packaging-from-source"><img src="assets/badge-zig.svg" alt="Language: Zig 0.17" /></a>
    <a href="#installation--setup"><img src="https://img.shields.io/badge/platform-Windows%20%7C%20Linux-blue" alt="Platform: Windows | Linux" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-EPL--2.0-blueviolet" alt="License: EPL-2.0" /></a>
  </p>

</div>

> [!NOTE]
> **Developer's Note:** AI was used throughout this project for coding/development.

## Preview

<div align="center">
  <img src="assets/preview.png" alt="EU4 Discord Rich Presence showing Portugal (1444), Regent, Age of Discovery, and v1.37.5.0" width="416" />
</div>

## Features

- **100% Pure Zig (Zero Runtime Dependencies)**: Every single source file — the EU4 telemetry daemon, Discord IPC client, Windows GUI setup installer, Linux desktop installer, and `.tar.gz` release packager — is written strictly in Zig. End users need no runtime installed.
- **Dynamic Live EU4 Polling**:
  - Polls live **Steam Rich Presence** published directly by `eu4.exe` every 1.5 seconds (via passive read-only `steamclient64.dll` / `steamclient.so` local IPC scoped to Steam AppID `236850` while EU4 is running).
  - Parses EU4's exact live presence formats across **English, French, German, and Spanish** (`Ruling as $TITLE$ of $COUNTRY$ in $YEAR$`, `Leading as $TITLE$ of $COUNTRY$ in war against $ENEMY$ in $YEAR$`, `Observing the world in $YEAR$`, Main Menu, Singleplayer/Multiplayer Lobby) — so your played country, ruler title, current year, and active war enemy update dynamically as you play, form nations, load saves, or tag-switch mid-game.
  - Reads `logs/game.log` to display the installed EU4 version (e.g., `v1.37.5.0`).
  - Displays EU4's four historical Ages (`Age of Discovery`, `Age of Reformation`, `Age of Absolutism`, `Age of Revolutions`).
- **100% VAC-Safe, Ironman & Achievement Safe**: Strictly external and read-only — never calls `OpenProcess` or `ReadProcessMemory`, never injects DLLs, never hooks game code, never modifies save files or game checksums, and never calls `SteamAPI_Init`.
- **Zero Console Popups**: Uses native Win32 `CreateToolhelp32Snapshot` on Windows (and `/proc` on Linux) to watch `eu4.exe` silently in the background.
- **Zero-Setup Discord Linking**: Automatically connects to your running Discord desktop app over local IPC using Discord's official public `Europa Universalis IV` detectable-application ID (`363409417632481280`). No Discord Developer Portal app or manual configuration needed.
- **Windows `.exe` Installer + Desktop Shortcut**: `EU4-RPC-Setup-v0.1.2-win64.exe` (written in 100% pure Zig) installs `eu4-rpc.exe` to `%LOCALAPPDATA%\EU4-RPC`, creates Desktop & Start Menu shortcuts that launch Europa Universalis IV (Steam AppID `236850`) with Discord Rich Presence, and registers Windows Add/Remove Programs uninstall support.
- **Linux Native & Steam Proton Package**: `eu4-rpc-linux-x86_64.tar.gz` bundles the prebuilt native `x86_64` Linux binary with built-in `./eu4-rpc --install` / `--uninstall` desktop integration for `~/.local`, supporting both native Linux EU4 and Steam Proton / Wine across standard, Flatpak, and custom Steam library drives.

## Installation & Setup

Requires Steam, Europa Universalis IV, and the Discord desktop app running. Make sure EU4's in-game **Rich Presence** setting is enabled (on by default).

### Windows (`.exe` Installer)

1. Download `EU4-RPC-Setup-v0.1.2-win64.exe` from the [Releases](../../releases) page.
2. Run `EU4-RPC-Setup-v0.1.2-win64.exe` to install to `%LOCALAPPDATA%\EU4-RPC` and create the **"EU4 RPC"** Desktop shortcut.
3. Double-click **"EU4 RPC"** on your Desktop to launch Europa Universalis IV with Discord Rich Presence automatically.

> [!NOTE]
> Windows may show a **"Windows protected your PC"** warning. This happens because the app is not signed, not because it is harmful. Click **More info**, then **Run anyway**. If you'd rather verify the code yourself, [build from source](#building--packaging-from-source).

### Linux (`.tar.gz` Native Binary)

```bash
tar -xzf eu4-rpc-linux-x86_64.tar.gz
cd eu4-rpc-linux-x86_64
./eu4-rpc --install
eu4-rpc
```

## CLI Flags

| Flag | Description |
|------|-------------|
| `--no-launch` | Skip launching Europa Universalis IV via Steam on startup. |
| `--keep-open` | Keep running after EU4 closes. |
| `--once` | Probe current EU4 telemetry once, print status, and exit. |
| `--install` | Install binary, icon, and XDG desktop entry to `~/.local` (Linux). |
| `--uninstall` | Remove installed binary and XDG desktop entry (Linux). |
| `-v`, `--version` | Print version (`v0.1.2`) and exit. |
| `-h`, `--help` | Show CLI usage help. |

## Building & Packaging from Source

Requires only [Zig 0.17.1](https://ziglang.org/download/).

```bash
git clone https://github.com/buntatoes/eu4-rpc.git
cd eu4-rpc

# Run unit tests
zig build test

# Build optimized native executable
zig build -Doptimize=ReleaseSafe

# Build both dist/EU4-RPC-Setup-v0.1.2-win64.exe and dist/eu4-rpc-linux-x86_64.tar.gz
zig build package
```

## Reporting Bugs & Security Issues

- **Bugs & Feature Requests**: Open an issue using the [Issue Templates](../../issues/new/choose).
- **Security Vulnerabilities**: Please report privately via [GitHub Security Advisories](https://github.com/buntatoes/eu4-rpc/security/advisories/new) (see [SECURITY.md](SECURITY.md)).

## License & Disclaimer

Source code is licensed under the **Eclipse Public License 2.0 ([EPL-2.0](LICENSE))** by **buntatoes / Buntato**.

**Name & Logo:** The **EU4 RPC** project name and custom application logo/icon artwork (`assets/icon.png`) are **Copyright (c) 2026 buntatoes. All rights reserved.**

Not affiliated with, endorsed by, or connected to Paradox Interactive AB. **Europa Universalis IV** and all related names and trademarks are the property of **Paradox Interactive AB**.
