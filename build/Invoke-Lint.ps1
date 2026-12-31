#Requires -Version 5.1
<#
.SYNOPSIS
Runs PSScriptAnalyzer over the PowerShell in this repository. Used locally and in CI.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$settings = Join-Path -Path $repoRoot -ChildPath 'PSScriptAnalyzerSettings.psd1'

Import-Module -Name PSScriptAnalyzer

$findings = @()
foreach ($folder in 'windows', 'build') {
    $findings += @(Invoke-ScriptAnalyzer -Path (Join-Path -Path $repoRoot -ChildPath $folder) -Recurse -Settings $settings)
}

if ($findings.Count -gt 0) {
    $findings |
        Select-Object -Property RuleName, Severity, ScriptName, Line, Message |
        Format-List |
        Out-String -Width 200 |
        Write-Output
    Write-Output "Lint failed: $($findings.Count) finding(s)."
    exit 1
}

Write-Output 'Lint passed.'
exit 0
