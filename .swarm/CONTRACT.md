# AOTR Suite v2 swarm contract

All agents work inside `AOTR-Suite-main/`. Read this file fully before writing code.

## Ground rules

1. Every module is a factory: `return function(Ctx) local M = {} ... return M end`.
2. Modules only read `Ctx.<Module>` at runtime. All modules receive the same `Ctx` table.
3. **File ownership is strict.** Edit only the files listed for you. Never edit `src/Config.lua`,
   `src/main.lua`, `src/Core.lua`, `tools/build.ps1`, `tools/check.ps1`, `tools/test.lua`,
   `tools/robloxmock.lua`, `dist/*` or another agent's files. The lead merges and builds.
4. **Do NOT run `tools/build.ps1` or `tools/test.lua`** while the swarm runs. The lead runs
   the full build and tests after all agents finish. Check your syntax with:
   `cd AOTR-Suite-main && ./tools/luau/luau-compile.exe --null src/YourFile.lua`
   You may write a small temporary runner under `tools/agent_checks/` that `require`s your
   module and the mock to test your own logic. Do not write to `dist/`.
5. Every loop must yield (`task.wait`), every risky call (Instance access, remotes, file IO, HTTP,
   VirtualInputManager, attributes, UserInputService, camera) must be wrapped in `pcall` or
   guarded with nil checks. No infinite loop without a yield. No `wait()`/`spawn()` globals:
   use `task.wait`, `task.spawn`, `task.delay`.
6. **Zero hallucinated APIs.** Use only:
   - The verified remote calls through `Ctx.Remotes` (POST/GET dispatcher). Known categories:
     `Attacks` (`Slash`, `Slash_Release`, `M1`, `Spears`, `Reload`), `Hitboxes` (`Register`),
     `S_Equipment` (`Spears`, `Fire`, `Refill`), `Equipment`/`Character` (`Refill`),
     `Blades` (`Reload`), `Functions` (`Settings`, `"Music"`, n).
   - The game UI through `Ctx.GameUI` keyword lookups and `Util.click` / `Util.pressKey`.
   - Standard Roblox APIs (`Players`, `RunService`, `TweenService`, `UserInputService`,
     `HttpService`, `TeleportService`, `Highlight`, `BillboardGui`, `Humanoid`, ...) always
     feature-detected and pcall-protected.
   Do not invent remote names, UI paths or instance attributes. When the game does not expose
   something, the feature must no-op safely (and report that state through your module table).
   For game UI features, find buttons/labels by keywords with `Ctx.GameUI.findClickables` /
   `Ctx.GameUI.find` / `Util.findDeep` and only click real visible `GuiObject`s.
7. Config access: `local settings = Ctx.Config.Get()`. Mutate settings fields only if you must
   (most modules only read). Never replace `Ctx.Config.Data`.
8. Comments must not mention a fake `Ctx.Whatever` name: `tools/check.ps1` regex-scans all
   source text, including comments, for `Ctx.<Name>` and requires every name to be wired in
   `main.lua`. Wired names are listed below.
9. No TODOs, no placeholders, no truncated functions. ASCII only in source files.
   Match the existing code style: tabs for indentation, `--[[ ... ]]` module header.
10. Under `tools/test.lua` the bundle boots in a mock Roblox environment with **no titans, no
    GUI, no camera**. Your `update()` must return quietly there without errors (defaults keep
    new features off, but `update()` is still called every loop tick). The test fails if any
    error reaches `Diagnostics`.

## Wired Ctx names (available in `Ctx`)

`Util`, `Core`, `Config`, `Remotes`, `GameUI`, `Targets`, `Stats`, `Safety`, `Webhook`,
`Farm`, `Combat`, `Reload`, `Claim`, `Boosts`, `AutoStart`, `Waves`, `ShadowBan`,
`CombatPro`, `RaidSolver`, `Shifter`, `Economy`, `AfkLoop`, `MacroRecorder`, `TaskSequencer`,
`Stealth`, `Panic`, `Optimizer`, `Watchdog`, `Visuals`, `Telemetry`, `FallbackUI`,
`Diagnostics`, `Hub`, `state`, `Rayfield`.

## Shared Core namespace (`Ctx.Core`, src/Core.lua, lead-owned)

Read `src/Core.lua` for the exact signatures. Highlights:

- `Core.vec.flat(v)`, `Core.vec.flatDistance(a, b)`, `Core.vec.magnitude(v)`, `Core.vec.unit(v)`
  (zero-safe, returns Vector3), `Core.vec.add/sub/scale/lerp(a, b, t)`, `Core.vec.clampMagnitude(v, max)`,
  `Core.vec.isFinite(v)`, `Core.vec.bezier(p0, p1, p2, p3, t)`, `Core.vec.orbit(center, angle, radius, height)`,
  `Core.vec.tangent(radial)`, `Core.vec.cframeLerp(a, b, alpha)`, `Core.vec.lookAt(fromPos, toPos)`.
- `Core.rateLimiter(interval)` -> `function(): boolean` (true at most once per interval).
- `Core.ring(capacity)` -> `{ push(value), list(), clear(), count() }`.
- `Core.guard(name, fn, fallback)` -> pcall wrapper that records failures in `Ctx.Diagnostics`.
- `Core.player()` -> `character, root, humanoid, rig` (fresh every call; rig is `Rig_<Name>`).
- `Core.bladeState()` -> `broken: boolean, sets: number|nil, blade: Instance|nil` (uses
  `rig.LeftHand.Blade_1` transparency and `Left_3` `Used` attribute, same logic as free.luau).
- `Core.reloadBlades()` -> fires `Blades.Reload` through `Ctx.Remotes` (pcall).
- `Core.reloadAtStation(station)` -> fires `Attacks.Reload` with the station instance/part.
- `Core.hitbox(nape, damage, crit)` -> `Ctx.Remotes.registerHitbox`.
- `Core.slash(release)` -> `Attacks.Slash` true/false; `Core.slashRelease()` alias for false.
- `Core.spear(position)` -> `Ctx.Remotes.fireSpears(position)`; `Core.refill()` -> `Ctx.Remotes.refill()`.
- `Core.tween(instance, goal, duration, style)` -> TweenService tween or nil (mock-safe).
- `Core.distributed(name)` -> shared table across all scripts of this executor via `getgenv()`.
- `Core.now()` -> `os.clock()`; `Core.log(...)`, `Core.warn(...)`.

## Shared state and stats

- `Ctx.state` is a free shared table (all modules). Use unique keys, e.g. `Ctx.state.panic = true`.
  Suggested shared keys: `target` (Farm target), `raidState`, `combatMode`, `pausedByStealth`,
  `optimizerLevel`, `lastError`.
- `Ctx.Stats.session` counters: `missions`, `raids`, `waves`, `titansKilled`, `bladesReloaded`,
  `boostsBought`, `achievementsClaimed`, `questsClaimed`, `startedAt` (+ Agent 10 additions).
- `Ctx.Stats.snapshot()` returns currencies + session copy + `sessionSeconds`.
- `Ctx.Safety`: `inMission()`, `elapsed()`, `lastDuration()`, `canLeave()`, `remaining()`, `timerAmount()`.

## Module contracts (files owned by each agent)

| Agent | Files (write only these) | Ctx name | Required public API |
|---|---|---|---|
| 1 | `src/Features/CombatPro.lua` | `CombatPro` | `update(dt)` (called on Heartbeat), `modes` list, `state`, `score(entry, settings)`, `selectTarget(list, settings)`, `currentMode()` |
| 2 | `src/Features/RaidSolver.lua` | `RaidSolver` | `update(dt)` (Heartbeat), `detectMode()`, `state`, `analyze()` -> snapshot table |
| 3 | `src/Features/Shifter.lua` | `Shifter` | `update()` (1s loop), `state`, `skills`, `transform()`, `eject()`, `applyPreset(name)` |
| 4 | `src/Features/Economy.lua` | `Economy` | `update()` (1s loop), `state`, `runOnce(kind)` (kind: quests, events, promo, chests, salvage, roll, craft, equip) |
| 5 | `src/Features/AfkLoop.lua` | `AfkLoop` | `update(dt)` (0.25s loop), `state`, `hop()`, `collectDrops()`, `antiStuck()`, `handleStillPlaying()` |
| 6 | `src/Features/MacroRecorder.lua`, `src/Features/TaskSequencer.lua` | `MacroRecorder`, `TaskSequencer` | Macro: `update(dt)` (0.1s), `startRecording(name)`, `stopRecording()`, `play(name, loops)`, `stop()`, `list()`, `delete(name)`, `actions`, `state`. Sequencer: `update(dt)` (0.25s), `addTask(task)`, `removeTask(i)`, `moveTask(i, delta)`, `setQueue(list)`, `getQueue()`, `start()`, `stop()`, `state`, `availableTasks` |
| 7 | `src/Hub.lua`, `src/FallbackUI.lua`, `src/Visuals.lua`, `src/Telemetry.lua` | `Hub`, `FallbackUI`, `Visuals`, `Telemetry` | Hub/Fallback: keep existing APIs + window. Visuals: `update(dt)` (0.25s), `destroy()`, `state`. Telemetry: `update()` (1s), `snapshot()`, `destroy()` |
| 8 | `src/Features/Stealth.lua`, `src/Features/Panic.lua`, `src/Webhook.lua` | `Stealth`, `Panic`, `Webhook` | Stealth: `update(dt)` (Heartbeat), `state`, `jitter(base)`, `variance()`, `shouldPause()`, `nearbyPlayers()`. Panic: `arm(handle)`, `trigger()`, `state`. Webhook: keep all existing functions + `alert(kind, title, lines)` rich embeds |
| 9 | `src/Features/Optimizer.lua` | `Optimizer` | `update()` (1s), `apply()`, `restore()`, `state`, `setLevel(level)`, `syncStatus()` |
| 10 | `src/Watchdog.lua`, `src/Diagnostics.lua`, `src/Util.lua`, `src/Remotes.lua`, `src/Safety.lua`, `src/Stats.lua`, `src/Targets.lua`, `src/GameUI.lua`, `src/Loader.lua` | `Watchdog`, `Diagnostics`, `Util`, `Remotes`, `Safety`, `Stats`, `Targets`, `GameUI` | Watchdog: `spawn(name, interval, fn)`, `stop(name)`, `stopAll()`, `stats()`, `state`. Diagnostics: keep `state`, `set`, `error`, `report`, `toast`, `publish`, `writeLog` + `logs` ring, `recentLogs(n)`, `remoteLog(n)`, `clear()`, `inspect(Ctx)`. Remotes: keep all existing functions + `onAction(fn)` -> unsubscribe, `history(n)`. |

## Config keys (already added to `Config.DEFAULTS` by the lead)

Existing keys stay unchanged. New keys you own:

**Agent 1 CombatPro**: `CombatEngine` ("Classic" | "Nape Orbit" | "Behind-Neck Lock" | "Bezier Strike" |
"Hit and Run" | "Aerial Dive"), `OrbitRadius` (5-80, def 18), `OrbitElevation` (0-120, def 12),
`OrbitPitch` (-45-45, def 0), `OrbitVelocity` (40-600, def 140), `StrafeSpeed` (20-600, def 120),
`PredictionEnabled` (true), `PredictionLead` (0-1, def 0.15), `AutoCrit` (false), `CritWindow`
(0.1-2, def 0.35), `AutoDodge` (false), `DodgeRange` (5-120, def 28), `AntiRagdoll` (true),
`FallProtection` (true), `AutoBladeSwap` (false). `TargetPriority` gains option `"Smart"`.

**Agent 2 RaidSolver**: `RaidSolver` (false), `RaidDodge` (true), `RaidEvac` (true),
`RaidWeakPointFirst` (true), `RaidMinionClear` (true), `RaidMinionThreshold` (1-20, def 3),
`RaidMinionRadius` (30-500, def 120), `RaidDangerRadius` (10-200, def 45), `RaidDodgeSpeed`
(50-600, def 180), `RaidEvacSpeed` (50-800, def 220), `RaidAutoSupply` (true).

**Agent 3 Shifter**: `ShifterAuto` (false), `ShifterTransformAt` (5-95, def 65), `ShifterEjectAt`
(5-95, def 25), `ShifterSkillQueue` (list, def `{"Skill 1","Skill 2","Skill 3","Skill 4"}`),
`ShifterAutoEject` (false), `ShifterBossLock` (true), `StatPreset` ("Full DMG" | "Balanced" |
"Crit/Speed", def "Balanced"), `AutoStatDistribute` (false), `AutoAwakening` (false),
`AutoResonance` (false), `MasteryFarm` (false). Reuse existing `AutoSkillTree`, `LeftPath`,
`MiddlePath`, `RightPath`, `PathPriority`.

**Agent 4 Economy**: `AutoQuests` (false), `QuestCategories` (list, def `{"Daily","Weekly","Story","Side"}`),
`AutoEventRewards` (false), `AutoPromoCodes` (false), `PromoCodes` (list, def `{}`),
`AutoOpenChests` (false), `AutoSalvage` (false), `SalvageRarities` (list, def `{"Common","Uncommon"}`),
`AutoRoll` (false), `RollStopKeywords` (list, def `{"Mythical","Legendary","Artifact"}`),
`RollStopFamilies` (list, def `{}`), `RollStopClans` (list, def `{}`), `RollMaxSpins` (1-500, def 50),
`AutoCraft` (false), `AutoUpgradeGear` (false), `AutoEquipBest` (false).

**Agent 5 AfkLoop**: `AfkLoop` (false), `AutoJoinLobby` (false), `AutoNextStage` (false),
`AutoCollectDrops` (false), `AntiStuck` (true), `AntiStuckTimeout` (1-15, def 3),
`AutoStillPlaying` (true), `AutoRejoin` (false), `AutoServerHop` (false), `ServerHopMode`
("Lowest Players" | "Lowest Ping" | "Active Event", def "Lowest Players"), `ServerHopMaxPlayers`
(1-20, def 3). Reuse `LeaveIfMorePlayers`, `PrivateServerCode`, `AutoStart*`, `Kaitun`.

**Agent 6 Macro/Sequencer**: `AutoExec` (false), `MacroLoop` (false), `ActiveMacro` (""), `TaskQueue`
(list, def `{}`), `TaskLoop` (false).

**Agent 7 UI/Visuals/Telemetry**: `ThemeName` ("Dark" | "Midnight" | "Ocean" | "Crimson" | "Forest"),
`Keybinds` table `{ ToggleUI = "RightShift", ToggleFarm = "F2", ToggleESP = "F3", Panic = "End" }`,
`EspNapes` (true), `EspBosses` (true), `EspStations` (false), `EspDrops` (false), `EspPlayers` (false),
`EspDangerZones` (true), `EspTracers` (false), `HudVisible` (true). Existing `TitanEsp` is the
master ESP toggle.

**Agent 8 Stealth/Panic/Webhook**: `Humanizer` (false), `HumanizeJitter` (0-80, def 25),
`ReactionDelay` (0-1, def 0.12), `OrbitVariance` (0-1, def 0.2), `CameraSmooth` (false),
`ProximityDetect` (false), `ProximityRadius` (10-500, def 80), `ProximityAction` ("Pause" |
"Server Hop" | "Notify", def "Pause"), `StaffKeywords` (list, def `{"Admin","Moderator","Staff","Owner","Creator","Developer"}`),
`WebhookAlerts` (false), `RareDropKeywords` (list, def `{"Mythical","Legendary","Artifact","Secret"}`).
Keybind for panic is `settings.Keybinds.Panic` (default "End").

**Agent 9 Optimizer**: `PotatoMode` (0-3, def 0), `FpsCap` (0-240, def 0 = off), `MemoryCleanup`
(true), `MemoryCleanupInterval` (15-900, def 120), `MultiInstanceSync` (false).
Do NOT auto-apply the old unused keys `DisableRendering` or `NoTitanLag` (their defaults are true).

**Agent 10 Watchdog/Diagnostics**: `Watchdog` (true), `WatchdogTimeout` (2-60, def 5),
`DebugLogging` (false).

## main.lua wiring (lead-owned, already written)

- Heartbeat (each in pcall): `Safety.update()`, `Farm.update(dt)`, `Combat.update()`,
  `CombatPro.update(dt)`, `RaidSolver.update(dt)`, `Stealth.update(dt)`.
- 0.1s loop: `MacroRecorder.update(dt)`.
- 0.25s loop: `AfkLoop.update(dt)`, `TaskSequencer.update(dt)`, `Visuals.update(dt)`.
- 1s loop: `Reload.update`, `Claim.update`, `Waves.update`, `ShadowBan.update`,
  `Shifter.update`, `Economy.update`, `Optimizer.update`, `Telemetry.update` (each pcall).
- 3s loop: `Boosts.update`, `AutoStart.update`.
- 0.5s loop: `Farm.extendNapes`.
- Task loops are started through `Ctx.Watchdog.spawn(name, interval, fn)` when Watchdog exists.
- After boot: `Ctx.Panic.arm(genv.AOTRSuite)` is called if present.
- `genv.AOTRSuite.Stop()` sets `running=false`, disconnects heartbeat, calls `Watchdog.stopAll()`,
  `TaskSequencer.stop()`, `MacroRecorder.stop()`, `Optimizer.restore()`, `Visuals.destroy()`,
  `Telemetry.destroy()`, `Panic.disarm()` (optional), destroys the window, sets `Running=false`.

## Tests that must keep passing (tools/test.lua)

- Wiring checks load every module in `MODULES` and expect each `Ctx.<name>` to be a table.
- The built bundle boots under `tools/robloxmock.lua` with Rayfield nil (built-in UI):
  the `AOTRSuiteUI` ScreenGui must exist in CoreGui, it must have more than 10 `TextButton`s,
  one `TextButton` must have `Text == "Diagnostics"`, `genv.AOTRSuite.Running == true`,
  `Diagnostics.report()` must contain `interface:` and must NOT contain `errors:` when clean,
  and `mock.runSpawned()` must return zero errors.
- The mock has no `TweenInfo`, no camera, no titans, no game UI. Guard those.
  `mock.task.wait()` throws `__mock_stop__` after 40 waits: loops are expected to stop that way.
- Existing public APIs of edited modules (Util, Remotes, Safety, Stats, Targets, GameUI,
  Diagnostics, Webhook, Hub, FallbackUI, Loader) must keep working.
