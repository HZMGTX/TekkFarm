<#
	AOTR Suite :: check
	One command release gate.

	1. Every source, vendor and dist file must parse as Luau.
	2. Every Ctx.<Module> used must be built in main.lua.
	3. The bundle must contain every module and boot main.
	4. Static contracts:
		- every Config.DEFAULTS key has a Hub control (except internal keys)
		- every settings.<Key> read exists in Config.DEFAULTS
		- no TODO / FIXME / STUB / PLACEHOLDER markers in src
		- no bare global wait() or spawn() calls
		- dist is not older than the newest source file
		- the standalone bundle has no Rayfield library and boots main
	5. Unit + integration tests (tools\test.lua), the chaos suite
		(tools\evolution_checks\chaos.lua) and every agent check runner
		(tools\agent_checks\*.lua) must exit 0.

	Usage:
		powershell -ExecutionPolicy Bypass -File tools\check.ps1
#>

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$luau = Join-Path $root "tools\luau\luau-compile.exe"
$luauExe = Join-Path $root "tools\luau\luau.exe"

if (-not (Test-Path $luau)) {
	throw "Luau compiler not found at $luau"
}
if (-not (Test-Path $luauExe)) {
	throw "Luau runtime not found at $luauExe"
}

$files = @()
$files += Get-ChildItem (Join-Path $root "src") -Recurse -Filter *.lua | ForEach-Object { $_.FullName }
$files += Get-ChildItem (Join-Path $root "vendor") -Filter *.lua | ForEach-Object { $_.FullName }
$files += Get-ChildItem (Join-Path $root "dist") -Filter *.lua -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }

$failed = 0
$ErrorActionPreference = "Continue"
foreach ($file in $files) {
	$output = & $luau --binary $file 2>&1 | Out-String
	if ($LASTEXITCODE -eq 0) {
		Write-Host ("OK    " + $file.Replace($root + "\", ""))
	} else {
		$failed = $failed + 1
		Write-Host ("FAIL  " + $file.Replace($root + "\", "")) -ForegroundColor Red
		($output -split "`r?`n") | Where-Object { $_ -match "Error" } | Select-Object -First 6 | ForEach-Object { Write-Host ("      " + $_.Trim()) -ForegroundColor DarkYellow }
	}
}

Write-Host ""
if ($failed -gt 0) {
	Write-Host "$failed file(s) failed to parse." -ForegroundColor Red
	exit 1
}
Write-Host "all files parse cleanly."

$problems = @()

# ---------------------------------------------------------------------------
# Wiring check: every Ctx.<Module> that is used has to be built in main.lua
# ---------------------------------------------------------------------------

$ctxRefs = @{}
$srcFiles = @(Get-ChildItem (Join-Path $root "src") -Recurse -Filter *.lua)
foreach ($file in $srcFiles) {
	$text = Get-Content $file.FullName -Raw
	[regex]::Matches($text, "Ctx\.([A-Za-z_]\w*)") | ForEach-Object {
		$ctxRefs[$_.Groups[1].Value] = $true
	}
}

$mainText = Get-Content (Join-Path $root "src\main.lua") -Raw
$built = @([regex]::Matches($mainText, 'build\("(\w+)"\)') | ForEach-Object { $_.Groups[1].Value })
$built += "Util"
$built += "Core"
$built += "Rayfield"
$built += "state"

$missing = @($ctxRefs.Keys | Where-Object { $built -notcontains $_ } | Sort-Object)
if ($missing.Count -gt 0) {
	Write-Host ""
	Write-Host "ctx wiring is incomplete, these are used but never built:" -ForegroundColor Red
	$missing | ForEach-Object { Write-Host "  Ctx.$_" -ForegroundColor DarkYellow }
	exit 1
}
Write-Host "ctx wiring is complete ($($ctxRefs.Count) references)."

# ---------------------------------------------------------------------------
# Bundle sanity check: every module has to end up in the built file
# ---------------------------------------------------------------------------

$bundle = Join-Path $root "dist\AOTR.lua"
if (Test-Path $bundle) {
	$bundleText = Get-Content $bundle -Raw
	$defined = @([regex]::Matches($bundleText, '__define\("(\w+)"') | ForEach-Object { $_.Groups[1].Value })
	$expected = @("Rayfield") + @([regex]::Matches((Get-Content (Join-Path $root "tools\build.ps1") -Raw), '"(\w+)"\s*=\s*Join-Path') | ForEach-Object { $_.Groups[1].Value })
	$missingBundle = @($expected | Where-Object { $defined -notcontains $_ })
	if ($missingBundle.Count -gt 0) {
		$problems += "the bundle is missing modules: " + ($missingBundle -join ", ")
	}
	if ($bundleText -notmatch '__MOD\["main"\]\(__MOD\)') {
		$problems += "the bundle does not boot the main module."
	}
	if ($problems.Count -eq 0) {
		Write-Host "bundle contains all $($expected.Count) modules and boots main."
	}

	# The standalone build must not carry the Rayfield library.
	$standalonePath = Join-Path $root "dist\AOTR-standalone.lua"
	if (Test-Path $standalonePath) {
		$standaloneText = Get-Content $standalonePath -Raw
		if ($standaloneText -notmatch '__define\("Rayfield", nil\)') {
			$problems += "the standalone bundle does not stub Rayfield to nil."
		}
		if ($standaloneText -notmatch '__MOD\["main"\]\(__MOD\)') {
			$problems += "the standalone bundle does not boot main."
		}
	} else {
		$problems += "dist\AOTR-standalone.lua is missing."
	}
} else {
	$problems += "dist\AOTR.lua is missing, run tools\build.ps1."
}

# ---------------------------------------------------------------------------
# Config <-> Hub coverage and settings key scan
# ---------------------------------------------------------------------------

$configText = Get-Content (Join-Path $root "src\Config.lua") -Raw
$defaultsMatch = [regex]::Match($configText, '(?s)Config\.DEFAULTS\s*=\s*\{(.*?)\r?\n\t\}')
if (-not $defaultsMatch.Success) {
	$problems += "could not read Config.DEFAULTS from src\Config.lua."
	$configKeys = @()
} else {
	$configKeys = @([regex]::Matches($defaultsMatch.Groups[1].Value, '(?m)^\t\t([A-Za-z_]\w*)\s*=') | ForEach-Object { $_.Groups[1].Value })
	if ($configKeys.Count -lt 100) {
		$problems += "Config.DEFAULTS scan looks wrong, only $($configKeys.Count) keys found."
	}
	$hubText = Get-Content (Join-Path $root "src\Hub.lua") -Raw
	$internalKeys = @("ConfigProfile", "ConfigSchema", "Keybinds", "TaskQueue")
	$missingUi = @()
	foreach ($key in $configKeys) {
		if ($internalKeys -contains $key) { continue }
		# Every key must be bound to a real create*/register call on a single
		# line, not just appear as a quoted string somewhere in the hub.
		$binding = [regex]::Matches($hubText, '(?:create[A-Za-z]*|register)\([^\r\n]*"' + [regex]::Escape($key) + '"')
		if ($binding.Count -eq 0) {
			$missingUi += $key
		} elseif ($binding.Count -gt 1) {
			$missingUi += ($key + " (bound " + $binding.Count + " times)")
		}
	}
	if ($missingUi.Count -gt 0) {
		$problems += ("config keys without a Hub control: " + ($missingUi -join ", "))
	} else {
		Write-Host "all $($configKeys.Count) config keys are wired to the hub ($($internalKeys.Count) internal keys skipped)."
	}
}

$allowedSettingsExtras = @("Name", "Tooltip")
$unknownSettings = @()
foreach ($file in $srcFiles) {
	$text = Get-Content $file.FullName -Raw
	[regex]::Matches($text, '\bsettings\.([A-Za-z_]\w*)') | ForEach-Object {
		$key = $_.Groups[1].Value
		if (($configKeys -notcontains $key) -and ($allowedSettingsExtras -notcontains $key)) {
			$unknownSettings += ($file.Name + "." + $key)
		}
	}
}
$unknownSettings = @($unknownSettings | Sort-Object -Unique)
if ($unknownSettings.Count -gt 0) {
	$problems += ("settings keys missing from Config.DEFAULTS: " + ($unknownSettings -join ", "))
} else {
	Write-Host "every settings key read in src exists in Config.DEFAULTS."
}

# ---------------------------------------------------------------------------
# Source hygiene: no markers, no bare global wait/spawn, fresh dist
# ---------------------------------------------------------------------------

$markerHits = @()
$globalHits = @()
foreach ($file in $srcFiles) {
	$text = Get-Content $file.FullName -Raw
	if ($text -cmatch '\b(TODO|FIXME|STUB|PLACEHOLDER)\b') {
		$markerHits += $file.Name
	}
	$lineNo = 0
	foreach ($line in (Get-Content $file.FullName)) {
		$lineNo++
		if ($line.TrimStart().StartsWith("--")) { continue }
		if ($line -match '(^|[^\w\.:])wait\s*\(' -or $line -match '(^|[^\w\.:])spawn\s*\(') {
			$globalHits += ($file.Name + ":" + $lineNo)
		}
	}
}
if ($markerHits.Count -gt 0) {
	$problems += ("files with TODO/FIXME/STUB/PLACEHOLDER markers: " + ($markerHits -join ", "))
}
if ($globalHits.Count -gt 0) {
	$problems += ("bare global wait()/spawn() calls: " + ($globalHits -join ", "))
}
if ($markerHits.Count -eq 0 -and $globalHits.Count -eq 0) {
	Write-Host "src is free of markers and bare global wait/spawn calls."
}

if (Test-Path $bundle) {
	$newestSrc = Get-ChildItem (Join-Path $root "src") -Recurse -Filter *.lua | Sort-Object LastWriteTime -Descending | Select-Object -First 1
	if ((Get-Item $bundle).LastWriteTime -lt $newestSrc.LastWriteTime.AddSeconds(-1)) {
		$problems += "dist is older than src (" + $newestSrc.Name + "), run tools\build.ps1."
	} else {
		Write-Host "dist is up to date with src."
	}
}

if ($problems.Count -gt 0) {
	Write-Host ""
	Write-Host "static checks failed:" -ForegroundColor Red
	$problems | ForEach-Object { Write-Host ("  - " + $_) -ForegroundColor DarkYellow }
	exit 1
}

# ---------------------------------------------------------------------------
# Test suites: bundle tests, chaos suite and every agent check runner
# ---------------------------------------------------------------------------

$suites = @()
$suites += @{ Name = "bundle tests (tools\test.lua)"; Path = "tools\test.lua" }
if (Test-Path (Join-Path $root "tools\evolution_checks\chaos.lua")) {
	$suites += @{ Name = "chaos suite (tools\evolution_checks\chaos.lua)"; Path = "tools\evolution_checks\chaos.lua" }
}
if (Test-Path (Join-Path $root "tools\evolution_checks\cycle3.lua")) {
	$suites += @{ Name = "cycle3 suite (tools\evolution_checks\cycle3.lua)"; Path = "tools\evolution_checks\cycle3.lua" }
}
$agentDir = Join-Path $root "tools\agent_checks"
if (Test-Path $agentDir) {
	Get-ChildItem $agentDir -Filter *.lua | Sort-Object Name | ForEach-Object {
		$suites += @{ Name = $_.BaseName; Path = ("tools\agent_checks\" + $_.Name) }
	}
}

$failedSuites = @()
Push-Location $root
try {
	foreach ($suite in $suites) {
		$output = & $luauExe $suite.Path 2>&1 | Out-String
		$code = $LASTEXITCODE
		if ($code -eq 0) {
			$last = ($output.Trim() -split "`r?`n" | Select-Object -Last 1)
			Write-Host ("OK    " + $suite.Name + " : " + $last)
		} else {
			$failedSuites += $suite.Name
			Write-Host ("FAIL  " + $suite.Name) -ForegroundColor Red
			($output -split "`r?`n") | Select-Object -Last 12 | ForEach-Object { Write-Host ("      " + $_) -ForegroundColor DarkYellow }
		}
	}
} finally {
	Pop-Location
}

Write-Host ""
if ($failedSuites.Count -gt 0) {
	Write-Host "$($failedSuites.Count) test suite(s) failed." -ForegroundColor Red
	exit 1
}
Write-Host "all $($suites.Count) test suites passed. check complete."
