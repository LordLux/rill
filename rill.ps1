# rill — build, run, package and check the app. `rill --help` for the full surface.
# This file is the only implementation; rill.bat forwards to it so cmd works too.

# Any failing cmdlet or missing command stops the script. Without this, a
# `Set-Location` that fails carries on in the wrong directory, and a missing
# `bun` leaves $LASTEXITCODE unset, so `exit $LASTEXITCODE` reports success.
$ErrorActionPreference = 'Stop'

$Subcommands = @('build', 'run', 'open', 'flutter', 'zip', 'check', 'todo')
$ReleaseDir = 'app\build\windows\x64\runner\Release'
$DebugDir = 'app\build\windows\x64\runner\Debug'
$ArchiveFile = 'app\build\windows\x64\runner\NativeYouTube.zip'

function Show-Help {
    Write-Host 'Usage: rill <subcommand> [options]'
    Write-Host ''
    Write-Host 'Subcommands:'
    Write-Host '  build    Compile sidecar and app, bundle, and stop.'
    Write-Host '  run      Build, bundle, then launch the exe attached to this terminal.'
    Write-Host '           The terminal stays busy until the app exits; its exit code is rill''s.'
    Write-Host '  open     Launch the existing release build without building, attached like run.'
    Write-Host '           Warns if the bundled sidecar is older than sidecar/dist.'
    Write-Host '  flutter  Run ''fvm flutter run --release -d windows'' (lets the Flutter tool drive).'
    Write-Host '  zip      Build, bundle, and Compress-Archive into a zip, then open explorer.'
    Write-Host '  check    Run the todo file and text file (control character) checks, the test suite guard and the lint gate using the pinned SDK.'
    Write-Host '  todo     List docs/todo.md, or print items: rill todo [number...] [-s section] [-q text].'
    Write-Host '           Takes its own arguments; ''rill todo --help'' has them.'
    Write-Host ''
    Write-Host 'Options:'
    Write-Host '  --target <dart file>  Build or run another entrypoint (build, run, flutter, zip).'
    Write-Host '                        e.g.  rill run --target lib/probe_task19.dart'
    Write-Host '  --debug               (run) Run interactively with Flutter hot reload instead of building/releasing.'
    Write-Host '  --detach              (run, open) Launch detached and return immediately.'
    Write-Host '  -h, --help            Show this help message.'
    Write-Host ''
    Write-Host 'Works from any directory: paths are resolved from where this script lives.'
    Write-Host 'Exit codes: 0 success, 1 a step failed, 2 bad arguments; run returns the app''s own.'
    Write-Host ''
    Write-Host 'Hazards & Notes:'
    Write-Host '  - run and zip imply a build, so nobody ships or measures stale code.'
    Write-Host '  - The script copies sidecar/dist/sidecar.exe into the release folder. The app prefers'
    Write-Host '    the copy beside its own executable, and ''flutter build windows'' does not refresh'
    Write-Host '    an already-populated bundle. This script prevents running stale sidecar code.'
    Write-Host '  - It also copies the VC++ runtime (MSVCP140/VCRUNTIME140/VCRUNTIME140_1) from'
    Write-Host '    System32 into the release folder, the same three DLLs the release workflow stages,'
    Write-Host '    so a build/run/zip output still starts on a machine without them already installed.'
    Write-Host '  - Whatever compiles the app (build, run, flutter, zip, check) first generates the model'
    Write-Host '    code (*.freezed.dart, *.g.dart) again if a model changed, as after a pull. That takes'
    Write-Host '    about a minute. A bare ''fvm flutter build'' or ''fvm flutter test'' does not do it.'
    Write-Host '  - It requires fvm (Flutter Version Management) and stops without it. Falling back to'
    Write-Host '    the global Flutter re-resolves app/pubspec.lock and breaks the next fvm command.'
    Write-Host '  - Loads YT_COOKIE from .env. A checkout can come up signed in with the variable unset'
    Write-Host '    in the environment.'
    Write-Host '  - For a fresh machine, run setup.bat first.'
}

function Stop-Usage([string]$Message) {
    [Console]::Error.WriteLine("rill: $Message")
    [Console]::Error.WriteLine("Run 'rill --help' for usage.")
    exit 2
}

# A native command's exit code is not an error to PowerShell, so every step is
# checked explicitly. A failed Flutter build must never go on to bundle and
# launch the previous release binary: it comes up, looks fine, and is old code.
function Invoke-Step([string]$Label, [scriptblock]$Command) {
    $global:LASTEXITCODE = 0
    & $Command
    if ($LASTEXITCODE -ne 0) { throw "$Label failed (exit $LASTEXITCODE)." }
}

# The generated model code is not in git, so a pull that changes a model leaves the old code
# behind, and the Flutter build fails on it. The generator takes about a minute, so it runs only
# if something it reads or wrote changed: tools/model-code.ts has the details.
function Update-ModelCode {
    $outdated = "$(Invoke-Step 'model-code.ts' { bun tools/model-code.ts --begin })"
    if (-not $outdated) { return }
    $madeFrom, $reason = $outdated -split ' ', 2
    Write-Host "Generating the model code ($reason)..."
    Set-Location 'app'
    Invoke-Step 'flutter pub get' { fvm flutter pub get }
    Invoke-Step 'build_runner' { fvm dart run build_runner build }
    Set-Location $PSScriptRoot
    Invoke-Step 'model-code.ts' { bun tools/model-code.ts --done $madeFrom }
}

function Get-AppDir([bool]$DebugMode) {
    if ($DebugMode) { return $DebugDir }
    return $ReleaseDir
}

function Get-AppExe([bool]$DebugMode) {
    [IO.Path]::GetFullPath((Join-Path $PSScriptRoot "$(Get-AppDir $DebugMode)\rill.exe"))
}

function Get-ReleaseExe {
    return Get-AppExe $false
}

# Returns the app's exit code, or 0 when detached.
function Start-ReleaseApp([bool]$Detached, [bool]$DebugMode = $false) {
    $exe = Get-AppExe $DebugMode
    if ($Detached) {
        Write-Host 'Launching application (detached)...'
        Start-Process -FilePath $exe | Out-Null
        return 0
    }
    Write-Host 'Launching application...'
    # rill.exe is a GUI-subsystem program, and PowerShell's `&` does not wait
    # for those: the prompt comes straight back and the app's output lands on
    # top of it. -NoNewWindow keeps it on this console (the runner attaches to
    # its parent's); -Wait holds the terminal until it exits.
    $proc = Start-Process -FilePath $exe -NoNewWindow -Wait -PassThru
    return $proc.ExitCode
}

# `todo` owns its arguments (-s, -q, item numbers), so it is handed everything
# after it before the strict parsing below, and needs neither fvm nor the build.
if ($args.Count -gt 0 -and "$($args[0])" -eq 'todo') {
    if (-not (Get-Command 'bun' -ErrorAction SilentlyContinue)) {
        [Console]::Error.WriteLine('rill: bun is not installed or not on PATH; rill todo runs on it.')
        exit 1
    }
    $todoArgs = @($args | Select-Object -Skip 1 | ForEach-Object { "$_" })
    & bun run (Join-Path $PSScriptRoot 'tools\todo\cli.ts') @todoArgs
    exit $LASTEXITCODE
}

# ---------------------------------------------------------------------------
# Arguments — anything unrecognised is an error, not a no-op. A mistyped
# `--traget` would otherwise build main.dart while you think you built a probe.
# ---------------------------------------------------------------------------

$Action = $null
$Target = $null
$Help = $false
$Detach = $false
$Debug = $false

for ($i = 0; $i -lt $args.Count; $i++) {
    $arg = "$($args[$i])"
    if ($Subcommands -contains $arg) {
        if ($Action) { Stop-Usage "one subcommand at a time ('$Action' and '$arg')" }
        $Action = $arg
    } elseif ($arg -eq '--detach') {
        $Detach = $true
    } elseif ($arg -eq '--debug') {
        $Debug = $true
    } elseif ($arg -eq '--target') {
        if ($i + 1 -ge $args.Count -or "$($args[$i + 1])".StartsWith('-')) {
            Stop-Usage '--target needs a Dart file, e.g. --target lib/probe_task19.dart'
        }
        $i++
        $Target = "$($args[$i])"
    } elseif ($arg -eq '-h' -or $arg -eq '--help') {
        $Help = $true
    } else {
        Stop-Usage "unrecognised argument '$arg'"
    }
}

if ($Help -or -not $Action) {
    Show-Help
    exit 0
}
if ($Detach -and $Action -notin @('run', 'open')) { Stop-Usage '--detach only applies to run and open' }
if ($Debug -and $Action -ne 'run') { Stop-Usage '--debug only applies to run' }
if ($Debug -and $Detach) { Stop-Usage '--detach cannot be used with --debug: Flutter needs the terminal for hot reload and quit commands' }
if ($Target -and $Action -eq 'check') { Stop-Usage '--target does not apply to check' }
if ($Target -and $Action -eq 'open') { Stop-Usage '--target does not apply to open: it opens whatever was last built' }

# ---------------------------------------------------------------------------
# Environment
# ---------------------------------------------------------------------------

if ($Action -ne 'open' -and -not (Get-Command 'fvm' -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('rill: fvm is not installed or not on PATH. The global Flutter is not a ' +
        'substitute: it re-resolves app/pubspec.lock and breaks the next fvm command. Install fvm, ' +
        'then run setup.bat.')
    exit 1
}
if ($Action -in @('build', 'run', 'flutter', 'zip') -and -not (Get-Command 'bun' -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('rill: bun is not installed or not on PATH; it builds the sidecar and checks the model code.')
    exit 1
}

$envFile = Join-Path $PSScriptRoot '.env'
if (Test-Path $envFile) {
    foreach ($line in Get-Content $envFile) {
        if ($line -match '^\s*YT_COOKIE\s*=\s*(.*)$') {
            $value = $Matches[1].Trim()
            # Strip one pair of surrounding quotes, as build.bat's %%~B and Bun's
            # own .env loader both do. A variable set here wins over Bun's .env,
            # so a quoted value would reach the sidecar as a cookie that starts
            # with a quote — a sign-in that silently comes up anonymous.
            if ($value.Length -ge 2 -and $value[0] -eq $value[-1] -and ($value[0] -eq '"' -or $value[0] -eq "'")) {
                $value = $value.Substring(1, $value.Length - 2)
            }
            $env:YT_COOKIE = $value
        }
    }
}

# ---------------------------------------------------------------------------
# Work — always from the repo root, and always back where the caller was.
# ---------------------------------------------------------------------------

$exitCode = 0
Push-Location $PSScriptRoot
try {
    if ($Action -eq 'check') {
        Write-Host 'Running check...'
        # The todo reader's tests, which also check docs/todo.md itself (unique item numbers, all
        # below "Next number"). Needs bun but no install, and runs from the repo root.
        if (-not (Get-Command 'bun' -ErrorAction SilentlyContinue)) {
            throw 'bun is not installed or not on PATH; the todo file check runs on it.'
        }
        Invoke-Step 'todo file check' { bun test tools/todo/parse.test.ts }
        # No tracked text file may hold a control character (a "\a" a shell turned into a BEL).
        Invoke-Step 'text files check' { bun test tools/check-text-files.test.ts }
        Invoke-Step 'text files' { bun tools/check-text-files.ts }
        # The pull request workflow runs the release gate's jobs, copied; they must stay the same.
        Invoke-Step 'workflow gate sync' { bun test tools/workflow-gate-sync.test.ts }
        # Which pull requests may skip the Windows gate jobs (tools/ci-changes.ts).
        Invoke-Step 'ci changes' { bun test tools/ci-changes.test.ts }
        # When the model code is generated again (Update-ModelCode above).
        Invoke-Step 'model code check' { bun test tools/model-code.test.ts }
        Update-ModelCode
        Set-Location 'app'
        Invoke-Step 'test_suite_guard.dart' { fvm dart run tool/test_suite_guard.dart }
        Invoke-Step 'lint_gate.dart' { fvm dart run tool/lint_gate.dart }
        Write-Host 'Check passed.'
    } elseif ($Action -eq 'flutter') {
        Update-ModelCode
        Write-Host 'Running Flutter app in release mode...'
        Set-Location 'app'
        $flutterArgs = @('run', '--release', '-d', 'windows')
        if ($Target) { $flutterArgs += @('-t', $Target) }
        Invoke-Step 'flutter run' { fvm flutter @flutterArgs }
    } elseif ($Action -eq 'open') {
        $exe = Get-ReleaseExe
        if (-not (Test-Path $exe)) { throw "there is no release build at $exe yet. Run 'rill build' first." }

        # The trap CLAUDE.md spends its longest paragraph on: the app runs the
        # sidecar bundled beside it, not the one in sidecar/dist. After a
        # `bun run build` without a `rill build`, open would silently test the
        # old one, so say so. A warning, not a failure: opening an older build
        # on purpose is legitimate.
        $dist = Get-Item -ErrorAction SilentlyContinue 'sidecar\dist\sidecar.exe'
        $bundled = Get-Item -ErrorAction SilentlyContinue "$ReleaseDir\sidecar\dist\sidecar.exe"
        if (-not $bundled) {
            Write-Warning "the release build has no bundled sidecar, so the app will look for the repo's. Run 'rill build'."
        } elseif ($dist -and $dist.LastWriteTime -gt $bundled.LastWriteTime) {
            # `-f` binds tighter than `+`, so the whole message is joined first.
            $message = 'sidecar/dist is newer than the bundled sidecar ({0:yyyy-MM-dd HH:mm} vs {1:yyyy-MM-dd HH:mm}), ' +
                "so this runs the older one. Run 'rill build' to update it."
            Write-Warning ($message -f $dist.LastWriteTime, $bundled.LastWriteTime)
        }
        $exitCode = Start-ReleaseApp $Detach
    } elseif ($Action -eq 'run' -and $Debug) {
        $debugExe = Get-AppExe $true
        $running = @(Get-Process -Name 'rill' -ErrorAction SilentlyContinue |
            Where-Object { $_.Path -and $_.Path -ieq $debugExe })
        if ($running.Count -gt 0) {
            throw "the debug app is running (PID $($running.Id -join ', ')) and locks its folder. Close it and try again."
        }

        Write-Host 'Building sidecar for interactive debug run...'
        Set-Location 'sidecar'
        Invoke-Step 'bun run build' { bun run build }
        Set-Location $PSScriptRoot

        Write-Host 'Bundling sidecar into the Debug app folder...'
        $debugDir = Get-AppDir $true
        New-Item -ItemType Directory -Force -Path "$debugDir\sidecar\dist" | Out-Null
        Copy-Item -Force 'sidecar\dist\sidecar.exe' "$debugDir\sidecar\dist\sidecar.exe"
        Write-Host "  ok: $debugDir\sidecar\dist\sidecar.exe"

        Update-ModelCode
        Write-Host 'Running Flutter app in debug mode...'
        Set-Location 'app'
        $flutterArgs = @('run', '-d', 'windows')
        if ($Target) { $flutterArgs += @('-t', $Target) }
        Invoke-Step 'flutter run' { fvm flutter @flutterArgs }
    } else {
        # A running release app locks its own folder. MSBuild then spends ~15 s
        # retrying a DLL copy before failing with a wall of warnings, and the
        # sidecar copy below would fail the same way — say it plainly instead.
        $appDir = Get-AppDir $Debug
        $appExe = Get-AppExe $Debug
        $running = @(Get-Process -Name 'rill' -ErrorAction SilentlyContinue |
            Where-Object { $_.Path -and $_.Path -ieq $appExe })
        if ($running.Count -gt 0) {
            $mode = if ($Debug) { 'debug' } else { 'release' }
            throw "the $mode app is running (PID $($running.Id -join ', ')) and locks its folder. Close it and try again."
        }

        Write-Host 'Building sidecar...'
        Set-Location 'sidecar'
        Invoke-Step 'bun run build' { bun run build }
        Set-Location $PSScriptRoot

        Update-ModelCode
        Write-Host 'Building Flutter app...'
        Set-Location 'app'
        $flutterArgs = @('build', 'windows')
        if ($Debug) {
            $flutterArgs += '--debug'
        } else {
            $flutterArgs += '--release'
        }
        if ($Target) { $flutterArgs += @('-t', $Target) }
        Invoke-Step 'flutter build' { fvm flutter @flutterArgs }
        Set-Location $PSScriptRoot

        # Bundle the sidecar INTO the app folder.
        # Without this the folder is not self-contained: the app finds the sidecar by
        # looking beside its own executable first and then walking up from the working
        # directory, and on any machine without a checkout neither exists. The symptom
        # is "Failed to start sidecar process", which reads like the sidecar crashed
        # rather than like it was never shipped.
        Write-Host 'Bundling sidecar into the app folder...'
        New-Item -ItemType Directory -Force -Path "$appDir\sidecar\dist" | Out-Null
        Copy-Item -Force 'sidecar\dist\sidecar.exe' "$appDir\sidecar\dist\sidecar.exe"
        Write-Host "  ok: $appDir\sidecar\dist\sidecar.exe"

        # App-local copies of the VC++ runtime, the same three DLLs and the same
        # source .github/workflows/release.yml stages before packaging (its
        # comment: "these three DLLs are what Microsoft's redistribution terms
        # allow"). Without them rill.exe fails before any of our code runs —
        # "MSVCP140.dll was not found" — on any machine that doesn't already
        # have the redistributable installed for some other reason, which is
        # every dev machine that has Visual Studio but no genuinely clean one.
        # Measured 2026-09-28: a `rill build` output installed into a fresh
        # Windows Sandbox hit exactly this before this step existed.
        if (-not $Debug) {
            Write-Host 'Bundling the VC++ runtime into the release folder...'
            $system32 = Join-Path $env:SystemRoot 'System32'
            foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
                Copy-Item -Force (Join-Path $system32 $dll) "$appDir\$dll"
                Write-Host "  ok: $appDir\$dll"
            }
        }

        if ($Action -eq 'zip') {
            Write-Host 'Zipping the release folder...'
            Compress-Archive -Force -Path "$ReleaseDir\*" -DestinationPath $ArchiveFile
            Write-Host "  ok: $ArchiveFile"
            Write-Host 'Opening file explorer...'
            Invoke-Item $ReleaseDir
        } elseif ($Action -eq 'run') {
            $exitCode = Start-ReleaseApp $Detach $Debug
        }
    }
} catch {
    [Console]::Error.WriteLine("rill: $($_.Exception.Message)")
    $exitCode = 1
} finally {
    Pop-Location
}
exit $exitCode
