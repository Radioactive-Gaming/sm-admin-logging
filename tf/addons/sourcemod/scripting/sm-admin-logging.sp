/**
 * Admin Logging
 *
 * Intercepts SourceMod admin actions (OnLogAction) and writes them to
 * per-admin daily log files keyed by SteamID64, with optional console/RCON
 * logging, flag filtering, custom log subdirectories, and automated log rotation.
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define MAX_STEAMID64_LENGTH    18
#define PLUGIN_AUTHORS          "vIr-Dan, Foxhound27, X8ETr1x, TheOGCaptainUndies"
#define PLUGIN_DESCRIPTION      "Logs admin commands and actions to per-admin daily files."
#define PLUGIN_NAME             "Admin logging"
#define PLUGIN_URL              "https://github.com/Radioactive-Gaming/sm-admin-logging"
#define PLUGIN_VERSION          "2.0.0"


/* ============================================================================
 * ConVars
 * ============================================================================ */

ConVar g_cvKeepMainLog;
ConVar g_cvMaxLogDays;
ConVar g_cvLogConsole;
ConVar g_cvLogDir;
ConVar g_cvMinFlags;

/* ============================================================================
 * Globals
 * ============================================================================ */

char g_sCurrentDate[16];
char g_sLogDir[PLATFORM_MAX_PATH];
char g_sPrevLogDir[PLATFORM_MAX_PATH];
char g_sConsoleLogPath[PLATFORM_MAX_PATH];
char g_sAdminSteamID[MAXPLAYERS + 1][MAX_STEAMID64_LENGTH];
char g_sAdminLogPath[MAXPLAYERS + 1][PLATFORM_MAX_PATH];
char g_sClientAuth64[MAXPLAYERS + 1][MAX_STEAMID64_LENGTH];

int g_iNextMidnight;
int g_iMinFlags;

bool g_bKeepMainLog;
bool g_bLogConsole;
bool g_bConfigsExecuted;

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

public void OnPluginStart()
{
    CreateConVar(
        "sm_al_version",
        PLUGIN_VERSION,
        "The version of 'admin logging' running.",
        FCVAR_NOTIFY | FCVAR_DONTRECORD
    );

    g_cvKeepMainLog = CreateConVar(
        "sm_al_keep_main_log",
        "0",
        "Whether to also log admin actions to the main SourceMod log (1 = Yes, 0 = No).",
                                   FCVAR_NONE,
                                   true, 0.0,
                                   true, 1.0
    );

    g_cvMaxLogDays = CreateConVar(
        "sm_al_max_days",
        "30",
        "Delete admin log files older than this many days on boot and midnight rollover (0 = Disable).",
                                  FCVAR_NONE,
                                  true, 0.0
    );

    g_cvLogConsole = CreateConVar(
        "sm_al_log_console",
        "1",
        "Whether to log console/RCON actions to a separate daily log file (1 = Yes, 0 = No).",
                                  FCVAR_NONE,
                                  true, 0.0,
                                  true, 1.0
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
    g_bKeepMainLog = g_cvKeepMainLog.BoolValue;
    g_bLogConsole  = g_cvLogConsole.BoolValue;
    UpdateMinFlags();
    UpdateLogDirectory();

    /* Hook live ConVar changes */
    g_cvKeepMainLog.AddChangeHook(OnConVarChanged);
    g_cvLogConsole.AddChangeHook(OnConVarChanged);
    g_cvLogDir.AddChangeHook(OnConVarChanged);
    g_cvMinFlags.AddChangeHook(OnConVarChanged);

    AutoExecConfig(true, "admin_logging");
    UpdateDateAndPaths();

    /* Support late-loading while players/admins are already connected */
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i) && !IsFakeClient(i))
        {
            if (IsClientAuthorized(i))
            {
                CacheClientAuth64(i);
            }
            RunAdminCacheChecks(i);
            CacheAdminSteamID(i);
        }
    }
}

public void OnConfigsExecuted()
{
    /* Defer initial log cleanup until cfg/sourcemod/admin_logging.cfg has loaded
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
}

public void OnMapStart()
{
    if (GetTime() >= g_iNextMidnight)
    {
        UpdateDateAndPaths();
    }
}

public void OnClientAuthorized(int client, const char[] auth)
{
    /* If Steam auth completed late and this admin was previously logged under "UNKNOWN",
     * upgrade their cached ID and log file path to their real SteamID64. */
    if (CacheClientAuth64(client) && StrEqual(g_sAdminSteamID[client], "UNKNOWN"))
    {
        CacheAdminSteamID(client);
    }
}

public void OnClientPostAdminCheck(int client)
{
    CacheAdminSteamID(client);
}

public void OnRebuildAdminCache(AdminCachePart part)
{
    if (part == AdminCache_Admins || part == AdminCache_Groups)
    {
        RefreshAllAdminCaches();
    }
}

public void OnClientDisconnect_Post(int client)
{
    g_sAdminSteamID[client][0] = '\0';
    g_sAdminLogPath[client][0] = '\0';
    g_sClientAuth64[client][0] = '\0';
}

/* ============================================================================
 * ConVar Change Callbacks & Parsers
 * ============================================================================ */

public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (convar == g_cvKeepMainLog)
    {
        g_bKeepMainLog = convar.BoolValue;
    }
    else if (convar == g_cvLogConsole)
    {
        g_bLogConsole = convar.BoolValue;
    }
    else if (convar == g_cvMinFlags)
    {
        UpdateMinFlags();
        RefreshAllAdminCaches();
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
        RebuildAllLogPaths();

        if (g_bConfigsExecuted && g_sPrevLogDir[0] != '\0' && !StrEqual(g_sPrevLogDir, g_sLogDir))
        {
            CleanOldLogsInDir(g_sPrevLogDir, GetTime());
        }
    }
}

/**
 * Parses sm_al_min_flags into a SourceMod admin flag bitmask.
 * Logs errors if invalid flag characters are encountered.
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
        LogError("No valid admin flag letters found in sm_al_min_flags ('%s'). Falling back to logging all admins.", flagStr);
    }

    g_iMinFlags = parsedFlags;
}

/* ============================================================================
 * Admin & SteamID64 Caching
 * ============================================================================ */

/**
 * Re-evaluates admin eligibility and log paths for all connected clients.
 */
void RefreshAllAdminCaches()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i) && !IsFakeClient(i))
        {
            CacheAdminSteamID(i);
        }
        else
        {
            g_sAdminSteamID[i][0] = '\0';
            g_sAdminLogPath[i][0] = '\0';
        }
    }
}

/**
 * Caches a client's 64-bit SteamID if not already stored.
 *
 * @param client    Client index.
 * @return          True if a valid SteamID64 is cached, false otherwise.
 */
bool CacheClientAuth64(int client)
{
    if (IsFakeClient(client))
    {
        return false;
    }

    if (g_sClientAuth64[client][0] != '\0')
    {
        return true;
    }

    return GetClientAuthId(client, AuthId_SteamID64, g_sClientAuth64[client], sizeof(g_sClientAuth64[]), false);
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
        return ((flags & ADMFLAG_ROOT) != 0 || (flags & g_iMinFlags) != 0);
    }

    return (GetUserAdmin(client) != INVALID_ADMIN_ID || flags != 0);
}

/**
 * Populates g_sAdminSteamID and builds g_sAdminLogPath for a qualifying admin.
 * Clears cached entries if the client is not a loggable admin.
 *
 * @param client    Client index.
 */
void CacheAdminSteamID(int client)
{
    if (IsFakeClient(client) || !IsClientLoggableAdmin(client))
    {
        g_sAdminSteamID[client][0] = '\0';
        g_sAdminLogPath[client][0] = '\0';
        return;
    }

    if (CacheClientAuth64(client))
    {
        strcopy(g_sAdminSteamID[client], sizeof(g_sAdminSteamID[]), g_sClientAuth64[client]);
    }
    else
    {
        strcopy(g_sAdminSteamID[client], sizeof(g_sAdminSteamID[]), "UNKNOWN");
    }

    BuildPath(
        Path_SM,
        g_sAdminLogPath[client],
        sizeof(g_sAdminLogPath[]),
              "%s/admin_%s_%s.log",
              g_sLogDir,
              g_sAdminSteamID[client],
              g_sCurrentDate
    );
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
 * traversal and illegal folder characters, and ensuring the directory exists.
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

    if (cleanDir[0] == '\0')
    {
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

    int smRootLen = BuildPath(Path_SM, fullPath, sizeof(fullPath), "");
    strcopy(fullPath[smRootLen], sizeof(fullPath) - smRootLen, relDir);

    for (int i = smRootLen; fullPath[i] != '\0'; i++)
    {
        if (fullPath[i] == '/')
        {
            fullPath[i] = '\0';
            if (!DirExists(fullPath) && !CreateDirectory(fullPath, 509)) /* 0775 permissions */
            {
                return false;
            }
            fullPath[i] = '/';
        }
    }

    if (!DirExists(fullPath) && !CreateDirectory(fullPath, 509))
    {
        return false;
    }

    return DirExists(fullPath);
}

/**
 * Rebuilds cached console and per-admin file paths using the active directory and date.
 */
void RebuildAllLogPaths()
{
    BuildPath(
        Path_SM,
        g_sConsoleLogPath,
        sizeof(g_sConsoleLogPath),
              "%s/admin_CONSOLE_%s.log",
              g_sLogDir,
              g_sCurrentDate
    );

    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_sAdminSteamID[i][0] != '\0')
        {
            BuildPath(
                Path_SM,
                g_sAdminLogPath[i],
                sizeof(g_sAdminLogPath[]),
                      "%s/admin_%s_%s.log",
                      g_sLogDir,
                      g_sAdminSteamID[i],
                      g_sCurrentDate
            );
        }
    }
}

/**
 * Updates g_sCurrentDate and schedules the next date check (capped at 1 hour to
 * stay resilient against Daylight Saving Time transitions). When the calendar
 * date rolls over, rebuilds all log paths and purges expired log files.
 */
void UpdateDateAndPaths()
{
    int now = GetTime();
    char stamp[24];
    FormatTime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", now);

    stamp[10] = '\0';
    bool dateChanged = !StrEqual(g_sCurrentDate, stamp);
    strcopy(g_sCurrentDate, sizeof(g_sCurrentDate), stamp);

    int hours = StringToInt(stamp[11]);
    int mins  = StringToInt(stamp[14]);
    int secs  = StringToInt(stamp[17]);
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

        RebuildAllLogPaths();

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
 * Deletes 'admin_*.log' files older than sm_al_max_days inside relDir.
 *
 * @param relDir    Directory relative to addons/sourcemod/.
 * @param now       Current Unix timestamp.
 */
void CleanOldLogsInDir(const char[] relDir, int now)
{
    int maxDays = g_cvMaxLogDays.IntValue;
    if (maxDays <= 0 || relDir[0] == '\0')
    {
        return;
    }

    char filepath[PLATFORM_MAX_PATH];
    int dirLen = BuildPath(Path_SM, filepath, sizeof(filepath), "%s/", relDir);

    DirectoryListing dir = OpenDirectory(filepath);
    if (dir == null)
    {
        return;
    }

    int cutoffTime = now - (maxDays * 86400);
    char filename[PLATFORM_MAX_PATH];
    FileType type;

    while (dir.GetNext(filename, sizeof(filename), type))
    {
        if (type != FileType_File)
        {
            continue;
        }

        int len = strlen(filename);
        if (len > 10 && strncmp(filename, "admin_", 6) == 0 && strcmp(filename[len - 4], ".log") == 0)
        {
            strcopy(filepath[dirLen], sizeof(filepath) - dirLen, filename);

            int lastModified = GetFileTime(filepath, FileTime_LastChange);
            if (lastModified != -1 && lastModified < cutoffTime)
            {
                DeleteFile(filepath);
            }
        }
    }

    delete dir;
}

/* ============================================================================
 * Action Logging
 * ============================================================================ */

/**
 * Formats and writes a single admin log entry to disk, appending target name
 * and SteamID64 if a distinct target was passed and is not already in message.
 *
 * @param logPath   Destination log file path.
 * @param source    Handle of the plugin or extension triggering the action.
 * @param ident     Source identity type.
 * @param client    Client index executing the action (0 for console/RCON).
 * @param target    Target client index (0 if none).
 * @param message   Formatted action description.
 */
void WriteAdminLog(const char[] logPath, Handle source, Identity ident, int client, int target, const char[] message)
{
    char logtag[PLATFORM_MAX_PATH];
    if (ident == Identity_Plugin)
    {
        GetPluginFilename(source, logtag, sizeof(logtag));
    }
    else
    {
        strcopy(logtag, sizeof(logtag), "SM");
    }

    if (target > 0 && target <= MaxClients && target != client && IsClientConnected(target))
    {
        bool hasSteam64 = (g_sClientAuth64[target][0] != '\0' && StrContains(message, g_sClientAuth64[target]) != -1);

        if (!hasSteam64)
        {
            LogToFileEx(
                logPath,
                "[%s] %s (Target: %N <%s>)",
                        logtag,
                        message,
                        target,
                        (g_sClientAuth64[target][0] != '\0') ? g_sClientAuth64[target] : "BOT"
            );
            return;
        }
    }

    LogToFileEx(logPath, "[%s] %s", logtag, message);
}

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

    /* Console / RCON actions */
    if (client == 0)
    {
        if (!g_bLogConsole)
        {
            return Plugin_Continue;
        }

        WriteAdminLog(g_sConsoleLogPath, source, ident, client, target, message);
        return g_bKeepMainLog ? Plugin_Continue : Plugin_Handled;
    }

    if (IsFakeClient(client))
    {
        return Plugin_Continue;
    }

    /* Re-verify live eligibility so dynamic flag grants and revocations take effect immediately */
    if (!IsClientLoggableAdmin(client))
    {
        g_sAdminSteamID[client][0] = '\0';
        g_sAdminLogPath[client][0] = '\0';
        return Plugin_Continue;
    }

    if (g_sAdminLogPath[client][0] == '\0')
    {
        CacheAdminSteamID(client);
    }

    WriteAdminLog(g_sAdminLogPath[client], source, ident, client, target, message);

    return g_bKeepMainLog ? Plugin_Continue : Plugin_Handled;
}
