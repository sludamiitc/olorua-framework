# Locate the Blender installation used by the blender-modeling skill.
# Prints the resolved blender.exe path, or exits 1 when none is found.
[CmdletBinding()]
param(
    [switch]$All
)

$ErrorActionPreference = 'Stop'
$found = New-Object System.Collections.Generic.List[string]

$roots = @(
    'C:\Program Files\Blender Foundation'
    "$env:LOCALAPPDATA\Programs\Blender Foundation"
    'C:\Program Files (x86)\Blender Foundation'
)

foreach ($root in $roots) {
    if (-not (Test-Path $root)) { continue }
    Get-ChildItem $root -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $exe = Join-Path $_.FullName 'blender.exe'
        if (Test-Path $exe) { $found.Add($exe) }
    }
}

# any Blender on PATH, as a last resort
$onPath = Get-Command blender -ErrorAction SilentlyContinue
if ($onPath) { $found.Add($onPath.Source) }

$found = @($found | Sort-Object -Unique -Descending)

if ($found.Count -eq 0) {
    Write-Error 'No Blender installation found. Install Blender, or extend the search roots in tools\find-blender.ps1.'
    exit 1
}

if ($All) {
    $found | ForEach-Object { Write-Output $_ }
} else {
    Write-Output $found[0]
}
exit 0
