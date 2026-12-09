English | [简体中文](README.zh-cn.md)

# ezbhop

Widens the perfect bunnyhop window in L4D2: jumping within the configured tick window after landing restores your ground speed to your horizontal speed at landing, and optionally caps max ground speed at the moment of jumping.

## Configuration

Config file: `cfg/sourcemod/ezbhop.cfg` (auto-generated on first load if missing).

| ConVar                           | Default | Description                                                                                                                                             |
| -------------------------------- | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ezbhop_enable`                  | `1`     | Master switch: `0` = off, `1` = on.                                                                                                                     |
| `ezbhop_team`                    | `1`     | Active teams: `1` = Survivors only, `2` = Infected only, `3` = both.                                                                                    |
| `ezbhop_perf_window`             | `4`     | Perfect bhop window in ticks (`1`–`10`; `1` = vanilla). Duration scales with tickrate (e.g., 4 ticks is ~133ms / ~67ms / ~40ms at 30 / 60 / 100 tick). |
| `ezbhop_max_jump_speed_survivor` | `286.0` | Max horizontal ground speed for Survivors at jump in u/s (`0` = unlimited).                                                                             |
| `ezbhop_max_jump_speed_infected` | `0.0`   | Max horizontal ground speed for Infected at jump in u/s (`0` = unlimited).                                                                              |

## Important

- **Not an auto-bhop plugin**: only triggers on a fresh jump input (holding jump will not auto-jump); speed capping applies only to ground speed and does not limit air speed.
