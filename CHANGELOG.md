# Change Log

## v2.1.5 - 2026-12-31

### Fixed

- **Optional `ripext` Native Registration (`__ext_rip_SetNTVOptional`):** Marked all `JSONArray`, `JSONObject`, `HTTPRequest`, and `HTTPResponse` natives optional via `MarkNativeAsOptional()` in `rg_discord_webhook.inc` and guarded non-target `WriteAdminLog()` webhook dispatch with `sm_al_discord_enabled` and `Discord_IsExtensionAvailable()` so `sm-admin-logging.smx` loads cleanly without `rip.ext`.

## v2.1.4 - 2026-12-31

### Added

- **Explicit Discord Toggle (`sm_al_discord_enabled`):** Added `sm_al_discord_enabled` (default `0` = flat-file `LYYYYMMDD.log` mode only; `1` = send direct Discord webhook embeds via `ripext`).

### Fixed

- **Optional `ripext` Extension Loading:** Marked `rip.ext` as optional in `rg_discord_webhook.inc` (`#undef REQUIRE_EXTENSIONS`) so `sm-admin-logging.smx` loads cleanly in flat-file mode when `rip.ext` is not installed.

## v2.1.3 - 2026-12-31

### Fixed

- **Discord Webhook URL Validation:** Updated `rg_discord_webhook.inc` so valid `discord.com`, `ptb.discord.com`, `canary.discord.com`, and `discordapp.com` webhook endpoints are accepted instead of rejected by off-by-one host prefix lengths.
- **Disconnected Client Admin Check:** Guarded `RG_ClientCache.IsLoggableAdmin()` with `IsClientConnected()` in `rg_client_cache.inc` so mid-disconnect events never trigger disconnected-client native errors.

### Changed

- **Centralized Build & Linting Tooling:** Removed duplicate `scripts/lint_sourcepawn.py` and `scripts/validate_translations.py` copies in favor of the master `rg-repo-template` linter locally and `spcomp64 -E` + Doxygen in public CI.

## v2.1.2 - 2026-12-30

### Fixed

- **Mid-Disconnect Client Connection Guards:** Guarded client connection state checks during disconnect races in `Event_PlayerChangeName()` and `HandleLogAction()`.

## v2.1.1 - 2026-12-27

### Changed

- **Cleaner Validation & Translation Scripts:** Broke down `scripts/lint_sourcepawn.py` and `scripts/validate_translations.py` into smaller, single-purpose helper functions and standardized formatting to 120-character lines.
- **Repository Metadata:** Added `.rg-repo.toml` to define the public game-plugin profile for Bash, Python, and SourcePawn.

### Fixed

- **Off-Box Header Downloads:** Fixed a duplicate `raw.` subdomain prefix in `scripts/build.sh` so external SourceMod and `ripext` headers resolve and download cleanly on fresh builds.

### Security

- **Hardened GitHub Actions Workflows:** Moved GitHub repository, commit, and tag context variables out of inline shell scripts and into explicit environment variables across our compile and release workflows.

## v2.1.0 - 2026-12-21

### Added

- **Discord Webhook Alerts:** Send admin actions to Discord channels as formatted embeds (`sm_al_discord_webhook`, `sm_al_discord_color`, `sm_al_discord_ping_role`).
- **Standardized `rg_*` Shared Libraries:** Adopted Radioactive Gaming's shared `rg_client_cache.inc`, `rg_daily_logger.inc`, `rg_deferred_errors.inc`, `rg_discord_webhook.inc`, and `rg_utf8.inc` headers for daily log rotation (`LYYYYMMDD.log`), client SteamID64/name caching, deferred error queuing, Discord webhook delivery, and UTF-8 safety.
- **Automatic Build Downloads:** Updated `./scripts/build.sh` and GitHub Actions workflows to automatically fetch SourceMod 1.12, `rg-sourcemod-libraries`, and `ripext` headers when missing.
- **SourcePawn 1.12 Linting & Doxygen:** Enforced SourcePawn 1.12 syntax, strict semicolons (`--require-semicolons -O2 -E`), complete Doxygen documentation (`WARN_AS_ERROR = YES`), and Unix `LF` line endings across the repository.

### Changed

- **Cleaner State Separation:** Separated live webhook settings from plugin configuration state and queued internal validation warnings safely outside active log callbacks.
- **Map-End Timer Cleanup & Build Checks:** Added `OnMapEnd()` flush timer cleanup (`StopFlushTimer()`), prioritized local project headers, enabled full compiler optimization (`-O2`), and verified `.smx` binary headers before packaging.

### Fixed

- **Self-Targeted Commands:** Running admin commands on yourself (`@me`) now keeps `(Target: ...)` attribution in both daily logs and Discord embeds.
- **Disconnecting Player & Bot Details:** Actions logged while a player or bot is disconnecting now keep the target's cached name and `<SteamID64>` or `<BOT>` tag instead of `"Disconnected"` or `<UNKNOWN>`.
- **Safer Name Lookups:** Verified player name lookups succeed before updating cached names.
- **Build & Linter Fixes:** Fixed `.smx` magic header checks and multi-line block tracking in the SourcePawn linter.

### Security

- **Discord Webhook Origin Pinning & Mention Lockdown:** Restricted `sm_al_discord_webhook` strictly to official `https://discord.com` webhook URLs (`CWE-918` SSRF protection), validated 17–20 digit Snowflake IDs for `sm_al_discord_ping_role`, escaped Markdown characters in embeds, and locked down mentions so only the configured role can be pinged.
- **Unicode Log-Injection & Recursion Guards:** Neutralized Unicode C1 controls (`U+0080`–`U+009F`), line/paragraph separators (`U+2028`–`U+2029`), and Bidi overrides/isolates (`U+202A`–`U+202E`, `U+2066`–`U+2069`), marked `sm_al_discord_webhook` as `FCVAR_PROTECTED`, and suppressed deeply nested recursive `LogAction()` calls (`Plugin_Handled`) with deferred error reporting.

## v2.0.1 - 2026-12-09

### Changed

- **Cleaner Internal State Management:** Organized player tracking, file logging, and plugin settings into structured components with automatic cleanup on unload.
- **Standardized Config File Path:** Changed the auto-generated configuration file path to `cfg/sourcemod/plugin.sm-admin-logging.cfg` to match standard SourceMod plugin naming conventions.
- **Consistent Log Attribution Format:** Standardized every log entry to include clean `[Name <SteamID64>]` executor tags and `(Target: Name <SteamID64>)` target tags with automatic filtering of special characters.

### Security

- **Infinite Recursion Protection:** Prevented nested admin log events and deferred internal error messages from triggering infinite logging loops.
- **Safe UTF-8 Truncation & Timestamp Spoof Protection:** Ensured long log lines trim cleanly without breaking multi-byte characters or emojis, and neutralized fake timestamps embedded inside player names or messages.
- **Stronger Directory & Log Cleanup Guards:** Blocked Windows reserved device names (such as `CON` or `NUL`) in custom log paths, protected core SourceMod root `logs/` files from deletion, and tracked previous log directories so old files still expire after changing `sm_al_log_dir`.

### Fixed

- **Disk Write Failure Recovery:** Added automatic retry cooldowns and seamless fallback to the main SourceMod log whenever opening or writing to the custom daily log file fails.

## v2.0.0 - 2026-12-08

### Added

- **Consolidated Daily Log Files:** Combined all admin activity into single daily files (`LYYYYMMDD.log`) with automatic midnight rollover and Daylight Saving Time (DST) drift protection.
- **Automatic SteamID64 Enrichment:** Automatically appended executor (`[Name <SteamID64>]`) and target (`(Target: Name <SteamID64>)`) identifiers whenever they were missing from the original plugin's log message.
- **Console & RCON Logging Toggle (`sm_al_log_console`):** Added a setting to include or exclude server console and RCON actions (`[CONSOLE]`).
- **Map-Start Markers (`sm_al_log_map_changes`):** Added an option to record a `Map started: <map>` entry whenever a new map loads.
- **Admin Flag Filtering (`sm_al_min_flags`):** Added support for filtering logged actions by required admin flag letters.
- **Plugin Exclusion List (`sm_al_ignore_plugins`):** Added a fast denylist to exclude noisy utility plugins by filename or relative path.
- **Custom Log Subdirectory (`sm_al_log_dir`):** Added support for storing daily logs inside a custom folder under `addons/sourcemod/logs/` with automatic folder creation.
- **Automatic Log Rotation (`sm_al_max_days`):** Added automatic cleanup of expired `LYYYYMMDD.log` files (`0`–`365` days, default `30`) on startup, config change, and midnight rollover.
- **Manual Flush & Cleanup Commands (`sm_al_flush`, `sm_al_clean`):** Added root admin commands to flush buffered logs to disk or delete expired log files on demand.
- **Complete Code Documentation:** Added Doxygen docblocks and inline comments across all plugin headers, settings, and functions.

### Changed

- **Unified Daily Logs:** Replaced separate per-admin `logs/admin_<STEAMID3>.log` files with consolidated `logs/admin_logging/LYYYYMMDD.log` files.
- **Updated Configuration Filename:** Renamed the auto-generated config file from `cfg/sourcemod/admin_logging.cfg` to `cfg/sourcemod/sm-admin-logging.cfg`.
- **Buffered File Writing:** Replaced opening and closing the log file on every action with a persistent file handle flushed every 5 seconds to reduce disk overhead.
- **Faster Setting & Name Lookups:** Cached ConVar settings, plugin filenames, and player names in memory to minimize repeated engine lookups during gameplay.
- **Version ConVar Flags:** Updated `sm_al_version` to use `FCVAR_NOTIFY | FCVAR_DONTRECORD` so it appears in server queries without being saved into config files.
- **Author Credits:** Added `Burlindw` to the plugin authors list.

### Security

- **Log Injection Prevention:** Stripped newline, carriage return, and escape control characters from player names and command arguments so crafted names cannot forge fake log lines.
- **Directory Traversal Protection:** Locked `sm_al_log_dir` strictly inside `addons/sourcemod/logs/` and blocked `..` parent traversal and invalid folder characters.
- **Verified SteamID Priority:** Prioritized Steam-validated IDs over unverified ticket IDs and upgraded cached IDs once a player finishes entering the server.
- **Fail-Closed Flag Validation:** Configured `sm_al_min_flags` to require root (`z`) access if an invalid flag letter is entered so typos never silently disable logging.

### Fixed

- **Larger Text Buffers:** Expanded name (`128` bytes) and log line (`2048` bytes) buffers so long UTF-8 player names and multi-target commands are not cut off.
- **Kick & Ban Target Attribution:** Preserved cached target names and SteamIDs across disconnects until the slot is reused so kick and ban logs retain full target details.
- **Accurate Player Name Caching:** Prevented caching blank or `"unconnected"` placeholder names before a player finishes loading, updating names on spawn and name changes.
- **Safe Log Retention Sweeps:** Protected today's active log file and strictly matched 13-character `LYYYYMMDD.log` filenames during cleanup so unrelated SourceMod logs are never deleted.
- **Main Log Fallback:** Automatically passed entries through to the standard SourceMod log if writing to the custom log file fails so audit records are never lost.
- **Late-Load Player Caching:** Cached SteamIDs and names for already-connected players when the plugin is loaded mid-match.

## v1.1.2 - 2026-09-05

### Added

- **Main Log Mirroring Option:** Added a ConVar to optionally duplicate admin log entries to the standard SourceMod log.
- **Automatic Config Generation:** Added `AutoExecConfig` support so the plugin generates its configuration file automatically.

### Changed

- **SteamID3 Format:** Updated logged player identifiers from SteamID2 to SteamID3 format.

### Fixed

- **Code Formatting & Connection Checks:** Cleaned up code formatting and streamlined client connection status checks.

## v1.1.1 - 2026-01-29

### Changed

- **Build Automation Naming & Formatting:** Renamed the plugin source file to match build automation standards and cleaned up formatting.

## v1.1.0 - 2019-12-15

### Changed

**Modern SourcePawn Syntax:** Migrated the codebase to modern transitional SourcePawn declarations (contributed by Foxhound27).

## v1.0.0 - 2007-09-04

### Added

- **Initial Release:** First public release of Admin Logging for SourceMod (written by Bailopan and released by TSCDan, requiring SourceMod r1385+ and logging per-admin `admin_STEAMID.log` files).
