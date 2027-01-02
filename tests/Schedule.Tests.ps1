# Pushing on a schedule. Most of it is tested with the Windows Task Scheduler stood in
# for by a table in memory; the last part, on Windows only, registers a real task under
# a name of its own, reads it back, and removes it again. Whether Windows then runs it,
# and what comes of that, is in Wsl.Tests.ps1, where there is something to push to.

BeforeDiscovery {
    $script:OnWindows = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    function Use-PretendScheduler {
        # A Task Scheduler that holds what it is given, and a computer that is Windows.
        $script:Tasks = @{}
        $script:Started = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:OnStart = $null
        $script:Waited = 0
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CurrentUserSid -MockWith { 'S-1-5-21-1111111111-2222222222-3333333333-1001' }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-TaskSchedulerTask -MockWith {
            if ($script:Tasks.ContainsKey($Name)) { return $script:Tasks[$Name] }
            return $null
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Register-TaskSchedulerTask -MockWith {
            $script:Tasks[$Name] = [pscustomobject]@{
                Xml = $Xml; Enabled = $true; State = 3; LastRunTime = [System.DateTime]::new(1899, 12, 30); LastTaskResult = [long]267011; NextRunTime = [System.DateTime]::Now.AddMinutes(5)
            }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Unregister-TaskSchedulerTask -MockWith {
            if (-not $script:Tasks.ContainsKey($Name)) { return $false }
            $script:Tasks.Remove($Name)
            return $true
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Start-TaskSchedulerTask -MockWith {
            $script:Started.Add($Name)
            if ($null -ne $script:OnStart) { & $script:OnStart | Out-Null }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Wait-Seconds -MockWith { $script:Waited += $Seconds }
    }

    function Get-Xml {
        param([int] $Minutes = 60, [switch] $ShowWindow, [string] $ConfigPath = '')
        InModuleScope OneDrivePinnedSync -Parameters @{ Minutes = $Minutes; ShowWindow = [bool]$ShowWindow; ConfigPath = $ConfigPath } {
            $action = Get-ScheduledPushAction -ConfigPath $ConfigPath -ShowWindow:$ShowWindow
            New-ScheduledTaskXml -Minutes $Minutes -Action $action -UserId 'S-1-5-21-1-2-3-1001' -Start ([System.DateTime]::new(2027, 1, 4, 9, 30, 42))
        }
    }

    function Write-AsTheTool {
        # A line written the way the tool writes for the person: for a stand-in that
        # speaks in the tool's place.
        param([string] $Text)
        & (Get-Module -Name OneDrivePinnedSync) { param($Line) Write-UserLine $Line } $Text
    }

    function Set-Record {
        # The record a scheduled run leaves, written the way the run writes it.
        param([string] $Path, [System.Collections.IDictionary] $Value)
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $Path; Value = $Value } { Write-TextFile -Path $Path -Text (ConvertTo-StatusText -Value $Value) }
    }
}

Describe 'How often' {
    It 'reads <Text> as <Minutes> minutes' -ForEach @(
        @{ Text = '15m'; Minutes = 15 }
        @{ Text = '15'; Minutes = 15 }
        @{ Text = ' 30 min '; Minutes = 30 }
        @{ Text = '1h'; Minutes = 60 }
        @{ Text = '4 hours'; Minutes = 240 }
        @{ Text = '1H'; Minutes = 60 }
        @{ Text = '1d'; Minutes = 1440 }
        @{ Text = '7 days'; Minutes = 10080 }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Text = $Text; Minutes = $Minutes } { ConvertTo-ScheduleMinutes -Text $Text | Should -Be $Minutes }
    }

    It 'refuses <Text>' -ForEach @(
        @{ Text = ''; Like = '*15m, 1h, 4h or 1d*' }
        @{ Text = 'hourly'; Like = '*is not understood*' }
        @{ Text = '1.5h'; Like = '*is not understood*' }
        @{ Text = '-5'; Like = '*is not understood*' }
        @{ Text = '2m'; Like = '*Five minutes is the least*' }
        @{ Text = '0'; Like = '*Five minutes is the least*' }
        @{ Text = '8d'; Like = '*Once a week*' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Text = $Text; Like = $Like } {
            { ConvertTo-ScheduleMinutes -Text $Text } | Should -Throw -ExpectedMessage $Like
        }
    }

    It 'says <Minutes> minutes as "<Expected>", and writes it for the Task Scheduler as <Span>' -ForEach @(
        @{ Minutes = 15; Expected = 'every 15 minutes'; Span = 'PT15M' }
        @{ Minutes = 60; Expected = 'every hour'; Span = 'PT1H' }
        @{ Minutes = 90; Expected = 'every 90 minutes'; Span = 'PT90M' }
        @{ Minutes = 240; Expected = 'every 4 hours'; Span = 'PT4H' }
        @{ Minutes = 1440; Expected = 'once a day'; Span = 'P1D' }
        @{ Minutes = 2880; Expected = 'every 2 days'; Span = 'P2D' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Minutes = $Minutes; Expected = $Expected; Span = $Span } {
            Format-ScheduleMinutes -Minutes $Minutes | Should -Be $Expected
            ConvertTo-TaskDuration -Minutes $Minutes | Should -Be $Span
            ConvertFrom-TaskDuration -Text $Span | Should -Be $Minutes
        }
    }

    It 'reads a span the Task Scheduler wrote another way, and makes nothing of what is not a span' {
        InModuleScope OneDrivePinnedSync {
            ConvertFrom-TaskDuration -Text 'PT1H30M' | Should -Be 90
            ConvertFrom-TaskDuration -Text 'P1DT2H' | Should -Be 1560
            ConvertFrom-TaskDuration -Text 'soon' | Should -Be 0
            ConvertFrom-TaskDuration -Text '' | Should -Be 0
        }
    }
}

Describe 'The task' {
    It 'runs this copy of the tool with the PowerShell that is part of Windows, without a window' {
        $action = InModuleScope OneDrivePinnedSync { Get-ScheduledPushAction }
        $action.Command | Should -BeLike '*System32*conhost.exe'
        $action.Arguments | Should -BeLike '--headless "*WindowsPowerShell*v1.0*powershell.exe" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "*pinned-sync.ps1" push -Scheduled'
        # The script it names is the one in this repository.
        $action.Script | Should -Exist
        (Split-Path -Leaf $action.Script) | Should -Be 'pinned-sync.ps1'
        $action.WorkingDirectory | Should -Be (Split-Path -Parent $action.Script)
    }

    It 'starts PowerShell itself when a window is wanted' {
        $action = InModuleScope OneDrivePinnedSync { Get-ScheduledPushAction -ShowWindow }
        $action.Command | Should -BeLike '*WindowsPowerShell*v1.0*powershell.exe'
        $action.Arguments | Should -BeLike '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "*pinned-sync.ps1" push -Scheduled'
        $action.Arguments | Should -Not -BeLike '*--headless*'
    }

    It 'names the settings file when it is not the usual one, and gets a name of its own then' {
        $config = Join-Path -Path $TestDrive -ChildPath 'other settings.json'
        InModuleScope OneDrivePinnedSync -Parameters @{ Config = $config } {
            (Get-ScheduledPushAction -ConfigPath $Config).Arguments | Should -BeLike "* push -Scheduled -ConfigPath `"$Config`""
            (Get-ScheduledPushAction -ConfigPath (Get-PinnedSyncDefaultConfigPath)).Arguments | Should -Not -BeLike '*-ConfigPath*'
            Get-ScheduledTaskName | Should -Be 'onedrive-pinned-sync'
            Get-ScheduledTaskName -ConfigPath (Get-PinnedSyncDefaultConfigPath) | Should -Be 'onedrive-pinned-sync'
            Get-ScheduledTaskName -ConfigPath $Config | Should -Match '^onedrive-pinned-sync [0-9a-f]{8}$'
            Get-ScheduledTaskName -ConfigPath $Config | Should -Be (Get-ScheduledTaskName -ConfigPath $Config)
        }
    }

    It 'is written as the Task Scheduler takes it: as the person, only while signed in, with no more rights, again and again' {
        $text = Get-Xml -Minutes 60
        $text | Should -BeLike '<?xml version="1.0" encoding="UTF-16"?>*'
        $xml = [xml]$text
        $task = $xml.Task
        $task.version | Should -Be '1.2'
        $task.Triggers.TimeTrigger.Repetition.Interval | Should -Be 'PT1H'
        $task.Triggers.TimeTrigger.Repetition.StopAtDurationEnd | Should -Be 'false'
        # To the minute, in the time of the computer.
        $task.Triggers.TimeTrigger.StartBoundary | Should -Be '2027-01-04T09:30:00'
        $task.Principals.Principal.UserId | Should -Be 'S-1-5-21-1-2-3-1001'
        $task.Principals.Principal.LogonType | Should -Be 'InteractiveToken'
        $task.Principals.Principal.RunLevel | Should -Be 'LeastPrivilege'
        $task.Settings.MultipleInstancesPolicy | Should -Be 'IgnoreNew'
        $task.Settings.DisallowStartIfOnBatteries | Should -Be 'false'
        $task.Settings.StopIfGoingOnBatteries | Should -Be 'false'
        $task.Settings.StartWhenAvailable | Should -Be 'true'
        $task.Settings.ExecutionTimeLimit | Should -Be 'PT12H'
        $task.Settings.Hidden | Should -Be 'false'
        $task.Actions.Exec.Command | Should -BeLike '*conhost.exe'
        $task.Actions.Exec.Arguments | Should -BeLike '--headless * push -Scheduled'
    }

    It 'carries a path with characters that mean something in XML' {
        $action = [pscustomobject]@{ Command = 'C:\Tools & more\conhost.exe'; Arguments = '--headless "C:\a <b>\powershell.exe" -File "C:\x\pinned-sync.ps1" push -Scheduled'; WorkingDirectory = 'C:\x' }
        $text = InModuleScope OneDrivePinnedSync -Parameters @{ Action = $action } { New-ScheduledTaskXml -Minutes 15 -Action $Action -UserId 'S-1-5-21-1-2-3-1001' }
        $xml = [xml]$text
        $xml.Task.Actions.Exec.Command | Should -Be 'C:\Tools & more\conhost.exe'
        $xml.Task.Actions.Exec.Arguments | Should -Be '--headless "C:\a <b>\powershell.exe" -File "C:\x\pinned-sync.ps1" push -Scheduled'
    }

    It 'can be read back: how often, what it runs, and whether with a window' {
        InModuleScope OneDrivePinnedSync -Parameters @{ Hidden = (Get-Xml -Minutes 240); Shown = (Get-Xml -Minutes 15 -ShowWindow) } {
            $read = ConvertFrom-ScheduledTaskXml -Xml $Hidden
            $read.Ours | Should -BeTrue
            $read.Minutes | Should -Be 240
            $read.ShowWindow | Should -BeFalse
            $read.Enabled | Should -BeTrue
            $read.Script | Should -Be (Get-ScheduledPushAction).Script

            $read = ConvertFrom-ScheduledTaskXml -Xml $Shown
            $read.Minutes | Should -Be 15
            $read.ShowWindow | Should -BeTrue
        }
    }

    It 'takes a task that is not this tool''s, or no task at all, for what it is' {
        InModuleScope OneDrivePinnedSync {
            $other = '<?xml version="1.0"?><Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task"><Actions><Exec><Command>notepad.exe</Command></Exec></Actions></Task>'
            (ConvertFrom-ScheduledTaskXml -Xml $other).Ours | Should -BeFalse
            (ConvertFrom-ScheduledTaskXml -Xml 'not xml').Ours | Should -BeFalse
            (ConvertFrom-ScheduledTaskXml -Xml '').Minutes | Should -Be 0
        }
    }
}

Describe 'A scheduled run' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("run-{0}.json" -f [guid]::NewGuid().ToString('N'))
        $script:StateRoot = Join-Path -Path $TestDrive -ChildPath 'state'
        Remove-Item -LiteralPath $script:StateRoot -Recurse -Force -ErrorAction SilentlyContinue
        $script:Log = Join-Path -Path $script:StateRoot -ChildPath 'scheduled.log'
        $script:RecordPath = Join-Path -Path $script:StateRoot -ChildPath 'scheduled-last.txt'
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
            New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu'
            New-TestConfiguration -Name 'notes' -RemotePath 'pinned-sync/notes' -WslDistribution 'Ubuntu'
        )
        # What each push comes to: '' for pushed, or why not; a script block is run.
        $script:Problems = @{ team = ''; notes = '' }
        $script:Pushed = New-Object -TypeName 'System.Collections.Generic.List[string]'
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-PinnedSyncPush -MockWith {
            $script:Pushed.Add($Name)
            $problem = $script:Problems[$Name]
            if ($problem -is [scriptblock]) { & $problem }
            Write-AsTheTool "Push '$Name': and so on"
            if ($problem -eq '') { Write-AsTheTool 'Done. The copy holds what the source holds.' }
            else { Write-AsTheTool "Not pushed: $problem" }
            return [pscustomobject]@{ Name = $Name; Problem = [string]$problem }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Write-Host -MockWith { }

        function Invoke-Run {
            InModuleScope OneDrivePinnedSync -Parameters @{ ConfigPath = $script:ConfigPath } { Invoke-ScheduledPush -ConfigPath $ConfigPath }
        }

        function Read-Record {
            InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath } { Read-ScheduledRunRecord -Path $Path }
        }
    }

    It 'pushes every configuration in turn, and leaves a record of each' {
        Invoke-Run | Should -Be 0
        $script:Pushed | Should -Be @('team', 'notes')
        $record = Read-Record
        $record['state'] | Should -Be 'done'
        $record['pushed'] | Should -Be '2'
        $record['failed'] | Should -Be '0'
        $record['config.team'] | Should -Be 'pushed'
        $record['config.notes'] | Should -Be 'pushed'
        $record['started'] | Should -Match '^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$'
        $record['finished'] | Should -Match '^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$'
    }

    It 'goes on to the next configuration when one is not pushed, and says which and why' {
        $script:Problems['team'] = 'Not every file in the source is kept on this device.'
        Invoke-Run | Should -Be 1
        $script:Pushed | Should -Be @('team', 'notes')
        $record = Read-Record
        $record['pushed'] | Should -Be '1'
        $record['failed'] | Should -Be '1'
        $record['config.team'] | Should -Be 'Not every file in the source is kept on this device.'
        $record['config.notes'] | Should -Be 'pushed'
    }

    It 'goes on, too, when a push stops with an error of its own' {
        $script:Problems['team'] = { throw 'the disk is full' }
        Invoke-Run | Should -Be 1
        $script:Pushed | Should -Be @('team', 'notes')
        (Read-Record)['config.team'] | Should -Be 'It stopped with an error: the disk is full'
        (Read-Record)['config.notes'] | Should -Be 'pushed'
    }

    It 'writes everything that is said into the log, each line with its time, one run after the other' {
        Invoke-Run | Out-Null
        Invoke-Run | Out-Null
        $lines = @(Get-Content -LiteralPath $script:Log)
        @($lines | Where-Object { $_ -like '*=== Scheduled push, started *' }).Count | Should -Be 2
        @($lines | Where-Object { $_ -like "*Push 'notes': and so on" }).Count | Should -Be 2
        @($lines | Where-Object { $_ -like '*=== Finished *: 2 pushed, 0 not pushed ===' }).Count | Should -Be 2
        foreach ($line in $lines) { $line | Should -Match '^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z  ' }
        # Nothing is written to it once the run is over.
        InModuleScope OneDrivePinnedSync { $script:UserLineLog | Should -Be ''; Write-UserLine 'said after the run' }
        @(Get-Content -LiteralPath $script:Log | Where-Object { $_ -like '*said after the run*' }).Count | Should -Be 0
    }

    It 'says in the record, while it runs, that it has started' {
        $script:Seen = $null
        $script:Problems['team'] = {
            $script:Seen = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath } { Read-ScheduledRunRecord -Path $Path }
            ''
        }
        Invoke-Run | Out-Null
        $script:Seen['state'] | Should -Be 'running'
        $script:Seen['started'] | Should -Not -BeNullOrEmpty
        $script:Seen.ContainsKey('finished') | Should -BeFalse
    }

    It 'records that there was nothing to push, as a run that did not go well' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @()
        Invoke-Run | Should -Be 1
        $record = Read-Record
        $record['state'] | Should -Be 'done'
        $record['error'] | Should -Be 'There are no configurations to push.'
        @(Get-Content -LiteralPath $script:Log | Where-Object { $_ -like '*Could not push: There are no configurations to push.' }).Count | Should -Be 1
    }

    It 'puts a log of more than 1 MB aside and starts a new one' {
        New-Item -Path $script:StateRoot -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllText($script:Log, ('x' * (1MB + 10)))
        Invoke-Run | Out-Null
        (Get-Item -LiteralPath "$($script:Log).1").Length | Should -Be (1MB + 10)
        (Get-Item -LiteralPath $script:Log).Length | Should -BeLessThan 10KB
    }

    It 'is what "pinned-sync push -Scheduled" runs, and that is never one configuration or a preview' {
        Use-ScriptedConsole
        Invoke-PinnedSyncCommand -Command 'push' -Scheduled -ConfigPath $script:ConfigPath | Should -Be 0
        $script:Pushed | Should -Be @('team', 'notes')
        Invoke-PinnedSyncCommand -Command 'push' -Name 'team' -Scheduled -ConfigPath $script:ConfigPath | Should -Be 1
        Get-ShownText | Should -BeLike '*A scheduled push covers every configuration, and is never a preview.*'
    }

    It 'says how the last run went: <Case>' -ForEach @(
        @{ Case = 'it never ran'; Value = $null; Expected = @('It has not run yet.') }
        @{ Case = 'it is running, or was cut short'; Value = [ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'running'; pushed = 0; failed = 0 }; Expected = @('A run started at 2027-01-04T09:00:02Z and has not said that it finished.') }
        @{ Case = 'everything was pushed'; Value = [ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'done'; pushed = 2; failed = 0; 'config.team' = 'pushed'; 'config.notes' = 'pushed' }; Expected = @('The last run, at 2027-01-04T09:00:02Z, pushed 2 configurations.') }
        @{ Case = 'one was not pushed'; Value = [ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'done'; pushed = 1; failed = 1; 'config.team' = 'pushed'; 'config.notes' = 'The Linux host could not be asked about the destination folder.' }; Expected = @('The last run, at 2027-01-04T09:00:02Z, pushed 1 of 2. Not pushed:', '  notes: The Linux host could not be asked about the destination folder.') }
        @{ Case = 'it could not start'; Value = [ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'done'; pushed = 0; failed = 0; error = 'There are no configurations to push.' }; Expected = @('The last run, at 2027-01-04T09:00:02Z, could not start pushing: There are no configurations to push.') }
    ) {
        $record = $null
        if ($null -ne $Value) {
            Set-Record -Path $script:RecordPath -Value $Value
            $record = Read-Record
        }
        InModuleScope OneDrivePinnedSync -Parameters @{ Record = $record; Expected = $Expected } {
            @(Format-ScheduledRunRecord -Record $Record) | Should -Be $Expected
        }
    }
}

Describe 'pinned-sync schedule' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("schedule-{0}.json" -f [guid]::NewGuid().ToString('N'))
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu')
        $script:RecordPath = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'state') -ChildPath 'scheduled-last.txt'
        Remove-Item -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'state') -Recurse -Force -ErrorAction SilentlyContinue
        Use-PretendScheduler
        $script:TaskName = InModuleScope OneDrivePinnedSync -Parameters @{ ConfigPath = $script:ConfigPath } { Get-ScheduledTaskName -ConfigPath $ConfigPath }

        function Invoke-Schedule {
            param([string] $Every = '', [switch] $Off, [switch] $ShowWindow)
            Invoke-PinnedSyncCommand -Command 'schedule' -ConfigPath $script:ConfigPath -Every $Every -Off:$Off -ShowWindow:$ShowWindow
        }
    }

    It 'makes the task when told how often, asks nothing, and says what it made' {
        Use-ScriptedConsole
        Invoke-Schedule -Every '1h' | Should -Be 0
        $script:Asked.Count | Should -Be 0
        $script:Tasks.Keys | Should -Be @($script:TaskName)
        $schedule = Get-PinnedSyncSchedule -ConfigPath $script:ConfigPath
        $schedule.Scheduled | Should -BeTrue
        $schedule.EveryMinutes | Should -Be 60
        $schedule.Description | Should -Be 'every hour'
        $schedule.ShowWindow | Should -BeFalse
        $schedule.RunsThisCopy | Should -BeTrue
        Get-ShownText | Should -BeLike '*Scheduled: every configuration is pushed every hour, from *Windows runs it while you are signed in, on battery too. Nothing appears on the screen when it runs.*scheduled.log*'
        # It was not run: nobody was there to agree to that.
        $script:Started.Count | Should -Be 0
    }

    It 'changes the task that is there, and shows a window when asked to' {
        Use-ScriptedConsole
        Invoke-Schedule -Every '1h' | Should -Be 0
        Invoke-Schedule -Every '15m' -ShowWindow | Should -Be 0
        $script:Tasks.Count | Should -Be 1
        $schedule = Get-PinnedSyncSchedule -ConfigPath $script:ConfigPath
        $schedule.EveryMinutes | Should -Be 15
        $schedule.ShowWindow | Should -BeTrue
        Get-ShownText | Should -BeLike '*A console window is shown while it runs.*'
    }

    It 'removes the schedule, and says so when there is none' {
        Use-ScriptedConsole
        Invoke-Schedule -Every '4h' | Should -Be 0
        Invoke-Schedule -Off | Should -Be 0
        $script:Tasks.Count | Should -Be 0
        (Get-PinnedSyncSchedule -ConfigPath $script:ConfigPath).Scheduled | Should -BeFalse
        Get-ShownText | Should -BeLike '*The schedule is removed. Pushes happen when you run them.*'
        Invoke-Schedule -Off | Should -Be 0
        Get-ShownText | Should -BeLike '*There is no schedule to remove.*'
    }

    It 'makes nothing of an answer to how often that it does not understand, and of both at once' {
        Use-ScriptedConsole
        Invoke-Schedule -Every 'often' | Should -Be 1
        $script:Tasks.Count | Should -Be 0
        Get-ShownText | Should -BeLike '*Could not finish: Say how often like this: 15m, 1h, 4h or 1d.*'
        Invoke-Schedule -Every '1h' -Off | Should -Be 1
        $script:Tasks.Count | Should -Be 0
    }

    It 'says that it needs Windows where it is not on Windows' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $false }
        Use-ScriptedConsole
        Invoke-Schedule -Every '1h' | Should -Be 1
        Get-ShownText | Should -BeLike '*needs Windows*'
        $script:Tasks.Count | Should -Be 0
    }

    It 'says so when Windows does not take the task' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Register-TaskSchedulerTask -MockWith { throw 'Access is denied.' }
        Use-ScriptedConsole
        Invoke-Schedule -Every '1h' | Should -Be 1
        Get-ShownText | Should -BeLike '*Windows did not take the task: Access is denied.*'
    }

    It 'asks how often and about the window, makes the task, and runs it once to show that it works' {
        # every hour: Enter; window: Enter (no); run it once: Enter (yes)
        Use-ScriptedConsole -Answer '', '', ''
        $script:OnStart = {
            # What the run leaves as it starts and as it ends.
            $started = InModuleScope OneDrivePinnedSync { Get-UtcStamp -Time ([System.DateTime]::UtcNow.AddSeconds(1)) }
            Set-Record -Path $script:RecordPath -Value ([ordered]@{ started = $started; state = 'done'; pushed = 1; failed = 0; 'config.team' = 'pushed' })
        }
        Invoke-Schedule | Should -Be 0
        $script:Asked | Should -Be @('Choose [1-4, Enter for 2]', 'Show a window while it runs? [y/N]', 'Run it once now, to see that it works on this computer? [Y/n]')
        $script:Started | Should -Be @($script:TaskName)
        $text = Get-ShownText
        $text | Should -BeLike '*Now: not scheduled. Pushes happen when you run them.*How often should every configuration be pushed?*1) Every 15 minutes*2) Every hour*3) Every 4 hours*4) Once a day*'
        $text | Should -BeLike '*Scheduled: every configuration is pushed every hour*Started. Waiting for it to report...*It is running.*The last run, at *, pushed 1 configuration.'
        (Get-PinnedSyncSchedule -ConfigPath $script:ConfigPath).EveryMinutes | Should -Be 60
    }

    It 'shows what is scheduled now and how the last run went, and offers to stop' {
        Use-ScriptedConsole
        Invoke-Schedule -Every '4h' | Should -Be 0
        Set-Record -Path $script:RecordPath -Value ([ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'done'; pushed = 0; failed = 1; 'config.team' = 'The Linux host could not be asked about the destination folder.' })
        # not on a schedule any more: 5
        Use-ScriptedConsole -Answer '5'
        Invoke-Schedule | Should -Be 0
        $text = Get-ShownText
        $text | Should -BeLike '*Now: every configuration is pushed every 4 hours, without a window, while you are signed in to Windows.*The last run, at 2027-01-04T09:00:02Z, pushed 0 of 1. Not pushed:*team: The Linux host could not be asked*5) Not on a schedule any more*The schedule is removed.*'
        $script:Tasks.Count | Should -Be 0
    }

    It 'is pointed out when the last configuration is removed and pushes are still scheduled' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $false }
        Use-ScriptedConsole
        Invoke-Schedule -Every '1h' | Should -Be 0
        Use-ScriptedConsole -Answer 'y'
        Invoke-PinnedSyncCommand -Command 'remove' -Name 'team' -ConfigPath $script:ConfigPath | Should -Be 0
        Get-ShownText | Should -BeLike "*Removed 'team'.*Pushes are still scheduled, and there is no configuration left to push. To remove the schedule:  pinned-sync schedule -Off*"
        # It is not removed for them: they may be about to add another configuration.
        $script:Tasks.Count | Should -Be 1
    }

    It 'leaves the schedule as it is when the question is cancelled' {
        Use-ScriptedConsole
        Invoke-Schedule -Every '4h' | Should -Be 0
        Use-ScriptedConsole -Answer 'q'
        Invoke-Schedule | Should -Be 1
        (Get-PinnedSyncSchedule -ConfigPath $script:ConfigPath).EveryMinutes | Should -Be 240
    }

    It 'says what to look at when the run that was to show it works does not report' {
        Use-ScriptedConsole -Answer '1', 'n', 'y'
        Invoke-Schedule | Should -Be 1
        $script:Started.Count | Should -Be 1
        $script:Waited | Should -BeGreaterOrEqual 90
        Get-ShownText | Should -BeLike "*Nothing came of it within a minute and a half*Look at the task '$($script:TaskName)' in the Task Scheduler*answer y to the window.*"
        # The task stays: it may well work at its next turn, and the person was told where to look.
        (Get-PinnedSyncSchedule -ConfigPath $script:ConfigPath).EveryMinutes | Should -Be 15
    }

    It 'takes a run that started but did not push everything as proof that the schedule works' {
        Use-ScriptedConsole -Answer '', '', 'y'
        $script:OnStart = {
            $started = InModuleScope OneDrivePinnedSync { Get-UtcStamp -Time ([System.DateTime]::UtcNow.AddSeconds(1)) }
            Set-Record -Path $script:RecordPath -Value ([ordered]@{ started = $started; state = 'done'; pushed = 0; failed = 1; 'config.team' = 'Not every file in the source is kept on this device.' })
        }
        Invoke-Schedule | Should -Be 0
        Get-ShownText | Should -BeLike '*pushed 0 of 1. Not pushed:*team: Not every file in the source is kept on this device.*The schedule itself works.*'
    }

    It 'does not take an earlier run for the one it started' {
        Set-Record -Path $script:RecordPath -Value ([ordered]@{ started = '2020-01-01T00:00:00Z'; state = 'done'; pushed = 1; failed = 0; 'config.team' = 'pushed' })
        Use-ScriptedConsole -Answer '', '', 'y'
        Invoke-Schedule | Should -Be 1
        Get-ShownText | Should -BeLike '*Nothing came of it within a minute and a half*'
    }
}

Describe 'The check, about the schedule' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("check-{0}.json" -f [guid]::NewGuid().ToString('N'))
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @()
        $script:RecordPath = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'state') -ChildPath 'scheduled-last.txt'
        Remove-Item -LiteralPath (Join-Path -Path $TestDrive -ChildPath 'state') -Recurse -Force -ErrorAction SilentlyContinue
        Use-PretendScheduler
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OsBuild -MockWith { 22631 }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-PowerShellInfo -MockWith { [pscustomobject]@{ Major = 5; Minor = 1; LanguageMode = 'FullLanguage' } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-ExecutionPolicyList -MockWith { @{ Process = 'Bypass' } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveInstalled -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveRunning -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OneDriveSyncEngineEntry -MockWith { }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $false }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $false }

        function Get-ScheduleCheck {
            return @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Where-Object { $_.Id -eq 'schedule' })[0]
        }

        function Set-Schedule {
            param([string] $Every = '1h')
            Use-ScriptedConsole
            Invoke-PinnedSyncCommand -Command 'schedule' -ConfigPath $script:ConfigPath -Every $Every | Should -Be 0
        }
    }

    It 'is content with no schedule, and says how to get one' {
        $check = Get-ScheduleCheck
        $check.Name | Should -Be 'Pushing on a schedule'
        $check.Status | Should -Be 'OK'
        $check.Detail | Should -Be @('Not scheduled: pushes happen when you run them. To have Windows run them:  pinned-sync schedule')
    }

    It 'says how often, and that it has not run yet' {
        Set-Schedule -Every '1h'
        $check = Get-ScheduleCheck
        $check.Status | Should -Be 'OK'
        $check.Detail | Should -Be @('Windows pushes every configuration every hour, without a window, while you are signed in.', 'It has not run yet.')
    }

    It 'warns when the last run did not push everything, and says where the log is' {
        Set-Schedule
        Set-Record -Path $script:RecordPath -Value ([ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'done'; pushed = 1; failed = 1; 'config.team' = 'pushed'; 'config.notes' = 'The source folder has no files in it.' })
        $check = Get-ScheduleCheck
        $check.Status | Should -Be 'Warning'
        ($check.Detail -join "`n") | Should -BeLike '*pushed 1 of 2. Not pushed:*notes: The source folder has no files in it.*What that run said is in: *scheduled.log'
    }

    It 'is content when the last run pushed everything' {
        Set-Schedule
        Set-Record -Path $script:RecordPath -Value ([ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'done'; pushed = 2; failed = 0; 'config.team' = 'pushed'; 'config.notes' = 'pushed' })
        (Get-ScheduleCheck).Status | Should -Be 'OK'
    }

    It 'wants action when the task is turned off' {
        Set-Schedule
        foreach ($name in @($script:Tasks.Keys)) { $script:Tasks[$name].Enabled = $false }
        $check = Get-ScheduleCheck
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike '*turned off in the Task Scheduler of Windows, so nothing is pushed.*'
        $check.Fix | Should -Be 'Run:  pinned-sync schedule'
    }

    It 'wants action when the task runs a copy of the tool that is gone, and warns about another copy that is there' {
        Set-Schedule
        $name = @($script:Tasks.Keys)[0]
        $here = InModuleScope OneDrivePinnedSync { (Get-ScheduledPushAction).Script }
        $gone = Join-Path -Path $TestDrive -ChildPath 'moved-away'
        $script:Tasks[$name].Xml = $script:Tasks[$name].Xml.Replace([System.Security.SecurityElement]::Escape($here), (Join-Path -Path $gone -ChildPath 'pinned-sync.ps1'))
        $check = Get-ScheduleCheck
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike '*runs a copy of this tool that is no longer there:*moved-away*'

        New-Item -Path $gone -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $gone -ChildPath 'pinned-sync.ps1') -Value '# another copy'
        $check = Get-ScheduleCheck
        $check.Status | Should -Be 'Warning'
        ($check.Detail -join ' ') | Should -BeLike '*The task runs another copy of this tool:*'
        $check.Fix | Should -Be 'If it should run this one:  pinned-sync schedule'
    }

    It 'keeps the paths out of a report that is redacted' {
        Set-Schedule
        Set-Record -Path $script:RecordPath -Value ([ordered]@{ started = '2027-01-04T09:00:02Z'; state = 'done'; pushed = 0; failed = 1; 'config.team' = 'x' })
        $report = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Format-PinnedSyncReport -Redact) -join "`n"
        $report | Should -BeLike '*What that run said is in: <redacted>*'
        $report | Should -Not -BeLike '*scheduled.log*'
    }
}

Describe 'A real task in the Windows Task Scheduler' -Skip:(-not $script:OnWindows) {
    BeforeAll {
        $script:RealConfig = Join-Path -Path $TestDrive -ChildPath 'real-task.json'
        Save-TestConfiguration -Path $script:RealConfig -Configuration @()
        $script:RealName = InModuleScope OneDrivePinnedSync -Parameters @{ ConfigPath = $script:RealConfig } { Get-ScheduledTaskName -ConfigPath $ConfigPath }

        function Test-TaskKnown {
            # Whether Windows' own command for tasks finds it. (Run through the module's
            # own way of running a program: in Windows PowerShell, what a program writes
            # as an error would otherwise stop the test.)
            $run = InModuleScope OneDrivePinnedSync -Parameters @{ Name = $script:RealName } {
                Invoke-NativeCommand -FilePath 'schtasks.exe' -ArgumentList @('/Query', '/TN', $Name) -TimeoutSeconds 60
            }
            return ($run.ExitCode -eq 0)
        }
    }

    AfterAll {
        # Only the task of this test, which has a name no other has.
        if ($script:RealName -match '^onedrive-pinned-sync [0-9a-f]{8}$') {
            InModuleScope OneDrivePinnedSync -Parameters @{ Name = $script:RealName } { [void](Unregister-TaskSchedulerTask -Name $Name) }
        }
    }

    It 'has a name of its own, apart from a schedule this computer may really have' {
        $script:RealName | Should -Match '^onedrive-pinned-sync [0-9a-f]{8}$'
    }

    It 'is made, is there for Windows, and reads back as it was asked for' {
        Use-ScriptedConsole
        Invoke-PinnedSyncCommand -Command 'schedule' -ConfigPath $script:RealConfig -Every '4h' | Should -Be 0 -Because (Get-ShownText)
        Test-TaskKnown | Should -BeTrue

        $schedule = Get-PinnedSyncSchedule -ConfigPath $script:RealConfig
        $schedule.Scheduled | Should -BeTrue
        $schedule.EveryMinutes | Should -Be 240
        $schedule.ShowWindow | Should -BeFalse
        $schedule.Enabled | Should -BeTrue
        $schedule.RunsThisCopy | Should -BeTrue
        $schedule.TaskName | Should -Be $script:RealName

        # As Windows holds it: for this account, only while signed in, no more rights.
        $task = InModuleScope OneDrivePinnedSync -Parameters @{ Name = $script:RealName } { Get-TaskSchedulerTask -Name $Name }
        $xml = [xml]$task.Xml
        $xml.Task.Principals.Principal.LogonType | Should -Be 'InteractiveToken'
        # Windows leaves the level of rights out when it is the least, which it is.
        $xml.Task.Principals.Principal.RunLevel | Should -BeIn @($null, 'LeastPrivilege')
        $xml.Task.Principals.Principal.UserId | Should -Be (InModuleScope OneDrivePinnedSync { Get-CurrentUserSid })
        $xml.Task.Triggers.TimeTrigger.Repetition.Interval | Should -Be 'PT4H'
        $xml.Task.Actions.Exec.Command | Should -BeLike '*conhost.exe'
        $xml.Task.Actions.Exec.Command | Should -Exist
        # The PowerShell it names is there too.
        $xml.Task.Actions.Exec.Arguments -match '--headless "([^"]+)"' | Should -BeTrue
        $Matches[1] | Should -Exist
    }

    It 'is changed in place, with a window this time' {
        Use-ScriptedConsole
        Invoke-PinnedSyncCommand -Command 'schedule' -ConfigPath $script:RealConfig -Every '15m' -ShowWindow | Should -Be 0 -Because (Get-ShownText)
        $schedule = Get-PinnedSyncSchedule -ConfigPath $script:RealConfig
        $schedule.EveryMinutes | Should -Be 15
        $schedule.ShowWindow | Should -BeTrue
    }

    It 'is reported by the check' {
        $check = @(Get-PinnedSyncPrerequisite -ConfigPath $script:RealConfig | Where-Object { $_.Id -eq 'schedule' })[0]
        $check.Status | Should -Be 'OK'
        $check.Detail[0] | Should -Be 'Windows pushes every configuration every 15 minutes, in a console window, while you are signed in.'
    }

    It 'is removed, and gone for Windows' {
        Use-ScriptedConsole
        Invoke-PinnedSyncCommand -Command 'schedule' -ConfigPath $script:RealConfig -Off | Should -Be 0 -Because (Get-ShownText)
        Test-TaskKnown | Should -BeFalse
        (Get-PinnedSyncSchedule -ConfigPath $script:RealConfig).Scheduled | Should -BeFalse
    }
}
