# AOTR Suite :: Evolution Cycle 2 contract

Read this before editing. The suite is already merged (35 modules, dist built,
132 checks green). This cycle hardens every subsystem, fixes real defects and
adds brand-new features. The lead wires Config, main, Hub, presets and tests.

## Hard rules

1. Edit ONLY the files listed in your ownership line. Never edit lead-owned
   files: src/Config.lua, src/main.lua, src/Core.lua, src/Hub.lua,
   src/Targets.lua, src/Remotes.lua, src/Util.lua, src/Loader.lua,
   src/GameUI.lua, src/Stats.lua, src/Safety.lua, src/Watchdog.lua (except
   Agent 11), src/Diagnostics.lua (except Agent 11), tools/test.lua,
   tools/check.ps1, tools/build.ps1, tools/robloxmock.lua, README.md.
   Never edit dist/ or another agent's files.
2. ASCII only, tabs for indentation, same comment style as the file.
3. Zero TODOs, zero placeholders, zero stubs, zero truncated functions.
4. Keep every existing public method, return shape and default behavior.
   New features must be OFF by default (or safe and behavior preserving)
   and must tolerate a missing settings key (nil) without error.
5. Never invent remotes or game APIs. Use only APIs already used in the
   codebase, or wrap a lookup in pcall/typeof checks. UI automation stays
   keyword based.
6. Lifecycle safety in every tick: look up the character/root/humanoid fresh
   (Ctx.Core.player() or Util.LocalPlayer.Character), never keep stale
   references across yields. Store every connection and disconnect it on
   stop/destroy. Guard risky calls with pcall. No bare wait()/spawn().
   Loops must yield with task.wait().
7. The Roblox mock in tests has no titans, no UI by default and limited APIs.
   Nothing you add may break module construction or updates with defaults.
8. Run `./tools/luau/luau-compile.exe --null <your files>` and your existing
   check runner (`./tools/luau/luau.exe tools/agent_checks/<runner>.lua`).
   It must still exit 0. You may add checks to YOUR runner only.
9. No git commit, no push.

## New features (2 to 4 per agent, concrete and complete)

Each agent implements at least 2 new, complete, useful features in its own
files. Every new setting must be read through the existing settings table
(`settings().Key` or `settings.Key`), with a safe default when nil.

Suggested features (adapt names if the code needs it, keep them clear):

- Agent 1, CombatPro: Combo rhythm (M1/slash/spear chain), lunge dodge using
  target velocity (ThreatHorizon), target hysteresis, low HP retreat, parry.
- Agent 2, RaidSolver: boss enrage guard, phase-change alerts, supply station
  memory/cooldowns.
- Agent 3, Shifter: awakened skill burst, gauge prediction transform lead,
  health-based eject threshold.
- Agent 4, Economy: roll session budget, equip after roll, salvage keep
  keywords, upgrade priority.
- Agent 5, AfkLoop: ping-aware server hop, rejoin backoff with attempt cap,
  configurable drop magnet radius.
- Agent 6, Macro + Sequencer: playback speed, smoothed waypoints, task retry
  limit / continue on error, conditional task steps (`If:<SettingName>`).
- Agent 7, FallbackUI + Telemetry: UI opacity, compact rows, per-hour rate
  and average clear time lines in the HUD, HUD lock.
- Agent 8, Visuals: ESP max distance, distance labels, current-target marker,
  waypoint beacon (guarded against missing modules).
- Agent 9, Stealth + Panic + Webhook: proximity whitelist, CFrame speed cap in
  humanizer, webhook cooldown/mention option, panic restore improvements.
- Agent 10, Optimizer: auto-potato on low FPS, keep-effects whitelist,
  aggressive GC option.
- Agent 11, Watchdog + Diagnostics: restart limit with auto-disable, stall
  webhook alert, report export to file, configurable log ring size.
- Agent 12, QA: no src edits. Write tools/evolution_checks/chaos.lua.

## Chaos audit (all agents)

While working in your files, fix real problems: nil indexing on missing or
destroyed instances, stale character references after respawn/teleport,
unprotected calls, leaked connections, loops that can stop yielding, rate
limiters that block the first call, settings read with raw dot access on a
nil table, state that is never reset on stop, numeric flags where booleans
are expected, off-by-one in ring buffers, and duplicate work.

## Report format (your final message)

1. Files changed.
2. New Config keys: exact name, type, default, accepted values, meaning.
3. UI controls wanted: tab, control type (toggle/slider/dropdown/input/list),
   range or options, tooltip.
4. Preset suggestions (Legit/Stealth, Speed-Farm, Raid-Carry, Full-AFK,
   Potato-AFK) for the new keys.
5. New or changed module methods and state fields (so main/Hub can call them).
6. Any required main.lua wiring (new tick, stop call) or Core helper.
7. Bug fixes made (file + what was wrong).
8. Check results (compile + runner).
