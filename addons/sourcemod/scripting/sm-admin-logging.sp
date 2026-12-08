/**
 * Admin Logging
 *
 * Intercepts SourceMod admin actions (OnLogAction) and writes them to a
 * consolidated daily log file (LYYYYMMDD.log), with optional console/RCON
 * logging, flag filtering, custom log subdirectories, and automated log rotation.
 *
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define MAX_STEAMID2_LENGTH     24
#define MAX_STEAMID3_LENGTH     24
#define MAX_STEAMID64_LENGTH    18
#define PLUGIN_AUTHORS          "vIr-Dan, Foxhound27, X8ETr1x, Burlindw, TheOGCaptainUndies"
#define PLUGIN_DESCRIPTION      "Logs admin commands and actions to a consolidated daily file."
#define PLUGIN_NAME             "Admin logging"
#define PLUGIN_URL              "https://github.com/Radioactive-Gaming/sm-admin-logging"
#define PLUGIN_VERSION          "2.0.0"

/* ============================================================================
 * ConVars
 * ============================================================================ */

ConVar g_cvIgnorePlugins; /**< Comma-separated plugin filenames excluded from admin logging. */
ConVar g_cvKeepMainLog;   /**< Whether to mirror admin actions to the main SourceMod log. */
ConVar g_cvLogConsole;    /**< Whether to include console and RCON actions in the admin log. */
ConVar g_cvLogDir;        /**< Target directory relative to addons/sourcemod/ for log files. */
ConVar g_cvLogMapChanges; /**< Whether to log a map-start marker whenever a map loads. */
ConVar g_cvMaxLogDays;    /**< Maximum retention age in days for daily admin log files. */
ConVar g_cvMinFlags;      /**< Minimum admin flag letters required to log a player's actions. */

/* ============================================================================
 * Globals
 * ============================================================================ */

bool g_bConfigsExecuted; /**< True once initial cfg/sourcemod/ config execution completes. */
bool g_bKeepMainLog;     /**< Cached boolean state of sm_al_keep_main_log. */
bool g_bLogConsole;      /**< Cached boolean state of sm_al_log_console. */
bool g_bLogDirty;        /**< True when buffered writes are pending disk flush. */
bool g_bLogMapChanges;   /**< Cached boolean state of sm_al_log_map_changes. */

char g_sAdminLogPath[PLATFORM_MAX_PATH];                        /**< Full resolved path to the active daily log file. */
char g_sClientAuth2[MAXPLAYERS + 1][MAX_STEAMID2_LENGTH];       /**< Cached SteamID2 string per client slot. */
char g_sClientAuth3[MAXPLAYERS + 1][MAX_STEAMID3_LENGTH];       /**< Cached SteamID3 string per client slot. */
char g_sClientAuth64[MAXPLAYERS + 1][MAX_STEAMID64_LENGTH];     /**< Cached 64-bit SteamID string per client slot. */
char g_sClientName[MAXPLAYERS + 1][MAX_NAME_LENGTH];            /**< Cached display name per client slot. */
char g_sCurrentDate[16];                                        /**< Active calendar date formatted as YYYYMMDD. */
char g_sLastPluginTag[PLATFORM_MAX_PATH];                       /**< Cached filename tag for g_hLastPluginSource. */
char g_sLogDir[PLATFORM_MAX_PATH];                              /**< Sanitized log directory relative to addons/sourcemod/. */
char g_sPrevLogDir[PLATFORM_MAX_PATH];                          /**< Previous log directory preserved for retention cleanup. */

File g_hAdminLogFile; /**< Persistent file handle for the active daily admin log. */

Handle g_hFlushTimer;       /**< Repeating timer handle that flushes buffered log writes. */
Handle g_hLastPluginSource; /**< Handle of the most recently resolved plugin source. */

int g_iMaxLogDays;   /**< Cached integer value of sm_al_max_days. */
int g_iMinFlags;     /**< Parsed admin flag bitmask from sm_al_min_flags. */
int g_iNextMidnight; /**< Unix timestamp of the next scheduled date rollover check. */
int g_iSmRootLen;    /**< Character length of the resolved addons/sourcemod/ root path. */

StringMap g_smIgnoredPlugins; /**< Set of lowercased plugin filenames excluded via sm_al_ignore_plugins. */
StringMap g_smPluginNames; /**< Cache mapping plugin handle hex strings to filenames. */

/* ============================================================================
 * Plugin Metadata
 * ============================================================================ */

public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHORS,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

/* ============================================================================
 * Global Forwards
 * ============================================================================ */

/**
 * Called when the plugin is fully initialized and all known external plugins
 * are loaded. Registers ConVars, hooks change events, initializes paths, and
 * caches SteamIDs for any already-connected clients.
 */
public void OnPluginStart()
{
    CreateConVar(
        "sm_al_version",
        PLUGIN_VERSION,
        "The version of 'admin logging' running.",
        FCVAR_NOTIFY | FCVAR_DONTRECORD
    );

    g_cvIgnorePlugins = CreateConVar(
        "sm_al_ignore_plugins",
        "",
        "Comma-separated list of plugin filenames to exclude from admin logging (e.g. 'afk_manager.smx,mapchooser.smx').",
        FCVAR_NONE
    );

    g_cvKeepMainLog = CreateConVar(
        "sm_al_keep_main_log",
        "0",
        "Whether to also log admin actions to the main SourceMod log (1 = Yes, 0 = No).",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvMaxLogDays = CreateConVar(
        "sm_al_max_days",
        "30",
        "Delete admin log files older than this many days on boot and midnight rollover (0 = Disable).",
        FCVAR_NONE,
        true,
        0.0,
        true,
        365.0
    );

    g_cvLogMapChanges = CreateConVar(
        "sm_al_log_map_changes",
        "1",
        "Whether to log a map-start marker when a map loads (1 = Yes, 0 = No).",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvLogConsole = CreateConVar(
        "sm_al_log_console",
        "1",
        "Whether to also log console/RCON actions into the consolidated admin log file (1 = Yes, 0 = No).",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvLogDir = CreateConVar(
        "sm_al_log_dir",
        "logs/admin_logging",
        "Directory relative to addons/sourcemod/ where admin log files are stored.",
        FCVAR_NONE
    );

    g_cvMinFlags = CreateConVar(
        "sm_al_min_flags",
        "",
        "Admin flag letters required to log a player's actions (e.g. 'b' or 'bc'; empty = any admin entry or any flag).",
        FCVAR_NONE
    );

    /* Initialize cached ConVar values and directory paths */
    char smRoot[PLATFORM_MAX_PATH];
    g_iSmRootLen    = BuildPath(Path_SM, smRoot, sizeof(smRoot), "");
    g_bKeepMainLog  = g_cvKeepMainLog.BoolValue;
    g_bLogConsole   = g_cvLogConsole.BoolValue;
    g_bLogMapChanges = g_cvLogMapChanges.BoolValue;
    g_iMaxLogDays   = g_cvMaxLogDays.IntValue;
    g_smIgnoredPlugins = new StringMap();
    g_smPluginNames = new StringMap();

    UpdateIgnoredPlugins();
    UpdateMinFlags();
    UpdateLogDirectory();

    /* Hook live ConVar changes */
    g_cvIgnorePlugins.AddChangeHook(OnConVarChanged);
    g_cvKeepMainLog.AddChangeHook(OnConVarChanged);
    g_cvLogConsole.AddChangeHook(OnConVarChanged);
    g_cvLogDir.AddChangeHook(OnConVarChanged);
    g_cvLogMapChanges.AddChangeHook(OnConVarChanged);
    g_cvMaxLogDays.AddChangeHook(OnConVarChanged);
    g_cvMinFlags.AddChangeHook(OnConVarChanged);

    /* Hook name changes to keep cached client names accurate */
    HookEvent("player_changename", Event_PlayerChangeName, EventHookMode_Post);

    RegAdminCmd(
        "sm_al_flush",
        Command_FlushAdminLog,
        ADMFLAG_ROOT,
        "Flushes any buffered admin log entries to disk immediately."
    );

    RegAdminCmd(
        "sm_al_clean",
        Command_CleanAdminLogs,
        ADMFLAG_ROOT,
        "Deletes expired LYYYYMMDD.log files older than sm_al_max_days immediately."
    );

    AutoExecConfig(true, "sm-admin-logging");
    UpdateDateAndPaths();

    /* Cache SteamIDs for any players already connected on late-load */
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i) && !IsFakeClient(i) && IsClientAuthorized(i))
        {
            CacheClientAuth(i);
        }
    }
}

/**
 * Called when the map has loaded and all plugin configuration files have
 * been executed. Performs initial expired log cleanup and starts the flush timer.
 */
public void OnConfigsExecuted()
{
    /* Defer initial log cleanup until cfg/sourcemod/sm-admin-logging.cfg has loaded
     * so custom sm_al_max_days and sm_al_log_dir settings are respected on boot. */
    if (!g_bConfigsExecuted)
    {
        g_bConfigsExecuted = true;

        int now = GetTime();
        CleanOldLogsInDir(g_sLogDir, now);

        if (g_sPrevLogDir[0] != '\0' && !StrEqual(g_sPrevLogDir, g_sLogDir))
        {
            CleanOldLogsInDir(g_sPrevLogDir, now);
        }
    }

    if (g_hFlushTimer == null)
    {
        g_hFlushTimer = CreateTimer(5.0, Timer_FlushAdminLog, _, TIMER_REPEAT);
    }
}

/**
 * Called when the map starts. Checks whether the calendar date has rolled
 * past midnight, updates the active log file path if needed, and optionally
 * logs a map-start marker.
 */
public void OnMapStart()
{
    if (GetTime() >= g_iNextMidnight)
    {
        UpdateDateAndPaths();
    }

    if (g_bLogMapChanges)
    {
        char mapName[PLATFORM_MAX_PATH];
        GetCurrentMap(mapName, sizeof(mapName));

        char logtag[PLATFORM_MAX_PATH];
        ResolvePluginTag(GetMyHandle(), Identity_Plugin, logtag, sizeof(logtag));

        WriteLogLine("[%s] Map started: %s", logtag, mapName);
    }
}

/**
 * Called when a client first connects to the server. Clears any stale cached
 * SteamIDs and display name left behind by the previous occupant of the slot.
 *
 * @param client    Client index.
 */
public void OnClientConnected(int client)
{
    ClearClientAuth(client);
}

/**
 * Called when a client receives a SteamID. Clears any stale cached data for
 * the slot and stores the newly authorized client's SteamIDs.
 *
 * @param client    Client index.
 * @param auth      Client Steam2/Steam3 authentication string.
 */
public void OnClientAuthorized(int client, const char[] auth)
{
    ClearClientAuth(client);
    CacheClientAuth(client);
}

/**
 * Called when a client enters the game. Refreshes their cached display name
 * once userinfo replication is complete and upgrades their cached SteamIDs to
 * Steam-validated IDs if available.
 *
 * @param client    Client index.
 */
public void OnClientPutInServer(int client)
{
    if (!IsFakeClient(client))
    {
        GetClientName(client, g_sClientName[client], sizeof(g_sClientName[]));
        CacheClientAuth(client);
    }
}

/**
 * Called when any plugin is unloaded. Evicts the unloaded plugin's cached
 * filename from g_smPluginNames and fast-path cache to prevent Handle reuse.
 *
 * @param plugin    Handle of the unloaded plugin.
 */
public void OnNotifyPluginUnloaded(Handle plugin)
{
    if (plugin == g_hLastPluginSource)
    {
        g_hLastPluginSource = null;
        g_sLastPluginTag[0] = '\0';
    }

    if (g_smPluginNames != null)
    {
        char key[16];
        FormatEx(key, sizeof(key), "%08x", view_as<int>(plugin));
        g_smPluginNames.Remove(key);
    }
}

/**
 * Called when the plugin is about to be unloaded. Stops the periodic flush
 * timer, flushes and closes the open log file, and frees the plugin name cache.
 */
public void OnPluginEnd()
{
    delete g_hFlushTimer;
    CloseAdminLogFile();
    g_hLastPluginSource = null;
    delete g_smPluginNames;
    delete g_smIgnoredPlugins;
}

/* ============================================================================
 * ConVar Change Callbacks & Parsers
 * ============================================================================ */

/**
 * Callback invoked whenever one of the plugin's monitored ConVars changes.
 *
 * @param convar    Handle to the ConVar that changed.
 * @param oldValue  Previous value string before the change.
 * @param newValue  New value string after the change.
 */
public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (convar == g_cvKeepMainLog)
    {
        g_bKeepMainLog = convar.BoolValue;
    }
    else if (convar == g_cvMaxLogDays)
    {
        int prevDays  = g_iMaxLogDays;
        g_iMaxLogDays = convar.IntValue;

        if (g_bConfigsExecuted && g_iMaxLogDays > 0 && (prevDays <= 0 || g_iMaxLogDays < prevDays))
        {
            int now = GetTime();
            CleanOldLogsInDir(g_sLogDir, now);

            if (g_sPrevLogDir[0] != '\0' && !StrEqual(g_sPrevLogDir, g_sLogDir))
            {
                CleanOldLogsInDir(g_sPrevLogDir, now);
            }
        }
    }
    else if (convar == g_cvLogConsole)
    {
        g_bLogConsole = convar.BoolValue;
    }
    else if (convar == g_cvMinFlags)
    {
        UpdateMinFlags();
    }
    else if (convar == g_cvLogDir)
    {
        /* Preserve the initial directory across pre-config overrides so retention
         * cleanup still purges expired files from the previous folder. */
        if (g_sLogDir[0] != '\0' && (g_bConfigsExecuted || g_sPrevLogDir[0] == '\0'))
        {
            strcopy(g_sPrevLogDir, sizeof(g_sPrevLogDir), g_sLogDir);
        }

        UpdateLogDirectory();
        RebuildAdminLogPath();

        if (g_bConfigsExecuted && g_sPrevLogDir[0] != '\0' && !StrEqual(g_sPrevLogDir, g_sLogDir))
        {
            CleanOldLogsInDir(g_sPrevLogDir, GetTime());
        }
    }
    else if (convar == g_cvLogMapChanges)
    {
        g_bLogMapChanges = convar.BoolValue;
    }
    else if (convar == g_cvIgnorePlugins)
    {
        UpdateIgnoredPlugins();
    }
}

/**
 * Parses sm_al_min_flags into a SourceMod admin flag bitmask.
 * Logs errors if invalid flag characters are encountered and fails closed to
 * ADMFLAG_ROOT if non-empty input yields no valid flag letters.
 */
void UpdateMinFlags()
{
    char flagStr[32];
    g_cvMinFlags.GetString(flagStr, sizeof(flagStr));
    TrimString(flagStr);

    if (flagStr[0] == '\0')
    {
        g_iMinFlags = 0;
        return;
    }

    int parsedFlags = 0;
    for (int i = 0; flagStr[i] != '\0'; i++)
    {
        AdminFlag flag;
        if (!FindFlagByChar(flagStr[i], flag))
        {
            LogError("Invalid admin flag character '%c' in sm_al_min_flags ('%s'). Ignoring invalid characters.", flagStr[i], flagStr);
            continue;
        }
        parsedFlags |= FlagToBit(flag);
    }

    if (parsedFlags == 0)
    {
        LogError("No valid admin flag letters found in sm_al_min_flags ('%s'). Falling back to requiring root ('z') flag.", flagStr);
        parsedFlags = ADMFLAG_ROOT;
    }

    g_iMinFlags = parsedFlags;
}

/**
 * Parses sm_al_ignore_plugins into g_smIgnoredPlugins as lowercased keys for
 * fast O(1) plugin exclusion lookups.
 */
void UpdateIgnoredPlugins()
{
    if (g_smIgnoredPlugins == null)
    {
        return;
    }

    g_smIgnoredPlugins.Clear();

    char rawList[512];
    g_cvIgnorePlugins.GetString(rawList, sizeof(rawList));
    TrimString(rawList);

    if (rawList[0] == '\0')
    {
        return;
    }

    char entries[32][PLATFORM_MAX_PATH];
    int count = ExplodeString(rawList, ",", entries, sizeof(entries), sizeof(entries[]));

    for (int i = 0; i < count; i++)
    {
        TrimString(entries[i]);
        if (entries[i][0] == '\0')
        {
            continue;
        }

        /* Normalize path separators and lowercase for case-insensitive matching */
        ReplaceString(entries[i], sizeof(entries[]), "\\", "/");
        for (int c = 0; entries[i][c] != '\0'; c++)
        {
            entries[i][c] = CharToLower(entries[i][c]);
        }

        g_smIgnoredPlugins.SetValue(entries[i], 1);
    }
}

/**
 * Checks whether a resolved plugin filename tag is listed in sm_al_ignore_plugins.
 *
 * @param logtag    Resolved plugin filename (e.g. "afk_manager.smx" or "subdir/plugin.smx").
 * @return          True if the plugin is ignored, false otherwise.
 */
bool IsPluginIgnored(const char[] logtag)
{
    if (g_smIgnoredPlugins == null || g_smIgnoredPlugins.Size == 0)
    {
        return false;
    }

    char normalized[PLATFORM_MAX_PATH];
    strcopy(normalized, sizeof(normalized), logtag);
    ReplaceString(normalized, sizeof(normalized), "\\", "/");

    for (int i = 0; normalized[i] != '\0'; i++)
    {
        normalized[i] = CharToLower(normalized[i]);
    }

    int dummy;
    if (g_smIgnoredPlugins.GetValue(normalized, dummy))
    {
        return true;
    }

    /* Also match by basename if the plugin lives inside a subfolder (e.g. disabled/ or custom/) */
    int slashPos = FindCharInString(normalized, '/', true);
    if (slashPos != -1 && normalized[slashPos + 1] != '\0')
    {
        return g_smIgnoredPlugins.GetValue(normalized[slashPos + 1], dummy);
    }

    return false;
}

/**
 * Event callback invoked when a player changes their in-game name.
 * Updates the cached display name for the client slot.
 *
 * @param event         Handle to the player_changename event.
 * @param name          Event name string.
 * @param dontBroadcast True if the event was not broadcast to clients.
 */
public void Event_PlayerChangeName(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));

    if (client > 0 && client <= MaxClients && !IsFakeClient(client))
    {
        event.GetString("newname", g_sClientName[client], sizeof(g_sClientName[]));
    }
}

/* ============================================================================
 * Admin Commands
 * ============================================================================ */

/**
 * Admin command callback for sm_al_flush. Immediately flushes buffered writes
 * in g_hAdminLogFile to disk.
 *
 * @param client    Client index executing the command (0 for server console).
 * @param args      Number of command arguments.
 * @return          Plugin_Handled.
 */
public Action Command_FlushAdminLog(int client, int args)
{
    if (g_hAdminLogFile == null)
    {
        ReplyToCommand(client, "[Admin Logging] No active log file handle is currently open (path: %s).", g_sAdminLogPath);
        return Plugin_Handled;
    }

    if (g_bLogDirty)
    {
        g_hAdminLogFile.Flush();
        g_bLogDirty = false;
        ReplyToCommand(client, "[Admin Logging] Flushed buffered admin log entries to '%s'.", g_sAdminLogPath);
    }
    else
    {
        ReplyToCommand(client, "[Admin Logging] Admin log '%s' is already up to date.", g_sAdminLogPath);
    }

    return Plugin_Handled;
}

/**
 * Admin command callback for sm_al_clean. Immediately deletes expired
 * LYYYYMMDD.log files older than sm_al_max_days.
 *
 * @param client    Client index executing the command (0 for server console).
 * @param args      Number of command arguments.
 * @return          Plugin_Handled.
 */
public Action Command_CleanAdminLogs(int client, int args)
{
    if (g_iMaxLogDays <= 0)
    {
        ReplyToCommand(client, "[Admin Logging] Log retention cleanup is disabled (sm_al_max_days = 0).");
        return Plugin_Handled;
    }

    int now = GetTime();
    int deleted = CleanOldLogsInDir(g_sLogDir, now);

    if (g_sPrevLogDir[0] != '\0' && !StrEqual(g_sPrevLogDir, g_sLogDir))
    {
        deleted += CleanOldLogsInDir(g_sPrevLogDir, now);
    }

    ReplyToCommand(client, "[Admin Logging] Cleanup complete: deleted %d expired log file(s) older than %d day(s).", deleted, g_iMaxLogDays);
    return Plugin_Handled;
}

/* ============================================================================
 * SteamID64 & Admin Eligibility Helpers
 * ============================================================================ */

/**
 * Caches a client's SteamID64, SteamID3, SteamID2, and display name.
 * Prefers Steam-validated IDs (validate = true) and overwrites earlier
 * unvalidated IDs once Steam ticket verification completes.
 *
 * @param client    Client index.
 * @return          True if a valid SteamID64 is cached, false otherwise.
 */
bool CacheClientAuth(int client)
{
    if (IsFakeClient(client))
    {
        return false;
    }

    if (g_sClientName[client][0] == '\0' && IsClientConnected(client))
    {
        char name[MAX_NAME_LENGTH];
        GetClientName(client, name, sizeof(name));

        if (name[0] != '\0' && !StrEqual(name, "unconnected"))
        {
            strcopy(g_sClientName[client], sizeof(g_sClientName[]), name);
        }
    }

    /* Prefer Steam-validated ID; fall back to unvalidated only if not yet verified */
    bool validated = GetClientAuthId(client, AuthId_SteamID64, g_sClientAuth64[client], sizeof(g_sClientAuth64[]), true);
    if (!validated)
    {
        if (g_sClientAuth64[client][0] != '\0')
        {
            return true;
        }

        if (!GetClientAuthId(client, AuthId_SteamID64, g_sClientAuth64[client], sizeof(g_sClientAuth64[]), false))
        {
            return false;
        }
    }

    GetClientAuthId(client, AuthId_Steam3, g_sClientAuth3[client], sizeof(g_sClientAuth3[]), validated);

    char auth2[MAX_STEAMID2_LENGTH];
    if (GetClientAuthId(client, AuthId_Steam2, auth2, sizeof(auth2), validated)
        && strncmp(auth2, "STEAM_", 6) == 0
        && auth2[8] != '\0')
    {
        strcopy(g_sClientAuth2[client], sizeof(g_sClientAuth2[]), auth2);
    }

    return true;
}

/**
 * Checks whether any cached SteamID format (SteamID64, SteamID3, or SteamID2)
 * for the given client already appears inside the log message.
 *
 * @param client    Client index.
 * @param message   Formatted log message.
 * @return          True if any SteamID format for the client is present.
 */
bool MessageHasClientAuth(int client, const char[] message)
{
    if (g_sClientAuth64[client][0] != '\0' && StrContains(message, g_sClientAuth64[client]) != -1)
    {
        return true;
    }

    if (g_sClientAuth3[client][0] != '\0' && StrContains(message, g_sClientAuth3[client]) != -1)
    {
        return true;
    }

    if (g_sClientAuth2[client][0] != '\0')
    {
        if (StrContains(message, g_sClientAuth2[client]) != -1)
        {
            return true;
        }

        /* Temporarily flip universe digit (STEAM_0: <-> STEAM_1:) in place to avoid stack copy */
        char origDigit = g_sClientAuth2[client][6];
        g_sClientAuth2[client][6] = (origDigit == '0') ? '1' : '0';
        bool foundAlt = (StrContains(message, g_sClientAuth2[client]) != -1);
        g_sClientAuth2[client][6] = origDigit;

        if (foundAlt)
        {
            return true;
        }
    }

    return false;
}

/**
 * Clears all cached SteamID strings and display name for a client slot.
 *
 * @param client    Client index.
 */
void ClearClientAuth(int client)
{
    g_sClientAuth64[client][0] = '\0';
    g_sClientAuth3[client][0]  = '\0';
    g_sClientAuth2[client][0]  = '\0';
    g_sClientName[client][0]   = '\0';
}

/**
 * Checks whether a client qualifies for admin action logging based on
 * sm_al_min_flags (if set) or SourceMod admin/flag assignment.
 *
 * @param client    Client index.
 * @return          True if the client's actions should be logged.
 */
bool IsClientLoggableAdmin(int client)
{
    int flags = GetUserFlagBits(client);

    if (g_iMinFlags != 0)
    {
        return ((flags & ADMFLAG_ROOT) != 0 || (flags & g_iMinFlags) == g_iMinFlags);
    }

    return (GetUserAdmin(client) != INVALID_ADMIN_ID || flags != 0);
}

/* ============================================================================
 * Directory Sanitization, Date Rollover & Log Rotation
 * ============================================================================ */

/**
 * Checks a path segment for characters disallowed in Windows folder names.
 *
 * @param segment   Single directory segment name.
 * @return          True if an invalid character is present.
 */
bool HasInvalidFolderChars(const char[] segment)
{
    for (int i = 0; segment[i] != '\0'; i++)
    {
        switch (segment[i])
        {
            case ':', '*', '?', '"', '<', '>', '|':
            {
                return true;
            }
        }
    }

    return false;
}

/**
 * Sanitizes sm_al_log_dir by stripping empty/dot segments, blocking '..' path
 * traversal and illegal folder characters, confining paths to 'logs/', and
 * ensuring the directory exists.
 */
void UpdateLogDirectory()
{
    char rawDir[PLATFORM_MAX_PATH];
    g_cvLogDir.GetString(rawDir, sizeof(rawDir));
    TrimString(rawDir);

    ReplaceString(rawDir, sizeof(rawDir), "\\", "/");

    char segments[16][64];
    int count = ExplodeString(rawDir, "/", segments, sizeof(segments), sizeof(segments[]));

    char cleanDir[PLATFORM_MAX_PATH];
    int outLen = 0;

    if (count < sizeof(segments))
    {
        for (int i = 0; i < count; i++)
        {
            TrimString(segments[i]);
            if (segments[i][0] == '\0' || StrEqual(segments[i], "."))
            {
                continue;
            }

            if (StrContains(segments[i], "..") != -1 || HasInvalidFolderChars(segments[i]))
            {
                cleanDir[0] = '\0';
                break;
            }

            if (outLen > 0 && outLen < sizeof(cleanDir) - 1)
            {
                cleanDir[outLen++] = '/';
            }

            outLen += strcopy(cleanDir[outLen], sizeof(cleanDir) - outLen, segments[i]);
        }
    }

    /* Confine custom log directories strictly under addons/sourcemod/logs/ */
    if (cleanDir[0] == '\0' || (!StrEqual(cleanDir, "logs") && strncmp(cleanDir, "logs/", 5) != 0))
    {
        if (cleanDir[0] != '\0')
        {
            LogError("Invalid sm_al_log_dir '%s' (must remain inside 'logs/'). Falling back to 'logs/admin_logging'.", cleanDir);
        }

        strcopy(g_sLogDir, sizeof(g_sLogDir), "logs/admin_logging");
    }
    else
    {
        strcopy(g_sLogDir, sizeof(g_sLogDir), cleanDir);
    }

    if (!EnsureLogDirectory(g_sLogDir))
    {
        LogError("Failed to create or verify log directory '%s' (check OS write permissions). Falling back to 'logs'.", g_sLogDir);
        strcopy(g_sLogDir, sizeof(g_sLogDir), "logs");
        EnsureLogDirectory(g_sLogDir);
    }
}

/**
 * Recursively creates a directory path relative to addons/sourcemod/.
 *
 * @param relDir    Normalized relative directory path.
 * @return          True if the directory exists or was created successfully.
 */
bool EnsureLogDirectory(const char[] relDir)
{
    char fullPath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, fullPath, sizeof(fullPath), "%s", relDir);

    if (DirExists(fullPath))
    {
        return true;
    }

    int startIdx = g_iSmRootLen;

    /* Skip any separator immediately following the SourceMod root path */
    if (fullPath[startIdx] == '/' || fullPath[startIdx] == '\\')
    {
        startIdx++;
    }

    for (int i = startIdx; fullPath[i] != '\0'; i++)
    {
        if (fullPath[i] == '/' || fullPath[i] == '\\')
        {
            char origSep = fullPath[i];
            fullPath[i] = '\0';

            if (!DirExists(fullPath) && !CreateDirectory(fullPath, 509)) /* 0775 permissions */
            {
                return false;
            }

            fullPath[i] = origSep;
        }
    }

    if (!DirExists(fullPath) && !CreateDirectory(fullPath, 509))
    {
        return false;
    }

    return DirExists(fullPath);
}

/**
 * Closes any active log file handle and rebuilds the cached consolidated
 * daily log file path.
 */
void RebuildAdminLogPath()
{
    CloseAdminLogFile();

    BuildPath(
        Path_SM,
        g_sAdminLogPath,
        sizeof(g_sAdminLogPath),
        "%s/L%s.log",
        g_sLogDir,
        g_sCurrentDate
    );
}

/**
 * Updates g_sCurrentDate and schedules the next date check (capped at 1 hour to
 * stay resilient against Daylight Saving Time transitions). When the calendar
 * date rolls over, rebuilds the log path and purges expired log files.
 */
void UpdateDateAndPaths()
{
    int now = GetTime();
    char stamp[24];
    FormatTime(stamp, sizeof(stamp), "%Y%m%d %H:%M:%S", now);

    stamp[8] = '\0';
    bool dateChanged = !StrEqual(g_sCurrentDate, stamp);
    strcopy(g_sCurrentDate, sizeof(g_sCurrentDate), stamp);

    int hours = StringToInt(stamp[9]);
    int mins  = StringToInt(stamp[12]);
    int secs  = StringToInt(stamp[15]);
    int secsUntilMidnight = 86400 - (hours * 3600 + mins * 60 + secs);
    g_iNextMidnight = now + (secsUntilMidnight > 3600 ? 3600 : secsUntilMidnight);

    if (dateChanged)
    {
        if (!EnsureLogDirectory(g_sLogDir))
        {
            LogError("Failed to create or verify log directory '%s' (check OS write permissions). Falling back to 'logs'.", g_sLogDir);
            strcopy(g_sLogDir, sizeof(g_sLogDir), "logs");
            EnsureLogDirectory(g_sLogDir);
        }

        RebuildAdminLogPath();

        if (g_bConfigsExecuted)
        {
            CleanOldLogsInDir(g_sLogDir, now);

            if (g_sPrevLogDir[0] != '\0' && !StrEqual(g_sPrevLogDir, g_sLogDir))
            {
                CleanOldLogsInDir(g_sPrevLogDir, now);
            }
        }
    }
}

/**
 * Deletes 'LYYYYMMDD.log' files older than sm_al_max_days inside relDir.
 *
 * @param relDir    Directory relative to addons/sourcemod/.
 * @param now       Current Unix timestamp.
 * @return          Number of expired log files deleted.
 */
int CleanOldLogsInDir(const char[] relDir, int now)
{
    if (g_iMaxLogDays <= 0 || relDir[0] == '\0')
    {
        return 0;
    }

    char filepath[PLATFORM_MAX_PATH];
    int dirLen = BuildPath(Path_SM, filepath, sizeof(filepath), "%s/", relDir);

    DirectoryListing dir = OpenDirectory(filepath);
    if (dir == null)
    {
        return 0;
    }

    int deletedCount = 0;
    int cutoffTime = now - (g_iMaxLogDays * 86400);
    char filename[PLATFORM_MAX_PATH];
    FileType type;

    while (dir.GetNext(filename, sizeof(filename), type))
    {
        if (type != FileType_File)
        {
            continue;
        }

        int len = strlen(filename);

        if (len == 13 && filename[0] == 'L' && strcmp(filename[9], ".log") == 0)
        {
            bool isDateDigits = true;
            for (int i = 1; i <= 8; i++)
            {
                if (!IsCharNumeric(filename[i]))
                {
                    isDateDigits = false;
                    break;
                }
            }

            if (!isDateDigits)
            {
                continue;
            }

            strcopy(filepath[dirLen], sizeof(filepath) - dirLen, filename);

            if (StrEqual(filepath, g_sAdminLogPath))
            {
                continue;
            }

            int lastModified = GetFileTime(filepath, FileTime_LastChange);

            if (lastModified != -1 && lastModified < cutoffTime && DeleteFile(filepath))
            {
                deletedCount++;
            }
        }
    }

    delete dir;
    return deletedCount;
}

/* ============================================================================
 * Action Logging
 * ============================================================================ */

/**
 * Formats and writes a single admin log entry to the consolidated daily file,
 * appending executor and target SteamID64 details only if absent from the message.
 *
 * @param logtag    Resolved source plugin filename tag.
 * @param client    Client index executing the action (0 for console/RCON).
 * @param target    Target client index (0 if none).
 * @param message   Formatted action description.
 * @return          True if the log entry was written successfully, false otherwise.
 */
bool WriteAdminLog(const char[] logtag, int client, int target, const char[] message)
{
    char executorPrefix[MAX_NAME_LENGTH + 32];

    if (client == 0)
    {
        if (StrContains(message, "Console<0>") == -1)
        {
            strcopy(executorPrefix, sizeof(executorPrefix), " [CONSOLE]");
        }
    }
    else
    {
        bool clientConnected = IsClientConnected(client);

        if (clientConnected)
        {
            CacheClientAuth(client);
        }

        if (!MessageHasClientAuth(client, message))
        {
            char clientName[MAX_NAME_LENGTH];

            if (g_sClientName[client][0] != '\0')
            {
                strcopy(clientName, sizeof(clientName), g_sClientName[client]);
            }
            else if (clientConnected)
            {
                GetClientName(client, clientName, sizeof(clientName));
            }
            else
            {
                strcopy(clientName, sizeof(clientName), "Disconnected");
            }

            FormatEx(
                executorPrefix,
                sizeof(executorPrefix),
                " [%s <%s>]",
                clientName,
                (g_sClientAuth64[client][0] != '\0') ? g_sClientAuth64[client] : "UNKNOWN"
            );
        }
    }

    if (target > 0 && target <= MaxClients && target != client && (IsClientConnected(target) || g_sClientAuth64[target][0] != '\0'))
    {
        bool connected = IsClientConnected(target);
        bool isBot     = connected && IsFakeClient(target);

        if (connected && !isBot)
        {
            CacheClientAuth(target);
        }

        bool hasTargetAuth = isBot
        ? (StrContains(message, "<BOT>") != -1)
        : MessageHasClientAuth(target, message);

        if (!hasTargetAuth)
        {
            char targetName[MAX_NAME_LENGTH];

            if (g_sClientName[target][0] != '\0')
            {
                strcopy(targetName, sizeof(targetName), g_sClientName[target]);
            }
            else if (connected)
            {
                GetClientName(target, targetName, sizeof(targetName));
            }
            else
            {
                strcopy(targetName, sizeof(targetName), "Disconnected");
            }

            char targetAuth[MAX_STEAMID64_LENGTH];
            if (isBot)
            {
                strcopy(targetAuth, sizeof(targetAuth), "BOT");
            }
            else if (g_sClientAuth64[target][0] != '\0')
            {
                strcopy(targetAuth, sizeof(targetAuth), g_sClientAuth64[target]);
            }
            else
            {
                strcopy(targetAuth, sizeof(targetAuth), "UNKNOWN");
            }

            return WriteLogLine(
                "[%s]%s %s (Target: %s <%s>)",
                logtag,
                executorPrefix,
                message,
                targetName,
                targetAuth
            );
        }
    }

    return WriteLogLine("[%s]%s %s", logtag, executorPrefix, message);
}


/**
 * Resolves the source plugin's filename tag using a fast-path last-handle cache
 * and g_smPluginNames StringMap, falling back to "SM" for non-plugin sources.
 *
 * @param source    Handle of the plugin or extension triggering the action.
 * @param ident     Source identity type.
 * @param buffer    Output buffer for the resolved plugin tag.
 * @param maxlen    Maximum length of the output buffer.
 */
void ResolvePluginTag(Handle source, Identity ident, char[] buffer, int maxlen)
{
    if (ident != Identity_Plugin || source == null)
    {
        strcopy(buffer, maxlen, "SM");
        return;
    }

    if (source == g_hLastPluginSource)
    {
        strcopy(buffer, maxlen, g_sLastPluginTag);
        return;
    }

    char key[16];
    FormatEx(key, sizeof(key), "%08x", view_as<int>(source));

    if (g_smPluginNames != null && g_smPluginNames.GetString(key, buffer, maxlen))
    {
        g_hLastPluginSource = source;
        strcopy(g_sLastPluginTag, sizeof(g_sLastPluginTag), buffer);
        return;
    }

    GetPluginFilename(source, buffer, maxlen);

    g_hLastPluginSource = source;
    strcopy(g_sLastPluginTag, sizeof(g_sLastPluginTag), buffer);

    if (g_smPluginNames != null)
    {
        g_smPluginNames.SetString(key, buffer);
    }
}

/**
 * Flushes and closes the active daily log file handle if currently open.
 */
void CloseAdminLogFile()
{
    if (g_hAdminLogFile != null)
    {
        if (g_bLogDirty)
        {
            g_hAdminLogFile.Flush();
            g_bLogDirty = false;
        }

        delete g_hAdminLogFile;
    }
}

/**
 * Formats and appends a timestamped line to the active daily admin log file,
 * opening the persistent file handle on demand or falling back to LogToFileEx.
 *
 * @param format    Formatting rules string.
 * @param ...       Variable number of format parameters.
 * @return          True if the line was written to a custom log file, false otherwise.
 */
bool WriteLogLine(const char[] format, any ...)
{
    if (g_sAdminLogPath[0] == '\0')
    {
        return false;
    }

    char line[2048];
    FormatTime(line, sizeof(line), "L %m/%d/%Y - %H:%M:%S: ");
    VFormat(line[24], sizeof(line) - 24, format, 2);

    /* Sanitize control characters to prevent log injection/forging via player names or reasons */
    for (int i = 24; line[i] != '\0'; i++)
    {
        if (line[i] == '\n' || line[i] == '\r' || line[i] == '\x1b')
        {
            line[i] = ' ';
        }
    }

    if (g_hAdminLogFile == null)
    {
        g_hAdminLogFile = OpenFile(g_sAdminLogPath, "a");
    }

    if (g_hAdminLogFile != null)
    {
        g_hAdminLogFile.WriteLine("%s", line);
        g_bLogDirty = true;
        return true;
    }

    /* Fallback if persistent file handle could not be opened (LogToFileEx prepends its own timestamp) */
    LogToFileEx(g_sAdminLogPath, "%s", line[24]);
    return true;
}

/**
 * Global SourceMod forward invoked whenever a plugin or extension logs an
 * administrative action via LogAction().
 *
 * @param source    Handle of the plugin or extension triggering the action.
 * @param ident     Source identity type.
 * @param client    Client index executing the action (0 for console/RCON).
 * @param target    Target client index (0 if none).
 * @param message   Formatted action description.
 * @return          Plugin_Handled to suppress main log output, or Plugin_Continue.
 */
public Action OnLogAction(Handle source, Identity ident, int client, int target, const char[] message)
{
    if (client < 0 || client > MaxClients)
    {
        return Plugin_Continue;
    }

    /* Catch midnight rollovers even on long-running single-map servers */
    if (GetTime() >= g_iNextMidnight)
    {
        UpdateDateAndPaths();
    }

    if (client == 0)
    {
        if (!g_bLogConsole)
        {
            return Plugin_Continue;
        }
    }
    else if (IsFakeClient(client) || !IsClientLoggableAdmin(client))
    {
        return Plugin_Continue;
    }

    char logtag[PLATFORM_MAX_PATH];
    ResolvePluginTag(source, ident, logtag, sizeof(logtag));

    if (IsPluginIgnored(logtag))
    {
        return Plugin_Continue;
    }

    if (!WriteAdminLog(logtag, client, target, message))
    {
        return Plugin_Continue;
    }

    return g_bKeepMainLog ? Plugin_Continue : Plugin_Handled;
}

/**
 * Repeating timer callback that flushes buffered log writes to disk.
 *
 * @param timer     Handle to the repeating flush timer.
 * @return          Plugin_Continue to keep the timer active.
 */
public Action Timer_FlushAdminLog(Handle timer)
{
    if (g_hAdminLogFile != null && g_bLogDirty)
    {
        g_hAdminLogFile.Flush();
        g_bLogDirty = false;
    }

    return Plugin_Continue;
}
