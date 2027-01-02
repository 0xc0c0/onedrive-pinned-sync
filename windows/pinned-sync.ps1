#Requires -Version 5.1
<#
.SYNOPSIS
The onedrive-pinned-sync command: set up what to copy and where to, set up SSH inside WSL,
check that everything is ready, and push.

.DESCRIPTION
  pinned-sync add             Add a configuration: choose a OneDrive-synced folder and where to copy it
  pinned-sync list            Show the configurations
  pinned-sync edit [name]     Change a configuration
  pinned-sync ssh [name]      Set up, repair or test SSH inside WSL for a configuration
  pinned-sync vpn [name]      Set up or test a VPN tunnel inside WSL that a push starts when it needs it
  pinned-sync check [name]    Report whether this computer and the configurations are ready
  pinned-sync fix [name]      Offer to put right what the check found and this tool can do itself
  pinned-sync push [name]     Copy the source folder to the Linux host, and check the result
  pinned-sync schedule        Have Windows push every configuration on a schedule, or stop that
  pinned-sync remove [name]   Remove a configuration
  pinned-sync help            Show the commands

Settings are changed with these commands, not by editing the settings file. The commands
that change settings ask questions, so run them in a console window; so does fix, before
it changes anything. check and push ask nothing.

.PARAMETER Command
add, list, edit, ssh, vpn, check, fix, push, schedule, remove or help.

.PARAMETER Name
The configuration the command is about. Where it is left out and there are several, the
command asks which one; check, fix and push without a name cover all of them.

.PARAMETER ConfigPath
The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

.PARAMETER Redact
With check: replace folder paths, host names, account and configuration names with
<redacted>, for a report you intend to share.

.PARAMETER AsJson
With check: write the results as JSON instead of text.

.PARAMETER Preview
With push: say what would be copied and deleted, and change nothing.

.PARAMETER Thorough
With push: after copying, compare every file with the source by content instead of by size
and time. Both computers read every file.

.PARAMETER AllowLargeDeletion
With push: let it delete more than half of the copy. Without this, such a push stops
before changing anything.

.PARAMETER Scheduled
With push: what the scheduled task runs. Every configuration is pushed, what is said goes
to a log as well, and a record of the run is kept for the check to report.

.PARAMETER Every
With schedule: how often to push, such as 15m, 1h, 4h or 1d. With it, nothing is asked.

.PARAMETER Off
With schedule: remove the schedule. With vpn: stop using the VPN add-on for a configuration.

.PARAMETER ShowWindow
With schedule and -Every: show a console window while a scheduled push runs.

.EXAMPLE
.\pinned-sync.cmd add

.EXAMPLE
.\pinned-sync.cmd push team -Preview

.EXAMPLE
.\pinned-sync.cmd check -Redact

.EXAMPLE
.\pinned-sync.cmd schedule -Every 1h

.NOTES
Exit code. For check: 0 ready, 1 action needed, 2 blocked. For the other commands:
0 done, 1 not done.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)] [string] $Command = 'help',
    [Parameter(Position = 1)] [string] $Name = '',
    [string] $ConfigPath = '',
    [switch] $Redact,
    [switch] $AsJson,
    [switch] $Preview,
    [switch] $Thorough,
    [switch] $AllowLargeDeletion,
    [switch] $Scheduled,
    [string] $Every = '',
    [switch] $Off,
    [switch] $ShowWindow
)

$ErrorActionPreference = 'Stop'

$modulePath = Join-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
Import-Module -Name $modulePath -Force

$code = Invoke-PinnedSyncCommand -Command $Command -Name $Name -ConfigPath $ConfigPath -Redact:$Redact -AsJson:$AsJson `
    -Preview:$Preview -Thorough:$Thorough -AllowLargeDeletion:$AllowLargeDeletion `
    -Scheduled:$Scheduled -Every $Every -Off:$Off -ShowWindow:$ShowWindow
exit $code
