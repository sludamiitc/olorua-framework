# Run a Blender python script headless, with unambiguous exit status.
#
# This host has no `pwsh` (Windows PowerShell 5.1 only) and its execution policy
# refuses even locally created unsigned .ps1 files, so always invoke it as:
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\bl.ps1 -Script .\build.py
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\bl.ps1 -Script .\build.py -Out .\out\model
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\bl.ps1 -Script tools\bl_render.py `
#       -Blend .\out\model.blend -Out .\out\views -Engine EEVEE -Res 768 -Extra '--views','iso,front'
#
# tools\bl.mjs is the primary wrapper; it needs no policy bypass and chains
# build -> inspect -> render in one call.
#
# -ByPython runs the file with the system python instead (only useful for scripts
# that do not import bpy). Blender's bundled python is not a pip target.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Script,
    [string]$Out,
    [string]$Blend,
    [string]$Input,
    [ValidateSet('EEVEE', 'CYCLES')][string]$Engine = 'EEVEE',
    [int]$Res = 768,
    [int]$Samples = 32,
    [string[]]$Extra = @(),
    [string]$BlenderExe,
    [switch]$NoFactoryStartup,
    [switch]$ByPython
)

# Blender writes progress, INFO and DeprecationWarning lines to stderr during a
# perfectly successful run. Under 'Stop' Windows PowerShell turns any native stderr
# into a terminating error, so keep this at 'Continue' and judge success by exit code
# and the report markers instead.
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$skill = Split-Path -Parent $here
$exe = $Script
if (-not [System.IO.Path]::IsPathRooted($exe)) { $exe = Join-Path (Get-Location).Path $exe }
if (-not (Test-Path $exe)) { throw "script not found: $exe" }

$leaves = @('bl_render.py', 'bl_inspect.py')
$isHelper = $leaves -contains (Split-Path -Leaf $exe)

$blenderArgs = @()
if ($ByPython) {
    $python = (Get-Command python -ErrorAction SilentlyContinue).Source
    if (-not $python) { throw '-ByPython requested but no python on PATH' }
    $blenderArgs += $exe
} else {
    if (-not $BlenderExe) {
        # this host's effective policy is RemoteSigned and child scopes are undefined,
        # so invoke the sibling helper with an explicit bypass instead of relying on
        # the caller's policy.
        $BlenderExe = & powershell.exe -NoProfile -ExecutionPolicy Bypass `
            -File (Join-Path $here 'find-blender.ps1')
        if (-not $BlenderExe) { throw 'no Blender installation found; run find-blender.ps1 -All to inspect' }
    }
    $blenderArgs += @($BlenderExe, '-b')
    if (-not $NoFactoryStartup) { $blenderArgs += '--factory-startup' }
    $blenderArgs += @('--python', $exe, '--')
    if ($isHelper) {
        if ($Blend) { $blenderArgs += @('--blend', $Blend) }
        elseif ($Input) { $blenderArgs += @('--input', $Input) }
        if ($Out) { $blenderArgs += @('--out-dir', $Out) }
        if ($Engine) { $blenderArgs += @('--engine', $Engine) }
        if ($Res) { $blenderArgs += @('--res', "$Res") }
        if ($Samples) { $blenderArgs += @('--samples', "$Samples") }
    } elseif ($Out -or $Blend -or $Input) {
        # give the user's own script the conventional flags after a bare --
        if ($Out) { $blenderArgs += @('--out-dir', $Out) }
        if ($Blend) { $blenderArgs += @('--blend', $Blend) }
        if ($Input) { $blenderArgs += @('--input', $Input) }
    }
}
if ($Extra.Count -gt 0) { $blenderArgs += $Extra }

Write-Verbose ("running: " + ($blenderArgs -join ' '))

$output = & $blenderArgs[0] $blenderArgs[1..($blenderArgs.Count - 1)] 2>&1
$code = $LASTEXITCODE
$text = $output | Out-String

# Blender can exit 0 while the python script has failed; surface that honestly.
$failed = ($code -ne 0) -or ($text -match '(?m)^Traceback \(most recent call last\)')
$markers = [regex]::Matches($text, '(?m)^(RENDER_REPORT|INSPECT_REPORT|RESULT|BL_REPORT) .*$')
foreach ($m in $markers) { Write-Output $m.Value }
if (-not $markers.Count) { Write-Output $text.TrimEnd() }

if ($failed) {
    $err = ($text -split "`n" | Where-Object { $_ -match 'Error|error:|Exception' } | Select-Object -Last 12) -join "`n"
    [Console]::Error.WriteLine("blender run FAILED (exit $code)")
    if ($err) { [Console]::Error.WriteLine($err) }
    exit 1
}
if (-not $markers.Count) {
    [Console]::Error.WriteLine('blender run produced no report marker - the script may not have run')
    exit 1
}
exit 0
