# Pushing on a schedule: one task in the Windows Task Scheduler, which runs
# "pinned-sync push -Scheduled" for every configuration, one after the other.
#
# The task is the only place the schedule is kept: how often it runs is read back from it,
# not from the settings file. It runs as the person who made it, only while they are
# signed in to Windows (so it needs no password), with no more rights than they have.
#
# A scheduled run has no window to write to. What it has to say goes into a log, and how
# it ended into a small record, both in the state folder:
#
#   scheduled.log        what every scheduled run said, with the time of each line
#   scheduled.log.1      the log before it was last started afresh (at about 1 MB)
#   scheduled-last.txt   the record of the last scheduled run: name=value lines

function ConvertTo-ScheduleMinutes {
    # "15m", "2h", "1d" or a number of minutes, as a number of minutes. Throws a sentence
    # for anything else, and for less than five minutes or more than a week.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'It returns a number of minutes.')]
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowNull()] [AllowEmptyString()] [string] $Text
    )

    $value = ([string]$Text).Trim().ToLowerInvariant()
    $minutes = 0
    if ($value -match '^([0-9]{1,5})\s*(m|min|minutes?)?$') { $minutes = [int]$Matches[1] }
    elseif ($value -match '^([0-9]{1,4})\s*(h|hours?)$') { $minutes = [int]$Matches[1] * 60 }
    elseif ($value -match '^([0-9]{1,2})\s*(d|days?)$') { $minutes = [int]$Matches[1] * 1440 }
    else { throw "Say how often like this: 15m, 1h, 4h or 1d. '$Text' is not understood." }

    if ($minutes -lt 5) { throw 'A push every few minutes would hardly finish before the next one starts. Five minutes is the least.' }
    if ($minutes -gt 10080) { throw 'Once a week (7d) is the longest.' }
    return $minutes
}

function Format-ScheduleMinutes {
    # 60 -> "every hour", 15 -> "every 15 minutes", 1440 -> "once a day".
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'It is given a number of minutes.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [int] $Minutes
    )

    if ($Minutes -eq 1440) { return 'once a day' }
    if ($Minutes -gt 0 -and $Minutes % 1440 -eq 0) { return "every $($Minutes / 1440) days" }
    if ($Minutes -eq 60) { return 'every hour' }
    if ($Minutes -gt 0 -and $Minutes % 60 -eq 0) { return "every $($Minutes / 60) hours" }
    return "every $Minutes minutes"
}

function ConvertTo-TaskDuration {
    # Minutes, in the form the Task Scheduler writes a span of time: PT15M, PT4H, P1D.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [ValidateRange(1, 44640)] [int] $Minutes
    )

    if ($Minutes % 1440 -eq 0) { return "P$($Minutes / 1440)D" }
    if ($Minutes % 60 -eq 0) { return "PT$($Minutes / 60)H" }
    return "PT${Minutes}M"
}

function ConvertFrom-TaskDuration {
    # The other way round; 0 for text that is not such a span.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowNull()] [AllowEmptyString()] [string] $Text
    )

    if ([string]$Text -cnotmatch '^P(?:([0-9]+)D)?(?:T(?:([0-9]+)H)?(?:([0-9]+)M)?(?:[0-9]+S)?)?$') { return 0 }
    $minutes = 0
    if ($Matches[1]) { $minutes += [int]$Matches[1] * 1440 }
    if ($Matches[2]) { $minutes += [int]$Matches[2] * 60 }
    if ($Matches[3]) { $minutes += [int]$Matches[3] }
    return $minutes
}

function Get-ScheduledTaskName {
    # The name of the task. Settings kept somewhere else than the usual place get a task
    # of their own, so that two sets of settings never share one.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()] [string] $ConfigPath = ''
    )

    $usual = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath((Get-PinnedSyncDefaultConfigPath))
    if (-not $ConfigPath) { return 'onedrive-pinned-sync' }
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
    if ([string]::Equals($full, $usual, [System.StringComparison]::OrdinalIgnoreCase)) { return 'onedrive-pinned-sync' }
    return 'onedrive-pinned-sync ' + (Get-TextSha256 -Text $full.ToLowerInvariant()).Substring(0, 8)
}

function Get-ScheduledPushAction {
    # The program the task starts, and what it is started with: the PowerShell that is
    # part of Windows, running this copy of pinned-sync.ps1.
    #
    # Without a window, that PowerShell is started through conhost.exe --headless, which
    # gives a console program a console that is not shown. (Started directly, PowerShell
    # would open a window every time, if only for a moment.)
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()] [string] $ConfigPath = '',
        [switch] $ShowWindow
    )

    # Paths of Windows, put together as text: they are for the task, and this also has
    # to work where a test runs it on another system.
    $windows = ([string]$env:SystemRoot).TrimEnd('\')
    if ($windows -eq '') { $windows = 'C:\Windows' }
    $system = $windows + '\System32'
    $shell = $system + '\WindowsPowerShell\v1.0\powershell.exe'
    $entry = Join-Path -Path (Split-Path -Parent $script:ModuleRoot) -ChildPath 'pinned-sync.ps1'

    $arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" push -Scheduled' -f $entry
    $usual = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath((Get-PinnedSyncDefaultConfigPath))
    if ($ConfigPath) {
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
        if (-not [string]::Equals($full, $usual, [System.StringComparison]::OrdinalIgnoreCase)) {
            $arguments += ' -ConfigPath "{0}"' -f $full
        }
    }
    foreach ($path in $entry, $arguments) {
        if ($path -match '[\x00-\x1F]') { throw 'The path of this tool has a character in it that a scheduled task cannot carry.' }
    }

    $command = $shell
    if (-not $ShowWindow) {
        $command = $system + '\conhost.exe'
        $arguments = '--headless "{0}" {1}' -f $shell, $arguments
    }
    return [pscustomobject]@{
        Command          = $command
        Arguments        = $arguments
        WorkingDirectory = (Split-Path -Parent $entry)
        Script           = $entry
    }
}

function New-ScheduledTaskXml {
    # The task, in the form the Task Scheduler takes it.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds a text; changes nothing.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [ValidateRange(5, 10080)] [int] $Minutes,
        [Parameter(Mandatory = $true)] $Action,
        # Who the task runs as: the security identifier of the Windows account.
        [Parameter(Mandatory = $true)] [string] $UserId,
        # When it runs first; after that, every so many minutes from then on.
        [System.DateTime] $Start = [System.DateTime]::Now.AddMinutes(5)
    )

    $escape = { param($Text) [System.Security.SecurityElement]::Escape([string]$Text) }
    $boundary = $Start.ToString('yyyy-MM-ddTHH:mm:00', [System.Globalization.CultureInfo]::InvariantCulture)
    $lines = @(
        '<?xml version="1.0" encoding="UTF-16"?>'
        '<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">'
        '  <RegistrationInfo>'
        '    <Description>onedrive-pinned-sync: pushes every configuration to its Linux host. Made, changed and removed with "pinned-sync schedule".</Description>'
        '  </RegistrationInfo>'
        '  <Triggers>'
        '    <TimeTrigger>'
        '      <Repetition>'
        "        <Interval>$(ConvertTo-TaskDuration -Minutes $Minutes)</Interval>"
        '        <StopAtDurationEnd>false</StopAtDurationEnd>'
        '      </Repetition>'
        "      <StartBoundary>$boundary</StartBoundary>"
        '      <Enabled>true</Enabled>'
        '    </TimeTrigger>'
        '  </Triggers>'
        '  <Principals>'
        '    <Principal id="Author">'
        "      <UserId>$(& $escape $UserId)</UserId>"
        '      <LogonType>InteractiveToken</LogonType>'
        '      <RunLevel>LeastPrivilege</RunLevel>'
        '    </Principal>'
        '  </Principals>'
        '  <Settings>'
        # A run that is still going when the next one is due is left to finish.
        '    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>'
        '    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>'
        '    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>'
        '    <AllowHardTerminate>true</AllowHardTerminate>'
        # A run that was missed, because the computer was asleep, is made up for once.
        '    <StartWhenAvailable>true</StartWhenAvailable>'
        '    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>'
        '    <IdleSettings>'
        '      <StopOnIdleEnd>false</StopOnIdleEnd>'
        '      <RestartOnIdle>false</RestartOnIdle>'
        '    </IdleSettings>'
        '    <AllowStartOnDemand>true</AllowStartOnDemand>'
        '    <Enabled>true</Enabled>'
        '    <Hidden>false</Hidden>'
        '    <RunOnlyIfIdle>false</RunOnlyIfIdle>'
        '    <WakeToRun>false</WakeToRun>'
        '    <ExecutionTimeLimit>PT12H</ExecutionTimeLimit>'
        '    <Priority>7</Priority>'
        '  </Settings>'
        '  <Actions Context="Author">'
        '    <Exec>'
        "      <Command>$(& $escape $Action.Command)</Command>"
        "      <Arguments>$(& $escape $Action.Arguments)</Arguments>"
        "      <WorkingDirectory>$(& $escape $Action.WorkingDirectory)</WorkingDirectory>"
        '    </Exec>'
        '  </Actions>'
        '</Task>'
    )
    return (($lines -join "`r`n") + "`r`n")
}

function ConvertFrom-ScheduledTaskXml {
    # What a registered task says about itself: how often, what it runs, with or without
    # a window. Every value is empty or 0 where the text is not a task of this tool.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()] [AllowEmptyString()] [string] $Xml
    )

    $result = [ordered]@{ Minutes = 0; Command = ''; Arguments = ''; Script = ''; ShowWindow = $false; Enabled = $false; Ours = $false }
    $document = New-Object -TypeName System.Xml.XmlDocument
    try {
        $document.LoadXml([string]$Xml)
    }
    catch {
        return [pscustomobject]$result
    }

    $names = New-Object -TypeName System.Xml.XmlNamespaceManager -ArgumentList $document.NameTable
    $names.AddNamespace('t', 'http://schemas.microsoft.com/windows/2004/02/mit/task')
    $read = {
        param($Path)
        $node = $document.SelectSingleNode($Path, $names)
        if ($null -eq $node) { return '' }
        return [string]$node.InnerText
    }

    $result.Minutes = ConvertFrom-TaskDuration -Text (& $read '/t:Task/t:Triggers/t:TimeTrigger/t:Repetition/t:Interval')
    $result.Command = & $read '/t:Task/t:Actions/t:Exec/t:Command'
    $result.Arguments = & $read '/t:Task/t:Actions/t:Exec/t:Arguments'
    $result.Enabled = ((& $read '/t:Task/t:Settings/t:Enabled') -ne 'false')
    $result.ShowWindow = ($result.Arguments -notmatch '^\s*--headless\s')
    if ($result.Arguments -match '-File\s+"([^"]+)"\s+push\s+-Scheduled') {
        $result.Script = [string]$Matches[1]
        $result.Ours = $true
    }
    return [pscustomobject]$result
}

function Get-ScheduledPushState {
    # Everything there is to know about the schedule: the task as it is registered, and
    # the record of its last run. Task is $null where there is none.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()] [string] $ConfigPath = ''
    )

    $name = Get-ScheduledTaskName -ConfigPath $ConfigPath
    $stateRoot = Get-PinnedSyncStateRoot -ConfigPath $ConfigPath
    $task = Get-TaskSchedulerTask -Name $name
    $parsed = $null
    if ($null -ne $task) { $parsed = ConvertFrom-ScheduledTaskXml -Xml ([string]$task.Xml) }

    return [pscustomobject]@{
        TaskName = $name
        Task     = $task
        Parsed   = $parsed
        # Where this copy of the tool is, which is what a task made now would run.
        Script   = (Get-ScheduledPushAction -ConfigPath $ConfigPath).Script
        Log      = (Join-Path -Path $stateRoot -ChildPath 'scheduled.log')
        Record   = (Read-ScheduledRunRecord -Path (Join-Path -Path $stateRoot -ChildPath 'scheduled-last.txt'))
    }
}

function Read-ScheduledRunRecord {
    # The record of the last scheduled run, as a table of its values; $null when there
    # is none. Names: started, finished, state (running or done), pushed, failed, and
    # one "config.<name>" for each configuration, holding "pushed" or why it was not.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $values = @{}
    try {
        foreach ($line in @([System.IO.File]::ReadAllLines($Path))) {
            if ([string]$line -cmatch '^([A-Za-z0-9._-]+)=(.*)$') { $values[[string]$Matches[1]] = [string]$Matches[2] }
        }
    }
    catch {
        return $null
    }
    return $values
}

function Format-ScheduledRunRecord {
    # The record of the last scheduled run, in sentences.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()] [hashtable] $Record
    )

    if ($null -eq $Record -or -not $Record.ContainsKey('started')) { return @('It has not run yet.') }
    $when = [string]$Record['started']
    if ([string]$Record['state'] -ne 'done') { return @("A run started at $when and has not said that it finished.") }

    $problems = @(
        foreach ($key in @($Record.Keys | Sort-Object)) {
            if ([string]$key -like 'config.*' -and [string]$Record[$key] -ne 'pushed') {
                "  $(([string]$key).Substring(7)): $($Record[$key])"
            }
        }
    )
    $pushed = [string]$Record['pushed']
    if ($problems.Count -eq 0) {
        if ([string]$Record['error'] -ne '') { return @("The last run, at ${when}, could not start pushing: $($Record['error'])") }
        return @("The last run, at ${when}, pushed $(Format-Count ([long]$pushed) 'configuration').")
    }
    return @("The last run, at ${when}, pushed $pushed of $([long]$pushed + $problems.Count). Not pushed:") + $problems
}

function Start-UserLineLog {
    # From here on, every line that is written for the person also goes into the file,
    # with the time in front. A file of about 1 MB is put aside first and started afresh.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes the tool''s own log.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    $folder = Split-Path -Parent $Path
    if ($folder) { [void][System.IO.Directory]::CreateDirectory($folder) }
    try {
        $existing = New-Object -TypeName System.IO.FileInfo -ArgumentList $Path
        if ($existing.Exists -and $existing.Length -gt 1MB) {
            Remove-Item -LiteralPath "$Path.1" -Force -ErrorAction SilentlyContinue
            Move-Item -LiteralPath $Path -Destination "$Path.1" -Force
        }
    }
    catch {
        Write-Verbose "The log could not be put aside: $($_.Exception.Message)"
    }
    $script:UserLineLog = $Path
}

function Stop-UserLineLog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only stops writing the tool''s own log.')]
    [CmdletBinding()]
    param()

    $script:UserLineLog = ''
}

function Invoke-ScheduledPush {
    # What the scheduled task runs: a push of every configuration, one after the other,
    # with everything that is said written to the log, and a record of how it ended.
    # Returns 0 when every configuration was pushed, and 1 otherwise.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowEmptyString()] [string] $ConfigPath = ''
    )

    $stateRoot = Get-PinnedSyncStateRoot -ConfigPath $ConfigPath
    $recordPath = Join-Path -Path $stateRoot -ChildPath 'scheduled-last.txt'
    $started = Get-UtcStamp
    $record = [ordered]@{ started = $started; state = 'running'; pushed = 0; failed = 0 }

    Start-UserLineLog -Path (Join-Path -Path $stateRoot -ChildPath 'scheduled.log')
    try {
        Write-UserLine "=== Scheduled push, started $started ==="
        Write-TextFile -Path $recordPath -Text (ConvertTo-StatusText -Value $record)

        $names = @()
        try {
            $file = Get-ValidConfigFile -ConfigPath $ConfigPath
            $names = @($file.Configurations | ForEach-Object { [string]$_.Name })
            if ($names.Count -eq 0) { throw 'There are no configurations to push.' }
            foreach ($name in $names) {
                Write-UserLine ''
                $problem = ''
                try {
                    $outcome = Invoke-PinnedSyncPush -Name $name -ConfigPath $file.Path
                    $problem = [string]$outcome.Problem
                }
                catch {
                    $problem = "It stopped with an error: $($_.Exception.Message)"
                    Write-UserLine "Not pushed: $problem"
                }
                if ($problem -eq '') {
                    $record['pushed'] = [int]$record['pushed'] + 1
                    $record["config.$name"] = 'pushed'
                }
                else {
                    $record['failed'] = [int]$record['failed'] + 1
                    $record["config.$name"] = $problem
                }
            }
        }
        catch {
            $record['error'] = [string]$_.Exception.Message
            Write-UserLine "Could not push: $($_.Exception.Message)"
        }

        $record['state'] = 'done'
        $record['finished'] = Get-UtcStamp
        Write-TextFile -Path $recordPath -Text (ConvertTo-StatusText -Value $record)
        Write-UserLine ''
        Write-UserLine "=== Finished $($record['finished']): $($record['pushed']) pushed, $($record['failed']) not pushed ==="
        if ([int]$record['failed'] -gt 0 -or $record.Contains('error')) { return 1 }
        return 0
    }
    finally {
        Stop-UserLineLog
    }
}

function Invoke-ScheduledTestRun {
    # Has the Task Scheduler run the task now, and says what came of it: the proof that a
    # scheduled push works on this computer, with or without a window.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()] [string] $ConfigPath = ''
    )

    $state = Get-ScheduledPushState -ConfigPath $ConfigPath
    $recordPath = Join-Path -Path (Split-Path -Parent $state.Log) -ChildPath 'scheduled-last.txt'
    $since = Get-UtcStamp
    try {
        Start-TaskSchedulerTask -Name $state.TaskName
    }
    catch {
        Write-UserLine "Windows did not start the task: $($_.Exception.Message)"
        return $false
    }
    Write-UserLine 'Started. Waiting for it to report...'

    # The run writes its record as soon as it starts, and again when it has finished.
    $record = $null
    $begun = $false
    for ($waited = 0; $waited -lt 90 -and -not $begun; $waited += 2) {
        Wait-Seconds -Seconds 2
        $record = Read-ScheduledRunRecord -Path $recordPath
        $begun = ($null -ne $record -and [string]::CompareOrdinal([string]$record['started'], $since) -ge 0)
    }
    if (-not $begun) {
        Write-UserLine 'Nothing came of it within a minute and a half: the task was started, and the push did not report.'
        Write-UserLine "Look at the task '$($state.TaskName)' in the Task Scheduler of Windows for what it says happened."
        Write-UserLine 'If it only works with a window on this computer:  pinned-sync schedule   and answer y to the window.'
        return $false
    }

    Write-UserLine 'It is running.'
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    for ($waited = 0; $waited -lt 900 -and [string]$record['state'] -ne 'done'; $waited += 2) {
        Wait-Seconds -Seconds 2
        $record = Read-ScheduledRunRecord -Path $recordPath
        if ($null -eq $record) { $record = @{} }
        if ($clock.Elapsed.TotalSeconds -ge $script:ProgressEverySeconds) {
            Write-UserLine '  ... still running'
            $clock.Restart()
        }
    }
    if ([string]$record['state'] -ne 'done') {
        Write-UserLine 'It is still running after a quarter of an hour, which is fine for a large folder.'
        Write-UserLine "What it says is in:  $($state.Log)"
        return $true
    }

    foreach ($line in @(Format-ScheduledRunRecord -Record $record)) { Write-UserLine $line }
    $failed = 0
    [void][int]::TryParse([string]$record['failed'], [ref]$failed)
    if ($failed -gt 0 -or [string]$record['error'] -ne '') {
        Write-UserLine "What it said is in:  $($state.Log)"
        Write-UserLine 'The schedule itself works. The pushes that did not go through need what a push by hand would need.'
    }
    return $true
}
