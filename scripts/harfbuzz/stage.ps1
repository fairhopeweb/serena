# Run from an x64 Visual Studio developer shell with Swift 6.4.4 and Git for Windows on PATH.
param(
  [Parameter(Mandatory)][string]$Cache,
  [Parameter(Mandatory)][string]$Output,
  [switch]$Fetch
)
$ErrorActionPreference = 'Stop'
$gitRoot = Split-Path -Parent (Split-Path -Parent (Get-Command git.exe).Source)
$bash = Join-Path $gitRoot 'bin/bash.exe'
if (!(Test-Path $bash)) { throw 'Use the Git for Windows cmd/git.exe on PATH.' }
foreach ($tool in 'swift', 'clang++', 'llvm-ar', 'dumpbin') {
  Get-Command $tool -ErrorAction Stop | Out-Null
}
$options = @()
if ($Fetch) { $options += '--fetch' }
# Use Git Bash rather than the WSL launcher. Preserve the developer shell's toolchain.
$entry = (Join-Path $PSScriptRoot 'stage.sh').Replace('\', '/')
& $bash $entry @options $Cache.Replace('\', '/') $Output.Replace('\', '/')
if ($LASTEXITCODE -ne 0) { throw "HarfBuzz staging failed ($LASTEXITCODE)" }
