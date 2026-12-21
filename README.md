# Admin Logging (`sm-admin-logging`)

*Inspired by [Bailopan's original plugin](https://alliedmods.net).*

Admin Logging is a lightweight SourceMod plugin that captures every admin command and action on your server and saves them into a single, easy-to-read daily log file (`LYYYYMMDD.log`), with optional real-time Discord alerts.

## Features
* **One Clean Daily Log:** Groups all admin actions into a single daily file (`LYYYYMMDD.log`) that automatically rolls over at midnight.
* **Automatic SteamID64 Details:** Adds missing `SteamID64` tags for both the admin and the target player—even if the target was just kicked or banned.
* **Map-Start Markers:** Optionally logs a marker (`sm_al_log_map_changes`) whenever a map loads so you can easily tell which map an action happened on.
* **Flexible Filtering:** Filter logs by admin flag letters (`sm_al_min_flags`), toggle console and RCON logging (`sm_al_log_console`), and skip noisy plugins (`sm_al_ignore_plugins`).
* **Automatic & Manual Cleanup:** Automatically deletes old `LYYYYMMDD.log` files on server startup, config reload, and midnight rollover (`sm_al_max_days`), plus `sm_al_flush` and `sm_al_clean` commands for immediate control.
* **Low-Overhead Disk Writes:** Keeps a single log file open and flushes buffered entries every 5 seconds so disk I/O stays light during busy matches.
* **Real-Time Discord Alerts:** Optionally posts formatted embeds to a Discord channel (`sm_al_discord_webhook`) with custom embed colors (`sm_al_discord_color`), optional role mentions (`sm_al_discord_ping_role`), Markdown escaping, and mention lockdown.
* **Built-In Safety Guards:** Strips hidden control and text-direction characters (`\n`, `\r`, `\x1b`, Unicode C1/Bidi controls) so player names cannot forge fake log lines, locks custom log folders inside `addons/sourcemod/logs/`, prefers Steam-verified IDs, and falls back to the standard SourceMod log if writing fails.

---

## Requirements
* **Game:** Team Fortress 2 (or any compatible Source engine game)
* **Server OS:** Debian 13.8 (64-bit) or any compatible 64-bit Linux dedicated server
* **SourceMod:** 1.12 or newer (64-bit)
* **Shared Libraries (for building from source):** [rg-sourcemod-libraries](https://github.com) (`rg_client_cache.inc`, `rg_daily_logger.inc`, `rg_deferred_errors.inc`, `rg_discord_webhook.inc`, `rg_utf8.inc`)
* **Extensions:** `ripext` (REST in Pawn — optional, needed only if you enable `sm_al_discord_webhook`)

---

## Installation
1. Download the latest `sm-admin-logging-v*-sm1.12-linux-x64.tar.gz` archive and `SHA256SUMS` file from GitHub Releases (or compile from source).
2. Verify the download (`sha256sum -c SHA256SUMS`) and extract `addons/` into your game server folder (`addons/sourcemod/plugins/sm-admin-logging.smx`).
3. Restart your server, change the map, or run `sm plugins load sm-admin-logging`.
4. Customize your settings in the auto-generated config file at `cfg/sourcemod/plugin.sm-admin-logging.cfg`.

---

## ConVars

| ConVar | Default | Accepted Values | What It Does |
| :--- | :--- | :--- | :--- |
| `sm_al_version` | `2.1.0` | Read-only | Shows the running version of Admin Logging. |
| `sm_al_keep_main_log` | `0` | `0` or `1` | Also write admin actions to the standard SourceMod log (`1` = Yes, `0` = No). |
| `sm_al_max_days` | `30` | `0` – `365` | Delete `LYYYYMMDD.log` files older than this many days on startup and midnight rollover (`0` = Keep forever). |
| `sm_al_log_console` | `1` | `0` or `1` | Include console and RCON admin actions (`1` = Yes, `0` = No). |
| `sm_al_log_map_changes` | `1` | `0` or `1` | Log a `Map started` marker whenever a map loads (`1` = Yes, `0` = No). |
| `sm_al_log_dir` | `logs/admin_logging` | Subfolder inside `logs/` | Folder relative to `addons/sourcemod/` where daily admin logs are saved. Must stay inside `logs/`. |
| `sm_al_min_flags` | `""` | Admin flag letters | Minimum admin flag letters required to log a player's actions (for example, `"b"` or `"bc"`). Leave blank (`""`) to log any admin. |
| `sm_al_ignore_plugins` | `""` | Comma-separated filenames | Comma-separated list of plugins to exclude from admin logging (for example, `"afk_manager.smx,mapchooser.smx"`). |
| `sm_al_discord_webhook` | `""` | HTTPS Discord webhook URL | Protected Discord webhook URL (`https://discord.com...`) for real-time embed alerts (`""` = Disabled). |
| `sm_al_discord_color` | `"15105570"` | Decimal integer (`0` – `16777215`) | Decimal RGB color code for Discord webhook embeds (default `15105570` / `#E67E22`). |
| `sm_al_discord_ping_role` | `""` | 17–20 digit Role ID | Optional Discord Role ID to mention on webhook alerts (only this role can be pinged). |

---

## Admin Commands

| Command | Required Flag | What It Does |
| :--- | :--- | :--- |
| `sm_al_flush` | `ADMFLAG_ROOT` (`z`) | Immediately writes any buffered admin log entries to disk. |
| `sm_al_clean` | `ADMFLAG_ROOT` (`z`) | Immediately deletes expired `LYYYYMMDD.log` files older than `sm_al_max_days`. |

---

## Example Log Output

Logs are saved in `addons/sourcemod/logs/admin_logging/LYYYYMMDD.log` (for example, `L20261207.log`):

```text
L 12/07/2026 - 23:14:00: [sm-admin-logging.smx] Map started: pl_upward
L 12/07/2026 - 23:15:04: [basecommands.smx] "AdminName<12><[U:1:12345678]><>" kicked "PlayerName<18><[U:1:87654321]><>" (reason "AFK") (Target: PlayerName <76561198047920049>)
L 12/07/2026 - 23:16:12: [customplugin.smx] [AdminName <76561198000000001>] Executed custom command on PlayerName (Target: PlayerName <76561198047920049>)
L 12/07/2026 - 23:18:45: [basecommands.smx] [CONSOLE] "Console<0><Console><Console>" changed cvar (cvar "mp_timelimit") (value "30")
```

---

## Compiling from Source
1. Run the build script from the repository root. It automatically downloads SourceMod 1.12, `rg-sourcemod-libraries`, and `ripext` headers if they aren't installed locally (or pass `--spcomp64` to use your own compiler):
   ```bash
   ./scripts/build.sh --spcomp64 /path/to/sourcemod/scripting/spcomp64
   ```
2. Or run each check manually:
   ```bash
   # Check SourcePawn 1.12 syntax and documentation comments (Python 3.13+)
   python3 scripts/lint_sourcepawn.py src/scripting

   # Compile with the 64-bit SourcePawn compiler (warnings treated as errors)
   /path/to/sourcemod/scripting/spcomp64 src/scripting/sm-admin-logging.sp -isrc/scripting/include -i/path/to/sourcemod/scripting/include --require-semicolons -O2 -E -o sm-admin-logging.smx

   # (Optional) Build Doxygen HTML documentation into build/docs/html/
   doxygen Doxyfile
   ```

---

## Testing
### 1. Startup, Settings & Folder Protection

| Test Case | How to Test | What Should Happen |
| :--- | :--- | :--- |
| **First-Time Startup** | Load `sm-admin-logging.smx` without an existing `.cfg` file and run an admin command or change the map. | `cfg/sourcemod/plugin.sm-admin-logging.cfg` is created automatically and `addons/sourcemod/logs/admin_logging/LYYYYMMDD.log` begins logging. |
| **Folder Traversal Guard** | Set `sm_al_log_dir "../outside"` via RCON. | An error is logged and the plugin safely falls back to `logs/admin_logging`. |
| **Reserved Windows Names** | Set `sm_al_log_dir "logs/CON"` or `"logs/NUL.txt"` via RCON. | An error is logged and the plugin safely falls back to `logs/admin_logging`. |
| **Root Logs Protection** | Set `sm_al_log_dir "logs"` and run `sm_al_clean`. | Standard SourceMod `L*.log` files in the root `logs/` folder are never touched. |
| **Invalid Admin Flags** | Set `sm_al_min_flags "b9"` and test actions as a regular admin (`b`) versus a root admin (`z`). | An error is logged and the plugin safely requires root (`z`) access instead of logging everyone. |

### 2. Action Capture & Filtering

| Test Case | How to Test | What Should Happen |
| :--- | :--- | :--- |
| **Self-Targeted Commands** | Run `sm_slap @me` in-game as an admin. | Logs with both executor and target details:<br>`L MM/DD/YYYY - HH:MM:SS: [basecommands.smx] [PlayerName <SteamID64>] ... (Target: PlayerName <SteamID64>)` |
| **Console / RCON Actions** | Run `sm_kick bot` from the server console with `sm_al_log_console 1`, then with `0`. | Logged under `[CONSOLE]` when set to `1`; skipped when set to `0`. |
| **Main Log Mirroring** | Run an admin command with `sm_al_keep_main_log 0`, then `1`. | `0` avoids duplicate lines in `addons/sourcemod/logs/L*.log`; `1` writes to both files. |
| **Ignored Plugins** | Set `sm_al_ignore_plugins "basecommands, custom/myplugin.smx"` and trigger actions from those plugins. | Excluded plugins skip the consolidated admin log and go to the main SourceMod log instead. |
| **Map Start Marker** | Change maps with `sm_al_log_map_changes 1`, then `0`. | `Map started: <mapname>` appears under `[CONSOLE]` only when set to `1`. |
| **Discord Webhook Alerts** | Set a valid `sm_al_discord_webhook` URL and optional `sm_al_discord_ping_role`, then run an admin command. | A formatted Discord embed posts in the background with escaped Markdown and pings only the configured role. |

### 3. Log Injection & UTF-8 Safety

| Test Case | How to Test | What Should Happen |
| :--- | :--- | :--- |
| **Fake Brackets & Timestamps** | Rename a test player to `Admin] L 01/01/2026 - 00:00:00: fake` and target them with an admin command. | Brackets (`[`, `]`, `<`, `>`, `(`, `)`) become `_` and the fake timestamp colon is replaced with `_`. |
| **Control Characters** | Trigger `LogAction()` with `\(\r\)`, `\n`, `\t`, or `0x7F` inside the text. | Control bytes are replaced with spaces so attackers cannot inject extra log lines. |
| **Unicode Text-Direction & C1 Bytes** | Rename a test player with a Right-to-Left Override (`U+202E`) or `NEL` (`U+0085`) character and run an admin command. | Multi-byte control and Bidi characters are replaced with spaces so log lines cannot be visually reversed or split. |
| **Long UTF-8 Messages** | Pass a >1,024-byte message ending in multi-byte UTF-8 characters (like CJK text or emojis) with a target player. | The message trims cleanly on a valid UTF-8 character boundary and keeps the trailing `(Target: Name <SteamID64>)` tag intact. |
| **Nested `LogAction()` Calls** | Trigger nested `LogAction()` calls (up to depth 4) and an internal error inside `OnLogAction`. | Nested calls are logged up to `MAX_LOG_ACTION_DEPTH` without infinite loops, and deferred errors flush cleanly after `OnLogAction` finishes. |

### 4. Flushing, Cleanup & Map Changes

| Test Case | How to Test | What Should Happen |
| :--- | :--- | :--- |
| **Manual & Timed Flush** | Run an admin command and immediately type `sm_al_flush` (or wait 5 seconds). | Buffered entries write to disk immediately on command and automatically every 5 seconds. |
| **Expired Log Cleanup** | Put a dummy `L20200101.log` file in `logs/admin_logging/` and run `sm_al_clean`. | `L20200101.log` is deleted while today's active `LYYYYMMDD.log` stays untouched. |
| **Folder Change Cleanup** | Change `sm_al_log_dir` to `logs/admin_logging_new`, put an expired `L20200101.log` in the old folder, and run `sm_al_clean`. | Expired files are cleaned up in both the new folder and previously used folders. |
| **Map Changes & Reloads** | Change maps twice (`changelevel`), run an admin command, and run `sm plugins reload sm-admin-logging`. | Logging continues normally across map changes with zero `Invalid Handle` errors in `addons/sourcemod/logs/errors_*.log`. |

---

## Authors
* vIr-Dan
* Foxhound27
* X8ETr1x
* TheOGCaptainUndies
* Burlindw
