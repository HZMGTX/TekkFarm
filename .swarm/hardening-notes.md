# Agent 10 hardening notes (Watchdog, Diagnostics, Remotes, Util, Safety, Stats, Targets, GameUI, Loader)

## Files changed

- `src/Watchdog.lua` (replaced stub)
- `src/Diagnostics.lua`
- `src/Remotes.lua`
- `src/Util.lua`
- `src/Safety.lua`
- `src/Stats.lua`
- `src/Targets.lua`
- `src/GameUI.lua`
- `src/Loader.lua`
- `tools/agent_checks/agent10.lua` (self check, 55 checks)

## Final APIs other modules can rely on

### Watchdog (`Ctx.Watchdog`)
- `Watchdog.spawn(name, interval, fn)` -> loop name. Re-spawning the same name replaces the loop
  (old generation is invalidated). `fn` is called in a protected call every `interval` seconds.
- Errors inside `fn` are counted, stored in `loop.lastError` and reported to `Diagnostics.error`
  at most once every 10 seconds per loop. The loop keeps running.
- The wait after each iteration is outside the pcall, so the test harness `__mock_stop__` error
  propagates and stops the thread. Errors equal to `__mock_stop__` raised inside `fn` are
  re-raised on purpose.
- Supervisor thread (one per module instance, started on the first `spawn`): every second, when
  `settings.Watchdog ~= false` and `Ctx.state.running ~= false`, loops with
  `now - lastBeat > settings.WatchdogTimeout` get a fresh generation (restart counter +1).
- `Watchdog.stop(name)`, `Watchdog.stopAll()`, `Watchdog.isAlive(name)`,
  `Watchdog.stats()` -> array of `{name, interval, runs, errors, restarts, lastRunAgo,
  lastDuration, alive, stalled, lastError}`.
- `Watchdog.state` = `{ loops = { [name] = loop }, order = { names }, restarts, supervisor }`.

### Diagnostics (`Ctx.Diagnostics`)
- Existing API and report lines are unchanged: `state`, `set`, `error`, `detectExecutor`,
  `report`, `toast`, `writeLog`, `publish`. `report()` contains `errors:` ONLY when there are
  errors (required by the bundle test).
- `Diagnostics.log(level, message)` (or `log(message)`) -> timestamped line, kept in a 200 entry
  ring (`Diagnostics.logs`, a `Core.ring`).
- `Diagnostics.recentLogs(limit)` -> array of strings, oldest first, newest last (default 40).
- `Diagnostics.remoteLog(limit)` -> array of formatted strings, newest first (default 20), read
  from `Ctx.Remotes.history(limit)`.
- `Diagnostics.clear(includeErrors)` -> clears log ring + remote history; errors cleared only
  when `includeErrors` is true.
- `Diagnostics.inspect(Ctx)` -> multi-line text of live module `state` tables (max 80 lines,
  values truncated). Used by the Diagnostics tab state inspector.
- `writeLog` appends the last 40 log lines after the report.

### Remotes (`Ctx.Remotes`)
- All existing functions kept: `resolve(force)`, `post(...)`, `invoke(...)`, `remember`,
  `recall`, `postAny(feature, candidates)`, `refill`, `registerHitbox`, `slash`, `fireSpears`,
  `getReady`.
- `Remotes.onAction(listener)` -> unsubscribe function. Listener is called as
  `listener(kind, ok, ...args)` AFTER every call, where `kind` is `"post"` or `"invoke"`, `ok`
  is a boolean, and `...args` are the original call arguments. Listener errors are swallowed.
  (MacroRecorder: subscribe with `local off = Ctx.Remotes.onAction(function(kind, ok, ...) ... end)`;
  args are the raw remote args, e.g. `("Attacks", "Slash", true)`.)
- `Remotes.history(limit)` -> newest-first array of
  `{ at, kind, ok, feature, action, summary }`; no limit returns all (max 120 kept).
- `Remotes.clearHistory()`.
- `Remotes.stats` = `{ posts, invokes, failures }` (live counters).
- `resolve` now re-resolves when a cached remote lost its Parent (destroyed remote), so a
  destroyed remote makes `post` return false and the next call looks it up again.
- `post` returns false when no remote or the fire errors; `invoke` returns nil on failure.

### Util (`Ctx.Util`)
- All existing functions kept with the same behavior and signatures.
- New: `Util.getGenv()`, `Util.keyName(keyCode)`, `Util.parseKey(name)` (nil when
  `Enum.KeyCode` is missing), `Util.toVector3(value)` (accepts Vector3 or `{x,y,z}`),
  `Util.tweenInfo(duration, style, direction)` (nil when TweenInfo is missing),
  `Util.isTable`, `Util.shallowCopy`, `Util.isGuiObject(value)`.
- `Util.httpRequest` now resolves the executor request client lazily (adds `codex.request`,
  `httpRequest`), so clients defined after the script starts are still found.
- `Util.click` / `pressKey` / `pressMouse` guard nil VirtualInputManager, nil key codes and
  invalid positions; `click` still yields `task.wait(0.04)`.
- `Util.isVisible` no longer relies on `typeof`; uses `IsA("GuiObject")` guarded by pcall.

### Stats (`Ctx.Stats`)
- Added session counters: `attacks`, `skillsUsed`, `rolls`, `itemsSalvaged`, `taskRuns`,
  `macroRuns`, `dropsCollected`, `stuckRecoveries`, `panics`, `skillPointsSpent`,
  `webhookAlerts`. `reset()` resets all of them (and `startedAt`).
- `Stats.record(name, amount)` increments a session counter (creates unknown counter names too).
- `Stats.SESSION_FIELDS` lists all counter names.

### Safety (`Ctx.Safety`)
- Same API, minimum 30 seconds kept. Starting a new mission now resets `trackedElapsed`,
  `lastSampleRemaining` and `lastHudValue`, so elapsed time never leaks between missions.

### Targets (`Ctx.Targets`)
- Existing entries keep all fields; added `isRunner`, `isShifter`, `isAttack`, `isColossal`,
  `isAberrant`, `isArmoredTitan`.
- `Targets.findWeakPoints(model)` -> up to 8 BaseParts named weakpoint/weak_point/core/nape/
  leg_l/leg_r/arm_l/arm_r/knee_l/knee_r/ankle_l/ankle_r, cached per model, safe against
  missing `IsDescendantOf` in the mock.
- `Targets.isBossEntry(entry)` -> true for a boss that is neither immune nor armored while
  protecting the boats.
- `Targets.smartTier(entry)` and priority `"Smart"` in `Targets.sort`: usable bosses (tier 4) >
  abnormal/crawler/runner/shifter/attack/colossal (3) > normal (2) > armored protecting boats
  (1) > immune (0); inside a tier lower HP (when more than 25 apart) then nearest.
- All other priorities and `pick` rules are unchanged.

### GameUI (`Ctx.GameUI`)
- All existing functions kept. `labelOf` is now pcall-guarded.
- New: `GameUI.findVisible(keywords, root)` -> first visible clickable or nil;
  `GameUI.clickKeyword(keywords, root)` -> bool; `GameUI.hasVisibleText(fragment, root)` -> bool
  (case-insensitive over visible TextLabel/TextButton);
  `GameUI.visibleTexts(root, limit)` -> array of trimmed visible texts (default limit 60).

### Loader (`src/Loader.lua`)
- Guards a missing global `loadstring` (reports `compile failed` instead of throwing).
  Everything else is unchanged and keeps the existing loader tests green.

## Recommendations for the lead

1. `Diagnostics.set("version", ...)` is optional; main already does this.
2. `webhookAlerts` counter exists in Stats for the Webhook agent: `Ctx.Stats.record("webhookAlerts")`.
3. `TargetPriority` "Smart" is available in Targets; the Hub dropdown should add it (Agent 7
   was asked to include "Smart").
4. `Stealth` / `Optimizer` loops and the Hub Diagnostics tab can read `Watchdog.stats()`,
   `Diagnostics.recentLogs()`, `Diagnostics.remoteLog()` and `Diagnostics.inspect(Ctx)`.
5. Under the mock, Watchdog loops spin until the 40 wait limit raises `__mock_stop__`; the first
   spawned loop absorbs the limit, later loops stop on their first `task.wait`. This is
   expected and `runSpawned` treats it as success.
