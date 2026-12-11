#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.1.0"

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3

#define TEAM_FLAG_SURVIVOR (1 << 0) // 1: 仅生还者
#define TEAM_FLAG_INFECTED (1 << 1) // 2: 仅特感

#define ZOMBIECLASS_CHARGER 6

#define CFG_DIR_ROOT "cfg"
#define CFG_DIR_SM "cfg/sourcemod"
#define CFG_FILE_PATH "cfg/sourcemod/ezbhop.cfg"
#define CFG_EXEC_PATH "sourcemod/ezbhop.cfg"

ConVar g_cvEnable;
ConVar g_cvTeam;
ConVar g_cvPerfWindow;
ConVar g_cvMaxSpeedSurvivor;
ConVar g_cvMaxSpeedInfected;

bool g_bEnable;
int g_iTeamMask;
int g_iPerfWindow;
float g_fMaxSpeedSurvivor;
float g_fMaxSpeedInfected;
bool g_bConfigExecuted;

bool g_bWasOnGround[MAXPLAYERS + 1];
int g_iGroundTicks[MAXPLAYERS + 1];
float g_fLandingSpeed[MAXPLAYERS + 1];
bool g_bLandingConsumed[MAXPLAYERS + 1];

public Plugin myinfo =
{
	name = "[L4D2] EZ Bhop",
	author = "ExpCharacter",
	description = "放宽连跳 perf 窗口并限制最高起跳地速",
	version = PLUGIN_VERSION,
	url = "https://github.com/ExpCharacter/oh-my-l4d2-plugins"
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "此插件仅支持 Left 4 Dead 2。");
		return APLRes_Failure;
	}

	return APLRes_Success;
}

public void OnPluginStart()
{
	g_cvEnable = CreateConVar("ezbhop_enable", "1",
		"插件总开关：0=关闭，1=开启", _, true, 0.0, true, 1.0);
	g_cvTeam = CreateConVar("ezbhop_team", "1",
		"生效阵营：1=仅生还者，2=仅特感，3=生还者与特感", _, true, 1.0, true, 3.0);
	g_cvPerfWindow = CreateConVar("ezbhop_perf_window", "4",
		"连跳 perf 窗口（tick）：落地后 N tick 内起跳可补回落地地速；1=原生",
		_, true, 1.0, true, 10.0);
	g_cvMaxSpeedSurvivor = CreateConVar("ezbhop_max_jump_speed_survivor", "286.0",
		"生还者最高起跳地速（u/s，0=不限制）：仅在起跳瞬间限速",
		_, true, 0.0);
	g_cvMaxSpeedInfected = CreateConVar("ezbhop_max_jump_speed_infected", "0.0",
		"特感最高起跳地速（u/s，0=不限制）：仅在起跳瞬间限速；需 ezbhop_team 开启特感",
		_, true, 0.0);

	g_cvEnable.AddChangeHook(OnConVarChanged);
	g_cvTeam.AddChangeHook(OnConVarChanged);
	g_cvPerfWindow.AddChangeHook(OnConVarChanged);
	g_cvMaxSpeedSurvivor.AddChangeHook(OnConVarChanged);
	g_cvMaxSpeedInfected.AddChangeHook(OnConVarChanged);

	// 自动生成配置文件
	if (EnsureConfigFile())
	{
		g_bConfigExecuted = true;
	}
	SyncConVars();
	ResetAllClients();

	HookEvent("player_spawn", Event_PlayerReset, EventHookMode_Post);
	HookEvent("player_death", Event_PlayerReset, EventHookMode_Post);
	HookEvent("player_team", Event_PlayerReset, EventHookMode_Post);
	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
}

public void OnConfigsExecuted()
{
	if (!g_bConfigExecuted)
	{
		g_bConfigExecuted = true;
		if (FileExists(CFG_FILE_PATH))
		{
			ServerCommand("exec %s", CFG_EXEC_PATH);
		}
	}

	SyncConVars();
}

public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
	SyncConVars();

	if (convar == g_cvEnable || convar == g_cvTeam)
	{
		ResetAllClients();
	}
}

public void OnClientPutInServer(int client)
{
	ResetClient(client);
}

public void OnClientDisconnect(int client)
{
	ResetClient(client);
}

public void Event_PlayerReset(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client > 0 && client <= MaxClients)
	{
		ResetClient(client);
	}
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	ResetAllClients();
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon, int &subtype, int &cmdnum, int &tickcount, int &seed, int mouse[2])
{
	if (!g_bEnable || !IsClientInGame(client) || !IsPlayerAlive(client) || IsFakeClient(client))
	{
		return Plugin_Continue;
	}

	int team = GetClientTeam(client);
	if (!IsTeamEnabled(team))
	{
		return Plugin_Continue;
	}

	bool onGround = (GetEntityFlags(client) & FL_ONGROUND) != 0;

	// 爬梯、noclip、泡在深水里，或者倒地/挂边/被控/特感灵魂态/牛冲锋时都不能正常连跳，直接跳过
	if (GetEntityMoveType(client) != MOVETYPE_WALK
		|| GetEntProp(client, Prop_Data, "m_nWaterLevel") >= 2
		|| IsClientRestrictedState(client, team))
	{
		ClearLandingWindow(client, onGround);
		return Plugin_Continue;
	}

	if (!onGround)
	{
		g_bWasOnGround[client] = false;
		g_iGroundTicks[client] = 0;
		g_fLandingSpeed[client] = 0.0;
		g_bLandingConsumed[client] = false;
		return Plugin_Continue;
	}

	if (!g_bWasOnGround[client])
	{
		float landVel[3];
		GetEntPropVector(client, Prop_Data, "m_vecVelocity", landVel);
		g_fLandingSpeed[client] = SquareRoot(landVel[0] * landVel[0] + landVel[1] * landVel[1]);
		g_iGroundTicks[client] = 1;
		g_bWasOnGround[client] = true;
		g_bLandingConsumed[client] = false;
	}
	else if (g_iGroundTicks[client] > 0 && g_iGroundTicks[client] <= g_iPerfWindow)
	{
		g_iGroundTicks[client]++;
	}

	if ((buttons & IN_JUMP) == 0 || (GetEntProp(client, Prop_Data, "m_nOldButtons") & IN_JUMP) != 0)
	{
		return Plugin_Continue;
	}

	bool canRestore = (!g_bLandingConsumed[client]
		&& g_iPerfWindow > 1
		&& g_iGroundTicks[client] >= 2
		&& g_iGroundTicks[client] <= g_iPerfWindow);

	if (g_iGroundTicks[client] >= 1)
	{
		g_bLandingConsumed[client] = true;
	}

	float maxSpeed = (team == TEAM_SURVIVOR) ? g_fMaxSpeedSurvivor : g_fMaxSpeedInfected;

	if (!canRestore && maxSpeed <= 0.0)
	{
		return Plugin_Continue;
	}

	float v[3];
	GetEntPropVector(client, Prop_Data, "m_vecVelocity", v);
	float curSpeedSq = v[0] * v[0] + v[1] * v[1];

	if (!canRestore && curSpeedSq <= maxSpeed * maxSpeed)
	{
		return Plugin_Continue;
	}

	if (curSpeedSq <= 0.0)
	{
		return Plugin_Continue;
	}

	float curSpeed = SquareRoot(curSpeedSq);
	float targetSpeed = curSpeed;

	// 窗口内起跳：把丢失的地速补回
	if (canRestore && curSpeed > 1.0 && g_fLandingSpeed[client] > targetSpeed)
	{
		targetSpeed = g_fLandingSpeed[client];
	}

	// 仅在起跳瞬间限制地速
	if (maxSpeed > 0.0 && targetSpeed > maxSpeed)
	{
		targetSpeed = maxSpeed;
	}

	if (FloatAbs(targetSpeed - curSpeed) > 0.01)
	{
		float scale = targetSpeed / curSpeed;
		v[0] *= scale;
		v[1] *= scale;
		TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, v);
	}

	return Plugin_Continue;
}

static void SyncConVars()
{
	g_bEnable = g_cvEnable.BoolValue;
	g_iTeamMask = g_cvTeam.IntValue;
	g_iPerfWindow = g_cvPerfWindow.IntValue;
	g_fMaxSpeedSurvivor = g_cvMaxSpeedSurvivor.FloatValue;
	g_fMaxSpeedInfected = g_cvMaxSpeedInfected.FloatValue;
}


static bool EnsureConfigFile()
{
	if (FileExists(CFG_FILE_PATH))
	{
		return false;
	}

	int dirPerm = FPERM_U_READ | FPERM_U_WRITE | FPERM_U_EXEC
		| FPERM_G_READ | FPERM_G_EXEC
		| FPERM_O_READ | FPERM_O_EXEC;

	if (!DirExists(CFG_DIR_ROOT) && !CreateDirectory(CFG_DIR_ROOT, dirPerm))
	{
		LogError("无法创建配置目录：%s", CFG_DIR_ROOT);
		return false;
	}

	if (!DirExists(CFG_DIR_SM) && !CreateDirectory(CFG_DIR_SM, dirPerm))
	{
		LogError("无法创建配置目录：%s", CFG_DIR_SM);
		return false;
	}

	File file = OpenFile(CFG_FILE_PATH, "w");
	if (file == null)
	{
		LogError("无法生成默认配置文件：%s", CFG_FILE_PATH);
		return false;
	}

	file.WriteLine("// [L4D2] EZ Bhop v%s Config", PLUGIN_VERSION);
	file.WriteLine("");
	file.WriteLine("// Enable plugin: 0 = off, 1 = on");
	file.WriteLine("// Default: 1 | Range: 0 - 1");
	file.WriteLine("ezbhop_enable \"1\"");
	file.WriteLine("");
	file.WriteLine("// Active teams: 1 = Survivors only, 2 = Infected only, 3 = Both");
	file.WriteLine("// Default: 1 | Range: 1 - 3");
	file.WriteLine("ezbhop_team \"1\"");
	file.WriteLine("");
	file.WriteLine("// Perfect bhop window in ticks (1 = vanilla). Scales with tickrate (4 ticks: ~133ms @30t, ~67ms @60t, ~40ms @100t)");
	file.WriteLine("// Default: 4 | Range: 1 - 10");
	file.WriteLine("ezbhop_perf_window \"4\"");
	file.WriteLine("");
	file.WriteLine("// Max horizontal jump speed for Survivors in u/s (0 = unlimited, clamped only on jump)");
	file.WriteLine("// Default: 286.0 | Min: 0.0");
	file.WriteLine("ezbhop_max_jump_speed_survivor \"286.0\"");
	file.WriteLine("");
	file.WriteLine("// Max horizontal jump speed for Infected in u/s (0 = unlimited, requires Infected in ezbhop_team)");
	file.WriteLine("// Default: 0.0 | Min: 0.0");
	file.WriteLine("ezbhop_max_jump_speed_infected \"0.0\"");

	delete file;
	return true;
}

static bool IsTeamEnabled(int team)
{
	if (team == TEAM_SURVIVOR)
	{
		return (g_iTeamMask & TEAM_FLAG_SURVIVOR) != 0;
	}
	if (team == TEAM_INFECTED)
	{
		return (g_iTeamMask & TEAM_FLAG_INFECTED) != 0;
	}
	return false;
}

static bool IsClientRestrictedState(int client, int team)
{
	if (team == TEAM_SURVIVOR)
	{
		if (GetEntProp(client, Prop_Send, "m_isIncapacitated") != 0
			|| GetEntProp(client, Prop_Send, "m_isHangingFromLedge") != 0)
		{
			return true;
		}

		if (GetEntPropEnt(client, Prop_Send, "m_pounceAttacker") > 0
			|| GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker") > 0
			|| GetEntPropEnt(client, Prop_Send, "m_tongueOwner") > 0
			|| GetEntPropEnt(client, Prop_Send, "m_pummelAttacker") > 0
			|| GetEntPropEnt(client, Prop_Send, "m_carryAttacker") > 0)
		{
			return true;
		}

		return false;
	}

	if (team == TEAM_INFECTED)
	{
		if (GetEntProp(client, Prop_Send, "m_isGhost") != 0)
		{
			return true;
		}

		if (GetEntProp(client, Prop_Send, "m_zombieClass") == ZOMBIECLASS_CHARGER)
		{
			int ability = GetEntPropEnt(client, Prop_Send, "m_customAbility");
			if (ability > MaxClients && IsValidEntity(ability)
				&& HasEntProp(ability, Prop_Send, "m_isCharging")
				&& GetEntProp(ability, Prop_Send, "m_isCharging") != 0)
			{
				return true;
			}
		}
	}

	return false;
}

static void ClearLandingWindow(int client, bool onGround)
{
	g_bWasOnGround[client] = onGround;
	g_iGroundTicks[client] = 0;
	g_fLandingSpeed[client] = 0.0;
	g_bLandingConsumed[client] = true;
}

static void ResetClient(int client)
{
	g_bWasOnGround[client] = true;
	g_iGroundTicks[client] = 0;
	g_fLandingSpeed[client] = 0.0;
	g_bLandingConsumed[client] = true;
}

static void ResetAllClients()
{
	for (int i = 1; i <= MAXPLAYERS; i++)
	{
		ResetClient(i);
	}
}
