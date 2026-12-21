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
 * @file        src/scripting/sm-admin-loogging.sp
 * @brief       Admin Logging Sourcemod Plugin
 * Intercepts SourceMod admin actions (OnLogAction) and writes them to a
 * consolidated daily log file (LYYYYMMDD.log), with optional console/RCON
 * logging, flag filtering, custom log subdirectories, and automated log rotation.
 *
 * @version     2.0.1
 * @copyright   Radioactive Gaming
 * @license     GPL-3.0-or-later
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define MAX_STEAMID64_LENGTH    18
#define MAX_PREV_LOG_DIRS       8
#define MAX_SAFE_MESSAGE_LENGTH 1024
#define MAX_LOG_LINE_LENGTH     2048
#define MAX_DEFERRED_ERRORS     8
#define MAX_DEFERRED_ERROR_LEN  256
#define MAX_LOG_ACTION_DEPTH    4
#define PLUGIN_AUTHORS          "vIr-Dan, Foxhound27, X8ETr1x, Burlindw, TheOGCaptainUndies"
#define PLUGIN_DESCRIPTION      "Logs admin commands and actions to a consolidated daily file."
#define PLUGIN_NAME             "Admin logging"
#define PLUGIN_URL              "https://github.com/Radioactive-Gaming/sm-admin-logging"
#define PLUGIN_VERSION          "2.0.1"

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
        if (IsFakeClient(this.index))
        {
            return false;
        }

        if (this.name[0] == '\0' && IsClientConnected(this.index))
        {
            char name[MAX_NAME_LENGTH];
            GetClientName(this.index, name, sizeof(name));

            if (name[0] != '\0' && !StrEqual(name, "unconnected"))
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

enum struct Logger
{
    bool flushDegraded;       /**< True when the most recent disk flush failed, forcing main-log fallback. */
    bool logDirty;            /**< True when buffered writes are pending disk flush. */
    bool keepMainLog;         /**< Cached boolean state of sm_al_keep_main_log. */
    bool logConsole;          /**< Cached boolean state of sm_al_log_console. */
    bool logMapChanges;       /**< Cached boolean state of sm_al_log_map_changes. */

    char adminLogPath[PLATFORM_MAX_PATH]; /**< Full resolved path to the active daily log file. */
    char currentDate[16];                 /**< Active calendar date formatted as YYYYMMDD. */
    char logDir[PLATFORM_MAX_PATH];       /**< Sanitized log directory relative to addons/sourcemod/. */

    ArrayList deferredErrors; /**< Deferred error queue emitted outside OnLogAction. */
    ArrayList prevLogDirs;    /**< History of previous log directories for retention cleanup. */

    File adminLogFile; /**< Persistent file handle for the active daily admin log. */
    Handle flushTimer; /**< Repeating timer handle that flushes buffered log writes. */

    int logActionDepth; /**< Current re-entrancy recursion depth inside OnLogAction. */
    int nextMidnight;   /**< Unix timestamp of the next scheduled date rollover check. */
    int nextOpenRetry;  /**< Unix timestamp before which failed OpenFile/WriteLine retries are suppressed. */
    int smRootLen;      /**< Character length of the resolved addons/sourcemod/ root path. */
    int maxLogDays;     /**< Cached integer value of sm_al_max_days. */

    /**
     * Closes and frees all active file, timer, and ArrayList handles and
     * resets all logger state fields to their default zero values.
     */
    void Reset()
    {
        delete this.adminLogFile;
        delete this.flushTimer;
        delete this.deferredErrors;
        delete this.prevLogDirs;

        Logger def;
        this = def;
    }

    /**
     * Recursively creates a directory path relative to addons/sourcemod/.
     * Uses restrictive 0700 (448) permissions to prevent group symlink injection.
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

        int startIdx = this.smRootLen;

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

                if (!DirExists(fullPath) && !CreateDirectory(fullPath, 448)) /* 0700 permissions */
                {
                    return false;
                }

                fullPath[i] = origSep;
            }
        }

        if (!DirExists(fullPath) && !CreateDirectory(fullPath, 448))
        {
            return false;
        }

        return DirExists(fullPath);
    }

    /**
     * Flushes and closes the active daily log file handle if currently open.
     */
    void CloseAdminLogFile()
    {
        if (this.adminLogFile != null)
        {
            if (this.logDirty)
            {
                if (this.adminLogFile.Flush())
                {
                    this.flushDegraded = false;
                }

                this.logDirty = false;
            }

            delete this.adminLogFile;
        }
    }

    /**
     * Closes any active log file handle, resets any open-retry cooldown, and
     * rebuilds the cached consolidated daily log file path.
     */
    void RebuildAdminLogPath()
    {
        this.CloseAdminLogFile();
        this.nextOpenRetry = 0;

        if (this.logDir[0] == '\0' || IsProtectedRootLogsDir(this.logDir))
        {
            this.adminLogPath[0] = '\0';
            this.flushDegraded = true;
            return;
        }

        BuildPath(
            Path_SM,
            this.adminLogPath,
            sizeof(this.adminLogPath),
            "%s/L%s.log",
            this.logDir,
            this.currentDate
        );
    }

    /**
     * Adds a prior log directory to the bounded in-memory tracking ring so
     * runtime directory changes continue receiving retention sweeps.
     *
     * @param dir              Relative directory path.
     * @param configsExecuted  True if initial server configs have completed execution.
     */
    void TrackPreviousLogDir(const char[] dir, bool configsExecuted)
    {
        if (this.prevLogDirs == null || IsProtectedRootLogsDir(dir))
        {
            return;
        }

        char cleanDir[PLATFORM_MAX_PATH];
        NormalizeRelativePath(dir, cleanDir, sizeof(cleanDir));

        if (IsProtectedRootLogsDir(cleanDir) || StrEqual(cleanDir, this.logDir, false))
        {
            return;
        }

        /* Case-insensitive duplicate check (essential for Windows paths) */
        if (this.prevLogDirs.FindString(cleanDir, false) != -1)
        {
            return;
        }

        if (this.prevLogDirs.Length >= MAX_PREV_LOG_DIRS)
        {
            char oldestDir[PLATFORM_MAX_PATH];
            this.prevLogDirs.GetString(0, oldestDir, sizeof(oldestDir));

            if (configsExecuted)
            {
                this.CleanOldLogsInDir(oldestDir, GetTime());
            }

            this.prevLogDirs.Erase(0);
        }

        this.prevLogDirs.PushString(cleanDir);
    }

    /**
     * Deletes 'LYYYYMMDD.log' files older than sm_al_max_days inside relDir.
     * Evaluates age using both the YYYYMMDD date encoded in the filename and
     * filesystem FileTime_LastChange so restored/touched files still expire on
     * schedule while clock-skew anomalies are safely bounded.
     * Unconditionally protects the root SourceMod 'logs' folder (and any non-logs
     * path) from automated retention deletion after path normalization so core
     * SourceMod logs can never be purged regardless of trailing slashes or dot prefixes.
     *
     * @param relDir  Directory relative to addons/sourcemod/.
     * @param now     Current Unix timestamp.
     * @return        Number of expired log files deleted.
     */
    int CleanOldLogsInDir(const char[] relDir, int now)
    {
        if (this.maxLogDays <= 0 || IsProtectedRootLogsDir(relDir))
        {
            return 0;
        }

        char cleanRelDir[PLATFORM_MAX_PATH];
        NormalizeRelativePath(relDir, cleanRelDir, sizeof(cleanRelDir));

        if (IsProtectedRootLogsDir(cleanRelDir))
        {
            return 0;
        }

        char filepath[PLATFORM_MAX_PATH];
        int dirLen = BuildPath(Path_SM, filepath, sizeof(filepath), "%s/", cleanRelDir);

        DirectoryListing dir = OpenDirectory(filepath);
        if (dir == null)
        {
            return 0;
        }

        int deletedCount = 0;
        int cutoffTime = now - (this.maxLogDays * 86400);

        char todayStamp[16];
        FormatTime(todayStamp, sizeof(todayStamp), "L%Y%m%d.log", now);
        int todayEpochDays = ParseLogFilenameEpochDays(todayStamp);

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

                if (StrEqual(filepath, this.adminLogPath, false))
                {
                    continue;
                }

                bool isExpired = false;
                int fileEpochDays = ParseLogFilenameEpochDays(filename);

                if (todayEpochDays > 0 && fileEpochDays > 0 && (todayEpochDays - fileEpochDays) > this.maxLogDays)
                {
                    isExpired = true;
                }
                else
                {
                    int lastModified = GetFileTime(filepath, FileTime_LastChange);
                    if (lastModified != -1 && lastModified < cutoffTime)
                    {
                        isExpired = true;
                    }
                }

                if (isExpired && DeleteFile(filepath))
                {
                    deletedCount++;
                }
            }
        }

        delete dir;
        return deletedCount;
    }

    /**
     * Runs retention cleanup across the active log directory and all tracked
     * previous log directories.
     *
     * @param now       Current Unix timestamp.
     * @return          Total number of expired log files deleted.
     */
    int CleanAllTrackedLogDirs(int now)
    {
        int deleted = this.CleanOldLogsInDir(this.logDir, now);

        if (this.prevLogDirs == null)
        {
            return deleted;
        }

        char prevDir[PLATFORM_MAX_PATH];
        int count = this.prevLogDirs.Length;

        for (int i = 0; i < count; i++)
        {
            this.prevLogDirs.GetString(i, prevDir, sizeof(prevDir));

            if (!IsProtectedRootLogsDir(prevDir) && !StrEqual(prevDir, this.logDir, false))
            {
                deleted += this.CleanOldLogsInDir(prevDir, now);
            }
        }

        return deleted;
    }

    /**
     * Sanitizes sm_al_log_dir by stripping empty/dot segments, stripping trailing
     * dots and spaces, blocking '..' parent traversal, Windows reserved device names,
     * and illegal folder characters, confining paths to 'logs/', and ensuring the
     * directory exists.
     *
     * @param logDir  Handle to the sm_al_log_dir ConVar.
     */
    void UpdateLogDirectory(ConVar logDir)
    {
        char rawDir[PLATFORM_MAX_PATH];
        logDir.GetString(rawDir, sizeof(rawDir));
        TrimString(rawDir);

        ReplaceString(rawDir, sizeof(rawDir), "\\", "/");

        char cleanDir[PLATFORM_MAX_PATH];
        char segment[PLATFORM_MAX_PATH];
        int outLen = 0;
        int pos = 0;
        int rawLen = strlen(rawDir);
        bool invalidPath = false;

        while (pos <= rawLen)
        {
            int nextSlash = FindCharInString(rawDir[pos], '/');
            int segLen = (nextSlash == -1) ? (rawLen - pos) : nextSlash;

            if (segLen >= sizeof(segment))
            {
                invalidPath = true;
                break;
            }

            strcopy(segment, segLen + 1, rawDir[pos]);
            TrimString(segment);

            if (segment[0] != '\0' && !StrEqual(segment, "."))
            {
                if (StrEqual(segment, "..") || HasInvalidFolderChars(segment))
                {
                    invalidPath = true;
                    break;
                }

                /* Strip trailing dots and spaces that Win32 path normalization silently drops */
                int trimmedLen = strlen(segment);
                while (trimmedLen > 0 && (segment[trimmedLen - 1] == '.' || segment[trimmedLen - 1] == ' '))
                {
                    segment[--trimmedLen] = '\0';
                }

                if (trimmedLen == 0 || StrEqual(segment, "..") || IsWindowsReservedName(segment))
                {
                    invalidPath = true;
                    break;
                }

                int needed = ((outLen > 0) ? 1 : 0) + trimmedLen;

                if (outLen + needed >= sizeof(cleanDir))
                {
                    invalidPath = true;
                    break;
                }

                if (outLen > 0)
                {
                    cleanDir[outLen++] = '/';
                }

                outLen += strcopy(cleanDir[outLen], sizeof(cleanDir) - outLen, segment);
            }

            if (nextSlash == -1)
            {
                break;
            }

            pos += nextSlash + 1;
        }

        if (invalidPath)
        {
            cleanDir[0] = '\0';
        }

        /* Confine custom log directories strictly under addons/sourcemod/logs/ */
        if (cleanDir[0] == '\0' || (!StrEqual(cleanDir, "logs") && strncmp(cleanDir, "logs/", 5) != 0))
        {
            if (rawDir[0] != '\0')
            {
                ReportLogErrorSafe("Invalid sm_al_log_dir '%s' (must be a valid path inside 'logs/'). Falling back to 'logs/admin_logging'.", rawDir);
            }

            strcopy(this.logDir, sizeof(this.logDir), "logs/admin_logging");
        }
        else
        {
            strcopy(this.logDir, sizeof(this.logDir), cleanDir);
        }

        if (!this.EnsureLogDirectory(this.logDir))
        {
            ReportLogErrorSafe("Failed to create or verify isolated log directory '%s' (check OS write permissions).", this.logDir);
            this.logDir[0] = '\0';
            this.adminLogPath[0] = '\0';
            this.flushDegraded = true;
        }
    }

    /**
     * Updates currentDate and schedules the next date check (capped at 1 hour to
     * stay resilient against Daylight Saving Time transitions). When the calendar
     * date rolls over, rebuilds the log path and purges expired log files.
     *
     * @param configsExecuted  True if initial server configs have completed execution.
     */
    void UpdateDateAndPaths(bool configsExecuted)
    {
        int now = GetTime();
        char stamp[24];
        FormatTime(stamp, sizeof(stamp), "%Y%m%d %H:%M:%S", now);

        stamp[8] = '\0';
        bool dateChanged = !StrEqual(this.currentDate, stamp);
        strcopy(this.currentDate, sizeof(this.currentDate), stamp);

        int hours = StringToInt(stamp[9]);
        int mins  = StringToInt(stamp[12]);
        int secs  = StringToInt(stamp[15]);
        int secsUntilMidnight = 86400 - (hours * 3600 + mins * 60 + secs);
        this.nextMidnight = now + (secsUntilMidnight > 3600 ? 3600 : secsUntilMidnight);

        if (dateChanged && this.logDir[0] != '\0')
        {
            if (!this.EnsureLogDirectory(this.logDir))
            {
                ReportLogErrorSafe("Failed to create or verify isolated log directory '%s' (check OS write permissions).", this.logDir);
                this.logDir[0] = '\0';
                this.adminLogPath[0] = '\0';
                this.flushDegraded = true;
            }
            else
            {
                this.RebuildAdminLogPath();

                if (configsExecuted)
                {
                    this.CleanAllTrackedLogDirs(now);
                }
            }
        }
    }

    /**
     * Formats and appends a timestamped line to the active daily admin log file.
     * Strips all ASCII control characters and neutralizes mid-line log timestamps
     * in a single pass, preserves UTF-8 character boundaries on truncation,
     * verifies disk write success, throttles retries on I/O failure, and returns
     * false on write failure so OnLogAction falls back to the main SourceMod log.
     *
     * @param format    Formatting rules string.
     * @param ...       Variable number of format parameters.
     * @return          True if the line was written to the custom log file, false otherwise.
     */
    bool WriteLogLine(const char[] format, any ...)
    {
        if (this.adminLogPath[0] == '\0')
        {
            return false;
        }

        char line[MAX_LOG_LINE_LENGTH];
        FormatTime(line, sizeof(line), "L %m/%d/%Y - %H:%M:%S: ");
        int written = VFormat(line[24], sizeof(line) - 24, format, 3);

        int totalLen = 24 + written;

        /* Prevent split multi-byte UTF-8 sequences if VFormat truncated at buffer end */
        if (totalLen >= sizeof(line) - 1)
        {
            TrimIncompleteUtf8(line, 24, sizeof(line) - 1);
        }

        /* Single-pass sanitization: strip ASCII control characters and neutralize
         * mid-line timestamps ("L MM/DD/YYYY - HH:MM:SS:") in one traversal. */
        int lineLen = strlen(line);
        for (int i = 24; i < lineLen; i++)
        {
            char ch = line[i];

            /* Using hex char literals + range guard for UTF-8 safety */
            if ((ch > '\0' && ch < '\x20') || ch == '\x7F')
            {
                line[i] = ' ';
            }
            else if ((ch == 'L' || ch == 'l') && i + 23 < lineLen && line[i + 1] == ' ')
            {
                if (IsCharNumeric(line[i + 2]) && IsCharNumeric(line[i + 3])
                    && line[i + 4] == '/'
                    && IsCharNumeric(line[i + 5]) && IsCharNumeric(line[i + 6])
                    && line[i + 7] == '/'
                    && IsCharNumeric(line[i + 8]) && IsCharNumeric(line[i + 9])
                    && IsCharNumeric(line[i + 10]) && IsCharNumeric(line[i + 11])
                    && line[i + 12] == ' ' && line[i + 13] == '-' && line[i + 14] == ' '
                    && IsCharNumeric(line[i + 15]) && IsCharNumeric(line[i + 16])
                    && line[i + 17] == ':'
                    && IsCharNumeric(line[i + 18]) && IsCharNumeric(line[i + 19])
                    && line[i + 20] == ':'
                    && IsCharNumeric(line[i + 21]) && IsCharNumeric(line[i + 22])
                    && line[i + 23] == ':')
                {
                    line[i + 23] = '_';
                    i += 23;
                }
            }
        }

        if (this.adminLogFile == null)
        {
            int now = GetTime();
            if (now < this.nextOpenRetry)
            {
                return false;
            }

            char fullLogDir[PLATFORM_MAX_PATH];
            BuildPath(Path_SM, fullLogDir, sizeof(fullLogDir), "%s", this.logDir);

            if (!DirExists(fullLogDir))
            {
                this.nextOpenRetry = now + 5;
                ReportLogErrorSafe("Log directory '%s' is missing; refusing to open log file.", fullLogDir);
                return false;
            }

            this.adminLogFile = OpenFile(this.adminLogPath, "a");
            if (this.adminLogFile == null)
            {
                this.nextOpenRetry = now + 5;
                ReportLogErrorSafe("Failed to open admin log file '%s' for writing; falling back to main SourceMod log.", this.adminLogPath);
                return false;
            }

            this.nextOpenRetry = 0;
        }

        if (this.adminLogFile.WriteLine("%s", line))
        {
            this.logDirty = true;
            return true;
        }

        /* Close broken file handle on I/O error (e.g., ENOSPC / read-only remount) and rate-limit retries */
        delete this.adminLogFile;
        this.logDirty = false;
        this.flushDegraded = true;
        this.nextOpenRetry = GetTime() + 5;

        ReportLogErrorSafe("Failed to write to admin log file '%s'; falling back to main SourceMod log.", this.adminLogPath);
        return false;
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
     */
    void UpdateMinFlags(ConVar cvMinFlags)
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
                ReportLogErrorSafe("Invalid admin flag character '%c' in sm_al_min_flags ('%s'). Failing closed to requiring root ('z') flag.", flagStr[i], flagStr);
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
     */
    void UpdateIgnoredPlugins(ConVar cvIgnorePlugins)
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
            ReportLogErrorSafe("sm_al_ignore_plugins exceeds maximum length (%d bytes); discarding truncated trailing entry.", sizeof(rawList) - 1);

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
                ReportLogErrorSafe("Ignoring overly long entry in sm_al_ignore_plugins (exceeds %d characters).", sizeof(entry) - 1);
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
                            ReportLogErrorSafe("Ignoring overly long entry in sm_al_ignore_plugins after '.smx' suffix (exceeds %d characters).", sizeof(entry) - 1);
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

/* ============================================================================
 * Globals
 * ============================================================================ */

Logger g_Logger;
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

    /* Initialize cached ConVar values and directory paths */
    char smRoot[PLATFORM_MAX_PATH];
    g_Logger.smRootLen           = BuildPath(Path_SM, smRoot, sizeof(smRoot), "");
    g_Logger.keepMainLog         = g_cvKeepMainLog.BoolValue;
    g_Logger.logConsole          = g_cvLogConsole.BoolValue;
    g_Logger.logMapChanges       = g_cvLogMapChanges.BoolValue;
    g_Logger.maxLogDays          = g_cvMaxLogDays.IntValue;
    g_Logger.deferredErrors      = new ArrayList(ByteCountToCells(MAX_DEFERRED_ERROR_LEN));
    g_Logger.prevLogDirs         = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
    g_PluginState.ignoredPlugins = new StringMap();

    g_PluginState.UpdateIgnoredPlugins(g_cvIgnorePlugins);
    g_PluginState.UpdateMinFlags(g_cvMinFlags);
    g_Logger.UpdateLogDirectory(g_cvLogDir);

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

    AutoExecConfig(true, "plugin.sm-admin-logging");
    g_Logger.UpdateDateAndPaths(g_PluginState.configsExecuted);

    /* Initialize client slot indices and cache SteamIDs on late-load */
    for (int i = 1; i <= MaxClients; i++)
    {
        g_Player[i].index = i;

        if (IsClientConnected(i) && !IsFakeClient(i))
        {
            g_Player[i].CacheClientAuth();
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
        g_Logger.CleanAllTrackedLogDirs(GetTime());
    }

    if (g_Logger.flushTimer == null)
    {
        g_Logger.flushTimer = CreateTimer(5.0, Timer_FlushAdminLog, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    }
}

/**
 * Called when the map starts. Checks whether the calendar date has rolled
 * past midnight, updates the active log file path if needed, and optionally
 * logs a map-start marker via WriteAdminLog for consistent SIEM schema formatting.
 */
public void OnMapStart()
{
    if (GetTime() >= g_Logger.nextMidnight)
    {
        g_Logger.UpdateDateAndPaths(g_PluginState.configsExecuted);
    }

    if (g_Logger.logMapChanges)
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
    if (!IsFakeClient(client))
    {
        GetClientName(client, g_Player[client].name, sizeof(g_Player[client].name));
        g_Player[client].CacheClientAuth();
    }
}

/**
 * Called when the plugin is about to be unloaded. Stops the periodic flush
 * timer, flushes and closes the open log file, and frees the ignored plugins map.
 */
public void OnPluginEnd()
{
    delete g_Logger.flushTimer;
    FlushDeferredErrors();
    g_Logger.CloseAdminLogFile();
    delete g_Logger.deferredErrors;
    delete g_Logger.prevLogDirs;
    delete g_PluginState.ignoredPlugins;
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

    if (g_Logger.logActionDepth <= 0 || g_Logger.deferredErrors == null)
    {
        LogError("%s", formatted);
        return;
    }

    if (g_Logger.deferredErrors.Length < MAX_DEFERRED_ERRORS)
    {
        g_Logger.deferredErrors.PushString(formatted);
    }
}

/**
 * Flushes any queued errors accumulated while inside OnLogAction.
 */
void FlushDeferredErrors()
{
    if (g_Logger.logActionDepth > 0 || g_Logger.deferredErrors == null || g_Logger.deferredErrors.Length == 0)
    {
        return;
    }

    char errorMsg[MAX_DEFERRED_ERROR_LEN];
    int count = g_Logger.deferredErrors.Length;

    for (int i = 0; i < count; i++)
    {
        g_Logger.deferredErrors.GetString(i, errorMsg, sizeof(errorMsg));
        LogError("%s", errorMsg);
    }

    g_Logger.deferredErrors.Clear();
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
        g_Logger.keepMainLog = convar.BoolValue;
    }
    else if (convar == g_cvMaxLogDays)
    {
        int prevDays = g_Logger.maxLogDays;
        g_Logger.maxLogDays = convar.IntValue;

        if (g_PluginState.configsExecuted && g_Logger.maxLogDays > 0 && (prevDays <= 0 || g_Logger.maxLogDays < prevDays))
        {
            g_Logger.CleanAllTrackedLogDirs(GetTime());
        }
    }
    else if (convar == g_cvLogConsole)
    {
        g_Logger.logConsole = convar.BoolValue;
    }
    else if (convar == g_cvMinFlags)
    {
        g_PluginState.UpdateMinFlags(g_cvMinFlags);
    }
    else if (convar == g_cvLogDir)
    {
        char prevDir[PLATFORM_MAX_PATH];
        strcopy(prevDir, sizeof(prevDir), g_Logger.logDir);

        g_Logger.UpdateLogDirectory(g_cvLogDir);
        g_Logger.RebuildAdminLogPath();

        if (!IsProtectedRootLogsDir(prevDir) && !StrEqual(prevDir, g_Logger.logDir, false))
        {
            g_Logger.TrackPreviousLogDir(prevDir, g_PluginState.configsExecuted);

            if (g_PluginState.configsExecuted)
            {
                g_Logger.CleanOldLogsInDir(prevDir, GetTime());
            }
        }
    }
    else if (convar == g_cvLogMapChanges)
    {
        g_Logger.logMapChanges = convar.BoolValue;
    }
    else if (convar == g_cvIgnorePlugins)
    {
        g_PluginState.UpdateIgnoredPlugins(g_cvIgnorePlugins);
    }
}

/**
 * Normalizes a relative path by converting backslashes, collapsing duplicate
 * '//' and embedded '/./' segments, stripping leading slashes and './' prefixes,
 * and removing trailing '/' or '/.' segments.
 *
 * @param rawPath   Input relative path.
 * @param outPath   Normalized output buffer.
 * @param maxlen    Maximum length of output buffer.
 */
void NormalizeRelativePath(const char[] rawPath, char[] outPath, int maxlen)
{
    strcopy(outPath, maxlen, rawPath);
    TrimString(outPath);
    ReplaceString(outPath, maxlen, "\\", "/");

    while (ReplaceString(outPath, maxlen, "//", "/") > 0) {}
    while (ReplaceString(outPath, maxlen, "/./", "/") > 0) {}

    while (outPath[0] == '/' || (outPath[0] == '.' && outPath[1] == '/'))
    {
        if (outPath[0] == '/')
        {
            strcopy(outPath, maxlen, outPath[1]);
        }
        else
        {
            strcopy(outPath, maxlen, outPath[2]);
        }
    }

    int len = strlen(outPath);
    while (len > 0)
    {
        if (outPath[len - 1] == '/')
        {
            outPath[--len] = '\0';
        }
        else if (len >= 2 && outPath[len - 2] == '/' && outPath[len - 1] == '.')
        {
            len -= 2;
            outPath[len] = '\0';
        }
        else
        {
            break;
        }
    }
}

/**
 * Checks whether a relative directory path resolves to the protected root
 * SourceMod 'logs' folder (or is empty / outside 'logs/'), preventing
 * automated retention cleanup from ever purging core SourceMod logs.
 *
 * @param relDir    Directory relative to addons/sourcemod/.
 * @return          True if the path must be protected from log cleanup.
 */
bool IsProtectedRootLogsDir(const char[] relDir)
{
    if (relDir[0] == '\0')
    {
        return true;
    }

    char norm[PLATFORM_MAX_PATH];
    NormalizeRelativePath(relDir, norm, sizeof(norm));

    if (norm[0] == '\0' || StrEqual(norm, ".") || StrEqual(norm, "logs", false))
    {
        return true;
    }

    return (strncmp(norm, "logs/", 5, false) != 0);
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
    NormalizeRelativePath(rawPath, outPath, maxlen);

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
 * in g_Logger.adminLogFile to disk.
 *
 * @param client    Client index executing the command (0 for server console).
 * @param args      Number of command arguments.
 * @return          Plugin_Handled.
 */
public Action Command_FlushAdminLog(int client, int args)
{
    if (g_Logger.adminLogFile == null)
    {
        ReplyToCommand(client, "[Admin Logging] No active log file handle is currently open (path: %s).", g_Logger.adminLogPath);
        return Plugin_Handled;
    }

    if (g_Logger.logDirty)
    {
        if (g_Logger.adminLogFile.Flush())
        {
            g_Logger.logDirty = false;
            g_Logger.flushDegraded = false;
            ReplyToCommand(client, "[Admin Logging] Flushed buffered admin log entries to '%s'.", g_Logger.adminLogPath);
        }
        else
        {
            LogError("Failed to flush admin log file '%s' to disk.", g_Logger.adminLogPath);
            ReplyToCommand(client, "[Admin Logging] Error flushing admin log '%s' to disk.", g_Logger.adminLogPath);
        }
    }
    else
    {
        ReplyToCommand(client, "[Admin Logging] Admin log '%s' is already up to date.", g_Logger.adminLogPath);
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
    if (g_Logger.maxLogDays <= 0)
    {
        ReplyToCommand(client, "[Admin Logging] Log retention cleanup is disabled (sm_al_max_days = 0).");
        return Plugin_Handled;
    }

    int deleted = g_Logger.CleanAllTrackedLogDirs(GetTime());
    ReplyToCommand(client, "[Admin Logging] Cleanup complete: deleted %d expired log file(s) older than %d day(s).", deleted, g_Logger.maxLogDays);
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
        char ch = dest[i];

        if ((ch > '\0' && ch < '\x20') || ch == '\x7F')
        {
            dest[i] = ' ';
        }
        else
        {
            switch (ch)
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
 * Checks whether a path segment matches a Windows reserved DOS device name
 * (CON, PRN, AUX, NUL, COM1-COM9, LPT1-LPT9), including forms with extensions
 * such as "NUL.txt" or "CON.log".
 *
 * @param segment   Single directory segment name (already trimmed of trailing dots/spaces).
 * @return          True if the segment is a reserved device name.
 */
bool IsWindowsReservedName(const char[] segment)
{
    char base[16];
    int baseLen = 0;

    for (int i = 0; segment[i] != '\0' && segment[i] != '.'; i++)
    {
        if (baseLen >= sizeof(base) - 1)
        {
            return false;
        }
        base[baseLen++] = CharToUpper(segment[i]);
    }
    base[baseLen] = '\0';

    if (baseLen == 3)
    {
        return (StrEqual(base, "CON")
            || StrEqual(base, "PRN")
            || StrEqual(base, "AUX")
            || StrEqual(base, "NUL")
        );
    }

    if (baseLen == 4 && base[3] >= '1' && base[3] <= '9')
    {
        return (strncmp(base, "COM", 3) == 0 || strncmp(base, "LPT", 3) == 0);
    }

    return false;
}

/**
 * Computes the integer calendar day number (days since 1970-01-01) for a
 * Gregorian date using Howard Hinnant's civil-from-days inverse algorithm.
 * Returns -1 if the calendar components are invalid (e.g. month 13 or day 32).
 *
 * @param year      4-digit Gregorian year (>= 1970).
 * @param month     Month (1-12).
 * @param day       Day of month (1-31).
 * @return          Days since Unix epoch, or -1 if invalid.
 */
int CivilDateToEpochDays(int year, int month, int day)
{
    if (year < 1970 || month < 1 || month > 12 || day < 1 || day > 31)
    {
        return -1;
    }

    static const int daysInMonth[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    int maxDay = daysInMonth[month - 1];
    if (month == 2 && ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)))
    {
        maxDay = 29;
    }

    if (day > maxDay)
    {
        return -1;
    }

    int y = year - (month <= 2 ? 1 : 0);
    int era = y / 400;
    int yoe = y - era * 400;
    int doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
    int doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    return era * 146097 + doe - 719468;
}

/**
 * Parses the YYYYMMDD date encoded in an 'LYYYYMMDD.log' filename into Unix
 * epoch days.
 *
 * @param filename  Log filename (already verified to match LYYYYMMDD.log).
 * @return          Days since Unix epoch, or -1 if the encoded date is invalid.
 */
int ParseLogFilenameEpochDays(const char[] filename)
{
    int year  = (filename[1] - '0') * 1000
        + (filename[2] - '0') * 100
        + (filename[3] - '0') * 10
        + (filename[4] - '0');
    int month = (filename[5] - '0') * 10 + (filename[6] - '0');
    int day   = (filename[7] - '0') * 10 + (filename[8] - '0');

    return CivilDateToEpochDays(year, month, day);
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

    if (client == 0)
    {
        strcopy(executorPrefix, sizeof(executorPrefix), " [CONSOLE]");
    }
    else
    {
        bool clientConnected = IsClientConnected(client);

        if (clientConnected)
        {
            g_Player[client].CacheClientAuth();
        }

        char rawClientName[MAX_NAME_LENGTH];

        if (clientConnected)
        {
            GetClientName(client, rawClientName, sizeof(rawClientName));
            if (rawClientName[0] != '\0' && !StrEqual(rawClientName, "unconnected"))
            {
                strcopy(g_Player[client].name, sizeof(g_Player[client].name), rawClientName);
            }
            else if (g_Player[client].name[0] != '\0')
            {
                strcopy(rawClientName, sizeof(rawClientName), g_Player[client].name);
            }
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
    }

    if (target > 0 && target <= MaxClients && target != client && IsClientConnected(target))
    {
        bool isBot = IsFakeClient(target);

        if (!isBot)
        {
            g_Player[target].CacheClientAuth();
        }

        char rawTargetName[MAX_NAME_LENGTH];
        GetClientName(target, rawTargetName, sizeof(rawTargetName));

        if (rawTargetName[0] != '\0' && !StrEqual(rawTargetName, "unconnected"))
        {
            strcopy(g_Player[target].name, sizeof(g_Player[target].name), rawTargetName);
        }
        else if (g_Player[target].name[0] != '\0')
        {
            strcopy(rawTargetName, sizeof(rawTargetName), g_Player[target].name);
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

        return g_Logger.WriteLogLine(
            "[%s]%s %s (Target: %s <%s>)",
            safeLogtag,
            executorPrefix,
            safeMessage,
            safeTargetName,
            targetAuth
        );
    }

    return g_Logger.WriteLogLine("[%s]%s %s", safeLogtag, executorPrefix, safeMessage);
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
    if (g_Logger.logActionDepth >= MAX_LOG_ACTION_DEPTH)
    {
        return Plugin_Continue;
    }

    g_Logger.logActionDepth++;
    Action result = HandleLogAction(source, ident, client, target, message);
    g_Logger.logActionDepth--;

    if (g_Logger.logActionDepth == 0)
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
    if (GetTime() >= g_Logger.nextMidnight)
    {
        g_Logger.UpdateDateAndPaths(g_PluginState.configsExecuted);
    }

    if (client == 0)
    {
        if (!g_Logger.logConsole)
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

    return (g_Logger.keepMainLog || g_Logger.flushDegraded) ? Plugin_Continue : Plugin_Handled;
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

    if (g_Logger.adminLogFile != null && g_Logger.logDirty)
    {
        if (g_Logger.adminLogFile.Flush())
        {
            g_Logger.logDirty = false;
            g_Logger.flushDegraded = false;
        }
        else
        {
            LogError("Periodic flush failed for admin log file '%s'; closing handle and mirroring to main log.", g_Logger.adminLogPath);
            delete g_Logger.adminLogFile;
            g_Logger.logDirty = false;
            g_Logger.flushDegraded = true;
            g_Logger.nextOpenRetry = GetTime() + 5;
        }
    }

    return Plugin_Continue;
}
