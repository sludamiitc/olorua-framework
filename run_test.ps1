param(
  [string]$Framework = "resource/snapshots/18岁健康男性_极端寒冷_衰竭测试_v1.json",
  [string]$Task = "resource/tasks/extreme_cold_death.json",
  [int]$Rounds = 0,
  [string]$Effort = "high",
  [int]$MaxTokens = 3000
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $root

New-Item -ItemType Directory -Force build | Out-Null
if (-not (Test-Path "build\olorua-test.exe")) {
  Write-Host "构建 runner..."
  & "C:\Users\GroupTheory\Dev\odin\odin.exe" build src/runner -out:build/olorua-test.exe
  if ($LASTEXITCODE -ne 0) { throw "构建失败" }
}

$arguments = @("--framework", $Framework, "--task", $Task, "--effort", $Effort, "--max-tokens", $MaxTokens, "--out", "resource/reports")
if ($Rounds -gt 0) { $arguments += @("--rounds", "$Rounds") }

& ".\build\olorua-test.exe" @arguments