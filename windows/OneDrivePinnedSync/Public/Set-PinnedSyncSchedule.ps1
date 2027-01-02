function Set-PinnedSyncSchedule {
    <#
    .SYNOPSIS
    Has Windows push every configuration on a schedule, changes that schedule, or removes it.

    .DESCRIPTION
    The schedule is one task in the Windows Task Scheduler, called onedrive-pinned-sync.
    It runs "pinned-sync push -Scheduled": a push of every configuration, one after the
    other, each with the same checks as a push you start yourself.

    The task runs as you, and only while you are signed in to Windows, so it needs no
    password and no administrator. It runs on battery too, and makes up once for a run
    that was missed while the computer was asleep. A run that is still going when the
    next one is due is left to finish.

    A scheduled run has no window to write to. What it says goes to a log, and the check
    (pinned-sync check) reports how the last run went.

    Without -Every or -Off it asks: how often, and whether to show a window. Then it
    offers to run the task once, which is the proof that it works on this computer.

    The task runs the copy of the tool this was called from. If you move that folder,
    run this again.

    .PARAMETER Every
    How often: 15m, 1h, 4h, 1d, or a number of minutes. Five minutes at least, a week at
    most. With this, nothing is asked.

    .PARAMETER Off
    Remove the schedule. Nothing is asked.

    .PARAMETER ShowWindow
    With -Every: show a console window while a scheduled push runs. Without it, nothing
    appears on the screen.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .OUTPUTS
    $true when the schedule is as asked for.

    .EXAMPLE
    Set-PinnedSyncSchedule -Every 1h

    .EXAMPLE
    Set-PinnedSyncSchedule -Off
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Asks the person itself, or is told exactly what to do.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [string] $Every = '',
        [switch] $Off,
        [switch] $ShowWindow,
        [string] $ConfigPath
    )

    if (-not (Test-IsWindowsHost)) {
        Write-UserLine 'Pushing on a schedule uses the Windows Task Scheduler, which needs Windows.'
        return $false
    }
    if ($Off -and $Every -ne '') { throw 'Say either how often (-Every) or that the schedule is to go (-Off), not both.' }

    $state = Get-ScheduledPushState -ConfigPath $ConfigPath
    $current = Get-PinnedSyncSchedule -ConfigPath $ConfigPath
    $asked = (-not $Off -and $Every -eq '')
    $minutes = 0
    $window = [bool]$ShowWindow

    if ($asked) {
        Write-UserLine 'Pushing on a schedule'
        Write-UserLine ''
        if ($current.Scheduled) {
            $how = 'without a window'
            if ($current.ShowWindow) { $how = 'in a console window' }
            Write-UserLine "Now: every configuration is pushed $($current.Description), $how, while you are signed in to Windows."
            foreach ($line in @(Format-ScheduledRunRecord -Record $current.LastRun)) { Write-UserLine "  $line" }
            if (-not $current.RunsThisCopy) {
                Write-UserLine "  It runs another copy of this tool: $($current.Script)"
                Write-UserLine '  Choosing how often, below, makes it run this one.'
            }
        }
        else {
            Write-UserLine 'Now: not scheduled. Pushes happen when you run them.'
        }
        Write-UserLine ''
        Write-UserLine 'How often should every configuration be pushed?'
        $options = @('Every 15 minutes', 'Every hour', 'Every 4 hours', 'Once a day')
        $values = @(15, 60, 240, 1440)
        if ($current.Scheduled) { $options += 'Not on a schedule any more' }
        $choice = Read-UserChoice -Option $options -Default 1
        if ($choice -ge $values.Count) {
            $Off = $true
        }
        else {
            $minutes = [int]$values[$choice]
            Write-UserLine ''
            Write-UserLine 'A scheduled push can run without anything appearing on the screen, or in a console window'
            Write-UserLine 'that closes when it is done. Either way, what it says is kept in a log.'
            $window = Read-UserConfirm -Prompt 'Show a window while it runs?' -Default ([bool]$current.ShowWindow)
        }
    }
    elseif (-not $Off) {
        $minutes = ConvertTo-ScheduleMinutes -Text $Every
    }

    if ($Off) {
        if ($null -eq $state.Task) {
            Write-UserLine 'There is no schedule to remove.'
            return $true
        }
        if (-not (Unregister-TaskSchedulerTask -Name $state.TaskName)) {
            Write-UserLine "The task '$($state.TaskName)' could not be removed. Remove it in the Task Scheduler of Windows."
            return $false
        }
        Write-UserLine 'The schedule is removed. Pushes happen when you run them.'
        return $true
    }

    $action = Get-ScheduledPushAction -ConfigPath $ConfigPath -ShowWindow:$window
    $start = [System.DateTime]::Now.AddMinutes(5)
    $xml = New-ScheduledTaskXml -Minutes $minutes -Action $action -UserId (Get-CurrentUserSid) -Start $start
    try {
        Register-TaskSchedulerTask -Name $state.TaskName -Xml $xml
    }
    catch {
        Write-UserLine "Windows did not take the task: $($_.Exception.Message)"
        return $false
    }
    # Read back, so that what is said is what Windows holds.
    $made = Get-PinnedSyncSchedule -ConfigPath $ConfigPath
    if (-not $made.Scheduled -or $made.EveryMinutes -ne $minutes) {
        Write-UserLine "The task '$($state.TaskName)' was handed to Windows, but it is not there as it should be. Look at it in the Task Scheduler."
        return $false
    }

    $how = 'Nothing appears on the screen when it runs.'
    if ($window) { $how = 'A console window is shown while it runs.' }
    Write-UserLine ''
    Write-UserLine "Scheduled: every configuration is pushed $($made.Description), from $($start.ToString('HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)) on."
    Write-UserLine "Windows runs it while you are signed in, on battery too. $how"
    Write-UserLine "What each run says is written to:  $($made.Log)"
    Write-UserLine 'How the last run went:  pinned-sync check     To change or remove the schedule:  pinned-sync schedule'

    if ($asked) {
        Write-UserLine ''
        if (Read-UserConfirm -Prompt 'Run it once now, to see that it works on this computer?' -Default $true) {
            return (Invoke-ScheduledTestRun -ConfigPath $ConfigPath)
        }
    }
    return $true
}
