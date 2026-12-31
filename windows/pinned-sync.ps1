#Requires -Version 5.1
<#
.SYNOPSIS
The onedrive-pinned-sync command: set up what to copy and where to, set up SSH inside WSL,
and check that everything is ready.

.DESCRIPTION
  pinned-sync add             Add a configuration: choose a OneDrive-synced folder and where to copy it
  pinned-sync list            Show the configurations
  pinned-sync edit [name]     Change a configuration
  pinned-sync ssh [name]      Set up, repair or test SSH inside WSL for a configuration
  pinned-sync check [name]    Report whether this computer and the configurations are ready
  pinned-sync remove [name]   Remove a configuration
  pinned-sync help            Show the commands

Settings are changed with these commands, not by editing the settings file. The commands
ask questions, so run them in a console window.

.PARAMETER Command
add, list, edit, ssh, check, remove or help.

.PARAMETER Name
The configuration the command is about. Where it is left out and there are several, the
command asks which one; check without a name covers all of them.

.PARAMETER ConfigPath
The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

.PARAMETER Redact
With check: replace folder paths, host names, account and configuration names with
<redacted>, for a report you intend to share.

.PARAMETER AsJson
With check: write the results as JSON instead of text.

.EXAMPLE
.\pinned-sync.cmd add

.EXAMPLE
.\pinned-sync.cmd check -Redact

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
    [switch] $AsJson
)

$ErrorActionPreference = 'Stop'

$modulePath = Join-Path -Path (Join-Path -Path $PSScriptRoot -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
Import-Module -Name $modulePath -Force

$code = Invoke-PinnedSyncCommand -Command $Command -Name $Name -ConfigPath $ConfigPath -Redact:$Redact -AsJson:$AsJson
exit $code
