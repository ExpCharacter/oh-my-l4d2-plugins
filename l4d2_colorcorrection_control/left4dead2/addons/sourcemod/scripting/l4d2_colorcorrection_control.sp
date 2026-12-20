/*
 * l4d2_colorcorrection_control
 * Copyright (C) 2026 ExpCharacter
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
// Written with ChatGPT 6.1 sol high + deepseek flash.
#pragma semicolon 1
#pragma newdecls required
#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <sendproxy>
#define VERSION "2.0"
// Force the client falloff factor to 1.0 so the final weight
// (flCurWeight * (1 - weight)) becomes exactly 0.0 even mid-fade.
#define CC_OVERRIDE_MIN_FALLOFF -3.0
#define CC_OVERRIDE_MAX_FALLOFF -2.0
#define CMD_COOLDOWN 0.5
#define PREF_MAP_LIMIT 1024
public Plugin myinfo =
{
    name = "L4D2 Color Correction Control",
    author = "ExpCharacter",
    description = "Players toggle map color correction with !cc",
    version = VERSION,
    url = "https://github.com/ExpCharacter/oh-my-l4d2-plugins"
};
ConVar g_cvEnable, g_cvAnnounce;
bool g_bEnabled = true, g_bAnnounce = true, g_bLateLoad = false;
StringMap g_Prefs;     // Steam2 AuthID -> 0/1, bounded by PREF_MAP_LIMIT.
ArrayList g_Cc, g_Vol; // color_correction / color_correction_volume entrefs.
int g_offMin = -1, g_offMax = -1, g_offVol = -1;
bool g_Want[MAXPLAYERS + 1], g_Toggled[MAXPLAYERS + 1];
float g_LastCmd[MAXPLAYERS + 1];
int g_Act[MAXPLAYERS + 1], g_ActPos[MAXPLAYERS + 1], g_ActCount = 0;
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;
    return APLRes_Success;
}
public void OnPluginStart()
{
    CreateConVar("l4d2_colorcorrection_control_version", VERSION, "CC toggle version", FCVAR_NOTIFY | FCVAR_DONTRECORD);
    g_cvEnable = CreateConVar("l4d2_colorcorrection_control_enable", "1", "Enable the plugin.", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvAnnounce = CreateConVar("l4d2_colorcorrection_control_announce", "1", "Show the !cc hint after a player joins.", FCVAR_NONE, true, 0.0, true, 1.0);
    g_bEnabled = g_cvEnable.BoolValue;
    g_bAnnounce = g_cvAnnounce.BoolValue;
    g_cvEnable.AddChangeHook(OnEnableCvarChanged);
    g_cvAnnounce.AddChangeHook(OnAnnounceCvarChanged);
    RegConsoleCmd("sm_cc", Cmd_ToggleCC, "切换地图色彩修正");
    g_Prefs = new StringMap();
    g_Cc = new ArrayList();
    g_Vol = new ArrayList();
    for (int i = 0; i <= MAXPLAYERS; i++)
        g_ActPos[i] = -1;
    HookEvent("round_start", Event_RoundStart);
    AutoExecConfig(true, "l4d2_colorcorrection_control");
    g_offMin = FindSendPropInfo("CColorCorrection", "m_MinFalloff");
    g_offMax = FindSendPropInfo("CColorCorrection", "m_MaxFalloff");
    if (g_offMin <= 0 || g_offMax <= 0)
        SetFailState("CColorCorrection falloff offsets not found (min=%d, max=%d).", g_offMin, g_offMax);
    g_offVol = FindSendPropInfo("CColorCorrectionVolume", "m_bEnabled");
    if (g_offVol <= 0)
        LogError("CColorCorrectionVolume::m_bEnabled offset not found; volume filters will not be controlled.");
    if (g_bLateLoad)
    {
        Scan(false);
        for (int client = 1; client <= MaxClients; client++)
        {
            if (!IsClientInGame(client) || IsFakeClient(client))
                continue;
            LoadPref(client);
            SyncClientActiveState(client, false);
        }
        if (g_bEnabled && g_ActCount > 0)
            MarkAllDirty();
    }
}
public void OnPluginEnd()
{
    bool hadActive = (g_ActCount > 0);
    g_ActCount = 0;
    for (int i = 0; i <= MAXPLAYERS; i++)
    {
        g_ActPos[i] = -1;
        g_Want[i] = false;
    }
    if (hadActive && g_bEnabled && (g_Cc.Length > 0 || g_Vol.Length > 0))
        MarkAllDirty();
}
public void OnMapStart()
{
    g_Cc.Clear(); g_Vol.Clear();
    for (int i = 0; i <= MAXPLAYERS; i++) g_LastCmd[i] = 0.0; // GetGameTime() restarts at 0.
    Scan(false);
    CreateTimer(0.5, Timer_LateScan, _, TIMER_FLAG_NO_MAPCHANGE);
}
public void OnMapEnd()
{
    g_Cc.Clear(); g_Vol.Clear(); for (int i = 0; i <= MAXPLAYERS; i++) g_LastCmd[i] = 0.0;
}
public Action Timer_LateScan(Handle timer)
{
    Scan(true);
    return Plugin_Stop;
}
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    RequestFrame(Frame_RoundScan);
}
public void Frame_RoundScan(any data)
{
    Scan(true);
}
public void OnEntityCreated(int entity, const char[] classname)
{
    if (entity <= MaxClients) return;
    if (StrEqual(classname, "color_correction") || (g_offVol > 0 && StrEqual(classname, "color_correction_volume")))
        SDKHook(entity, SDKHook_SpawnPost, Hook_SpawnPost);
}
public void Hook_SpawnPost(int entity)
{
    SDKUnhook(entity, SDKHook_SpawnPost, Hook_SpawnPost);
    if (!IsValidEntity(entity)) return;
    int ref = EntIndexToEntRef(entity);
    if (HasEntProp(entity, Prop_Send, "m_MinFalloff"))
    {
        if (g_Cc.FindValue(ref) == -1) g_Cc.Push(ref);
        if (g_bEnabled && g_ActCount > 0) MarkDirty(entity, g_offMin, g_offMax);
    }
    else
    {
        if (g_Vol.FindValue(ref) == -1) g_Vol.Push(ref);
        if (g_bEnabled && g_ActCount > 0) MarkDirty(entity, g_offVol);
    }
}
public void OnEntityDestroyed(int entity)
{
    if (entity == -1) return;
    int ref = (entity < 0) ? entity : EntIndexToEntRef(entity);
    int pos = g_Cc.FindValue(ref);
    if (pos != -1) g_Cc.Erase(pos);
    pos = g_Vol.FindValue(ref);
    if (pos != -1) g_Vol.Erase(pos);
}
void MarkDirty(int entity, int off1, int off2 = -1)
{
    if (entity <= 0 || !IsValidEntity(entity)) return;
    ChangeEdictState(entity, off1);
    if (off2 > 0) ChangeEdictState(entity, off2);
}
void Collect(ArrayList list, const char[] cls, int off1, int off2, bool markNew)
{
    for (int i = list.Length - 1; i >= 0; i--)
        if (EntRefToEntIndex(list.Get(i)) == INVALID_ENT_REFERENCE) list.Erase(i);
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, cls)) != -1)
    {
        int ref = EntIndexToEntRef(ent);
        if (list.FindValue(ref) != -1) continue;
        list.Push(ref);
        if (markNew && g_bEnabled && g_ActCount > 0) MarkDirty(ent, off1, off2);
    }
}
void Scan(bool markNew)
{
    Collect(g_Cc, "color_correction", g_offMin, g_offMax, markNew);
    if (g_offVol > 0) Collect(g_Vol, "color_correction_volume", g_offVol, -1, markNew);
}
void MarkList(ArrayList list, int off1, int off2)
{
    for (int i = list.Length - 1; i >= 0; i--)
    {
        int entity = EntRefToEntIndex(list.Get(i));
        if (entity == INVALID_ENT_REFERENCE) { list.Erase(i); continue; }
        MarkDirty(entity, off1, off2);
    }
}
void MarkAllDirty()
{
    MarkList(g_Cc, g_offMin, g_offMax);
    MarkList(g_Vol, g_offVol, -1);
}
public void OnSendProxyPre()
{
    if (!g_bEnabled || g_ActCount == 0) return;
    int ccLen = g_Cc.Length, volLen = g_Vol.Length;
    if (ccLen == 0 && volLen == 0) return;
    for (int i = 0; i < ccLen; i++)
    {
        int ref = g_Cc.Get(i);
        int entity = EntRefToEntIndex(ref);
        if (entity == INVALID_ENT_REFERENCE || !IsValidEdict(entity)) continue;
        // Guard against SendProxy 3 leaving spoofed PackedEntity in the global MRU cache.
        ChangeEdictState(entity, 0);
        for (int k = 0; k < g_ActCount; k++)
        {
            int client = g_Act[k];
            SendProxy.AddChangeFloat(client, ref, g_offMin, CC_OVERRIDE_MIN_FALLOFF);
            SendProxy.AddChangeFloat(client, ref, g_offMax, CC_OVERRIDE_MAX_FALLOFF);
        }
    }
    for (int i = 0; i < volLen; i++)
    {
        int ref = g_Vol.Get(i);
        int entity = EntRefToEntIndex(ref);
        if (entity == INVALID_ENT_REFERENCE || !IsValidEdict(entity)) continue;
        // AddChangeCell writes a whole 4-byte cell; keep the neighbours intact.
        int raw = GetEntData(entity, g_offVol, 4);
        if ((raw & 0xFF) == 0) continue;
        ChangeEdictState(entity, 0);
        int patched = raw & ~0xFF;
        for (int k = 0; k < g_ActCount; k++)
            SendProxy.AddChangeCell(g_Act[k], ref, g_offVol, patched);
    }
}
public void OnClientConnected(int client)
{
    ResetClient(client);
    SyncClientActiveState(client, false);
}
public void OnClientAuthorized(int client, const char[] auth)
{
    if (IsFakeClient(client)) return;
    if (g_Toggled[client])
        SavePref(client, g_Want[client]); // Persist an early manual toggle.
    else
        LoadPref(client);
    SyncClientActiveState(client, true);
}
public void OnClientPutInServer(int client)
{
    if (IsFakeClient(client)) return;
    SyncClientActiveState(client, true);
    if (g_Want[client]) RequestFrame(Frame_MarkDirty, GetClientUserId(client));
}
public void OnClientPostAdminCheck(int client)
{
    if (IsFakeClient(client)) return;
    LoadPref(client);
    SyncClientActiveState(client, true);
    if (g_bAnnounce) CreateTimer(25.0, Timer_Announce, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}
public void OnClientDisconnect(int client)
{
    ResetClient(client);
    SyncClientActiveState(client, true);
}
void ResetClient(int client)
{
    g_Want[client] = false; g_Toggled[client] = false; g_LastCmd[client] = 0.0;
}
public void Frame_MarkDirty(any data)
{
    int client = GetClientOfUserId(view_as<int>(data));
    if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client)) return;
    if (g_Want[client] && g_bEnabled) MarkAllDirty();
}
public void OnEnableCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    bool enabled = convar.BoolValue;
    if (enabled == g_bEnabled) return;
    g_bEnabled = enabled;
    if (g_ActCount > 0) MarkAllDirty();
}
public void OnAnnounceCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_bAnnounce = convar.BoolValue;
}
public Action Timer_Announce(Handle timer, any data)
{
    if (!g_bEnabled || !g_bAnnounce) return Plugin_Stop;
    int client = GetClientOfUserId(view_as<int>(data));
    if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client)) return Plugin_Stop;
    if (g_Want[client])
        PrintToChat(client, "\x01\x0B\x01\x03[\x04CC\x03] 已按上次偏好关闭地图色彩修正，输入 \x04!cc\x03 可随时重新开启");
    else
        PrintToChat(client, "\x01\x0B\x01\x03输入 \x04!cc\x03 可开关地图自带的色彩修正滤镜");
    return Plugin_Stop;
}
public Action Cmd_ToggleCC(int client, int args)
{
    if (client <= 0)
    {
        ReplyToCommand(client, "[CC] 该命令仅限游戏内玩家使用。");
        return Plugin_Handled;
    }
    if (!IsClientInGame(client) || !g_bEnabled) return Plugin_Handled;
    float now = GetGameTime();
    if (g_LastCmd[client] > 0.0 && now - g_LastCmd[client] < CMD_COOLDOWN)
    {
        PrintToChat(client, "\x01\x0B\x01\x03[\x04CC\x03] 操作过于频繁，请稍后再试。");
        return Plugin_Handled;
    }
    g_LastCmd[client] = now;
    g_Toggled[client] = true;
    g_Want[client] = !g_Want[client];
    SavePref(client, g_Want[client]);
    SyncClientActiveState(client, true);
    if (g_Want[client])
        PrintToChat(client, "\x01\x0B\x01\x03[\x04CC\x03] 地图色彩修正已\x04关闭\x03（黑白视野不受影响）");
    else
        PrintToChat(client, "\x01\x0B\x01\x03[\x04CC\x03] 地图色彩修正已\x04开启\x03");
    if (g_Cc.Length == 0 && g_Vol.Length == 0)
        PrintToChat(client, "\x01\x0B\x01\x03[\x04CC\x03] 当前地图未检测到色彩修正实体，偏好在后续地图自动生效");
    return Plugin_Handled;
}
void SyncClientActiveState(int client, bool markDirtyIfChanged)
{
    if (client <= 0 || client > MaxClients) return;
    bool shouldActive = (g_Want[client] && IsClientInGame(client) && !IsFakeClient(client));
    bool isActive = (g_ActPos[client] != -1);
    if (shouldActive == isActive) return;
    if (shouldActive)
    {
        g_ActPos[client] = g_ActCount;
        g_Act[g_ActCount++] = client;
    }
    else
    {
        int pos = g_ActPos[client], last = --g_ActCount;
        if (pos != last)
        {
            int moved = g_Act[last];
            g_Act[pos] = moved;
            g_ActPos[moved] = pos;
        }
        g_ActPos[client] = -1;
    }
    if (markDirtyIfChanged && g_bEnabled) MarkAllDirty();
}
bool TryGetClientAuthKey(int client, char[] buf, int maxlen)
{
    if (client <= 0 || client > MaxClients || IsFakeClient(client)) return false;
    if (!GetClientAuthId(client, AuthId_Steam2, buf, maxlen, true)) return false;
    if (buf[0] == '\0') return false;
    if (StrEqual(buf, "STEAM_ID_PENDING") || StrEqual(buf, "STEAM_ID_LAN") || StrEqual(buf, "BOT")) return false;
    return true;
}
void LoadPref(int client)
{
    if (g_Toggled[client]) return;
    char key[32];
    if (!TryGetClientAuthKey(client, key, sizeof(key))) return;
    int value;
    if (g_Prefs.GetValue(key, value)) g_Want[client] = (value != 0);
}
void SavePref(int client, bool wantDisable)
{
    char key[32];
    if (!TryGetClientAuthKey(client, key, sizeof(key))) return;
    if (g_Prefs.Size >= PREF_MAP_LIMIT)
    {
        g_Prefs.Clear();
        for (int i = 1; i <= MaxClients; i++)
        {
            if (i == client || !IsClientInGame(i) || IsFakeClient(i)) continue;
            char other[32];
            if (!TryGetClientAuthKey(i, other, sizeof(other))) continue;
            g_Prefs.SetValue(other, g_Want[i] ? 1 : 0);
        }
    }
    g_Prefs.SetValue(key, wantDisable ? 1 : 0);
}
