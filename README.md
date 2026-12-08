# Admin Logging (`sm-admin-logging`)

*Inspired by [Bailopan's original plugin](https://forums.alliedmods.net/showthread.php?t=60471).*

A lightweight, high-performance SourceMod plugin that intercepts all administrative actions (`OnLogAction`) and writes them to a consolidated daily log file (`LYYYYMMDD.log`).

## Features
* **Consolidated Daily Logs:** Groups all admin actions into clean daily files (`LYYYYMMDD.log`) with automatic midnight rollover.
* **Automatic SteamID64 Enrichment:** Appends executor and target `SteamID64` identifiers whenever they are absent from the original plugin's log string—preserving target metadata even after kick or ban disconnects.
* **Configurable Filtering:** Filter logged actions by admin flag letters (`sm_al_min_flags`) and toggle console/RCON logging (`sm_al_log_console`).
* **Automated Log Rotation:** Automatically deletes expired `admin_*.log` files on server boot, config reload, and midnight rollover (`sm_al_max_days`).
* **High-Performance Buffered I/O:** Keeps a single persistent `File` handle open and flushes buffered writes every 5 seconds to minimize disk overhead.
* **Defense-in-Depth Hardening:** Strips control characters (`\n`, `\r`, `\x1b`) to prevent log injection, confines custom directories strictly under `addons/sourcemod/logs/`, prefers Steam-validated IDs, and falls back to the main SourceMod log if custom file writing fails.

---

## Requirements
* **Game:** Team Fortress 2 (or compatible Source engine game)
* **SourceMod:** 1.12 or newer

---

## Installation
1. Download or compile `sm-admin-logging.smx`.
2. Place `sm-admin-logging.smx` into `addons/sourcemod/plugins/`.
3. Restart the server, change the map, or run `sm plugins load sm-admin-logging`.
4. Edit the auto-generated configuration file at `cfg/sourcemod/sm-admin-logging.cfg` as needed.

---

## ConVars

| ConVar | Default | Range / Values | Description |
| :--- | :--- | :--- | :--- |
| `sm_al_version` | `2.0.0` | Read-only | Displays the running version of Admin Logging. |
| `sm_al_keep_main_log` | `0` | `0` or `1` | Whether to also write admin actions to the standard SourceMod log (`1` = Yes, `0` = No). |
| `sm_al_max_days` | `30` | `0` – `365` | Delete `admin_*.log` files older than this many days on boot and midnight rollover (`0` = Disable). |
| `sm_al_log_console` | `1` | `0` or `1` | Whether to log console and RCON admin actions (`1` = Yes, `0` = No). |
| `sm_al_log_dir` | `logs/admin_logging` | Path under `logs/` | Directory relative to `addons/sourcemod/` where daily admin logs are stored. Must remain inside `logs/`. |
| `sm_al_min_flags` | `""` | Admin flag letters | Minimum admin flag letters required to log a player's actions (e.g., `"b"` or `"bc"`). Leave empty (`""`) to log any player with an admin entry or any flag. |

---

## Example Log Output

Logs are written to `tf/addons/sourcemod/logs/admin_logging/admin_YYYY-MM-DD.log`:

```text
L 12/07/2026 - 23:15:04: [basecommands.smx] "AdminName<12><[U:1:12345678]><>" kicked "PlayerName<18><[U:1:87654321]><>" (reason "AFK") (Target: PlayerName <76561198047920049>)
L 12/07/2026 - 23:16:12: [customplugin.smx] [AdminName <76561198000000001>] Executed custom command on PlayerName (Target: PlayerName <76561198047920049>)
L 12/07/2026 - 23:18:45: [basecommands.smx] [CONSOLE] "Console<0><Console><Console>" changed cvar (cvar "mp_timelimit") (value "30")
```

---

## Compiling from Source
1. Copy `scripting/sm-admin-logging.sp` into your SourceMod `addons/sourcemod/scripting/` folder.
2. Run the SourcePawn compiler:
   ```bash
   ./spcomp64 sm-admin-logging.sp -o../plugins/sm-admin-logging.smx
   ```

---

## Authors
* vIr-Dan
* Foxhound27
* X8ETr1x
* TheOGCaptainUndies
* Burlindw
