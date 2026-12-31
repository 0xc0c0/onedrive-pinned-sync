#Requires -Version 5.1
<#
.SYNOPSIS
Checks that this Windows computer has everything onedrive-pinned-sync needs, and reports it.

.DESCRIPTION
Read-only: nothing is installed, created or changed. The report lists each requirement as
OK, WARNING, ACTION (something you can fix, with the fix), BLOCKED (this computer's policy
or version prevents it) or SKIPPED (waiting on an earlier item).

Run it as often as you like. A later version adds a setup mode that makes the fixes for you.

.PARAMETER ConfigPath
The config file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

.PARAMETER Redact
Replace folder paths, host names and the Windows user and computer names with <redacted>,
for a report you intend to share.

.PARAMETER AsJson
Write the results as JSON instead of text.

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\bootstrap.ps1

.EXAMPLE
powershell -NoProfile -ExecutionPolicy Bypass -File .\bootstrap.ps1 -Redact

.NOTES
Exit code: 0 ready, 1 action needed, 2 blocked.
#>
[CmdletBinding()]
param(
    [string] $ConfigPath,
    [switch] $Redact,
    [switch] $AsJson
)

$ErrorActionPreference = 'Stop'

$modulePath = Join-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
Import-Module -Name $modulePath -Force

$arguments = @{}
if ($ConfigPath) { $arguments['ConfigPath'] = $ConfigPath }
$results = @(Get-PinnedSyncPrerequisite @arguments)

if ($AsJson) {
    if ($Redact) {
        Write-Warning 'The JSON output is not redacted. Use the text report with -Redact for sharing.'
    }
    $results | Select-Object -Property Id, Name, Status, Detail, Fix | ConvertTo-Json -Depth 4
}
else {
    Format-PinnedSyncReport -Result $results -Redact:$Redact
}

$statuses = @($results | ForEach-Object { $_.Status })
if ($statuses -contains 'Blocked') { exit 2 }
if ($statuses -contains 'ActionNeeded') { exit 1 }
exit 0
