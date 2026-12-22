# Evolution chaos checks

`tools/evolution_checks/chaos.lua` boots the real bundle (`dist/AOTR.mod.lua`)
against the Roblox mock (`tools/robloxmock.lua`) and runs lifecycle, failure
and persistence checks.

## Run

From the repo root:

```
tools/luau/luau.exe tools/evolution_checks/chaos.lua
```

The script prints `ok` or `FAIL` for every check and exits non-zero if any
check fails. Rebuild `dist/` with `tools/build.ps1` before running it so the
bundle matches `src/`.

## What it covers

| Section | Scenario |
|---|---|
| boot | Bundle boots, interface exists, report clean, first loop pass clean, AutoFarm picks a live titan |
| respawn lifecycle | Player character replaced mid-run (CharacterAdded), heartbeat and spawned loops stay clean, AutoFarm resumes |
| titan despawn | Titan destroyed mid-fight and a new one spawned; heartbeat stays clean and AutoFarm picks the new titan |
| teleport lifecycle | Root moved 48000 studs away and back, heartbeat stays clean |
| rapid toggle storm | 25 rounds of flipping major toggles, combat modes and optimizer levels; heartbeat and spawned loops stay clean |
| failing remote | POST remote throws on every call; the suite survives and recovers when the remote works again |
| garbage settings | Strings/tables put into numeric settings; heartbeat and spawned loops tolerate them, then recover |
| config schema persistence | Save/load a profile, verify typed and nested values, load a legacy profile missing keys, check defaults and active-profile file, delete profile |
| presets and restart | Apply all five presets, fire heartbeat, Stop, verify UI removal, reboot a second suite and verify it starts clean |
| panic unload | Panic stops the suite, disables farm toggles, removes the UI, disarms the listener, restores collision, F2 hotkey does nothing, heartbeat is harmless |

## Notes

- The in-memory filesystem (`writefile`, `readfile`, `isfile`, `listfiles`,
  `makefolder`, `delfile`) is installed before the bundle loads so config
  writes never touch the real disk.
- The mock's POST/GET remotes are created under
  `ReplicatedStorage.Assets.Remotes` so combat calls go through the normal
  remote wrapper.
- `setclipboard` and `queue_on_teleport` are provided as recording shims so
  executor-only code paths cannot fail the run.
- The checks assert behavior, not exact new Config key names, so they stay
  valid as the schema grows.
