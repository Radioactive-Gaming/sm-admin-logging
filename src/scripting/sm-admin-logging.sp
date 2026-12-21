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
 * @version     2.1.0
 * @copyright   Radioactive Gaming
 * @license     GPL-3.0-or-later
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define MAX_STEAMID64_LENGTH    18
#define MAX_SAFE_MESSAGE_LENGTH 1024
#define MAX_LOG_LINE_LENGTH     2048
#define MAX_DEFERRED_ERRORS     8
#define MAX_DEFERRED_ERROR_LEN  256
#define MAX_LOG_ACTION_DEPTH    4

/* Override daily_logger.inc line buffer size before include so full timestamp,
 * plugin tag, executor tag, message payload, and target attribution never truncate. */
#define DAILY_LOG_MAX_LINE_LENGTH MAX_LOG_LINE_LENGTH

/* Include standardized shared RG headers from src/scripting/include/ */
#include <daily_logger>
#include <discord_webhook>
#define PLUGIN_AUTHORS          "vIr-Dan, Foxhound27, X8ETr1x, Burlindw, TheOGCaptainUndies"
#define PLUGIN_DESCRIPTION      "Logs admin commands and actions to a consolidated daily file."
#define PLUGIN_NAME             "Admin logging"
#define PLUGIN_URL              "https://github.com/Radioactive-Gaming/sm-admin-logging"
#define PLUGIN_VERSION          "2.1.0"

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

enum struct Player
{
    int index;                         /**< Client slot index (1 to MaxClients). */
    bool isBot;                        /**< True when the slot is occupied by a fake client (bot). */
    bool authValidated;                /**< True when cached SteamIDs for the slot are Steam-validated. */
    char auth64[MAX_STEAMID64_LENGTH]; /**< Cached 64-bit SteamID string per client slot. */
    char name[MAX_NAME_LENGTH];        /**< Cached display name per client slot. */

    /**
     * Efficiently resets all cached SteamID strings, validation state, and
     * display name for a client slot while preserving its client index.
     */
    void Reset()
    {
        int savedIndex = this.index;

        Player def;
        this = def;
        this.index = savedIndex;
    }

    /**
     * Caches the client's SteamID64 and display name.
     * Uses temporary buffers before committing so a transient false return from
     * GetClientAuthId(..., true) cannot overwrite previously validated SteamIDs.
     *
     * @return          True if a valid SteamID64 is cached, false otherwise.
     */
    bool CacheClientAuth()
    {
        /* Guard IsFakeClient with IsClientConnected so rapid disconnect transitions
         * cannot throw a native exception and abort audit log recording. */
        if (!IsClientConnected(this.index) || IsFakeClient(this.index))
        {
            return false;
        }

        if (this.name[0] == '\0')
        {
            char name[MAX_NAME_LENGTH];
            /* Verify GetClientName succeeds before reading stack buffer */
            if (GetClientName(this.index, name, sizeof(name)) && name[0] != '\0' && !StrEqual(name, "unconnected"))
            {
                strcopy(this.name, sizeof(this.name), name);
            }
        }

        char auth64[MAX_STEAMID64_LENGTH];
        bool validated = GetClientAuthId(this.index, AuthId_SteamID64, auth64, sizeof(auth64), true);

        if (!validated)
        {
            if (this.authValidated && this.auth64[0] != '\0')
            {
                return true;
            }

            if (!GetClientAuthId(this.index, AuthId_SteamID64, auth64, sizeof(auth64), false))
            {
                return false;
            }
        }

        strcopy(this.auth64, sizeof(this.auth64), auth64);
        this.authValidated = validated;

        return true;
    }

    /**
     * Checks whether the client qualifies for admin action logging based on
     * minFlags (if non-zero) or SourceMod admin/flag assignment.
     *
     * @param minFlags  Required admin flag bitmask (0 = any admin entry or flag).
     * @return          True if the client's actions should be logged.
     */
    bool IsLoggableAdmin(int minFlags)
    {
        int flags = GetUserFlagBits(this.index);

        if (minFlags != 0)
        {
            return ((flags & ADMFLAG_ROOT) != 0 || (flags & minFlags) != 0);
        }

        return (GetUserAdmin(this.index) != INVALID_ADMIN_ID || flags != 0);
    }

    /**
     * Formats the client's SteamID64 attribution string, prefixing unvalidated
     * ticket IDs with "UNVALIDATED:" so they cannot masquerade as verified IDs.
     *
     * @param buffer    Output buffer.
     * @param maxlen    Maximum length of output buffer.
     */
    void FormatAuthTag(char[] buffer, int maxlen)
    {
        if (this.auth64[0] == '\0')
        {
            strcopy(buffer, maxlen, "UNKNOWN");
        }
        else if (!this.authValidated)
        {
            FormatEx(buffer, maxlen, "UNVALIDATED:%s", this.auth64);
        }
        else
        {
            strcopy(buffer, maxlen, this.auth64);
        }
    }
}

enum struct PluginRuntime
{
    bool keepMainLog;         /**< Cached boolean state of sm_al_keep_main_log. */
    bool logConsole;          /**< Cached boolean state of sm_al_log_console. */
    bool logMapChanges;       /**< Cached boolean state of sm_al_log_map_changes. */
    ArrayList deferredErrors; /**< Deferred error queue emitted outside OnLogAction. */
    int logActionDepth; /**< Current re-entrancy recursion depth inside OnLogAction. */
    int discordColor;   /**< Cached decimal RGB embed color from sm_al_discord_color. */
    char discordWebhook[DISCORD_MAX_URL_LENGTH]; /**< Cached Discord webhook URL (empty = disabled). */
    char discordPingRole[32];                    /**< Optional Discord Role ID permitted to be pinged. */

    /**
     * Frees the deferred error ArrayList handle and resets runtime state fields.
     */
    void Reset()
    {
        delete this.deferredErrors;

        PluginRuntime def;
        this = def;
    }
}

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
     * Parses sm_al_min_flags into a SourceMod admin flag bitmask.
     * Fails closed immediately to ADMFLAG_ROOT if any invalid flag character is
     * encountered so typos never silently weaken the audit logging threshold.
     *
     * @param cvMinFlags  Handle to the sm_al_min_flags ConVar.
     * @param errorQueue  Optional ArrayList to receive formatted validation errors
     *                    without referencing global state inside an enum struct.
     */
    void UpdateMinFlags(ConVar cvMinFlags, ArrayList errorQueue = null)
    {
        char flagStr[32];
        cvMinFlags.GetString(flagStr, sizeof(flagStr));
        TrimString(flagStr);

        if (flagStr[0] == '\0')
        {
            this.minFlags = 0;
            return;
        }

        int parsedFlags = 0;
        for (int i = 0; flagStr[i] != '\0'; i++)
        {
            AdminFlag flag;
            if (!FindFlagByChar(flagStr[i], flag))
            {
                /* Queue error into caller-supplied list to keep enum struct free of global calls */
                if (errorQueue != null && errorQueue.Length < MAX_DEFERRED_ERRORS)
                {
                    char err[MAX_DEFERRED_ERROR_LEN];
                    FormatEx(err, sizeof(err), "Invalid admin flag character '%c' in sm_al_min_flags ('%s'). Failing closed to requiring root ('z') flag.", flagStr[i], flagStr);
                    errorQueue.PushString(err);
                }
                this.minFlags = ADMFLAG_ROOT;
                return;
            }
            parsedFlags |= FlagToBit(flag);
        }

        this.minFlags = parsedFlags;
    }

    /**
     * Parses sm_al_ignore_plugins into ignoredPlugins as lowercased keys for
     * fast O(1) exact relative path plugin exclusion lookups.
     * Discards any trailing partial segment if the ConVar string hits the buffer
     * limit so a mid-filename cutoff cannot accidentally ignore an unintended prefix.
     * Automatically appends ".smx" if omitted by the administrator.
     *
     * @param cvIgnorePlugins  Handle to the sm_al_ignore_plugins ConVar.
     * @param errorQueue       Optional ArrayList to receive formatted validation errors
     *                         without referencing global state inside an enum struct.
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
            /* Queue truncation warning into caller-supplied list instead of calling global helper */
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

ConVar g_cvIgnorePlugins; /**< Comma-separated plugin paths excluded from admin logging. */
ConVar g_cvKeepMainLog;   /**< Whether to mirror admin actions to the main SourceMod log. */
ConVar g_cvLogConsole;    /**< Whether to include console and RCON actions in the admin log. */
ConVar g_cvLogDir;        /**< Target directory relative to addons/sourcemod/ for log files. */
ConVar g_cvLogMapChanges; /**< Whether to log a map-start marker whenever a map loads. */
ConVar g_cvMaxLogDays;    /**< Maximum retention age in days for daily admin log files. */
ConVar g_cvMinFlags;      /**< Minimum admin flag letters required to log a player's actions. */
ConVar g_cvDiscordWebhook;  /**< Optional Discord webhook URL for real-time admin log embeds. */
ConVar g_cvDiscordColor;    /**< Decimal RGB embed accent color for Discord notifications. */
ConVar g_cvDiscordPingRole; /**< Optional Discord Role ID permitted to be pinged in notifications. */

/* ============================================================================
 * Globals
 * ============================================================================ */

DailyLogger g_DailyLogger;
PluginRuntime g_Runtime;
Player g_Player[MAXPLAYERS + 1]; /**< Cached SteamID and display name state per client slot. */
PluginState g_PluginState;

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
    g_Runtime.discordColor       = g_cvDiscordColor.IntValue;
    g_Runtime.deferredErrors     = new ArrayList(ByteCountToCells(MAX_DEFERRED_ERROR_LEN));
    g_PluginState.ignoredPlugins = new StringMap();

    /* Validate Discord webhook URL (HTTPS) and ping role ID (numeric Snowflake) on startup */
    UpdateDiscordWebhook(g_cvDiscordWebhook);
    UpdateDiscordPingRole(g_cvDiscordPingRole);

    /* Pass g_Runtime.deferredErrors explicitly and flush immediately during startup */
    g_PluginState.UpdateIgnoredPlugins(g_cvIgnorePlugins, g_Runtime.deferredErrors);
    g_PluginState.UpdateMinFlags(g_cvMinFlags, g_Runtime.deferredErrors);
    FlushDeferredErrors();
    g_DailyLogger.Init(g_cvLogDir, "logs/admin_logging", g_cvMaxLogDays.IntValue);

    /* Hook live ConVar changes */
    g_cvIgnorePlugins.AddChangeHook(OnConVarChanged);
    g_cvKeepMainLog.AddChangeHook(OnConVarChanged);
    g_cvLogConsole.AddChangeHook(OnConVarChanged);
    g_cvLogDir.AddChangeHook(OnConVarChanged);
    g_cvLogMapChanges.AddChangeHook(OnConVarChanged);
    g_cvMaxLogDays.AddChangeHook(OnConVarChanged);
    g_cvMinFlags.AddChangeHook(OnConVarChanged);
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
                g_Player[i].CacheClientAuth();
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
    g_Player[client].CacheClientAuth();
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
        g_Player[client].CacheClientAuth();
    }
}

/**
 * Called when the plugin is about to be unloaded. Stops the periodic flush
 * timer, flushes and closes the open log file, and frees the ignored plugins map.
 */
public void OnPluginEnd()
{
    FlushDeferredErrors();
    g_DailyLogger.Reset();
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

    if (g_Runtime.logActionDepth <= 0 || g_Runtime.deferredErrors == null)
    {
        LogError("%s", formatted);
        return;
    }

    if (g_Runtime.deferredErrors.Length < MAX_DEFERRED_ERRORS)
    {
        g_Runtime.deferredErrors.PushString(formatted);
    }
}

/**
 * Flushes any queued errors accumulated while inside OnLogAction.
 */
void FlushDeferredErrors()
{
    if (g_Runtime.logActionDepth > 0 || g_Runtime.deferredErrors == null || g_Runtime.deferredErrors.Length == 0)
    {
        return;
    }

    char errorMsg[MAX_DEFERRED_ERROR_LEN];
    int count = g_Runtime.deferredErrors.Length;

    for (int i = 0; i < count; i++)
    {
        g_Runtime.deferredErrors.GetString(i, errorMsg, sizeof(errorMsg));
        LogError("%s", errorMsg);
    }

    g_Runtime.deferredErrors.Clear();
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
        g_PluginState.UpdateMinFlags(g_cvMinFlags, g_Runtime.deferredErrors);
        FlushDeferredErrors();
    }
    else if (convar == g_cvLogDir)
    {
        char prevDir[PLATFORM_MAX_PATH];
        strcopy(prevDir, sizeof(prevDir), g_DailyLogger.logDir);

        g_DailyLogger.UpdateLogDirectory(g_cvLogDir);
        g_DailyLogger.RebuildLogPath();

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
        g_PluginState.UpdateIgnoredPlugins(g_cvIgnorePlugins, g_Runtime.deferredErrors);
        FlushDeferredErrors();
    }
    else if (convar == g_cvDiscordWebhook)
    {
        /* Validate HTTPS scheme immediately on live ConVar update */
        UpdateDiscordWebhook(g_cvDiscordWebhook);
        FlushDeferredErrors();
    }
    else if (convar == g_cvDiscordColor)
    {
        g_Runtime.discordColor = convar.IntValue;
    }
    else if (convar == g_cvDiscordPingRole)
    {
        /* Validate numeric Discord Snowflake ID immediately on live ConVar update */
        UpdateDiscordPingRole(g_cvDiscordPingRole);
        FlushDeferredErrors();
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

    if (client > 0 && client <= MaxClients && !IsFakeClient(client))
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
 * SteamID64 & Admin Eligibility Helpers
 * ============================================================================ */

/**
 * Copies and sanitizes an untrusted string in a single pass:
 * - Preserves UTF-8 character boundaries on truncation.
 * - Replaces bracket/parenthesis delimiters ('[', ']', '<', '>', '(', ')') with '_'.
 * - Replaces ASCII control characters (0x01-0x1F, 0x7F) with spaces.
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

    int copiedLen = strcopy(dest, maxlen, src);

    if (copiedLen >= maxlen - 1)
    {
        TrimIncompleteUtf8(dest, 0, maxlen - 1);
    }

    /* Using hex char literals + range guard for UTF-8 safety */
    for (int i = 0; dest[i] != '\0'; i++)
    {
        int byteVal = view_as<int>(dest[i]) & 0xFF;

        if ((byteVal > 0x00 && byteVal < 0x20) || byteVal == 0x7F)
        {
            dest[i] = ' ';
        }
        /* Neutralize UTF-8 C1 control characters (U+0080..U+009F, e.g. NEL U+0085) */
        else if (byteVal == 0xC2 && dest[i + 1] != '\0')
        {
            int nextByte = view_as<int>(dest[i + 1]) & 0xFF;
            if (nextByte >= 0x80 && nextByte <= 0x9F)
            {
                dest[i] = ' ';
                dest[i + 1] = ' ';
                i++;
            }
        }
        /* Neutralize UTF-8 Line Separator (U+2028) and Paragraph Separator (U+2029) */
        else if (byteVal == 0xE2 && dest[i + 1] != '\0' && dest[i + 2] != '\0')
        {
            int b2 = view_as<int>(dest[i + 1]) & 0xFF;
            int b3 = view_as<int>(dest[i + 2]) & 0xFF;
            if (b2 == 0x80 && (b3 == 0xA8 || b3 == 0xA9))
            {
                dest[i] = ' ';
                dest[i + 1] = ' ';
                dest[i + 2] = ' ';
                i += 2;
            }
        }
        else
        {
            /* Replace bracket/parenthesis delimiters with underscores */
            switch (dest[i])
            {
                case '[', ']', '<', '>', '(', ')':
                {
                    dest[i] = '_';
                }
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
 * player names, and message payload in a single pass, bounding message length
 * so target metadata can never be truncated, and always appending canonical,
 * sanitized [Name <SteamID64>] and (Target: Name <SteamID64>) attribution tags.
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
            g_Player[client].CacheClientAuth();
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
            g_Player[target].CacheClientAuth();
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
            TrimIncompleteUtf8(payload, 0, sizeof(payload) - 1);
        }

        if (g_Runtime.discordWebhook[0] != '\0')
        {
            SendAdminLogDiscordWebhook(safeLogtag, executorField, targetField, hasTarget, safeMessage);
        }

        return g_DailyLogger.WriteLine(payload);
    }

    char payload[DAILY_LOG_MAX_LINE_LENGTH];
    int written = FormatEx(payload, sizeof(payload), "[%s]%s %s", safeLogtag, executorPrefix, safeMessage);

    if (written >= sizeof(payload) - 1)
    {
        TrimIncompleteUtf8(payload, 0, sizeof(payload) - 1);
    }

    if (g_Runtime.discordWebhook[0] != '\0')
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
 * Validates and caches sm_al_discord_webhook, requiring an HTTPS URL without
 * control or whitespace characters.
 *
 * @param cvWebhook Handle to the sm_al_discord_webhook ConVar.
 */
void UpdateDiscordWebhook(ConVar cvWebhook)
{
    char rawUrl[DISCORD_MAX_URL_LENGTH];
    cvWebhook.GetString(rawUrl, sizeof(rawUrl));
    TrimString(rawUrl);

    if (rawUrl[0] == '\0')
    {
        g_Runtime.discordWebhook[0] = '\0';
        return;
    }

    if (!Discord_IsValidWebhookUrl(rawUrl))
    {
        g_Runtime.discordWebhook[0] = '\0';
        ReportLogErrorSafe("Invalid Discord webhook URL in sm_al_discord_webhook (must start with https://); disabling webhook notifications.");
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
        /* Pass rawRole argument to match the '%s' format specifier in ReportLogErrorSafe */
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
    /* HTTPResponse is a non-nullable methodmap in ripext; check its underlying
     * Handle against INVALID_HANDLE to guard against failed requests. */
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
 * Trims a trailing incomplete multi-byte UTF-8 sequence if truncation occurred
 * at endIdx, while preserving complete 2-, 3-, and 4-byte characters that
 * happen to end cleanly at the boundary.
 *
 * @param buffer    Null-terminated UTF-8 string buffer.
 * @param startIdx  Minimum index to inspect.
 * @param endIdx    Index of the null terminator.
 */
void TrimIncompleteUtf8(char[] buffer, int startIdx, int endIdx)
{
    if (endIdx <= startIdx)
    {
        return;
    }

    int i = endIdx - 1;
    while (i > startIdx && (view_as<int>(buffer[i]) & 0xC0) == 0x80)
    {
        i--;
    }

    int lead = view_as<int>(buffer[i]) & 0xFF;
    if ((lead & 0x80) == 0)
    {
        return;
    }

    int expectedLen = 1;
    if ((lead & 0xE0) == 0xC0)
    {
        expectedLen = 2;
    }
    else if ((lead & 0xF0) == 0xE0)
    {
        expectedLen = 3;
    }
    else if ((lead & 0xF8) == 0xF0)
    {
        expectedLen = 4;
    }

    if ((endIdx - i) < expectedLen)
    {
        buffer[i] = '\0';
    }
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
        /* Suppress deeply nested recursive calls rather than letting them bypass
         * admin audit logging via Plugin_Continue. */
        ReportLogErrorSafe("Exceeded MAX_LOG_ACTION_DEPTH (%d); suppressing recursive LogAction call.", MAX_LOG_ACTION_DEPTH);
        return Plugin_Handled;
    }

    g_Runtime.logActionDepth++;
    Action result = HandleLogAction(source, ident, client, target, message);
    g_Runtime.logActionDepth--;

    if (g_Runtime.logActionDepth == 0)
    {
        FlushDeferredErrors();
    }

    return result;
}

/**
 * Internal handler for OnLogAction wrapped by a bounded recursion guard.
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
    else if (IsFakeClient(client) || !g_Player[client].IsLoggableAdmin(g_PluginState.minFlags))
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
    FlushDeferredErrors();

    if (!g_DailyLogger.FlushBuffer())
    {
        LogError("Periodic flush failed for admin log file '%s'; closing handle and mirroring to main log.", g_DailyLogger.logFilePath);
    }

    return Plugin_Continue;
}
