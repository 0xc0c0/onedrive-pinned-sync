function Get-PinnedSyncSchedule {
    <#
    .SYNOPSIS
    Says whether pushes run on a schedule, how often, and how the last scheduled run went.

    .DESCRIPTION
    Read-only. The schedule is one task in the Windows Task Scheduler, made with
    Set-PinnedSyncSchedule (pinned-sync schedule). This reads it back, with the record
    the last scheduled run left.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .OUTPUTS
    An object: Scheduled says whether there is a task; EveryMinutes and Description say
    how often it runs; ShowWindow whether a console window is shown while it runs;
    Enabled whether it is turned on; RunsThisCopy whether it runs the copy of the tool
    this was called from; TaskName, Script and Log say where things are; LastRun holds
    the record of the last scheduled run, or $null.

    .EXAMPLE
    Get-PinnedSyncSchedule
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string] $ConfigPath
    )

    $state = Get-ScheduledPushState -ConfigPath $ConfigPath
    $parsed = $state.Parsed
    $scheduled = ($null -ne $state.Task -and $null -ne $parsed -and $parsed.Ours -and $parsed.Minutes -gt 0)

    $minutes = 0
    $description = 'not scheduled'
    $showWindow = $false
    $script = ''
    if ($scheduled) {
        $minutes = [int]$parsed.Minutes
        $description = Format-ScheduleMinutes -Minutes $minutes
        $showWindow = [bool]$parsed.ShowWindow
        $script = [string]$parsed.Script
    }

    return [pscustomobject][ordered]@{
        Scheduled    = $scheduled
        EveryMinutes = $minutes
        Description  = $description
        ShowWindow   = $showWindow
        Enabled      = ($scheduled -and [bool]$state.Task.Enabled -and [bool]$parsed.Enabled)
        RunsThisCopy = ($scheduled -and [string]::Equals($script, [string]$state.Script, [System.StringComparison]::OrdinalIgnoreCase))
        TaskName     = [string]$state.TaskName
        Script       = $script
        Log          = [string]$state.Log
        LastRun      = $state.Record
    }
}
