/**
 *                                      :---.
 *                                    :---------
 *                                 :-----:  .------.
 *                              :-----:---   --:------.
 *                           :-----:------   -----:------.
 *                        :-----:---------   --------:------.
 *                     :-----:------------   -----------:------.
 *                  :-----:-------.   ----   ----  .:------:------.
 *               .-----:  :---:       ----   ----       :---  .------.
 *            .-----:     :---:       ----   ----                .------.
 *         .-----:        :---:       ----   ----                   .-----:
 *      .-----:           :---:       ----   ----                      .-----:
 *   .------              :---------------   ----   :------:              .-----:
 *  :-----.               :---------------   ----   --------               .:-----
 *     :-----.            :---::---::::--:   ----   ... ----             :-----.
 *        :-----.         :---: :---.        ----       ----          :-----.
 *           :-----.      :---:  ----        ----       ----       :-----.
 *             .------.   :---:   ----       ----       ----    :-----.
 *                .------.:---:    ---:      ----    .:----- :-----:
 *                   .------:-:    .---.     ----.:-------:-----:
 *                      .------.    :---     ----------:-----:
 *                         .------.  ---:    -------..----:
 *                            .------.---    ----..----:
 *                               .-----------..----:
 *                                  .-----------:
 *                                     .-----:
 *
 * @file        src/scripting/sm-admin-logging.sp
 * @brief       Admin Logging Sourcemod Plugin
 * Intercepts SourceMod admin actions (OnLogAction) and writes them to a
 * consolidated daily log file (LYYYYMMDD.log), with optional console/RCON
 * logging, flag filtering, custom log subdirectories, and automated log rotation.
 *
 * @version     2.1.5
 * @copyright   Radioactive Gaming
 * License:     GPL-3.0-or-later
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define MAX_STEAMID64_LENGTH    18      /**< Maximum buffer size for 64-bit SteamID strings. */
#define MAX_SAFE_MESSAGE_LENGTH 1024    /**< Maximum sanitized action message payload length. */
#define MAX_LOG_LINE_LENGTH     2048    /**< Maximum total formatted daily log line length. */
#define MAX_DEFERRED_ERRORS     8       /**< Maximum queued deferred error entries inside OnLogAction. */
#define MAX_DEFERRED_ERROR_LEN  256     /**< Maximum byte length of a deferred error message. */
#define MAX_LOG_ACTION_DEPTH    4       /**< Maximum allowed OnLogAction re-entrancy recursion depth. */

/* Override rg_daily_logger.inc and rg_deferred_errors.inc limits before inclusion
 * so full timestamp, plugin tag, executor tag, message payload, and target attribution never truncate. */
#define DAILY_LOG_MAX_LINE_LENGTH MAX_LOG_LINE_LENGTH /**< Overrides rg_daily_logger line buffer size. */
#define RG_MAX_DEFERRED_ERRORS    MAX_DEFERRED_ERRORS /**< Overrides rg_deferred_errors queue capacity. */
#define RG_MAX_DEFERRED_ERROR_LEN MAX_DEFERRED_ERROR_LEN /**< Overrides rg_deferred_errors string buffer length. */
#define RG_MAX_STEAMID64_LENGTH   MAX_STEAMID64_LENGTH /**< Overrides rg_client_cache SteamID64 buffer length. */

/* Include standardized shared RG headers from src/scripting/include/ */
#include <rg_client_cache>
#include <rg_daily_logger>
#include <rg_deferred_errors>
#include <rg_discord_webhook>
#include <rg_utf8>

#define PLUGIN_AUTHORS          "vIr-Dan, Foxhound27, X8ETr1x, Burlindw, TheOGCaptainUndies" /**< Plugin author list. */
#define PLUGIN_DESCRIPTION      "Logs admin commands and actions to a consolidated daily file." /**< Plugin description string. */
#define PLUGIN_NAME             "Admin logging" /**< Display name of the plugin. */
#define PLUGIN_URL              "https://github.com" /**< Repository URL for plugin metadata. */
#define PLUGIN_VERSION          "2.1.5" /**< Semantic version of the plugin. */

/* Compile-time guard ensuring MAX_LOG_LINE_LENGTH can always hold the 24-byte
 * timestamp prefix, plugin tag, executor tag, MAX_SAFE_MESSAGE_LENGTH payload,
 * and target attribution suffix without truncating trailing target metadata. */
static_assert(
    MAX_LOG_LINE_LENGTH >= (24 + PLATFORM_MAX_PATH + MAX_SAFE_MESSAGE_LENGTH + (2 * MAX_NAME_LENGTH) + 128),
    "MAX_LOG_LINE_LENGTH is too small to hold timestamp, tags, message, and target attribution."
);

/* ============================================================================
 * Data Structures
 * ============================================================================ */

/**
 * @brief Holds cached live ConVar values and active OnLogAction recursion state.
 */
enum struct PluginRuntime
{
    bool keepMainLog;                            /**< Cached boolean state of sm_al_keep_main_log. */
    bool logConsole;                             /**< Cached boolean state of sm_al_log_console. */
    bool logMapChanges;                          /**< Cached boolean state of sm_al_log_map_changes. */
    bool discordEnabled;                         /**< Cached boolean state of sm_al_discord_enabled. */
    int logActionDepth;                          /**< Current re-entrancy recursion depth inside OnLogAction. */
    int discordColor;                            /**< Cached decimal RGB embed color from sm_al_discord_color. */
    char discordWebhook[DISCORD_MAX_URL_LENGTH]; /**< Cached Discord webhook URL (empty = disabled). */
    char discordPingRole[32];                    /**< Optional Discord Role ID permitted to be pinged. */

    /**
     * Resets runtime state fields to their default values.
     */
    void Reset()
    {
        PluginRuntime def;
        this = def;
    }
}

/**
 * @brief Holds parsed admin flag masks, config execution status, and ignored plugin paths.
 */
enum struct PluginState
{
    bool configsExecuted;     /**< True once initial cfg/sourcemod/ config execution completes. */
    int minFlags;             /**< Parsed admin flag bitmask from sm_al_min_flags. */
    StringMap ignoredPlugins; /**< Set of lowercased relative plugin paths excluded via sm_al_ignore_plugins. */

    /**
     * Frees the ignored plugins StringMap handle and resets all plugin state
     * fields to their default zero values.
     */
    void Reset()
    {
        delete this.ignoredPlugins;

        PluginState def;
        this = def;
    }

    /**
     * Parses sm_al_min_flags into a SourceMod admin flag bitmask via RG_ParseAdminFlags().
     * Fails closed immediately to ADMFLAG_ROOT if any invalid flag character is encountered.
     *
     * @param cvMinFlags  Handle to the sm_al_min_flags ConVar.
     * @param errorQueue  Optional ArrayList to receive formatted validation errors.
     */
    void UpdateMinFlags(ConVar cvMinFlags, ArrayList errorQueue = null)
    {
        char flagStr[32];
        cvMinFlags.GetString(flagStr, sizeof(flagStr));
        this.minFlags = RG_ParseAdminFlags(
            flagStr,
            "sm_al_min_flags",
            errorQueue,
            MAX_DEFERRED_ERRORS,
            MAX_DEFERRED_ERROR_LEN
        );
    }

    /**
     * Parses sm_al_ignore_plugins into ignoredPlugins as lowercased keys for
     * fast O(1) exact relative path plugin exclusion lookups.
     *
     * @param cvIgnorePlugins  Handle to the sm_al_ignore_plugins ConVar.
     * @param errorQueue       Optional ArrayList to receive formatted validation errors.
     */
    void UpdateIgnoredPlugins(ConVar cvIgnorePlugins, ArrayList errorQueue = null)
    {
        if (this.ignoredPlugins == null)
        {
            return;
        }

        this.ignoredPlugins.Clear();

        char rawList[2048];
        cvIgnorePlugins.GetString(rawList, sizeof(rawList));
        int rawLen = strlen(rawList);
        bool wasTruncated = (rawLen >= sizeof(rawList) - 1);

        if (wasTruncated)
        {
            if (errorQueue != null && errorQueue.Length < MAX_DEFERRED_ERRORS)
            {
                char err[MAX_DEFERRED_ERROR_LEN];
                FormatEx(err, sizeof(err), "sm_al_ignore_plugins exceeds maximum length (%d bytes); discarding truncated trailing entry.", sizeof(rawList) - 1);
                errorQueue.PushString(err);
            }

            int lastComma = FindCharInString(rawList, ',', true);
            if (lastComma == -1)
            {
                return;
            }

            rawList[lastComma] = '\0';
        }

        TrimString(rawList);
        rawLen = strlen(rawList);

        if (rawLen == 0)
        {
            return;
        }

        char entry[PLATFORM_MAX_PATH];
        int pos = 0;

        while (pos <= rawLen)
        {
            int nextComma = FindCharInString(rawList[pos], ',');
            int segLen = (nextComma == -1) ? (rawLen - pos) : nextComma;

            if (segLen >= sizeof(entry))
            {
                if (errorQueue != null && errorQueue.Length < MAX_DEFERRED_ERRORS)
                {
                    char err[MAX_DEFERRED_ERROR_LEN];
                    FormatEx(err, sizeof(err), "Ignoring overly long entry in sm_al_ignore_plugins (exceeds %d characters).", sizeof(entry) - 1);
                    errorQueue.PushString(err);
                }
            }
            else if (segLen > 0)
            {
                strcopy(entry, segLen + 1, rawList[pos]);
                TrimString(entry);

                if (entry[0] != '\0')
                {
                    NormalizePluginPath(entry, entry, sizeof(entry));

                    /* Append '.smx' automatically if omitted */
                    int entryLen = strlen(entry);
                    if (entryLen > 0 && (entryLen < 4 || !StrEqual(entry[entryLen - 4], ".smx")))
                    {
                        if (entryLen + 4 < sizeof(entry))
                        {
                            StrCat(entry, sizeof(entry), ".smx");
                        }
                        else
                        {
                            if (errorQueue != null && errorQueue.Length < MAX_DEFERRED_ERRORS)
                            {
                                char err[MAX_DEFERRED_ERROR_LEN];
                                FormatEx(err, sizeof(err), "Ignoring overly long entry in sm_al_ignore_plugins after '.smx' suffix (exceeds %d characters).", sizeof(entry) - 1);
                                errorQueue.PushString(err);
                            }
                            if (nextComma == -1)
                            {
                                break;
                            }
                            pos += nextComma + 1;
                            continue;
                        }
                    }

                    if (entry[0] != '\0')
                    {
                        this.ignoredPlugins.SetValue(entry, 1);
                    }
                }
            }

            if (nextComma == -1)
            {
                break;
            }

            pos += nextComma + 1;
        }
    }

    /**
     * Checks whether a resolved plugin filename tag matches an exact relative
     * path entry in sm_al_ignore_plugins (case-insensitive).
     *
     * @param logtag    Resolved plugin filename (e.g. "afk_manager.smx" or "subdir/plugin.smx").
     * @return          True if the plugin is ignored, false otherwise.
     */
    bool IsPluginIgnored(const char[] logtag)
    {
        if (this.ignoredPlugins == null || this.ignoredPlugins.Size == 0)
        {
            return false;
        }

        char normalized[PLATFORM_MAX_PATH];
        NormalizePluginPath(logtag, normalized, sizeof(normalized));

        return this.ignoredPlugins.ContainsKey(normalized);
    }
}

/* ============================================================================
 * ConVars
 * ============================================================================ */

ConVar g_cvIgnorePlugins;   /**< Comma-separated plugin paths excluded from admin logging. */
ConVar g_cvKeepMainLog;     /**< Whether to mirror admin actions to the main SourceMod log. */
ConVar g_cvLogConsole;      /**< Whether to include console and RCON actions in the admin log. */
ConVar g_cvLogDir;          /**< Target directory relative to addons/sourcemod/ for log files. */
ConVar g_cvLogMapChanges;   /**< Whether to log a map-start marker whenever a map loads. */
ConVar g_cvMaxLogDays;      /**< Maximum retention age in days for daily admin log files. */
ConVar g_cvMinFlags;        /**< Minimum admin flag letters required to log a player's actions. */
ConVar g_cvDiscordEnabled;  /**< Whether direct Discord webhook alerts via ripext are enabled (1 = Yes, 0 = No). */
ConVar g_cvDiscordWebhook;  /**< Optional Discord webhook URL for real-time admin log embeds. */
ConVar g_cvDiscordColor;    /**< Decimal RGB embed accent color for Discord notifications. */
ConVar g_cvDiscordPingRole; /**< Optional Discord Role ID permitted to be pinged in notifications. */

/* ============================================================================
 * Globals
 * ============================================================================ */

DailyLogger g_DailyLogger;                /**< Daily rotating file logger instance. */
RG_DeferredErrorQueue g_ErrorQueue;       /**< Bounded re-entrancy-safe deferred LogError queue. */
PluginRuntime g_Runtime;                  /**< Live ConVar values and OnLogAction recursion depth state. */
RG_ClientCache g_Player[MAXPLAYERS + 1]; /**< Cached SteamID and display name state per client slot. */
PluginState g_PluginState;              /**< Parsed admin flag masks, config status, and ignored plugins. */

/* ============================================================================
 * Plugin Metadata
 * ============================================================================ */

/**
 * SourceMod plugin metadata registration.
 */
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
        "Comma-separated list of exact relative plugin paths under addons/sourcemod/plugins/ to exclude from admin logging (e.g. 'afk_manager.smx,custom/mapchooser.smx').",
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

    g_cvDiscordEnabled = CreateConVar(
        "sm_al_discord_enabled",
        "0",
        "Whether to directly send admin action alerts to Discord using ripext (1 = Yes, 0 = Flat-file only).",
        FCVAR_NONE,
        true,
        0.0,
        true,
        1.0
    );

    g_cvDiscordWebhook = CreateConVar(
        "sm_al_discord_webhook",
        "",
        "Optional Discord webhook URL to forward logged admin actions as embeds (empty = disabled).",
        FCVAR_PROTECTED
    );

    g_cvDiscordColor = CreateConVar(
        "sm_al_discord_color",
        "15105570",
        "Decimal RGB embed accent color for Discord admin action notifications (default: 15105570 / orange).",
        FCVAR_NONE,
        true,
        0.0,
        true,
        16777215.0
    );

    g_cvDiscordPingRole = CreateConVar(
        "sm_al_discord_ping_role",
        "",
        "Optional Discord Role ID permitted to be pinged in admin action notifications (empty = ping none).",
        FCVAR_NONE
    );

    /* Initialize cached ConVar values and directory paths */
    g_Runtime.keepMainLog        = g_cvKeepMainLog.BoolValue;
    g_Runtime.logConsole         = g_cvLogConsole.BoolValue;
    g_Runtime.logMapChanges      = g_cvLogMapChanges.BoolValue;
    g_Runtime.discordEnabled     = g_cvDiscordEnabled.BoolValue;
    g_Runtime.discordColor       = g_cvDiscordColor.IntValue;
    g_ErrorQueue.Init(MAX_DEFERRED_ERRORS, MAX_DEFERRED_ERROR_LEN);
    g_PluginState.ignoredPlugins = new StringMap();

    /* Validate Discord webhook URL (HTTPS) and ping role ID (numeric Snowflake) on startup */
    UpdateDiscordWebhook(g_cvDiscordWebhook);
    UpdateDiscordPingRole(g_cvDiscordPingRole);

    /* Pass g_ErrorQueue.entries explicitly and flush immediately during startup */
    g_PluginState.UpdateIgnoredPlugins(g_cvIgnorePlugins, g_ErrorQueue.entries);
    g_PluginState.UpdateMinFlags(g_cvMinFlags, g_ErrorQueue.entries);
    g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    g_DailyLogger.Init(g_cvLogDir, "logs/admin_logging", g_cvMaxLogDays.IntValue);

    /* Hook live ConVar changes */
    g_cvIgnorePlugins.AddChangeHook(OnConVarChanged);
    g_cvKeepMainLog.AddChangeHook(OnConVarChanged);
    g_cvLogConsole.AddChangeHook(OnConVarChanged);
    g_cvLogDir.AddChangeHook(OnConVarChanged);
    g_cvLogMapChanges.AddChangeHook(OnConVarChanged);
    g_cvMaxLogDays.AddChangeHook(OnConVarChanged);
    g_cvMinFlags.AddChangeHook(OnConVarChanged);
    g_cvDiscordEnabled.AddChangeHook(OnConVarChanged);
    g_cvDiscordWebhook.AddChangeHook(OnConVarChanged);
    g_cvDiscordColor.AddChangeHook(OnConVarChanged);
    g_cvDiscordPingRole.AddChangeHook(OnConVarChanged);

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

    AutoExecConfig(true, "plugin.sm-admin-logging");

    /* Initialize client slot indices and cache SteamIDs on late-load */
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].index = i;

        if (IsClientConnected(i))
        {
            g_Player[i].isBot = IsFakeClient(i);

            if (g_Player[i].isBot)
            {
                char name[MAX_NAME_LENGTH];
                if (GetClientName(i, name, sizeof(name)) && name[0] != '\0' && !StrEqual(name, "unconnected"))
                {
                    strcopy(g_Player[i].name, sizeof(g_Player[i].name), name);
                }
            }
            else
            {
                g_Player[i].CacheAuth();
            }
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
    if (!g_PluginState.configsExecuted)
    {
        g_PluginState.configsExecuted = true;
        g_DailyLogger.CleanAllTrackedLogDirs(GetTime());
    }

    g_DailyLogger.StartFlushTimer(Timer_FlushAdminLog);
}

/**
 * Called when the map starts. Checks whether the calendar date has rolled
 * past midnight, updates the active log file path if needed, and optionally
 * logs a map-start marker via WriteAdminLog for consistent SIEM schema formatting.
 */
public void OnMapStart()
{
    if (GetTime() >= g_DailyLogger.nextMidnight)
    {
        g_DailyLogger.UpdateDateAndPaths(g_PluginState.configsExecuted);
    }

    if (g_Runtime.logMapChanges)
    {
        char mapName[PLATFORM_MAX_PATH];
        GetCurrentMap(mapName, sizeof(mapName));

        char logtag[PLATFORM_MAX_PATH];
        ResolvePluginTag(GetMyHandle(), Identity_Plugin, logtag, sizeof(logtag));

        char msg[PLATFORM_MAX_PATH + 32];
        FormatEx(msg, sizeof(msg), "Map started: %s", mapName);

        WriteAdminLog(logtag, 0, 0, msg);
    }
}

/**
 * Called when the map ends. Clears the cached flush timer handle because
 * SourceMod automatically frees TIMER_FLAG_NO_MAPCHANGE handles on map end.
 */
public void OnMapEnd()
{
    g_DailyLogger.StopFlushTimer();
}

/**
 * Called when a client first connects to the server. Clears any stale cached
 * SteamIDs and display name left behind by the previous occupant of the slot.
 *
 * @param client    Client index.
 */
public void OnClientConnected(int client)
{
    g_Player[client].index = client;
    g_Player[client].Reset();
}

/**
 * Called after a client disconnects from the server (after all plugins'
 * OnClientDisconnect forwards have completed). Clears cached SteamIDs and
 * display name so mid-disconnect admin actions retain accurate attribution
 * while future slot occupants cannot inherit stale data.
 *
 * @param client    Client index.
 */
public void OnClientDisconnect_Post(int client)
{
    g_Player[client].Reset();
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
    g_Player[client].Reset();
    g_Player[client].CacheAuth();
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
    g_Player[client].isBot = IsFakeClient(client);

    char name[MAX_NAME_LENGTH];
    /* Cache display name for both players and bots so mid-disconnect target
     * attribution retains the bot's name before OnClientDisconnect_Post. */
    if (GetClientName(client, name, sizeof(name)) && name[0] != '\0' && !StrEqual(name, "unconnected"))
    {
        strcopy(g_Player[client].name, sizeof(g_Player[client].name), name);
    }

    if (!g_Player[client].isBot)
    {
        g_Player[client].CacheAuth();
    }
}

/**
 * Called when the plugin is about to be unloaded. Stops the periodic flush
 * timer, flushes and closes the open log file, and frees the ignored plugins map.
 */
public void OnPluginEnd()
{
    g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    g_DailyLogger.Reset();
    g_ErrorQueue.Reset();
    g_Runtime.Reset();
    g_PluginState.Reset();
}

/* ============================================================================
 * Deferred Error Helpers
 * ============================================================================ */

/**
 * Logs an error immediately if outside OnLogAction, or queues it for flush
 * once OnLogAction returns or on the periodic timer so LogError() cannot
 * trigger re-entrant OnLogAction callbacks that bypass logging.
 *
 * @param format    Formatting rules string.
 * @param ...       Variable number of format parameters.
 */
void ReportLogErrorSafe(const char[] format, any ...)
{
    char formatted[MAX_DEFERRED_ERROR_LEN];
    VFormat(formatted, sizeof(formatted), format, 2);

    if (g_Runtime.logActionDepth <= 0)
    {
        LogError("%s", formatted);
        return;
    }

    g_ErrorQueue.Push(formatted);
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
        g_Runtime.keepMainLog = convar.BoolValue;
    }
    else if (convar == g_cvMaxLogDays)
    {
        int prevDays = g_DailyLogger.maxLogDays;
        g_DailyLogger.maxLogDays = convar.IntValue;

        if (g_PluginState.configsExecuted && g_DailyLogger.maxLogDays > 0 && (prevDays <= 0 || g_DailyLogger.maxLogDays < prevDays))
        {
            g_DailyLogger.CleanAllTrackedLogDirs(GetTime());
        }
    }
    else if (convar == g_cvLogConsole)
    {
        g_Runtime.logConsole = convar.BoolValue;
    }
    else if (convar == g_cvMinFlags)
    {
        /* Pass deferred error queue and flush safely if outside OnLogAction */
        g_PluginState.UpdateMinFlags(g_cvMinFlags, g_ErrorQueue.entries);
        g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    }
    else if (convar == g_cvLogDir)
    {
        char prevDir[PLATFORM_MAX_PATH];
        strcopy(prevDir, sizeof(prevDir), g_DailyLogger.logDir);

        g_DailyLogger.UpdateLogDirectory(g_cvLogDir);

        if (!DailyLog_IsProtectedRootDir(prevDir) && !StrEqual(prevDir, g_DailyLogger.logDir, false))
        {
            g_DailyLogger.TrackPreviousLogDir(prevDir, g_PluginState.configsExecuted);

            if (g_PluginState.configsExecuted)
            {
                g_DailyLogger.CleanOldLogsInDir(prevDir, GetTime());
            }
        }
    }
    else if (convar == g_cvLogMapChanges)
    {
        g_Runtime.logMapChanges = convar.BoolValue;
    }
    else if (convar == g_cvIgnorePlugins)
    {
        /* Pass deferred error queue and flush safely if outside OnLogAction */
        g_PluginState.UpdateIgnoredPlugins(g_cvIgnorePlugins, g_ErrorQueue.entries);
        g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    }
    else if (convar == g_cvDiscordEnabled)
    {
        g_Runtime.discordEnabled = convar.BoolValue;
        UpdateDiscordWebhook(g_cvDiscordWebhook);
        g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    }
    else if (convar == g_cvDiscordWebhook)
    {
        /* Validate HTTPS Discord webhook URL immediately on live ConVar update */
        UpdateDiscordWebhook(g_cvDiscordWebhook);
        g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    }
    else if (convar == g_cvDiscordColor)
    {
        g_Runtime.discordColor = convar.IntValue;
    }
    else if (convar == g_cvDiscordPingRole)
    {
        /* Validate numeric Discord Snowflake ID immediately on live ConVar update */
        UpdateDiscordPingRole(g_cvDiscordPingRole);
        g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    }
}

/**
 * Normalizes a relative plugin path for consistent O(1) StringMap lookups by
 * normalizing path separators/dot segments and lowercasing.
 *
 * @param rawPath   Input plugin path.
 * @param outPath   Normalized output buffer.
 * @param maxlen    Maximum length of output buffer.
 */
void NormalizePluginPath(const char[] rawPath, char[] outPath, int maxlen)
{
    DailyLog_NormalizeRelativePath(rawPath, outPath, maxlen);

    for (int i = 0; outPath[i] != '\0'; i++)
    {
        outPath[i] = CharToLower(outPath[i]);
    }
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

    if (client > 0 && client <= MaxClients && IsClientConnected(client) && !IsFakeClient(client))
    {
        event.GetString("newname", g_Player[client].name, sizeof(g_Player[client].name));
    }
}

/* ============================================================================
 * Admin Commands
 * ============================================================================ */

/**
 * Admin command callback for sm_al_flush. Immediately flushes buffered writes
 * in g_DailyLogger to disk.
 *
 * @param client    Client index executing the command (0 for server console).
 * @param args      Number of command arguments.
 * @return          Plugin_Handled.
 */
public Action Command_FlushAdminLog(int client, int args)
{
    if (g_DailyLogger.logFile == null)
    {
        ReplyToCommand(client, "[Admin Logging] No active log file handle is currently open (path: %s).", g_DailyLogger.logFilePath);
        return Plugin_Handled;
    }

    if (g_DailyLogger.logDirty)
    {
        if (g_DailyLogger.FlushBuffer())
        {
            ReplyToCommand(client, "[Admin Logging] Flushed buffered admin log entries to '%s'.", g_DailyLogger.logFilePath);
        }
        else
        {
            LogError("Failed to flush admin log file '%s' to disk.", g_DailyLogger.logFilePath);
            ReplyToCommand(client, "[Admin Logging] Error flushing admin log '%s' to disk.", g_DailyLogger.logFilePath);
        }
    }
    else
    {
        ReplyToCommand(client, "[Admin Logging] Admin log '%s' is already up to date.", g_DailyLogger.logFilePath);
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
    if (g_DailyLogger.maxLogDays <= 0)
    {
        ReplyToCommand(client, "[Admin Logging] Log retention cleanup is disabled (sm_al_max_days = 0).");
        return Plugin_Handled;
    }

    int deleted = g_DailyLogger.CleanAllTrackedLogDirs(GetTime());
    ReplyToCommand(client, "[Admin Logging] Cleanup complete: deleted %d expired log file(s) older than %d day(s).", deleted, g_DailyLogger.maxLogDays);
    return Plugin_Handled;
}

/* ============================================================================
 * Field Sanitization
 * ============================================================================ */

/**
 * Copies and sanitizes an untrusted string:
 * - Preserves UTF-8 character boundaries on truncation via RG_Utf8_CopyClamped().
 * - Neutralizes ASCII/Unicode control and Bidi characters via RG_Utf8_NeutralizeControls().
 * - Replaces bracket/parenthesis delimiters ('[', ']', '<', '>', '(', ')') with '_'.
 *
 * @param src       Source string.
 * @param dest      Sanitized output buffer.
 * @param maxlen    Maximum length of output buffer.
 */
void SanitizeLogField(const char[] src, char[] dest, int maxlen)
{
    if (maxlen <= 0)
    {
        return;
    }

    int len = RG_Utf8_CopyClamped(src, dest, maxlen);
    RG_Utf8_NeutralizeControls(dest, 0, len);

    for (int i = 0; i < len; i++)
    {
        switch (dest[i])
        {
            case '[', ']', '<', '>', '(', ')':
            {
                dest[i] = '_';
            }
        }
    }
}

/* ============================================================================
 * Action Logging
 * ============================================================================ */

/**
 * Formats and writes a single admin log entry to the consolidated daily file,
 * sanitizing untrusted delimiter and control characters in the plugin tag,
 * player names, and message payload, bounding message length so target metadata
 * can never be truncated, and always appending canonical, sanitized
 * [Name {SteamID64}] and (Target: Name {SteamID64}) attribution tags.
 *
 * @param logtag    Resolved source plugin filename tag.
 * @param client    Client index executing the action (0 for console/RCON).
 * @param target    Target client index (0 if none).
 * @param message   Formatted action description.
 * @return          True if the log entry was written successfully, false otherwise.
 */
bool WriteAdminLog(const char[] logtag, int client, int target, const char[] message)
{
    char safeLogtag[PLATFORM_MAX_PATH];
    SanitizeLogField(logtag, safeLogtag, sizeof(safeLogtag));

    char safeMessage[MAX_SAFE_MESSAGE_LENGTH];
    SanitizeLogField(message, safeMessage, sizeof(safeMessage));

    char executorPrefix[MAX_NAME_LENGTH + 48];
    char executorField[MAX_NAME_LENGTH * 2 + 64];
    char targetField[MAX_NAME_LENGTH * 2 + 64];
    bool hasTarget = false;

    if (client == 0)
    {
        strcopy(executorPrefix, sizeof(executorPrefix), " [CONSOLE]");
        strcopy(executorField, sizeof(executorField), "`CONSOLE`");
    }
    else
    {
        bool clientConnected = IsClientConnected(client);

        if (clientConnected)
        {
            g_Player[client].CacheAuth();
        }

        char rawClientName[MAX_NAME_LENGTH];

        /* Check GetClientName return value to prevent reading uninitialized stack data */
        if (clientConnected && GetClientName(client, rawClientName, sizeof(rawClientName)) && rawClientName[0] != '\0' && !StrEqual(rawClientName, "unconnected"))
        {
            strcopy(g_Player[client].name, sizeof(g_Player[client].name), rawClientName);
        }
        else if (g_Player[client].name[0] != '\0')
        {
            strcopy(rawClientName, sizeof(rawClientName), g_Player[client].name);
        }
        else
        {
            strcopy(rawClientName, sizeof(rawClientName), "Disconnected");
        }

        char safeClientName[MAX_NAME_LENGTH];
        SanitizeLogField(rawClientName, safeClientName, sizeof(safeClientName));

        char clientAuth[MAX_STEAMID64_LENGTH + 16];
        g_Player[client].FormatAuthTag(clientAuth, sizeof(clientAuth));

        FormatEx(
            executorPrefix,
            sizeof(executorPrefix),
            " [%s <%s>]",
            safeClientName,
            clientAuth
        );

        char escapedExecutor[MAX_NAME_LENGTH * 2];
        Discord_EscapeMarkdown(safeClientName, escapedExecutor, sizeof(escapedExecutor));
        FormatEx(executorField, sizeof(executorField), "%s (`%s`)", escapedExecutor, clientAuth);
    }

    /* Preserve target attribution for self-targeted actions (target == client) and
     * mid-disconnect actions before OnClientDisconnect_Post clears g_Player[target]. */
    if (target > 0 && target <= MaxClients)
    {
        bool targetConnected = IsClientConnected(target);
        /* Check cached isBot flag so mid-disconnect bot targets still log <BOT> */
        bool isBot = (g_Player[target].isBot || (targetConnected && IsFakeClient(target)));

        if (targetConnected && !isBot)
        {
            g_Player[target].CacheAuth();
        }

        char rawTargetName[MAX_NAME_LENGTH];

        if (targetConnected && GetClientName(target, rawTargetName, sizeof(rawTargetName)) && rawTargetName[0] != '\0' && !StrEqual(rawTargetName, "unconnected"))
        {
            strcopy(g_Player[target].name, sizeof(g_Player[target].name), rawTargetName);
        }
        else if (g_Player[target].name[0] != '\0')
        {
            strcopy(rawTargetName, sizeof(rawTargetName), g_Player[target].name);
        }
        else
        {
            strcopy(rawTargetName, sizeof(rawTargetName), "Disconnected");
        }

        char safeTargetName[MAX_NAME_LENGTH];
        SanitizeLogField(rawTargetName, safeTargetName, sizeof(safeTargetName));

        char targetAuth[MAX_STEAMID64_LENGTH + 16];
        if (isBot)
        {
            strcopy(targetAuth, sizeof(targetAuth), "BOT");
        }
        else
        {
            g_Player[target].FormatAuthTag(targetAuth, sizeof(targetAuth));
        }

        hasTarget = true;
        char escapedTarget[MAX_NAME_LENGTH * 2];
        Discord_EscapeMarkdown(safeTargetName, escapedTarget, sizeof(escapedTarget));
        FormatEx(targetField, sizeof(targetField), "%s (`%s`)", escapedTarget, targetAuth);

        char payload[DAILY_LOG_MAX_LINE_LENGTH];
        int written = FormatEx(
            payload,
            sizeof(payload),
            "[%s]%s %s (Target: %s <%s>)",
            safeLogtag,
            executorPrefix,
            safeMessage,
            safeTargetName,
            targetAuth
        );

        if (written >= sizeof(payload) - 1)
        {
            RG_Utf8_TrimIncomplete(payload, 0, sizeof(payload) - 1);
        }

        if (g_Runtime.discordEnabled && g_Runtime.discordWebhook[0] != '\0' && Discord_IsExtensionAvailable())
        {
            SendAdminLogDiscordWebhook(safeLogtag, executorField, targetField, hasTarget, safeMessage);
        }

        return g_DailyLogger.WriteLine(payload);
    }

    char payload[DAILY_LOG_MAX_LINE_LENGTH];
    int written = FormatEx(payload, sizeof(payload), "[%s]%s %s", safeLogtag, executorPrefix, safeMessage);

    if (written >= sizeof(payload) - 1)
    {
        RG_Utf8_TrimIncomplete(payload, 0, sizeof(payload) - 1);
    }

    if (g_Runtime.discordEnabled && g_Runtime.discordWebhook[0] != '\0' && Discord_IsExtensionAvailable())
    {
        SendAdminLogDiscordWebhook(safeLogtag, executorField, targetField, hasTarget, safeMessage);
    }

    return g_DailyLogger.WriteLine(payload);
}

/**
 * Builds and dispatches an asynchronous Discord webhook embed for a logged admin action.
 *
 * @param pluginTag     Sanitized source plugin filename tag.
 * @param executorField Formatted Markdown-safe executor attribution string.
 * @param targetField   Formatted Markdown-safe target attribution string.
 * @param hasTarget     True when targetField contains valid target attribution.
 * @param message       Sanitized action message payload.
 */
void SendAdminLogDiscordWebhook(
    const char[] pluginTag,
    const char[] executorField,
    const char[] targetField,
    bool hasTarget,
    const char[] message
)
{
    char escapedPlugin[PLATFORM_MAX_PATH * 2];
    Discord_EscapeMarkdown(pluginTag, escapedPlugin, sizeof(escapedPlugin));

    char escapedAction[MAX_SAFE_MESSAGE_LENGTH * 2];
    Discord_EscapeMarkdown(message, escapedAction, sizeof(escapedAction));

    JSONArray fields = new JSONArray();
    Discord_AddEmbedField(fields, "Admin", executorField, true);

    if (hasTarget)
    {
        Discord_AddEmbedField(fields, "Target", targetField, true);
    }

    Discord_AddEmbedField(fields, "Plugin", escapedPlugin, true);

    JSONObject payload = Discord_BuildEmbedPayload(
        "",
        g_Runtime.discordPingRole,
        "Admin Action Logged",
        escapedAction,
        g_Runtime.discordColor,
        PLUGIN_NAME,
        "",
        fields
    );

    Discord_PostWebhook(g_Runtime.discordWebhook, payload, OnAdminLogWebhookComplete);
}

/**
 * Validates and caches sm_al_discord_webhook, requiring an official HTTPS Discord
 * webhook URL without control or whitespace characters.
 *
 * @param cvWebhook Handle to the sm_al_discord_webhook ConVar.
 */
void UpdateDiscordWebhook(ConVar cvWebhook)
{
    char rawUrl[DISCORD_MAX_URL_LENGTH];
    cvWebhook.GetString(rawUrl, sizeof(rawUrl));
    TrimString(rawUrl);

    if (!g_Runtime.discordEnabled || rawUrl[0] == '\0')
    {
        g_Runtime.discordWebhook[0] = '\0';
        return;
    }

    if (!Discord_IsExtensionAvailable())
    {
        g_Runtime.discordWebhook[0] = '\0';
        ReportLogErrorSafe("sm_al_discord_enabled is 1, but optional extension 'rip.ext' is not loaded; disabling Discord webhook notifications.");
        return;
    }

    if (!Discord_IsValidWebhookUrl(rawUrl))
    {
        g_Runtime.discordWebhook[0] = '\0';
        ReportLogErrorSafe("Invalid Discord webhook URL in sm_al_discord_webhook; disabling webhook notifications.");
        return;
    }

    strcopy(g_Runtime.discordWebhook, sizeof(g_Runtime.discordWebhook), rawUrl);
}

/**
 * Validates and caches sm_al_discord_ping_role, ensuring only a well-formed
 * numeric Discord Snowflake ID (17 to 20 ASCII digits) is accepted.
 *
 * @param cvPingRole Handle to the sm_al_discord_ping_role ConVar.
 */
void UpdateDiscordPingRole(ConVar cvPingRole)
{
    char rawRole[32];
    cvPingRole.GetString(rawRole, sizeof(rawRole));
    TrimString(rawRole);

    if (rawRole[0] == '\0')
    {
        g_Runtime.discordPingRole[0] = '\0';
        return;
    }

    if (!Discord_IsValidSnowflake(rawRole))
    {
        g_Runtime.discordPingRole[0] = '\0';
        ReportLogErrorSafe("Invalid Discord Role ID '%s' in sm_al_discord_ping_role (must be 17-20 digits); disabling role pings.", rawRole);
        return;
    }

    strcopy(g_Runtime.discordPingRole, sizeof(g_Runtime.discordPingRole), rawRole);
}

/**
 * HTTP completion callback for Discord webhook notifications.
 * Logs non-2xx HTTP status codes safely via ReportLogErrorSafe.
 *
 * @param response  HTTPResponse handle from ripext.
 * @param value     Optional user data passed to Discord_PostWebhook.
 */
public void OnAdminLogWebhookComplete(HTTPResponse response, any value)
{
    if (view_as<Handle>(response) == INVALID_HANDLE)
    {
        ReportLogErrorSafe("Discord webhook request failed: invalid HTTPResponse handle.");
        return;
    }

    int status = view_as<int>(response.Status);
    if (status < 200 || status >= 300)
    {
        ReportLogErrorSafe("Discord webhook returned HTTP status %d.", status);
    }
}

/**
 * Resolves the source plugin's filename tag directly via GetPluginFilename(),
 * falling back to "SM" for non-plugin sources.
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

    GetPluginFilename(source, buffer, maxlen);
}

/**
 * Global SourceMod forward invoked whenever a plugin or extension logs an
 * administrative action via LogAction(). Uses a bounded recursion depth
 * counter so legitimate nested LogAction() calls are captured while infinite
 * recursion is prevented.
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
    if (g_Runtime.logActionDepth >= MAX_LOG_ACTION_DEPTH)
    {
        ReportLogErrorSafe("Exceeded MAX_LOG_ACTION_DEPTH (%d); suppressing recursive LogAction call.", MAX_LOG_ACTION_DEPTH);
        return Plugin_Handled;
    }

    g_Runtime.logActionDepth++;
    Action result = HandleLogAction(source, ident, client, target, message);
    g_Runtime.logActionDepth--;

    if (g_Runtime.logActionDepth == 0)
    {
        g_ErrorQueue.Flush(g_Runtime.logActionDepth);
    }

    return result;
}

/**
 * Internal handler for OnLogAction wrapped by a bounded recursion guard.
 *
 * @param source    Handle of the plugin or extension triggering the action.
 * @param ident     Source identity type.
 * @param client    Client index executing the action (0 for console/RCON).
 * @param target    Target client index (0 if none).
 * @param message   Formatted action description.
 * @return          Plugin_Handled to suppress main log output, or Plugin_Continue.
 */
Action HandleLogAction(Handle source, Identity ident, int client, int target, const char[] message)
{
    if (client < 0 || client > MaxClients)
    {
        return Plugin_Continue;
    }

    /* Catch midnight rollovers even on long-running single-map servers */
    if (GetTime() >= g_DailyLogger.nextMidnight)
    {
        g_DailyLogger.UpdateDateAndPaths(g_PluginState.configsExecuted);
    }

    if (client == 0)
    {
        if (!g_Runtime.logConsole)
        {
            return Plugin_Continue;
        }
    }
    else if ((IsClientConnected(client) ? IsFakeClient(client) : g_Player[client].isBot) || !g_Player[client].IsLoggableAdmin(g_PluginState.minFlags))
    {
        return Plugin_Continue;
    }

    char logtag[PLATFORM_MAX_PATH];
    ResolvePluginTag(source, ident, logtag, sizeof(logtag));

    if (g_PluginState.IsPluginIgnored(logtag))
    {
        return Plugin_Continue;
    }

    if (!WriteAdminLog(logtag, client, target, message))
    {
        return Plugin_Continue;
    }

    return (g_Runtime.keepMainLog || g_DailyLogger.flushDegraded) ? Plugin_Continue : Plugin_Handled;
}

/**
 * Repeating timer callback that flushes buffered log writes to disk.
 *
 * @param timer     Handle to the repeating flush timer.
 * @return          Plugin_Continue to keep the timer active.
 */
public Action Timer_FlushAdminLog(Handle timer)
{
    g_ErrorQueue.Flush(g_Runtime.logActionDepth);

    if (!g_DailyLogger.FlushBuffer())
    {
        LogError("Periodic flush failed for admin log file '%s'; closing handle and mirroring to main log.", g_DailyLogger.logFilePath);
    }

    return Plugin_Continue;
}
