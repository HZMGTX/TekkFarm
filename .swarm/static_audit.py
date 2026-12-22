import re, os, glob

src = {}
for p in glob.glob('src/**/*.lua', recursive=True):
    key = p.replace(os.sep, '/')
    src[key] = open(p, encoding='utf-8', errors='replace').read()

core = src['src/Core.lua']

used = {}
for p, t in src.items():
    if p == 'src/Core.lua':
        continue
    for m in re.finditer(r'\bCore\.([A-Za-z_]\w*)(?:\.([A-Za-z_]\w*))?', t):
        key = m.group(1) + ('.' + m.group(2) if m.group(2) else '')
        used.setdefault(key, set()).add(p)

missing = []
for key in sorted(used):
    parts = key.split('.')
    if len(parts) == 1:
        ok = re.search(r'\bCore\.' + re.escape(parts[0]) + r'\s*=', core) or re.search(r'^\s*' + re.escape(parts[0]) + r'\s*=', core, re.M)
        if not ok and parts[0] not in ('VERSION',):
            missing.append((key, sorted(used[key])))
    else:
        ok = re.search(r'\b' + re.escape(parts[0]) + r'\.' + re.escape(parts[1]) + r'\s*=', core)
        if not ok:
            missing.append((key, sorted(used[key])))
print('MISSING Core members:', missing)

mods = {
    'Diagnostics': 'src/Diagnostics.lua', 'Remotes': 'src/Remotes.lua', 'Stats': 'src/Stats.lua', 'Targets': 'src/Targets.lua',
    'GameUI': 'src/GameUI.lua', 'Webhook': 'src/Webhook.lua', 'Safety': 'src/Safety.lua', 'Reload': 'src/Features/Reload.lua',
    'Claim': 'src/Features/Claim.lua', 'Boosts': 'src/Features/Boosts.lua', 'AutoStart': 'src/Features/AutoStart.lua',
    'Waves': 'src/Features/Waves.lua', 'Farm': 'src/Features/Farm.lua', 'Combat': 'src/Features/Combat.lua',
    'CombatPro': 'src/Features/CombatPro.lua', 'RaidSolver': 'src/Features/RaidSolver.lua', 'Shifter': 'src/Features/Shifter.lua',
    'Economy': 'src/Features/Economy.lua', 'AfkLoop': 'src/Features/AfkLoop.lua', 'MacroRecorder': 'src/Features/MacroRecorder.lua',
    'TaskSequencer': 'src/Features/TaskSequencer.lua', 'Stealth': 'src/Features/Stealth.lua', 'Panic': 'src/Features/Panic.lua',
    'Optimizer': 'src/Features/Optimizer.lua', 'Watchdog': 'src/Watchdog.lua', 'Visuals': 'src/Visuals.lua', 'Telemetry': 'src/Telemetry.lua',
    'FallbackUI': 'src/FallbackUI.lua', 'Hub': 'src/Hub.lua', 'Util': 'src/Util.lua', 'Config': 'src/Config.lua', 'Core': 'src/Core.lua',
}

for mod, path in mods.items():
    text = src[path]
    refs = {}
    for p, t in src.items():
        if p == path:
            continue
        for m in re.finditer(r'\bCtx\.' + mod + r'\.([A-Za-z_]\w*)', t):
            refs.setdefault(m.group(1), set()).add(os.path.basename(p))
    miss = []
    for fn, files in sorted(refs.items()):
        if not re.search(r'\b' + re.escape(fn) + r'\s*=', text):
            miss.append((fn, sorted(files)))
    if miss:
        print(mod + ' missing members:', miss)

records = set()
for p, t in src.items():
    for m in re.finditer(r'Stats\.record\(\s*"([^"]+)"', t):
        records.add(m.group(1))
print('Stats.record names used:', sorted(records))

for p, t in src.items():
    for i, line in enumerate(t.splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith('--'):
            continue
        for m in re.finditer(r'(?<![\w.:])(wait|spawn)\s*\(', line):
            print('global wait/spawn?', p, i, stripped[:90])

for p, t in src.items():
    for kw in ('TODO', 'FIXME', 'STUB', 'placeholder'):
        for i, line in enumerate(t.splitlines(), 1):
            if kw.lower() in line.lower():
                print('kw', kw, p, i, line.strip()[:90])

# Config keys used vs defined
cfg = src['src/Config.lua']
defined = set(re.findall(r'^\t\t([A-Za-z_]\w*)\s*=', cfg, re.M))
for p, t in src.items():
    for m in re.finditer(r'settings\.([A-Za-z_]\w*)', t):
        if m.group(1) not in defined and p != 'src/main.lua':
            line_no = t[:m.start()].count('\n') + 1
            print('config key not in DEFAULTS:', m.group(1), p, line_no)
print('audit done')
