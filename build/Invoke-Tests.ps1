#Requires -Version 5.1
<#
.SYNOPSIS
Runs the Pester tests. Used locally and in CI.

.DESCRIPTION
Some tests need more than PowerShell and say so by skipping themselves:

  - tests/EndToEnd.Tests.ps1, tests/PushEndToEnd.Tests.ps1 and
    tests/WslHelperScript.Tests.ps1 need a Linux computer with sshd, rsync and rrsync
    (the second also sha256sum and python3). They start an SSH server of their own on
    localhost, and the second runs real pushes against it.
  - tests/Verify.Tests.ps1 needs a Linux computer with python3.
  - tests/Wsl.Tests.ps1 needs Windows with a Linux distribution in WSL, and only runs
    when PINNED_SYNC_WSL_TESTS=1, because it works inside that distribution. Its second
    part pushes from Windows to an SSH server it starts inside the distribution, for
    which the distribution needs sshd, rsync with rrsync, python3 and sha256sum.

Set PINNED_SYNC_REQUIRE_LAB=1 to have these fail, rather than skip, where a tool they
need is missing.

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
