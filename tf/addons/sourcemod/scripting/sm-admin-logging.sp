#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define PLUGIN_VERSION "2.0.0"

ConVar g_cvKeepMainLog;
ConVar g_cvMaxLogDays;

char g_sCurrentDate[16];
char g_sAdminSteamID[MAXPLAYERS + 1][32];
char g_sAdminLogPath[MAXPLAYERS + 1][PLATFORM_MAX_PATH];
char g_sClientAuth2[MAXPLAYERS + 1][32];
char g_sClientAuth3[MAXPLAYERS + 1][32];
int g_iNextMidnight;


public Plugin myinfo =
{
    name = "Admin logging",
    author = "vIr-Dan, Foxhound27, X8ETr1x, TheOGCaptainUndies",
    description = "Logs admin commands and action to a file.",
    version = PLUGIN_VERSION,
    url = "https://github.com/Radioactive-Gaming/sm-admin-logging"
};

public void OnPluginStart()
{
    CreateConVar("sm_al_version", PLUGIN_VERSION, "The version of 'admin logging' running.", FCVAR_NOTIFY|FCVAR_DONTRECORD);
    g_cvKeepMainLog = CreateConVar("sm_al_keep_main_log", "0", "Whether to also log admin actions to the main SourceMod log (1 = Yes, 0 = No).", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvMaxLogDays = CreateConVar("sm_al_max_days", "30", "Delete admin log files older than this many days on map start (0 = Disable).", FCVAR_NONE, true, 0.0);

    AutoExecConfig(true, "admin_logging");
    UpdateDateAndPaths();

    // Populate caches for players already connected if late-loaded
    char auth[32];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientConnected(i) && IsClientAuthorized(i) && !IsFakeClient(i))
        {
            if (GetClientAuthId(i, AuthId_Steam2, auth, sizeof(auth), false))
            {
                OnClientAuthorized(i, auth);
            }
            CacheAdminSteamID(i);
        }
    }
}

public void OnMapStart()
{
    if (GetTime() >= g_iNextMidnight)
    {
        UpdateDateAndPaths();
    }

    int maxDays = g_cvMaxLogDays.IntValue;
    if (maxDays <= 0)
    {
        return;
    }

    char filepath[PLATFORM_MAX_PATH];
    int dirLen = BuildPath(Path_SM, filepath, sizeof(filepath), "logs/");

    DirectoryListing dir = OpenDirectory(filepath);
    if (dir == null)
    {
        return;
    }

    int cutoffTime = GetTime() - (maxDays * 86400);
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
            if (lastModified != -1 && !(lastModified >= cutoffTime))
            {
                DeleteFile(filepath);
            }
        }
    }

    delete dir;
}

public void OnClientAuthorized(int client, const char[] auth)
{
    if (!IsFakeClient(client))
    {
        strcopy(g_sClientAuth2[client], sizeof(g_sClientAuth2[]), auth);
        GetClientAuthId(client, AuthId_Steam3, g_sClientAuth3[client], sizeof(g_sClientAuth3[]), false);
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
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientConnected(i) && IsClientAuthorized(i))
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
}

public void OnClientDisconnect_Post(int client)
{
    g_sAdminSteamID[client][0] = '\0';
    g_sAdminLogPath[client][0] = '\0';
    g_sClientAuth2[client][0] = '\0';
    g_sClientAuth3[client][0] = '\0';
}

void CacheAdminSteamID(int client)
{
    if (IsFakeClient(client) || GetUserAdmin(client) == INVALID_ADMIN_ID)
    {
        g_sAdminSteamID[client][0] = '\0';
        g_sAdminLogPath[client][0] = '\0';
        return;
    }

    char steamid[32];
    if (!GetClientAuthId(client, AuthId_Steam3, steamid, sizeof(steamid), true)
        && !GetClientAuthId(client, AuthId_Steam3, steamid, sizeof(steamid), false))
    {
        strcopy(steamid, sizeof(steamid), "UNKNOWN");
    }

    int out = 0;
    for (int i = 0; steamid[i] != '\0' && out < sizeof(g_sAdminSteamID[]) - 1; i++)
    {
        char c = steamid[i];
        if (c == '[' || c == ']')
        {
            continue;
        }
        if (c == ':')
        {
            c = '-';
        }
        g_sAdminSteamID[client][out++] = c;
    }
    g_sAdminSteamID[client][out] = '\0';

    BuildPath(Path_SM, g_sAdminLogPath[client], sizeof(g_sAdminLogPath[]), "logs/admin_%s_%s.log", g_sAdminSteamID[client], g_sCurrentDate);
}

void UpdateDateAndPaths()
{
    int now = GetTime();
    char stamp[24];
    FormatTime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", now);

    stamp[10] = '\0';
    strcopy(g_sCurrentDate, sizeof(g_sCurrentDate), stamp);

    int hours = StringToInt(stamp[11]);
    int mins = StringToInt(stamp[14]);
    int secs = StringToInt(stamp[17]);
    int secsUntilMidnight = 86400 - (hours * 3600 + mins * 60 + secs);
    g_iNextMidnight = now + (secsUntilMidnight > 3600 ? 3600 : secsUntilMidnight);

    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_sAdminSteamID[i][0] != '\0')
        {
            BuildPath(Path_SM, g_sAdminLogPath[i], sizeof(g_sAdminLogPath[]), "logs/admin_%s_%s.log", g_sAdminSteamID[i], g_sCurrentDate);
        }
    }
}


public Action OnLogAction(Handle source, Identity ident, int client, int target, const char[] message)
{
    if (client < 1 || client > MaxClients || g_sAdminLogPath[client][0] == '\0')
    {
        return Plugin_Continue;
    }

    // Ensure midnight rollovers are caught even on long-running maps
    if (GetTime() >= g_iNextMidnight)
    {
        UpdateDateAndPaths();
    }

    char logtag[PLATFORM_MAX_PATH];
    if (ident == Identity_Plugin)
    {
        GetPluginFilename(source, logtag, sizeof(logtag));
    }
    else
    {
        strcopy(logtag, sizeof(logtag), "SM");
    }

    // Append target details if a distinct valid target was passed and isn't already in the message
    if (target > 0 && target <= MaxClients && target != client && IsClientConnected(target))
    {
        bool hasSteam2 = (g_sClientAuth2[target][0] != '\0' && StrContains(message, g_sClientAuth2[target]) != -1);
        bool hasSteam3 = (g_sClientAuth3[target][0] != '\0' && StrContains(message, g_sClientAuth3[target]) != -1);

        if (!hasSteam2 && !hasSteam3)
        {
            LogToFileEx(g_sAdminLogPath[client], "[%s] %s (Target: %L)", logtag, message, target);
            return g_cvKeepMainLog.BoolValue ? Plugin_Continue : Plugin_Handled;
        }
    }

    LogToFileEx(g_sAdminLogPath[client], "[%s] %s", logtag, message);

    return g_cvKeepMainLog.BoolValue ? Plugin_Continue : Plugin_Handled;
}
