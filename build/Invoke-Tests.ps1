#Requires -Version 5.1
<#
.SYNOPSIS
Runs the Pester tests. Used locally and in CI.

.DESCRIPTION
Some tests need more than PowerShell and say so by skipping themselves:

  - tests/EndToEnd.Tests.ps1 and tests/WslHelperScript.Tests.ps1 need a Linux computer
    with sshd, rsync and rrsync. They start an SSH server of their own on localhost.
    Set PINNED_SYNC_REQUIRE_LAB=1 to have them fail, rather than skip, where they cannot
    run.
  - tests/Wsl.Tests.ps1 needs Windows with a Linux distribution in WSL, and only runs
    when PINNED_SYNC_WSL_TESTS=1, because it works inside that distribution.

.PARAMETER Path
The test file or folder to run. Defaults to all of tests/.
#>
[CmdletBinding()]
param(
    [string] $Path
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $Path) { $Path = Join-Path -Path $repoRoot -ChildPath 'tests' }

Import-Module -Name Pester -MinimumVersion 5.5.0 -MaximumVersion 5.99.99

$configuration = New-PesterConfiguration
$configuration.Run.Path = $Path
$configuration.Run.Exit = $true
$configuration.Output.Verbosity = 'Detailed'

Invoke-Pester -Configuration $configuration
