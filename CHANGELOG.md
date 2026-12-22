# Changelog

## 2.4.3 - Menu clicks during Auto Farm attacks (2026-12-22)

### Bug fixes
- Auto Farm attacks could eat clicks on the menu buttons. The Classic
  swing sends a synthetic left click to the game, and it did that on every
  slash even while the menu was open or the player was pressing a button,
  which can cancel a button press in progress. The attack click now skips
  while the hub window (built in or Rayfield) is on screen or a mouse
  button is held, and it sends the down and up events without the 10 ms
  wait, so a swing never stalls the frame loop. The cursor guard that
  keeps the pointer visible and unlocked while the menu is open now runs
  every frame instead of every 0.15 s, so an attack swing cannot leave
  the cursor locked while a button is clicked.
- Classic Auto Farm flight was 60 times too slow and fell under gravity:
  `HoverSpeed` was divided by 60 and the vertical velocity was kept, so
  at the default 3000 the character drifted at about 50 studs per second
  and dropped out of the sky before it reached a titan. One frame now
  covers `HoverSpeed * dt` studs, the hover cancels the velocity on every
  axis, and a zero speed or frame time no longer warps the character onto
  the target. Classic farm should now reach the nape and land its swings.
- `Targets.pick` now skips a living titan whose nape sits far below the
  map (Y under -100). Live missions had one titan under the terrain, the
  Classic farm flew down after it and the character died in the void.
  The titan stays alive, it is just not chosen as a target.

### Tests
- `cycle4_combat.lua`: 48 -> 59 checks (attack click guard with the menu
  open and with a mouse button held, Classic swing with the menu open and
  after it closes, Classic flight distance per frame, arrival behind the
  nape after 70 frames, hover cancels the falling velocity,
  `DisableHovering` keeps the velocity, pick skips a titan under the map).
  The invisible-nape checks now run repeated scans and call
  `Farm.extendNapes` instead of setting the transparency by hand.
- `agent7.lua`: 44 -> 47 checks (`Util.isMenuVisible` follows the hub
  window visibility, the cursor guard frees a hidden and locked cursor on
  one frame and leaves it alone while the window is hidden).

## 2.4.2 - Live test fixes (2026-12-22)

### Bug fixes (found in a live Roblox mission)
- `Targets.isAlive` treated a living titan as dead when its nape hitbox was
  invisible (`Transparency >= 1` and not anchored) and stored that in the
  dead cache for good. Live mission titans carry their Nape part at
  Transparency 1 until NapeExtend makes it visible, so a new wave of titans
  (or any titan with NapeExtend off) was never targeted again: the Classic
  farm stayed idle with four healthy titans in front of it. Liveness now
  uses only the model, the humanoid health and an explicit
  `Targets.markDead`, and one bad reading (for example Health 0 at spawn)
  no longer poisons the cache, so the titan is a target again on the next
  call.

### Tests
- `cycle4_combat.lua`: 41 -> 48 checks (invisible welded nape hitbox is a
  living titan, repeated checks, marked-dead titan skipped, hitbox shown
  after NapeExtend, 0 health at spawn is not alive and recovers, Classic
  farm picks a target with an invisible nape).

## 2.4.1 - Live test fixes (2026-12-22)

### Bug fixes (found in a live Roblox mission)
- CombatPro rejected live Roblox Vector3 values: `type()` returns "vector"
  for them in Luau, and the guard only allowed "table" and "userdata". The
  extended combat engines (Nape Orbit, Behind-Neck Lock, Bezier Strike, Hit
  and Run, Aerial Dive) stayed idle with "no nape" and never attacked.
- CombatPro `predictIntercept` had the same fault in its local dot product,
  so it always returned nil in game and Lunge Dodge and Auto Parry never
  fired. The kind check is now one shared helper, `Core.vec.isVector`, and
  the dot product is `Core.vec.dot`; CombatPro and Visuals both use them.
- Visuals `toPosition` rejected live Roblox Vector3 values for the same
  reason, so `Visuals.setBeacon(Vector3.new(...))` returned false in game.

### Tests
- `cycle4_combat.lua`: native Luau vector checks for the CombatPro update,
  predictIntercept and its moving-away rejection (41 checks).
- `agent8_visuals.lua`: native Luau vector checks for setBeacon (63 checks).

## 2.4.0 - Evolution Cycle 4: more automation settings and fixes (2026-12-22)

### New settings (30, total 410 config keys, all wired to Hub controls and presets)
- Combat and farm: `SpearBossOnly` (false, spears only on bosses),
  `NapeExtendSize` (12 studs, 8 to 32), `CritDamage` (500, 100 to 5000, Auto
  Crit hitbox damage), `AutoDodgeIgnoreTarget` (false, Auto Dodge ignores the
  titan you are attacking) and `TargetMaxDistance` (0 = off, up to 2000
  studs, `Targets.pick` ignores titans farther away).
- Raids, Shifter and Waves: `RaidTargetStick` (0 = off, up to 15 s, keep the
  same raid target), `RaidWeakPointDamage` (500, 50 to 5000),
  `RaidStageAlerts` (false), `ShifterCycleMaxAttempts` (0 = unlimited, up to
  50 transform attempts per cycle), `ShifterMasteryDelay` (3 s, 1 to 30),
  `WavesAnnounceWave` (false, toast and webhook alert for a new wave),
  `WavesActionInterval` (0.6 s, 0.3 to 5) and `WavesBlessingMaxRolls`
  (0 = unlimited, up to 50 blessing rerolls per wave session).
- Economy, Claim and Boosts: `BoostBuyInterval` (5 s, 2 to 120),
  `BoostBuyLimit` (0 = unlimited, up to 999 purchases per session),
  `RollStopPause` (30 s, 0 to 600, pause after a roll stop match),
  `SalvageMinLevel` (0 = off, never salvage items at or above this level),
  `AutoStartFailLimit` (0 = off, up to 20 failed starts in a row) and
  `ClaimCooldown` (3 s, 1 to 60).
- Macros, Optimizer, Watchdog and Visuals: `MacroLoopDelay` (0 = off, up to
  60 s real time pause between macro loop passes), `TaskLoopLimit`
  (0 = unlimited, up to 1000 loops), `OptimizerScanInterval` (5 s, 1 to 60),
  `WatchdogErrorLimit` (0 = off, up to 100 errors in a row disables a loop)
  and `EspTracerBossesOnly` (false, tracers only to bosses).
- Stealth, Webhook and Panic: `StealthHeatDecay` (2 per second, 0 to 20),
  `StealthHeatHopAt` (0 = off, server hop at this heat then reset heat),
  `StealthAlertToast` (true), `WebhookGlobalCooldown` (2 s, 0 to 60),
  `WebhookKindCooldown` (5 s, 0 to 120) and `PanicHistoryLimit` (10, 1 to
  100).
- Presets: Legit/Stealth, Speed-Farm, Raid-Carry, Full-AFK and Potato-AFK
  carry the new keys that fit them.

### Bug fixes
- Farm `clearTarget` marked the live titan dead in the target dead cache
  when Auto Farm was toggled off, so that titan was never targeted again
  while alive. It now only clears the target references.
- CombatPro Finish target did nothing with the default Target Stickiness of
  0. The held target is now passed when `FinishTargetHp` is above 0.
- Combat `registerBossLimbs` sent up to 8 registrations per frame per boss
  and ignored Damage Extender. It is limited to one pass per 0.5 s per boss
  and uses the same damage arguments as normal hits.
- `Reload.perform` ignored its `force` argument and the 40 swing fallback
  counted slow loop ticks instead of swings. `force` now bypasses the 1 s
  cooldown and swings are read from `Combat.state.slashCount` when available.
- Waves: `TargetBoss` overwrote `TargetPriority` with "Bosses First" and
  never restored it when turned off; `currentWave` read the first label with
  "wave" even when it had no number. The old priority is restored on the next
  tick after `TargetBoss` is turned off and the wave counter scans the HUD for
  a wave label with a number.
- Shifter: `cycleAttempts` counted update ticks instead of transform click
  attempts; the eject log said "gauge limit" when blades broke. Both fixed.
- `Boosts.update` opened the boost shop during panic, a stealth pause and
  missions. It now returns early like Economy and Claim.
- AfkLoop anti-stuck did not run with Kaitun Loop alone. It now runs when
  Auto Farm or Kaitun is on.
- Claim clicked buttons like "Claimed" or "Locked" because the label contains
  "claim". Those captions are now skipped.
- Economy: "Unequipped" matched the "equipped" check in smart equip, and promo
  codes were marked tried before a redeem click. Both fixed.
- TaskSequencer: a failing condition only skipped the next token, so chained
  conditions ran the gated task; empty and unknown condition names were
  silently skipped; `start()` ran invalid queues. Chains are now AND gated,
  `validate` reports bad condition names, and `start` refuses invalid queues.
  The menu Start queue button now shows the reason.
- Watchdog restart backoff set `nextRestartAt` and still restarted in the same
  pass. The restart now waits for the backoff delay and fires once when it
  expires.
- `Macro.duplicate` overwrote an existing macro silently. It now refuses with
  a message like rename.
- Stealth: switching `ProximityAction` to Alert left AutoFarm saved off and
  the suite paused; stopping the suite during a proximity pause left AutoFarm
  off. Both release the pause now.
- Telemetry HUD drag kept dragging after a mouse release outside the window
  and leaked connections when the HUD became locked mid drag. The drag now
  ends on the first mouse move without a held button, or when the HUD is
  locked.

### Tests and release gate
- 5 new check runners: `cycle4_combat.lua` (38 checks), `cycle4_raids.lua`
  (49), `cycle4_economy.lua` (35), `cycle4_macros.lua` (37) and
  `cycle4_safety.lua` (41).
- `tools/test.lua`: 274 checks. 30 test suites pass with check.ps1; 410
  config keys are wired to Hub controls; 37 modules in the bundle.

## 2.3.5 - New menu look and Rewards Logger embed (2026-12-22)

- Fixed a crash in the nape extender: it called `weld.Destroy()` instead of
  `weld:Destroy()`, so every pass errored on a titan nape that had a weld.
- Kaitun Loop now works as the auto play switch. With it on, Auto Farm,
  the combat engines and Auto Start run without turning those toggles on.
- The generated loader and the teleport auto-run fetch the suite from the
  TekkFarm repository instead of the old AOTR-Suite repository.
- Buttons of the current game UI (title screen, Gear Up lobby, missions,
  settings) are found again: the game wraps them as <Name>/Interact with the
  caption in a separate Title label, so the keyword search now reads the
  caption, the parent name and the grandparent name.
- Clicks no longer depend on VirtualInputManager alone: the suite fires the
  button's own MouseButton1Click / Activated handlers first when the executor
  exposes firesignal and getconnections, and resolves VirtualInputManager
  through GetService when it is not a global.
- Auto Start follows the real lobby flow: choose an unlocked save slot, press
  PLAY on the title menu, press the lobby PLAY tile, pick MISSIONS in the
  prompt, click the map tile's Icon button, pick the difficulty on the map
  screen arrows (Forward_/Backward_Missions; a locked difficulty steps back
  to the highest unlocked one, Easy on a new profile), press CREATE, toggle
  the modifiers in Options/<Name>/Interact, close the panel and press START.
  Raids walk the same screens on Missions.Raids. The default slot is A.
- Auto Start has a second route for missions: when the lobby interface does
  not respond (the PLAY tile reports no click handlers, the prompt does not
  open, a screen stays blocked), it starts the mission through the game's own
  server API (ReplicatedStorage.Assets.Remotes.GET: "S_Missions" Create,
  Modify, Start), stepping down a refused difficulty and sending the
  configured objective. Remotes.invoke now uses the GET RemoteFunction
  instead of the POST RemoteEvent.

- Menu restyle: charcoal window with a taller header that shows the bold
  "TekkFarm" title, the "Attack on Titan: Revolution" subtitle and a version
  pill (v2.3.5). Minimise, fullscreen and close are flat icons in the header.
- Window controls: the button between - and X is now a fullscreen button.
  It fills the screen with the window and shows a restore icon; press it
  again to return to the old size and position. The window can be resized
  from any edge or corner (not only the bottom right grip), up to the
  screen size, and the sidebar narrows on small widths. Double click
  the title bar still centers the window.
- Sidebar tabs are grouped under small headings: In-Game (Combat, Raids,
  Shifter, Farming, Gacha/Gear, Macros), Utility (Visuals, Safety) and Misc
  (Config, Diagnostics, Admin). The active tab is a filled pill.
- Settings are rounded cards with a title line, a quiet description line
  from the tooltip text and the control on the right. Toggles are green
  pills when on. Dropdowns, sliders, inputs, buttons and help paragraphs
  use the same card style. Compact mode hides the description line.
- Mission reports use the Rewards Logger embed: "TekkFarm | Rewards Logger"
  with code-block fields User, Player Stats, Mission Stats (time taken and
  difficulty), Drops, Session Stats and Safety Status (shadow ban and
  safety check flags). Numbers in drops and stats use comma separators.
  Alerts use the same "User:" and "Player Stats:" code-block fields.

## 2.3.4 - TekkFarm rename, cursor on menu, live fixes (2026-12-22)

- Renamed the menu and user-facing titles from "AOTR Suite" to "TekkFarm".
  The window title is now "TekkFarm | Attack on Titan: Revolution", the
  launcher button reads "TekkFarm Menu", and the HUD, toasts, webhook and
  loader titles use TekkFarm.
- Opening the menu now shows the mouse cursor and moves it onto the menu
  header, both on first load and when the menu is opened again from the
  launcher. The move is scheduled on its own thread, so a click handler can
  never swallow it. While the menu is open, a light heartbeat check keeps
  the cursor visible and unlocked if the game hides or locks it again.
- The launcher button starts below the telemetry HUD instead of on top of
  it, and it can still be dragged anywhere on screen.
- Slider value text has more room. "9 targets" and "18 studs" no longer
  show as "9 tar..." and "18...". The slider track is a little shorter to
  make space.

## 2.3.3 - Menu usability pass 3 (2026-12-22)

- The "Other tabs: Name (n)" search hint is now a button. One tap jumps to
  the first tab with hits.
- Escape clears the search box while the box is focused. Escape in any
  other text box leaves the search alone.
- The launcher button remembers its dragged position when the menu is rebuilt
  and is clamped back on screen if the viewport is smaller.
- The "Other tabs" hint button has extra top and bottom padding for a
  touch target of about 24px.
- Visuals tab: the Menu tips paragraph, Switch to next theme and Reset menu
  layout moved from the collapsed Interface & HUD v2 section into the main
  Interface & HUD section.

## 2.3.2 - Menu usability pass 2 (2026-12-22)

- Search: a tab with no hits now shows which other tabs have hits
  ("Other tabs: Raids (1)"). The hint hides again when the search is cleared.
- Section headers are full width buttons, so a section can be collapsed or
  expanded by tapping its title, not only the small Show/Hide button.
- Sliders have a 24 px tall touch area around the 8 px bar, which makes them
  easier to grab on phones.
- Dropdown rows use proportional widths, so option names stay readable at the
  minimum window width. Long options in the popup are truncated with an ellipsis.
- SetGeometry keeps the minimized height while the window is minimized.
- Config tab: Delete profile now needs a second click within 10 seconds, like
  Reset all settings. The confirm only deletes the profile that was active at
  the first click.
- Section headers own the collapse toggle; the Show/Hide arrow is a plain
  label, so one tap gives one toggle. SearchStats() also exposes the
  "other tabs" hint.

## 2.3.1 - Menu and interface polish (2026-12-22)

Menu reliability and usability pass. No config keys were added or renamed.

### Built in menu (FallbackUI)
- The X button now hides the window and shows an AOTR Menu launcher button on
  screen, so the menu can be reopened on phones without the ToggleUI keybind.
- Search now matches every word in any order, shows the hit count on each tab,
  and has a clear (x) button in the header. Filtering writes directly to the
  rows, which keeps typing smooth on 380 settings.
- Click a slider value to type an exact number. Values are parsed, clamped and
  stepped with the - and + buttons.
- Double click the title bar to center the window. Dragging keeps part of the
  window and the title bar on screen.
- Toasts have a dismiss (x) button.
- ToggleVisible and SetVisible clear the launcher and restore the window.
- The launcher button can be dragged away from the game HUD.
- Text input rows use proportional label and box widths, so labels stay
  readable at the 420 px minimum window width.
- Reopening a window that was closed while minimized restores the full window.
- Typed slider values accept plain and scientific numbers; invalid text is
  ignored instead of half parsed.

### Hub
- Config tab: Reset all settings to defaults button with a two click confirm.
- Visuals tab: Switch to next theme and Reset menu layout buttons, plus a menu
  tips paragraph. Preset buttons now describe what each preset does.
- Reset menu layout uses the same viewport clamp as the first start.
- Reset all settings restores its button label after the 10 second confirm
  window expires.

## 2.3.0 - Evolution Cycle 3 (2026-12-21)

Third feature pass across all 12 domains. All existing features, keybinds,
presets and saved config schemas are kept. The 145 new settings are off or
neutral by default, so classic behavior does not change until they are enabled.
Every new key is wired to Config.DEFAULTS, a Hub control, presets and JSON.

### Combat
- Gas guard with refill threshold (GasGuard, GasRefillPercent).
- Infinite stamina (InfiniteStamina).
- Dash assist with speed boost (DashAssist, DashBoost).
- Counter attack after a parry or blocked lunge (CounterAttack, CounterWindow, CounterDamage).
- Acceleration aware nape prediction with lead cap (PredictionAccel, PredictionMaxLead).
- Orbit direction and timed direction flip (OrbitDirection, OrbitFlipInterval).
- Finish target commit below a health percent (FinishTargetHp).

### Raids
- Raid stage machine and boss profiles (RaidStageMachine, RaidBossProfiles).
- Weak point order, burst window, colossal radius and aberrant range
  (RaidWeakPointOrder, RaidBurstWindow, RaidColossalRadius, RaidAberrantRange).
- Smart evacuation, lead dodge and escort defense
  (RaidSmartEvac, RaidLeadDodge, RaidLeadTime, RaidEscortDefense, RaidEscortRadius).
- Wave tracker, mechanic timers, hardened warning and supply choice
  (RaidWaveTracker, RaidMechanicTimers, RaidHardenedWarn, RaidSupplyChoice).

### Shifter
- Auto shift cycle with delay (ShifterCycle, ShifterCycleDelay).
- Opener skill list (ShifterOpener).
- Boss phase reserve and boss scoring with lock range
  (ShifterSaveForBoss, ShifterBossPhaseHp, ShifterBossScore, ShifterBossLockRange).
- Skill tree plans and click cap (ShifterTreePlan, ShifterTreeMaxClicks).
- Custom stat list and clicks (ShifterCustomStats, ShifterStatClicks), plus the
  Tank and Speed Shifter presets alongside Full DMG, Balanced and Crit/Speed.
- Mastery retry limit and combo trigger (ShifterMasteryRetryLimit,
  ShifterComboTrigger, ShifterComboWindow).

### Economy and Claim
- Roll session stats, history limit, export and reset
  (RollSessionStats, RollHistoryLimit, Economy.exportRollStats, Economy.resetRollStats).
- Chest batch limit and stop keywords (ChestBatchLimit, ChestStopKeywords).
- Duplicate only salvage and per pass cap (SalvageDupesOnly, SalvageMaxPerPass).
- Upgrade per pass cap and stop level (UpgradeMaxPerPass, UpgradeStopLevel).
- Smart equip score and per pass cap (EquipSmartScore, EquipMaxPerPass).
- Claim order and battle pass sweep (ClaimOrder, BattlePassAutoSweep).

### AfkLoop and AutoStart
- Server scoring with ping weight (SmartHopScoring, HopPingWeight).
- Hop history and visited server blacklist
  (HopAvoidVisited, HopBlacklistMinutes, HopBlacklistSize).
- Rejoin target policy (RejoinTarget).
- Next stage policy (NextStagePolicy).
- Multi drop sweep and magnet strength (DropSweepCount, DropMagnetStrength).
- Idle nudge (IdleNudge, IdleNudgeInterval).
- Low population hop (HopOnLowPlayers, HopMinPlayers).
- Lobby presets (LobbyPreset: Custom, Speed Mission, Hard Raid, Chill Mission).

### Macros and TaskSequencer
- Macro rename, duplicate, export and import, details and statistics.
- Waypoint and action buffer editing.
- Record filters (MacroRecordKeys, MacroRecordActionsOnly, MacroWaypointSpacing).
- Playback modes Forward, Reverse and Ping-Pong (MacroPlaybackMode), checkpoint,
  pause and resume (MacroCheckpoint).
- Sequencer Repeat:<n>:<Task>, Parallel:<A>|<B>, @<seconds> timeouts,
  TaskTimeoutScale and TaskRetryDelay.
- Run history, templates, validation, checkpoints and resume.
- Persisted progress with AutoExec resume on start (TaskPersistProgress).

### FallbackUI and Telemetry
- Search v2 across tabs, tooltip v2, notification history and toast limit
  (UiTooltips, UiNotifyHistory, UiToastLimit).
- Three new themes: Neon, Amoled and Sunset.
- Window layout remember (UiRememberLayout, UiWindowGeometry).
- HUD bests, totals, scale, opacity and position
  (HudShowBests, HudShowTotals, HudScale, HudOpacity, HudRememberPosition, HudPosition).
- Telemetry reset, history and HUD placement helpers.

### Visuals
- Chams with mode and fill (EspChams, EspChamsMode, EspChamFill).
- Health bars (EspHealthBars).
- Threat arrows with range (EspThreatArrows, EspArrowRange).
- Tracer origin and color overrides
  (EspTracerOrigin, EspTracerColor, EspColorTitans, EspColorBosses, EspColorNapes, EspColorDrops).
- Waypoint path drawing (WaypointPath).
- Camera FOV, max zoom and orbit tools
  (CameraFov, CameraMaxZoom, CameraOrbit, CameraOrbitRadius, CameraOrbitSpeed, CameraOrbitHeight).

### Stealth, Webhook and Panic
- Reaction minimum, burst humanizer and rest breaks
  (ReactionDelayMin, HumanizeBurstChance, HumanizeBurstDuration,
  HumanizeBreakEvery, HumanizeBreakLength).
- Staff chat evidence, staff only proximity, scan interval and cooldowns
  (ProximityChatMemory, ProximityStaffOnly, ProximityScanInterval,
  ProximityAlertCooldown, ProximityHopCooldown).
- Heat stats and reset helpers.
- Webhook alert queue with retries and summary embeds
  (WebhookQueueSize, WebhookRetries, WebhookRetryDelay, WebhookSummary, WebhookSummaryInterval).
- Panic countdown, rejoin, disable all, character restore, history and audit log
  (PanicHoldTime, PanicRejoin, PanicDisableAll, PanicRestoreCharacter, PanicAuditLog).

### Optimizer
- RAM guard and limit (RamGuard, RamLimitMb).
- Adaptive quality ladder (AdaptiveQuality, AdaptiveQualityFps, AdaptiveQualityHold).
- LOD, terrain and lighting optimize (LodOptimize, TerrainOptimize, LightingOptimize).
- Extra effect classes list (ExtraEffectClasses).

### Watchdog and Diagnostics
- Watchdog history, health, summary and recover API.
- Restart backoff and auto recover
  (WatchdogBackoff, WatchdogBackoffMax, WatchdogAutoRecover, WatchdogRecoverDelay).
- Grouped errors, auto export and threshold
  (DiagnosticsGroupErrors, DiagnosticsAutoExport, DiagnosticsAutoExportAfter).
- Debug console commands (DebugConsole, Diagnostics.command).
- Remote log filter and inspect line cap (RemoteLogFilter, InspectMaxLines).

### Presets and wiring
- Presets gained Cycle 3 values: Legit/Stealth (burst humanizer and staff only
  proximity), Speed-Farm (gas guard, dash assist, dupes only salvage, smart
  equip, upgrade stop level 20, Speed Mission lobby), Raid-Carry (gas guard,
  stamina, counter, acceleration prediction, finish target, raid stage machine,
  boss profiles, smart evac, lead dodge, shifter cycle, boss reserve and score,
  boss lock range 300, Hard Raid lobby), Full-AFK (gas guard, smart hop scoring,
  visited hop guard, idle nudge, adaptive quality, LOD optimize, watchdog
  backoff and auto recover, persisted progress, webhook summary, roll stats,
  battle pass sweep, shifter cycle) and Potato-AFK (smart hop scoring, visited
  hop guard, idle nudge, RAM guard 2500 MB, adaptive quality, LOD, terrain and
  lighting optimize).
- Hub controls added for every new key; StatPreset now offers Tank and Speed.
- main.lua calls Stealth.destroy on stop and resumes a saved sequencer run when
  AutoExec and TaskPersistProgress are on.

### Tests and release gate
- 146 new settings (145 Cycle 3 settings plus AdminPinnedOwnerId), total 380
  config keys, all wired to Hub controls.
- Admin owner lock accepts one or more pinned Roblox UserIds. The hard pin
  PINNED_OWNER_IDS in src/Features/Admin.lua defaults to 11106557187 and
  9268499163 and overrides the AdminPinnedOwnerId setting and
  AOTRSuite/owner.pin, so it locks before the first claim and a saved profile
  cannot remove it. With the hard pin empty, the setting and owner.pin file
  accept one id or a comma separated list.
- 37 modules in the bundle, 230 bundle checks, 25 test suites pass with
  check.ps1 (including tools/evolution_checks/cycle3.lua with 107 checks).
- Rebuilt dist/AOTR.lua (1109.5 KB) and dist/AOTR-standalone.lua (914.7 KB).
- Project moved from AOTR-Suite-main/ to the repo root. build.ps1 also writes
  root AOTR.lua (standalone bundle, 914.7 KB) and run.cmd builds and checks.

## 2.2.0 - Owner Admin panel

Adds an owner locked Admin panel, a remote spy module, a command console and
master automation switches. Existing features, keybinds, presets and config
schemas are unchanged; all new settings are neutral by default.

### Owner lock
- The Admin tab exists only for the claimed owner account. The first account
  that presses "Claim owner (this account)" on the Config tab stores its Roblox
  user id in `AOTRSuite/owner.json`. The owner file is written without needing
  HttpService JSON, so it works on executors that block JSON calls.
- Other accounts on the same executor do not see the Admin tab and every Admin
  action re-checks the owner before it runs.
- The lock can be released with a two click button or `release confirm` in the
  console, so the owner can claim it again on another account.
- Optional permanent pin: set `PINNED_OWNER_ID` in src/Features/Admin.lua, or
  write the Roblox user id into `AOTRSuite/owner.pin`. A pinned lock needs no
  file access, only that account can claim or use Admin, and release is refused.
- Without file access (and no pin) the owner lock stays closed and explains why.
- Releasing cleans the session: the camera is restored, spectating stops, the
  spy is disabled and its buffer cleared, history and last output are removed.
- Owner only readers: RemoteSpy public APIs and Admin history, lastOutput,
  stopSpectate and spectating deny any account that is not the owner.

### Admin tab (owner only)
- Server panel: Job ID, Place ID, Game ID, player count, ping, uptime, executor,
  profile and version, with Copy Job ID and Copy server info.
- Players panel: online player list with id, health and distance; Teleport to
  player, Spectate player, Stop spectating, Refresh players. Spectating
  follows the target across a respawn and stops when the target leaves.
- Teleport panel: Teleport to coordinates and Copy my coordinates.
- Remote spy panel: clear buffer, export log, live summary and recent calls.
- Master switches: Enable all automation and Disable all automation. Enable all
  turns on every automation toggle (including AutoRoll, AutoSalvage, AutoCraft,
  AutoUpgradeGear, AutoEquipBest, AutoServerHop, AutoRejoin, BuyBoosts,
  AutoPotato and the Waves toggles); Disable all turns them off. The self harm
  toggles AutoWaveDie, StreakDie and LeaveIfMorePlayers always stay off.
- Command console with history and last output. Commands: help, owner, info,
  players, coords, tp, tpto, spectate, unspectate, beacon, farm, esp, spy,
  everything, set, config, save, reload, export, ui, hop, rejoin, panic, release.
- `set <Setting> <value>` changes any of the 234 config settings with type checks;
  ConfigProfile and ConfigSchema are read only.
- Risky commands (hop, rejoin, panic, release) need the word confirm while
  AdminConfirmRisky is true.
- `set` accepts lists (`set RollStopFamilies Alpha, Beta`) and teleport input
  must be exactly three numbers.

### Remote spy module
- New src/Features/RemoteSpy.lua listens to Remotes.onAction and records the
  outgoing calls newest first with per action counts, a bounded ring buffer
  (AdminSpyBuffer, 20 to 2000), log export and clean unsubscribe on stop.
- The public spy functions check the owner first; the spy state table is not
  exposed.

### New settings (4, total 234, all wired to Config, Hub and JSON)
- AdminRemoteSpy (false), AdminSpyBuffer (200), AdminTeleportOffset (4),
  AdminConfirmRisky (true).

### Hardening
- Admin.destroy restores the camera after spectating. main.lua stops the spy
  and the admin module on stop, and runs Admin.update in the slow loop to stop
  spectating when the target leaves and to rebind the camera after a respawn.
- Every Admin action is pcall guarded and returns a readable message.
- Admin.state is not exposed; the Diagnostics state inspector does not include
  Admin or RemoteSpy.

### Tests and release gate
- tools/test.lua: 170 -> 230 checks (owner claim, no file access lock, lock
  against another account, server info, player list, console setting, list and
  ESP and teleport validation, coords, owner, save, export and config commands,
  teleport, beacon, spectate restore, respawn follow and target leave, master
  switches incl. the full toggle set, remote spy capture, status, usage,
  buffer clamp, export and console export, history, risky command confirm,
  release cleanup and owner only readers, reclaim with a clean session, pinned
  owner lock, owner-only Rayfield tab creation and non-owner rebuild, fallback
  Admin tab boot, standalone boot without owner).
- tools/build.ps1 builds 37 modules. check.ps1 is green: 234 config keys wired,
  all 13 suites pass (230 bundle checks, 64 chaos checks, 12 module runners).
- Rebuilt dist/AOTR.lua (841 KB) and dist/AOTR-standalone.lua (646 KB).

## 2.1.0 - Evolution Cycle 2

Hardening and feature pass across all 12 domains. All existing features,
keybinds, presets and saved config schemas are kept. New options are off or
neutral by default, so classic behavior does not change until they are enabled.

### New features (63 new settings, all wired to Config, Hub, presets and JSON)

Combat (CombatPro)
- Combo rhythm chain (slash, spear, power slash) with ComboLength and ComboInterval.
- Predictive lunge dodge from titan velocity (LungeDodge, ThreatHorizon).
- Auto parry inside the parry window (AutoParry, ParryWindow).
- Target hysteresis to stop target thrash (TargetHysteresis).
- Low HP retreat with recover threshold (LowHpRetreat, RetreatHpPercent, RetreatRecoverPercent).

Raids (RaidSolver)
- Boss enrage guard (RaidEnrageGuard, RaidEnrageHp, RaidEnrageDistance) and shared raidEnraged flag.
- Boss phase alerts with cooldown (RaidPhaseAlerts, RaidPhaseAlertCooldown).
- Supply station cache and cooldown (RaidSupplyMemory, RaidSupplyCooldown, RaidSupplyRange).
- Evacuation hold time and scan interval (RaidEvacHold, RaidScanInterval).

Shifter
- Awakened skill burst (ShifterBurstOnAwaken).
- Gauge rate prediction and early transform (ShifterGaugePredict, ShifterGaugeAt, ShifterTransformLead).
- Health based eject threshold (ShifterEjectHp).

Economy
- Roll session budget (RollSessionLimit), memory enchant stop filter (RollStopMemories).
- Equip after a roll stop match.
- Salvage keep keywords (SalvageKeepKeywords).
- Upgrade rarity priority (UpgradePriority).

AFK loop and server
- Ping aware hopping (HopPingCheck, MaxPing) and configurable hop cooldown (HopCooldown).
- Rejoin backoff with attempt cap (RejoinBackoff, RejoinMaxAttempts).
- Configurable drop magnet radius (DropMagnetRadius).

Macros and task sequencer
- Playback speed scale (MacroSpeed), smoothed waypoint glides (MacroSmooth, MacroSmoothTime).
- Task retry limit and continue on error (TaskRetryLimit, TaskContinueOnError).
- Conditional steps If:<Setting> and IfNot:<Setting>.

UI and telemetry
- Window opacity and compact rows (UiOpacity, UiCompact).
- HUD per hour rates, average clear time and drag lock (HudShowRates, HudShowClearTime, HudLock).

Visuals
- ESP max distance and distance labels (EspMaxDistance, EspDistanceLabels).
- Current target marker and world waypoint beacon (EspCurrentTarget, WaypointBeacon).
- Beacon follows the next macro waypoint during playback.

Stealth, panic and webhooks
- Proximity whitelist (ProximityWhitelist).
- Humanizer camera speed cap (HumanizeMaxSpeed).
- Webhook mention for rare drop and raid clear alerts (WebhookMention, WebhookMentionOnRare).
- Panic camera restore (PanicRestoreCamera).

Optimizer
- Auto potato on sustained low FPS (AutoPotato, AutoPotatoFps, AutoPotatoHold).
- Keep effects whitelist (KeepEffects) and aggressive GC option (GcAggressive).

Watchdog and diagnostics
- Watchdog restart limit with auto disable (WatchdogMaxRestarts).
- Stall webhook alerts (WatchdogStallAlerts).
- Diagnostics log buffer size (DiagnosticsBuffer) and Diagnostics.export() report file (Hub button).

Config
- Schema version 2 with automatic migration: missing keys filled from defaults,
  wrong types repaired, lists and keybinds kept, unknown keys preserved.
- Older profiles are backed up to AOTRSuite/configs/backups/<name>-v1.json
  before migration. Malformed JSON is rejected without a crash.

### Audit fixes
- Raid enrage guard is now end to end: while RaidSolver kites an enraged boss,
  Farm stops moving the character, Combat sends no spears, skills or slashes,
  and CombatPro stands down. End to end checks cover both the guarded and the
  resumed state.
- AfkLoop ping now reads StatsItem:GetValueString() (GetValue is plugin security
  on clients) with a Player:GetNetworkPing() fallback.
- Preset switching is isolated: every key any preset controls is reset to its
  default before the selected preset applies, so Raid-Carry or Full-AFK values
  no longer leak into Legit/Stealth. Settings no preset touches stay as they are.
- Backup files under configs/backups/ are excluded from Config.listProfiles().
- Core.connections() and Core.number() are now used by main.lua (heartbeat,
  anti-AFK and config teardown, return amount clamp).
- tools/test.lua boots the standalone bundle for real after the first suites
  stop; the old check was masked by the single instance guard.
- tools/check.ps1 now requires each non-internal config key to be bound to a
  real create*/register call and rejects duplicate bindings.

### Bug fixes and hardening
- Panic camera lookup no longer references a nonexistent Ctx.Workspace field.
- CombatPro clears stale target, combo and dodge state on idle, pause, death or mode change; nil safe settings.
- RaidSolver clears stale boss, hazard, enrage and supply state when paused or disabled; guarded analysis.
- Shifter prunes removed skill cooldown records, clears stale boss lock on pause and resets toggle flags.
- Economy fixes promo redeem clicking the tab opener, nil settings in public actions, repeated row clicks and AutoRoll not resetting after toggling off.
- AfkLoop fixes stale anti-stuck position after respawn, full servers being chosen, rejoin failure tracking and guarded GUI lookups.
- MacroRecorder no longer rewinds on negative dt, clears stale glides and empty recordings; TaskSequencer first poll is immediate and TaskLoop cannot spin on skipped condition steps.
- FallbackUI paragraph titles accept Rayfield style Title, resize listeners and config listener are disconnected on Destroy; Telemetry drag connections are cleaned and the HUD is reused.
- Visuals recreates destroyed highlights, skips nil models, refreshes the local player each tick and guards Reload/Targets lookups.
- Stealth, Panic and Webhook: bounded webhook queue, guarded HTTP and stats reads, descendant collision restore, whitelist before staff detection.
- Optimizer unsubscribes its config listener on restore, captures the previous FPS cap and resolves the character once per scan.
- Watchdog clamps intervals, skips disabled loops and stops its supervisor cleanly; Diagnostics guards inspect and remote log reads.
- Core adds connection bag and safe number helpers.
- Hub fixes teardown: hotkey listener, config listener and refresh loops stop on Stop/Panic; presets are readable for tests.
- Program diagnostics tab has Export report and DiagnosticsBuffer controls.

### Tests and release gate
- tools/test.lua: 132 -> 170 checks (config schema migration, backup, malformed
  profile, preset validation and preset switching isolation through the
  Rayfield stub, export, Core helpers, beacon, UI controls, raid enrage guard,
  client safe ping, real standalone boot).
- New tools/evolution_checks/chaos.lua: 64 chaos and lifecycle checks
  (respawn, teleport, toggle storm, failing remote, nil settings, config
  save/load, presets, restart, panic unload).
- Agent check runners expanded to 12 runners (new agent8_visuals.lua).
- tools/check.ps1 is now the full gate: parse, Ctx wiring, bundle sanity,
  config-to-Hub coverage (230 keys), settings key scan, marker scan, bare
  global wait/spawn scan, dist freshness, then all 13 test suites.
- Rebuilt dist/AOTR.lua (778 KB), dist/AOTR-standalone.lua (583 KB), mod
  bundles and loader.lua.
