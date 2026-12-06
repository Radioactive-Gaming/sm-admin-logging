#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>

#define PLUGIN_VERSION "1.2.0"

ConVar g_cvKeepMainLog;


public Plugin myinfo =
{
    name = "Admin logging",
    author = "vIr-Dan, Foxhound27, X8ETr1x, TheOGCaptainUndies",
    description = "Logs to admin_STEAMID",
    version = PLUGIN_VERSION,
    url = "https://github.com/Radioactive-Gaming/sm-admin-logging"
};

public void OnPluginStart()
{
    CreateConVar("sm_al_version", PLUGIN_VERSION, "The version of 'admin logging' running.", FCVAR_SPONLY|FCVAR_REPLICATED);
    g_cvKeepMainLog = CreateConVar("sm_al_keep_main_log", "0", "Whether to also log admin actions to the main SourceMod log (1 = Yes, 0 = No).", FCVAR_NONE, true, 0.0, true, 1.0);

    AutoExecConfig(true, "admin_logging");
}

public Action OnLogAction(Handle source, Identity ident, int client, int target, const char[] message)
{
    /* If there is no client or they're not an admin, we don't care. */
    if (client < 1 || !IsClientConnected(client) || GetUserAdmin(client) == INVALID_ADMIN_ID)
    {
        return Plugin_Continue;
    }

    char logtag[64];

    /* At the moment extensions can't be passed through here yet,
    * so we only bother with plugins, and use "SM" for anything else.
    */
    if (ident == Identity_Plugin)
    {
        GetPluginFilename(source, logtag, sizeof(logtag));
    }
    else
    {
        strcopy(logtag, sizeof(logtag), "SM");
    }

    /* ':' is not a valid filesystem token on Windows so we replace
    * it with '-' to keep the file names readable.
    */
    char steamid[32];
    if (!GetClientAuthId(client, AuthId_Steam3, steamid, sizeof(steamid), false))
    {
        strcopy(steamid, sizeof(steamid), "UNKNOWN");
    }

    ReplaceString(steamid, sizeof(steamid), ":", "-");
    ReplaceString(steamid, sizeof(steamid), "[", "");
    ReplaceString(steamid, sizeof(steamid), "]", "");

    /* Prefix our file with the word 'admin_' */
    char file[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, file, sizeof(file), "logs/admin_%s.log", steamid);

    /* Finally, write to the log file with the log tag we deduced. */
    LogToFileEx(file, "[%s] %s", logtag, message);

    /* Allow or block Core from re-logging this based on ConVar. */
    return g_cvKeepMainLog.BoolValue ? Plugin_Continue : Plugin_Handled;
}
