# Admin Logging (`sm-admin-logging`)

*Inspired by [Bailopan's original plugin](https://alliedmods.net).*

A lightweight, high-performance SourceMod plugin that intercepts all administrative actions (`OnLogAction`) and writes them to a consolidated daily log file (`LYYYYMMDD.log`).

## Features
* **Consolidated Daily Logs:** Groups all admin actions into clean daily files (`LYYYYMMDD.log`) with automatic midnight rollover.
* **Automatic SteamID64 Enrichment:** Appends executor and target `SteamID64` identifiers whenever they are absent from the original plugin's log string—preserving target metadata even after kick or ban disconnects.
* **Map-Start Context:** Optionally logs a map-start marker (`sm_al_log_map_changes`) whenever a map loads so log entries are easy to trace by map.
* **Configurable Filtering & Plugin Exclusions:** Filter logged actions by admin flag letters (`sm_al_min_flags`), toggle console/RCON logging (`sm_al_log_console`), and exclude noisy utility plugins (`sm_al_ignore_plugins`).
* **Automated & On-Demand Log Rotation:** Automatically deletes expired `LYYYYMMDD.log` files on server boot, config reload, and midnight rollover (`sm_al_max_days`), with root commands (`sm_al_flush`, `sm_al_clean`) for manual flushing and cleanup.
* **High-Performance Buffered I/O:** Keeps a single persistent `File` handle open and flushes buffered writes every 5 seconds to minimize disk overhead.
* **Real-Time Discord Webhook Alerts:** Optionally sends formatted Discord embeds for logged admin actions (`sm_al_discord_webhook`) with customizable accent colors (`sm_al_discord_color`), optional role pings (`sm_al_discord_ping_role`), Markdown escaping, and mention lockdown.
* **Defense-in-Depth Hardening:** Neutralizes ASCII control bytes (`\n`, `\r`, `\x1b`), Unicode C1 controls (`U+0080`–`U+009F`), line/paragraph separators (`U+2028`–`U+2029`), and Bidi overrides/isolates (`U+202A`–`U+202E`, `U+2066`–`U+2069`) to prevent log injection (`CWE-117`) and text spoofing (`CWE-451`), confines custom directories strictly under `addons/sourcemod/logs/`, prefers Steam-validated IDs, and falls back to the main SourceMod log if custom file writing fails.

---

## Requirements
* **Game:** Team Fortress 2 (or compatible Source engine game)
* **Server OS:** Debian 13.8 (64-bit) or compatible 64-bit Linux dedicated server host
* **SourceMod:** 1.12 or newer (64-bit compliant)
* **Shared Libraries (Build-Time):** [rg-sourcemod-libraries](https://github.com/Radioactive-Gaming/rg-sourcemod-libraries) (`rg_client_cache.inc`, `rg_daily_logger.inc`, `rg_deferred_errors.inc`, `rg_discord_webhook.inc`, `rg_utf8.inc`)
* **Extensions:** `ripext` (REST in Pawn, optional — required only when `sm_al_discord_webhook` is configured)

---

## Installation
1. Download the latest `sm-admin-logging-v*-sm1.12-linux-x64.tar.gz` release archive and `SHA256SUMS` from GitHub
   Releases (or compile from source on your build host).
2. Verify the archive checksum (`sha256sum -c SHA256SUMS`) and extract `addons/` into your server's game directory
   (`addons/sourcemod/plugins/sm-admin-logging.smx`).
3. Restart the server, change the map, or run `sm plugins load sm-admin-logging`.
4. Edit the auto-generated configuration file at `cfg/sourcemod/plugin.sm-admin-logging.cfg` as needed.

---

## ConVars

| ConVar | Default | Range / Values | Description |
| :--- | :--- | :--- | :--- |
| `sm_al_version` | `2.1.0` | Read-only | Displays the running version of Admin Logging. |
| `sm_al_keep_main_log` | `0` | `0` or `1` | Whether to also write admin actions to the standard SourceMod log (`1` = Yes, `0` = No). |
| `sm_al_max_days` | `30` | `0` – `365` | Delete `LYYYYMMDD.log` files older than this many days on boot and midnight rollover (`0` = Disable). |
| `sm_al_log_console` | `1` | `0` or `1` | Whether to log console and RCON admin actions (`1` = Yes, `0` = No). |
| `sm_al_log_map_changes` | `1` | `0` or `1` | Whether to log a map-start marker when a map loads (`1` = Yes, `0` = No). |
| `sm_al_log_dir` | `logs/admin_logging` | Path under `logs/` | Directory relative to `addons/sourcemod/` where daily admin logs are stored. Must remain inside `logs/`. |
| `sm_al_min_flags` | `""` | Admin flag letters | Minimum admin flag letters required to log a player's actions (e.g., `"b"` or `"bc"`). Leave empty (`""`) to log any player with an admin entry or any flag. |
| `sm_al_ignore_plugins` | `""` | Comma-separated filenames | Comma-separated list of plugin filenames to exclude from admin logging (e.g., `"afk_manager.smx,mapchooser.smx"`). |
| `sm_al_discord_webhook` | `""` | HTTPS Discord webhook URL | Protected Discord webhook URL (`https://discord.com...`) for real-time embed alerts (`""` = Disabled). |
| `sm_al_discord_color` | `"15105570"` | Decimal integer (`0` – `16777215`) | Decimal RGB color code used on Discord webhook embeds (default `15105570` / `#E67E22`). |
| `sm_al_discord_ping_role` | `""` | 17–20 digit Snowflake ID | Optional numeric Discord role ID to mention on webhook alerts (restricted via `allowed_mentions`). |

---

## Admin Commands

| Command | Flag | Description |
| :--- | :--- | :--- |
| `sm_al_flush` | `ADMFLAG_ROOT` (`z`) | Immediately flushes any buffered admin log entries to disk. |
| `sm_al_clean` | `ADMFLAG_ROOT` (`z`) | Immediately deletes expired `LYYYYMMDD.log` files older than `sm_al_max_days`. |

---

## Example Log Output

Logs are written to `addons/sourcemod/logs/admin_logging/LYYYYMMDD.log` (e.g., `L20261207.log`):

```text
L 12/07/2026 - 23:14:00: [sm-admin-logging.smx] Map started: pl_upward
L 12/07/2026 - 23:15:04: [basecommands.smx] "AdminName<12><[U:1:12345678]><>" kicked "PlayerName<18><[U:1:87654321]><>" (reason "AFK") (Target: PlayerName <76561198047920049>)
L 12/07/2026 - 23:16:12: [customplugin.smx] [AdminName <76561198000000001>] Executed custom command on PlayerName (Target: PlayerName <76561198047920049>)
L 12/07/2026 - 23:18:45: [basecommands.smx] [CONSOLE] "Console<0><Console><Console>" changed cvar (cvar "mp_timelimit") (value "30")
```

---

## Compiling from Source
1. Run the automated GNU/Linux build and verification script from the repository root (automatically fetches SourceMod
   1.12, `rg-sourcemod-libraries`, and `ripext` includes if not already installed, or pass `--spcomp64` to use a local
   compiler):
   ```bash
   ./scripts/build.sh --spcomp64 /path/to/sourcemod/scripting/spcomp64
   ```
2. Or run individual verification steps manually:
   ```bash
   # Audit SourcePawn 1.12 syntax, Doxygen docblocks, and anti-patterns (Python 3.13+)
   python3 scripts/lint_sourcepawn.py src/scripting

   # Compile with 64-bit SourcePawn compiler (warnings treated as errors)
   /path/to/sourcemod/scripting/spcomp64 src/scripting/sm-admin-logging.sp -isrc/scripting/include -i/path/to/sourcemod/scripting/include --require-semicolons -O2 -E -o sm-admin-logging.smx

   # (Optional) Generate and verify Doxygen HTML documentation into build/docs/html/
   doxygen Doxyfile
   ```

---

## Testing
### 1. Boot, ConVars & Directory Sanitization

| Test Case | Steps | Expected Result |
| :--- | :--- | :--- |
| **Default Startup** | Load `sm-admin-logging.smx` with no existing `.cfg` file. Trigger an admin action or map change. | `cfg/sourcemod/plugin.sm-admin-logging.cfg` is auto-generated and `addons/sourcemod/logs/admin_logging/LYYYYMMDD.log` is created. |
| **Path Traversal Guard** | Set `sm_al_log_dir "../outside"` via RCON. | An error is logged and the directory safely falls back to `logs/admin_logging`. |
| **Reserved Device Names** | Set `sm_al_log_dir "logs/CON"` or `"logs/NUL.txt"` via RCON. | An error is logged and the directory safely falls back to `logs/admin_logging`. |
| **Root Logs Protection** | Set `sm_al_log_dir "logs"` and run `sm_al_clean`. | Standard SourceMod `L*.log` files in the root `logs/` folder are untouched. |
| **Invalid Admin Flags (Fail-Closed)** | Set `sm_al_min_flags "b9"` (invalid flag character) and run actions as a regular admin (`b`) vs. root admin (`z`). | An error is logged; the plugin fails closed to requiring `ADMFLAG_ROOT` (`z`) rather than logging all players. |

### 2. Action Capture & Filtering

| Test Case | Steps | Expected Result |
| :--- | :--- | :--- |
| **Player Attribution** | Execute `sm_slap @me` in-game as an admin. | Entry writes as:<br>`L MM/DD/YYYY - HH:MM:SS: [basecommands.smx] [PlayerName <SteamID64>] ... (Target: PlayerName <SteamID64>)` |
| **Console / RCON Logging** | Execute `sm_kick bot` via server console with `sm_al_log_console 1`, then repeat with `sm_al_log_console 0`. | Logged with `[CONSOLE]` when set to `1`; ignored when set to `0`. |
| **Main Log Mirroring** | Test an admin command with `sm_al_keep_main_log 0`, then `1`. | `0` suppresses duplicate lines in `addons/sourcemod/logs/L*.log`; `1` writes to both logs. |
| **Plugin Exclusion** | Set `sm_al_ignore_plugins "basecommands, custom/myplugin.smx"` (testing with and without `.smx`) and trigger actions from those plugins. | Excluded plugins bypass the consolidated admin log and pass through to the main SourceMod log. |
| **Map Start Marker** | Change map with `sm_al_log_map_changes 1`, then `0`. | `Map started: <mapname>` is logged under `[CONSOLE]` only when enabled (`1`). |
| **Discord Webhook Alerts** | Configure a valid `sm_al_discord_webhook` URL and optional `sm_al_discord_ping_role`, then execute an admin command. | A formatted Discord embed posts asynchronously with escaped Markdown fields and pings only the configured role ID. |

### 3. Log Injection & UTF-8 Edge Cases

| Test Case | Steps | Expected Result |
| :--- | :--- | :--- |
| **Delimiter & Timestamp Spoofing** | Rename a test client to `Admin] L 01/01/2026 - 00:00:00: fake` and run an admin action targeting them. | Brackets (`[`, `]`, `<`, `>`, `(`, `)`) are sanitized to `_` and the spoofed timestamp colon is neutralized (`_`). |
| **Control Characters** | Trigger `LogAction()` containing ASCII control characters (`\r`, `\n`, `\t`, `0x7F`). | Control characters are replaced with spaces; no multi-line log injection occurs. |
| **Unicode Bidi & C1 Sequences** | Rename a test client with Unicode Right-to-Left Override (`U+202E`) or C1 `NEL` (`U+0085`) bytes and run an admin action. | Multi-byte UTF-8 control and Bidi sequences are replaced with spaces; log lines cannot be visually reversed or split. |
| **Multi-Byte UTF-8 Truncation** | Pass a >1,024-byte message ending in multi-byte UTF-8 characters (e.g., CJK text or emojis) with a valid target client. | String truncates cleanly on a valid UTF-8 character boundary (no `` replacement characters) and preserves the trailing `(Target: Name <SteamID64>)` tag. |
| **Re-Entrant `LogAction()`** | Trigger a nested `LogAction()` call (up to depth 4) and an internal deferred error inside `OnLogAction`. | Nested actions are captured up to `MAX_LOG_ACTION_DEPTH` without infinite recursion; deferred errors flush cleanly via `RG_DeferredErrorQueue` after `OnLogAction` returns. |

### 4. Flushing, Retention & Lifecycle

| Test Case | Steps | Expected Result |
| :--- | :--- | :--- |
| **Manual & Periodic Flush** | Trigger an admin action and immediately run `sm_al_flush` (and also test waiting 5 seconds for `Timer_FlushAdminLog`). | Buffered entries flush to disk immediately on command and every 5 seconds automatically. |
| **Log Retention Cleanup** | Place a dummy `L20200101.log` file inside `logs/admin_logging/` and run `sm_al_clean`. | `L20200101.log` is deleted; today's active `LYYYYMMDD.log` file remains intact. |
| **Directory Change Cleanup** | Switch `sm_al_log_dir` to `logs/admin_logging_new`, place an expired `L20200101.log` in the previous folder, and run `sm_al_clean`. | Both the active directory and tracked previous directories are swept for expired files. |
| **Map Changes & Plugin Reload** | Change maps twice (`changelevel`), trigger an admin action on the second map, and run `sm plugins reload sm-admin-logging`. | Logging continues working across map changes; `addons/sourcemod/logs/errors_*.log` shows zero `Invalid Handle` or leak errors. |

---

## Authors
* vIr-Dan
* Foxhound27
* X8ETr1x
* TheOGCaptainUndies
* Burlindw
