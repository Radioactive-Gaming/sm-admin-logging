# Change Log

## v2.0.1 - 2026-12-09

### Changed

- Consolidated plugin globals into encapsulated `Player`, `Logger`, and `PluginState` `enum struct` types with explicit state ownership and cleanup.
- Updated `AutoExecConfig` target to `cfg/sourcemod/plugin.sm-admin-logging.cfg` to match SourceMod plugin configuration naming conventions.
- Standardized canonical `[Name <SteamID64>]` and `(Target: Name <SteamID64>)` attribution formatting with single-pass delimiter and control-character sanitization.

### Security

- Added bounded `OnLogAction` re-entrancy protection (`MAX_LOG_ACTION_DEPTH`) and deferred error queueing (`ReportLogErrorSafe` / `FlushDeferredErrors`) to prevent recursive `LogError()` loops.
- Added multi-byte UTF-8 boundary preservation (`TrimIncompleteUtf8`) on buffer truncation and mid-line timestamp neutralization in `WriteLogLine`.
- Added Windows reserved device name checks (`IsWindowsReservedName`), root `logs/` directory protection (`IsProtectedRootLogsDir`), and prior log directory retention tracking (`prevLogDirs`).

### Fixed

- Added rate-limited file open/write retry backoff and automatic fallback to the main SourceMod log when custom log writes fail.

## v2.0.0 - 2026-12-08

### Added

- Consolidated daily log files (`LYYYYMMDD.log`) with automatic midnight rollover and Daylight Saving Time (DST) drift protection.
- Automatic `SteamID64` enrichment for executors (`[Name <SteamID64>]`) and targets (`(Target: Name <SteamID64>)`) when absent from the original log message.
- `sm_al_log_console` CVar to toggle logging of server console and RCON actions (`[CONSOLE]`).
- `sm_al_log_map_changes` CVar to log map-start markers (`Map started: <map>`) on `OnMapStart`.
- `sm_al_min_flags` CVar to filter logged actions by required admin flag letters.
- `sm_al_ignore_plugins` CVar backed by an O(1) `StringMap` denylist to exclude noisy plugins by filename or basename.
- `sm_al_log_dir` CVar to configure a custom subdirectory under `addons/sourcemod/logs/` with recursive directory creation.
- `sm_al_max_days` CVar to automatically delete expired `LYYYYMMDD.log` files (`0`–`365` days, default `30`) on boot, config change, and midnight rollover.
- `sm_al_flush` and `sm_al_clean` (`ADMFLAG_ROOT`) admin commands for on-demand log flushing and expired log file cleanup.
- JavaDoc C-style docblocks and inline annotations across all file headers, ConVars, globals, and functions.

### Changed

- Replaced per-admin `logs/admin_<STEAMID3>.log` files with consolidated `logs/admin_logging/LYYYYMMDD.log` files.
- Renamed auto-generated configuration file from `cfg/sourcemod/admin_logging.cfg` to `cfg/sourcemod/sm-admin-logging.cfg`.
- Replaced per-action `LogToFileEx` calls with a persistent `File` handle flushed every 5 seconds via `Timer_FlushAdminLog` (with automatic `LogToFileEx` fallback).
- Added two-tier plugin tag caching (`g_hLastPluginSource` fast-path and `g_smPluginNames` `StringMap`) with automatic eviction in `OnNotifyPluginUnloaded`.
- Cached all ConVar values via `AddChangeHook` and reused cached client names to avoid redundant native calls.
- Optimized hot-path string operations using a fixed `24`-byte timestamp offset in `WriteLogLine`, O(1) character checks in `CacheClientAuth`, and in-place `STEAM_0:` / `STEAM_1:` universe digit swapping in `MessageHasClientAuth`.
- Changed `sm_al_version` CVar flags from `FCVAR_SPONLY | FCVAR_REPLICATED` to `FCVAR_NOTIFY | FCVAR_DONTRECORD`.
- Added `Burlindw` to plugin authors.

### Security

- Sanitized `\n`, `\r`, and `\x1b` control characters in `WriteLogLine` to prevent log injection and spoofing via player names or command reasons.
- Confined `sm_al_log_dir` strictly under `addons/sourcemod/logs/` and blocked `..` path traversal, Windows-illegal folder characters (`:`, `*`, `?`, `"`, `<`, `>`, `|`), and segment array overflow.
- Updated `CacheClientAuth` to prefer Steam-validated IDs (`validate = true`) over unvalidated IDs and upgrade early unvalidated IDs upon `OnClientPutInServer`.
- Configured `UpdateMinFlags` to fail closed to `ADMFLAG_ROOT` (`z`) if non-empty input contains no valid admin flag letters.

### Fixed

- Expanded name (`128` bytes), prefix (`160` bytes), and line (`2048` bytes) buffers to prevent truncating long Team Fortress 2 UTF-8 player names and multi-target commands.
- Preserved cached target names and SteamIDs across disconnect until slot reuse (`OnClientConnected`) so target metadata persists on kick and ban logs.
- Prevented caching empty or `"unconnected"` placeholder names prior to TF2 `userinfo` replication, refreshing names in `OnClientPutInServer` and `player_changename`.
- Protected the active daily log file (`g_sAdminLogPath`) and validated strict 13-character `LYYYYMMDD.log` filenames during retention cleanup so other SourceMod log files are never touched.
- Added fallback to `Plugin_Continue` in `OnLogAction` when custom file writing fails so audit entries are never silently dropped.
- Added late-load SteamID and name caching in `OnPluginStart` for already-connected players.

## v1.1.2 - 2026-09-05

### Added

- A CVar for an option to duplicate plugin logging to the main log file.
- AutoExecConfig creation.
- Logic to dictate plugin status based on the above CVar.

### Changed

- Changed SteamID from version 2 to version 3 in the logs.

### Fixed

- Formatting.
- A logic inefficiency for checking the connection status of a client.

## v1.1.1 - 2026-01-29

### Changed

- File name to match new automation.

## v1.1.1 - 2026-01-29

### Changed

- Formatting updates.

## v1.1.0 - 2019-12-15

### Changed

- Updated to new declarations syntax.

## v1.0.0 - 2007-09-04

- Initial release.
