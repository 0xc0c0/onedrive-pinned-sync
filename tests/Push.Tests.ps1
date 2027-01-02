# The parts of a push that need no second computer: what a step makes of rsync's answer,
# what it says when the step went wrong, and what Invoke-PinnedSyncPush does around the
# attempt itself. The attempt is run for real in tests/PushEndToEnd.Tests.ps1.

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule
}

Describe 'What went wrong in a step of a push' {
    BeforeAll {
        function Get-Problem {
            param([int] $Code, [string[]] $Note = @(), $Run = (New-HelperResult), [int] $RemotePort = 22)
            $configuration = New-TestConfiguration -WslDistribution 'Ubuntu' -RemotePort $RemotePort
            @(InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration; Run = $Run; Code = $Code; Note = $Note } {
                    Get-PushProblem -Configuration $Configuration -Run $Run -Code $Code -Note $Note
                })
        }
    }

    It 'says that a step ran out of time' {
        Get-Problem -Code -1 -Run (New-HelperResult -ExitCode -2 -TimedOut $true) | Should -Be @('It did not finish in time and was stopped.')
    }

    It 'explains the session that rrsync would not let in, and how to renew the commands on the Linux host' {
        $lines = Get-Problem -Code 12 -Note @(
            '/usr/bin/rrsync error: Another instance of rrsync is already accessing this directory.'
            'rsync: connection unexpectedly closed (0 bytes received so far) [sender]'
            'rsync error: error in rsync protocol data stream (code 12) at io.c(232) [sender=3.2.7]'
        )
        ($lines -join ' ') | Should -BeLike 'The Linux host says that another session has the destination folder:*a push that was cut off*or a push from another computer.*quarter of an hour.*pinned-sync ssh team'
        # Not the words of rsync: they say nothing a person could act on.
        ($lines -join ' ') | Should -Not -BeLike '*protocol data stream*'
    }

    It 'tells a session that was kept out, and a connection that did not hold, from other failures: <Case>' -ForEach @(
        @{ Case = 'rrsync lets one session in at a time'; Code = 12; Note = @('/usr/bin/rrsync error: Another instance of rrsync is already accessing this directory.', 'rsync: connection unexpectedly closed (0 bytes received so far) [sender]'); Expected = 'Busy' }
        @{ Case = 'the connection went away in the middle'; Code = 12; Note = @('rsync: connection unexpectedly closed (1234 bytes received so far) [sender]'); Expected = 'Lost' }
        @{ Case = 'the connection was reset'; Code = 12; Note = @('client_loop: send disconnect: Broken pipe', 'rsync: [sender] write error: Broken pipe (32)'); Expected = 'Lost' }
        @{ Case = 'the host did not answer'; Code = 255; Note = @('ssh: connect to host 192.0.2.10 port 22: Connection timed out'); Expected = 'Lost' }
        @{ Case = 'the server stopped answering'; Code = 255; Note = @('Timeout, server 192.0.2.10 not responding.'); Expected = 'Lost' }
        @{ Case = 'nothing moved for too long'; Code = 30; Note = @('rsync error: timeout in data send/receive (code 30)'); Expected = 'Lost' }
        @{ Case = 'a socket error'; Code = 10; Note = @(); Expected = 'Lost' }
        @{ Case = 'the key was refused'; Code = 255; Note = @('you@192.0.2.10: Permission denied (publickey).'); Expected = '' }
        @{ Case = 'the host shows another identity'; Code = 255; Note = @('Host key verification failed.'); Expected = '' }
        @{ Case = 'rrsync refused what was asked of it'; Code = 12; Note = @('/usr/bin/rrsync error: option --remove-source-files has been disabled on this server.', 'rsync: connection unexpectedly closed (0 bytes received so far) [sender]'); Expected = '' }
        @{ Case = 'a file could not be read'; Code = 23; Note = @('rsync: [sender] send_files failed to open "x": Permission denied (13)'); Expected = '' }
        @{ Case = 'too many deletions'; Code = 25; Note = @(); Expected = '' }
        @{ Case = 'rsync is not installed'; Code = 127; Note = @(); Expected = '' }
        @{ Case = 'no error'; Code = 0; Note = @(); Expected = '' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Code = $Code; Note = $Note; Expected = $Expected } {
            Get-StepFailureKind -Code $Code -Note $Note | Should -Be $Expected
        }
    }

    It 'passes on what the helper said when it could not run rsync at all, and points to the check' {
        $lines = Get-Problem -Code -1 -Run (New-HelperResult -ExitCode 1 -Value @{ error = 'There is no key for this configuration inside WSL yet.' })
        $lines | Should -Be @('There is no key for this configuration inside WSL yet.', 'To see what is wrong:  pinned-sync check team')
    }

    It 'does not trust an answer that has no result from rsync in it' {
        $lines = Get-Problem -Code -1 -Run (New-HelperResult -ExitCode 0)
        $lines[1] | Should -Be 'To see what is wrong:  pinned-sync check team'
    }

    It 'says that rsync is missing' {
        @(Get-Problem -Code 127 -Note @('sh: 1: rsync: not found'))[0] | Should -BeLike 'rsync is not installed inside the Linux distribution.*pinned-sync check team'
    }

    It 'tells a host that shows another identity from one that cannot be reached' {
        $lines = Get-Problem -Code 255 -Note @('@@@@@@@@@@', 'WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!', 'Host key verification failed.', 'rsync: connection unexpectedly closed (0 bytes received so far) [sender]')
        $lines[0] | Should -BeLike 'The Linux host does not show the identity that was accepted during setup.*'
        $lines[-1] | Should -Be 'To put that right:  pinned-sync ssh team'
    }

    It 'tells a key that is refused from a host that cannot be reached' {
        $lines = Get-Problem -Code 255 -Note @('you@linux-host.example.org: Permission denied (publickey).', 'rsync: connection unexpectedly closed (0 bytes received so far) [sender]')
        $lines[0] | Should -BeLike 'The Linux host refused the key.*'
        $lines[-1] | Should -Be 'To put that right:  pinned-sync ssh team'
    }

    It 'says so when there is no connection, with what ssh said, and does not send the person to the SSH setup' {
        $lines = Get-Problem -Code 255 -RemotePort 2222 -Note @('ssh: connect to host linux-host.example.org port 2222: Connection refused', 'rsync: connection unexpectedly closed (0 bytes received so far) [sender]')
        $lines[0] | Should -Be 'No connection to linux-host.example.org port 2222 from inside WSL.'
        ($lines -join "`n") | Should -BeLike '*Connection refused*'
        ($lines -join "`n") | Should -Not -BeLike '*pinned-sync ssh*'
    }

    It 'shows the last things rsync said when it could not copy everything' {
        $notes = @(1..8 | ForEach-Object { "rsync: [sender] link_stat `"/mnt/c/file $_`" failed: No such file or directory (2)" })
        $lines = Get-Problem -Code 23 -Note $notes
        $lines[0] | Should -Be 'rsync could not copy everything:'
        $lines.Count | Should -Be 6
        $lines[-1] | Should -BeLike '  rsync: *file 8*'
        @(Get-Problem -Code 24 -Note @('file has vanished: "/mnt/c/x"'))[0] | Should -Be 'rsync could not copy everything:'
    }

    It 'explains the limit on deleting when the Linux host stopped at it' {
        @(Get-Problem -Code 25 -Note @('Deletions stopped due to --max-delete limit (2 skipped)'))[0] | Should -BeLike 'The Linux host stopped deleting, because it was asked to delete more than this push had worked out.*'
    }

    It 'says that the connection went quiet' {
        @(Get-Problem -Code 30 -Note @('[Receiver] io timeout after 180 seconds -- exiting'))[0] | Should -Be 'The connection to the Linux host went quiet for too long and was given up.'
        @(Get-Problem -Code 35)[0] | Should -Be 'The connection to the Linux host went quiet for too long and was given up.'
    }

    It 'gives the code for anything else' {
        @(Get-Problem -Code 12 -Note @('rsync error: error in rsync protocol data stream (code 12) at io.c(232) [sender=3.2.7]'))[0] | Should -Be 'rsync stopped with an error (code 12):'
    }

    It 'does not pass on what rsync says about folders it leaves in place on purpose' {
        $lines = Get-Problem -Code 23 -Note @('cannot delete non-empty directory: General', 'rsync: [sender] read errors mapping "/mnt/c/x": Input/output error (5)', 'cannot delete non-empty directory: Projects')
        ($lines -join "`n") | Should -Not -BeLike '*non-empty directory*'
        $lines[-1] | Should -BeLike '  rsync: *Input/output error*'
    }
}

Describe 'A step of a push' {
    BeforeEach {
        $script:Context = [pscustomobject]@{
            Configuration = (New-TestConfiguration -WslDistribution 'Ubuntu' -RemotePort 2222)
            Distribution  = 'Ubuntu'
            Run           = 'C:\Users\you\AppData\Local\onedrive-pinned-sync\state\team\run'
        }
        $script:HelperAnswer = New-HelperResult -Value @{ rsync = '0' }
        $script:HelperCall = $null
        $script:HelperLines = @()
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -MockWith {
            $script:HelperCall = @{ Distribution = $Distribution; Verb = $Verb; Argument = $Argument; TimeoutSeconds = $TimeoutSeconds; OnLine = $OnLine }
            if ($null -ne $OnLine) {
                foreach ($line in $script:HelperLines) { & $OnLine $line }
            }
            $script:HelperAnswer
        }
        Use-ScriptedConsole

        function Invoke-Step {
            param([string] $Verb, [string[]] $Value = @(), [int] $TimeoutSeconds = 900, [string] $ProgressWord = '')
            InModuleScope OneDrivePinnedSync -Parameters @{ Context = $script:Context; Verb = $Verb; Value = $Value; TimeoutSeconds = $TimeoutSeconds; ProgressWord = $ProgressWord } {
                Invoke-PushStep -Context $Context -Verb $Verb -Value $Value -TimeoutSeconds $TimeoutSeconds -ProgressWord $ProgressWord
            }
        }
    }

    It 'asks the helper in the configuration''s distribution, with the configuration, the working folder, and then its own values' {
        $null = Invoke-Step -Verb 'send' -Value @('C:\Users\you\Contoso\Team Site - Documents', 'files', 'real') -TimeoutSeconds 86400
        $script:HelperCall.Distribution | Should -Be 'Ubuntu'
        $script:HelperCall.Verb | Should -Be 'send'
        $script:HelperCall.Argument | Should -Be @('team', 'linux-host.example.org', '2222', 'you', 'C:\Users\you\AppData\Local\onedrive-pinned-sync\state\team\run', 'C:\Users\you\Contoso\Team Site - Documents', 'files', 'real')
        $script:HelperCall.TimeoutSeconds | Should -Be 86400
        $script:HelperCall.OnLine | Should -BeNullOrEmpty
    }

    It 'is in order when rsync ended without an error, and gives what rsync reported about each path' {
        $script:HelperAnswer = New-HelperResult -Value @{
            rsync = '0'
            item  = @('<f+++++++++ General/new.txt', '.f          General/same.txt', 'cd+++++++++ General/New folder/', '*deleting   General/old.txt')
            note  = @('sending incremental file list')
        }
        $step = Invoke-Step -Verb 'send'
        $step.Ok | Should -BeTrue
        $step.Code | Should -Be 0
        $step.Problem | Should -BeNullOrEmpty
        @($step.Items | ForEach-Object { "$($_.Kind) $($_.Change) $($_.Path)".Trim() }) | Should -Be @('File New General/new.txt', 'File Same General/same.txt', 'Folder New General/New folder', 'Deleted  General/old.txt')
        $step.Notes | Should -Be @('sending incremental file list')
        @($step.Extras).Count | Should -Be 0
    }

    It 'keeps apart what the other requests report' {
        $script:HelperAnswer = New-HelperResult -Value @{ rsync = '0'; extra = @('*deleting   not ours.txt', '*deleting   Not ours/'); proved = '0'; proof = @('.f          .pinned-sync/manifest', '.f          .pinned-sync/status') }
        $step = Invoke-Step -Verb 'finish'
        @($step.Extras | ForEach-Object { "$($_.Path) $($_.IsFolder)" }) | Should -Be @('not ours.txt False', 'Not ours True')
        @($step.Proofs | ForEach-Object { "$($_.Change) $($_.Path)" }) | Should -Be @('Same .pinned-sync/manifest', 'Same .pinned-sync/status')
        $step.Proved | Should -BeTrue
        @($step.Items).Count | Should -Be 0
    }

    It 'is not proved when the second look of "finish" ended with an error, or did not happen' {
        $script:HelperAnswer = New-HelperResult -Value @{ rsync = '0'; proved = '255' }
        (Invoke-Step -Verb 'finish').Proved | Should -BeFalse
        $script:HelperAnswer = New-HelperResult -Value @{ rsync = '0' }
        (Invoke-Step -Verb 'finish').Proved | Should -BeFalse
    }

    It 'is not in order when rsync ended with an error, and says what went wrong' {
        $script:HelperAnswer = New-HelperResult -Value @{ rsync = '23'; item = @('<f+++++++++ a.txt'); note = @('rsync: [sender] link_stat "/mnt/c/b.txt" failed: No such file or directory (2)') }
        $step = Invoke-Step -Verb 'send'
        $step.Ok | Should -BeFalse
        $step.Code | Should -Be 23
        $step.Problem[0] | Should -Be 'rsync could not copy everything:'
        @($step.Items).Count | Should -Be 1
    }

    It 'takes the last result for the one that counts: a file name cannot pass for it' {
        # What rsync says comes first, the result of the helper last.
        $script:HelperAnswer = New-HelperResult -Value @{ rsync = @('0', '12') }
        $step = Invoke-Step -Verb 'send'
        $step.Ok | Should -BeFalse
        $step.Code | Should -Be 12
    }

    It 'is not in order when <Case>' -ForEach @(
        @{ Case = 'the helper gave no result from rsync'; Answer = @{ Value = @{}; ExitCode = 0; TimedOut = $false }; Code = -1 }
        @{ Case = 'the helper failed before it ran rsync'; Answer = @{ Value = @{ error = 'A working file for this step is missing: files.list' }; ExitCode = 1; TimedOut = $false }; Code = -1 }
        @{ Case = 'the result is not a number'; Answer = @{ Value = @{ rsync = 'zero' }; ExitCode = 0; TimedOut = $false }; Code = -1 }
        @{ Case = 'the step ran out of time, whatever it had reported'; Answer = @{ Value = @{ rsync = '0' }; ExitCode = -2; TimedOut = $true }; Code = 0 }
    ) {
        $script:HelperAnswer = New-HelperResult -Value $Answer.Value -ExitCode $Answer.ExitCode -TimedOut $Answer.TimedOut
        $step = Invoke-Step -Verb 'audit'
        $step.Ok | Should -BeFalse
        $step.Code | Should -Be $Code
        @($step.Problem).Count | Should -BeGreaterThan 0
    }

    It 'counts the files as they are reported, and says now and then how far it has got' {
        $script:HelperLines = @('@@note=sending incremental file list', '@@item=<f+++++++++ a.txt', '@@item=.f          same.txt', '@@item=cd+++++++++ Folder/', '@@item=<f.st...... b.txt', '@@rsync=0')
        InModuleScope OneDrivePinnedSync { $script:ProgressEverySeconds = 0 }
        try {
            $null = Invoke-Step -Verb 'send' -ProgressWord 'copied'
        }
        finally {
            InModuleScope OneDrivePinnedSync { $script:ProgressEverySeconds = 20 }
        }
        $script:HelperCall.OnLine | Should -Not -BeNullOrEmpty
        @($script:Shown) | Should -Be @('  ... 0 copied so far', '  ... 1 copied so far', '  ... 1 copied so far', '  ... 1 copied so far', '  ... 2 copied so far', '  ... 2 copied so far')
    }

    It 'says nothing of the kind within the first seconds, and forgets the count afterwards' {
        $script:HelperLines = @('@@item=<f+++++++++ a.txt', '@@item=<f+++++++++ b.txt')
        $null = Invoke-Step -Verb 'send' -ProgressWord 'copied'
        $script:Shown.Count | Should -Be 0
        InModuleScope OneDrivePinnedSync { $script:PushProgress } | Should -BeNullOrEmpty
    }

    It 'forgets the count even when the request fails outright' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -MockWith { throw 'wsl.exe is gone' }
        { Invoke-Step -Verb 'send' -ProgressWord 'copied' } | Should -Throw '*wsl.exe is gone*'
        InModuleScope OneDrivePinnedSync { $script:PushProgress } | Should -BeNullOrEmpty
    }
}

Describe 'Whether the source is still what the list says' {
    BeforeAll {
        $script:Folder = Join-Path -Path $TestDrive -ChildPath 'source'
        New-Item -Path $script:Folder -ItemType Directory -Force | Out-Null

        function New-Listed {
            param([string] $RelativePath, [long] $Length = 10, [long] $Ticks = 1000)
            [pscustomobject]@{ RelativePath = $RelativePath; Length = $Length; LastWriteTicks = $Ticks }
        }
        function New-Entry {
            param([string] $Path, [long] $Size = 10, [long] $Ticks = 1000)
            [pscustomobject]@{ Path = $Path; Size = $Size; Ticks = $Ticks; Hash = ('a' * 64) }
        }
        function Test-Unchanged {
            param([object[]] $Entry)
            InModuleScope OneDrivePinnedSync -Parameters @{ Source = $script:Folder; Entry = $Entry } {
                Test-SourceUnchanged -Source $Source -Exclude @('~$*') -Entry $Entry
            }
        }
    }

    BeforeEach {
        $script:Gate = [pscustomobject]@{ Passed = $true; Files = @((New-Listed 'General\minutes.docx'), (New-Listed 'budget.xlsx' 20 2000)) }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDrivePinned -MockWith { $script:Gate }
        $script:Entries = @((New-Entry 'General/minutes.docx'), (New-Entry 'budget.xlsx' 20 2000))
    }

    It 'says yes when the same files are there, each with the size and time the list was made from' {
        Test-Unchanged -Entry $script:Entries | Should -BeTrue
        Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Test-OneDrivePinned -Times 1 -Exactly -ParameterFilter { $IncludeFiles -and $Path -eq $script:Folder -and ($Exclude -join ',') -eq '~$*' }
    }

    It 'says no when <Case>' -ForEach @(
        @{ Case = 'a file was added'; Files = @(@('General\minutes.docx', 10, 1000), @('budget.xlsx', 20, 2000), @('new.txt', 1, 1)) }
        @{ Case = 'a file has gone'; Files = @(, @('General\minutes.docx', 10, 1000)) }
        @{ Case = 'a file was renamed'; Files = @(@('General\Minutes.docx', 10, 1000), @('budget.xlsx', 20, 2000)) }
        @{ Case = 'a file has another size'; Files = @(@('General\minutes.docx', 11, 1000), @('budget.xlsx', 20, 2000)) }
        @{ Case = 'a file has another time'; Files = @(@('General\minutes.docx', 10, 1001), @('budget.xlsx', 20, 2000)) }
    ) {
        $script:Gate = [pscustomobject]@{ Passed = $true; Files = @($Files | ForEach-Object { New-Listed $_[0] $_[1] $_[2] }) }
        Test-Unchanged -Entry $script:Entries | Should -BeFalse
    }

    It 'says no when a file is no longer kept on this device' {
        $script:Gate = [pscustomobject]@{ Passed = $false; Files = $script:Gate.Files }
        Test-Unchanged -Entry $script:Entries | Should -BeFalse
    }

    It 'says no when the source cannot be listed any more' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDrivePinned -MockWith { throw 'The folder is gone.' }
        Test-Unchanged -Entry $script:Entries | Should -BeFalse
    }
}

Describe 'Invoke-PinnedSyncPush' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("push-{0}.json" -f [guid]::NewGuid().ToString('N'))
        $script:StatePath = Join-Path -Path $TestDrive -ChildPath ("state-{0}" -f [guid]::NewGuid().ToString('N'))
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
            New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu'
            New-TestConfiguration -Name 'fresh' -RemotePath 'pinned-sync/fresh'
        )
        $script:OnWindowsNow = $true
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $script:OnWindowsNow }

        $script:Rounds = New-Object -TypeName 'System.Collections.Generic.List[object]'
        $script:Outcomes = New-Object -TypeName 'System.Collections.Generic.Queue[object]'
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-PushRound -MockWith {
            $script:Rounds.Add([pscustomobject]@{
                    Name = [string]$Configuration.Name; StateFolder = $StateFolder
                    Preview = [bool]$Preview; Thorough = [bool]$Thorough; AllowLargeDeletion = [bool]$AllowLargeDeletion
                })
            $next = $script:Outcomes.Dequeue()
            if ($next -is [scriptblock]) { return (& $next $StateFolder) }
            return $next
        }
        Use-ScriptedConsole

        function New-Outcome {
            param([string] $Problem = '', [switch] $Retry)
            InModuleScope OneDrivePinnedSync -Parameters @{ Problem = $Problem; Retry = $Retry } {
                New-PushOutcome -Name 'team' -Problem $Problem -Retry:$Retry -FileCount 3
            }
        }
    }

    It 'says what it is about to push, then makes one attempt and returns how it went' {
        $script:Outcomes.Enqueue((New-Outcome))
        $outcome = Invoke-PinnedSyncPush -Name 'TEAM' -ConfigPath $script:ConfigPath -StatePath $script:StatePath

        $outcome.Pushed | Should -BeTrue
        $outcome.FileCount | Should -Be 3
        $script:Rounds.Count | Should -Be 1
        $script:Rounds[0].Name | Should -Be 'team'
        $script:Rounds[0].StateFolder | Should -Be (Join-Path -Path $script:StatePath -ChildPath 'team')
        $script:Rounds[0].Preview | Should -BeFalse
        $script:Shown[0] | Should -Be "Push 'team':  C:\Users\you\Contoso\Team Site - Documents  ->  you@linux-host.example.org:pinned-sync/team"
        Get-ShownText | Should -Not -BeLike '*Not pushed*'
    }

    It 'passes on what it was asked for' {
        $script:Outcomes.Enqueue((New-Outcome))
        $null = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath -Preview -Thorough -AllowLargeDeletion
        $script:Rounds[0].Preview | Should -BeTrue
        $script:Rounds[0].Thorough | Should -BeTrue
        $script:Rounds[0].AllowLargeDeletion | Should -BeTrue
    }

    It 'keeps its record beside a settings file of your own when no other place is given' {
        $script:Outcomes.Enqueue((New-Outcome))
        $null = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath
        $script:Rounds[0].StateFolder | Should -Be (Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'state') -ChildPath 'team')
    }

    It 'makes a second attempt, once, when files were changing during the first' {
        $script:Outcomes.Enqueue((New-Outcome -Problem 'The source changed while the push was running.' -Retry))
        $script:Outcomes.Enqueue((New-Outcome))
        $outcome = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath

        $outcome.Pushed | Should -BeTrue
        $script:Rounds.Count | Should -Be 2
        Get-ShownText | Should -BeLike '*Files in the source were changing. Starting again, once.*'
        Get-ShownText | Should -Not -BeLike '*still changing*'
    }

    It 'does not make a third' {
        $script:Outcomes.Enqueue((New-Outcome -Problem 'The source changed while the push was running.' -Retry))
        $script:Outcomes.Enqueue((New-Outcome -Problem 'The source changed while the push was running.' -Retry))
        $outcome = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath

        $outcome.Pushed | Should -BeFalse
        $outcome.Problem | Should -Be 'The source changed while the push was running.'
        $script:Rounds.Count | Should -Be 2
        Get-ShownText | Should -BeLike '*The source is still changing. Push again when OneDrive has finished syncing and nobody is saving into the folder.*'
        @($script:Shown)[-1] | Should -Be 'Not pushed: The source changed while the push was running.'
    }

    It 'does not try again after a problem that trying again will not cure' {
        $script:Outcomes.Enqueue((New-Outcome -Problem 'Not every file in the source is kept on this device.'))
        $outcome = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath
        $outcome.Pushed | Should -BeFalse
        $script:Rounds.Count | Should -Be 1
    }

    It 'ends by saying that it did not push, and why, whatever was said on the way' {
        $script:Outcomes.Enqueue((New-Outcome -Problem 'Not every file in the source is kept on this device.'))
        $null = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath
        @($script:Shown)[-2] | Should -Be ''
        @($script:Shown)[-1] | Should -Be 'Not pushed: Not every file in the source is kept on this device.'
    }

    It 'ends a preview that could not be made by saying so' {
        $script:Outcomes.Enqueue((New-Outcome -Problem 'The Linux host could not say what would be copied.'))
        $null = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath -Preview
        @($script:Shown)[-1] | Should -Be 'No preview: The Linux host could not say what would be copied.'
    }

    It 'lets no second push of the configuration run at the same time, and lets the next one run afterwards' {
        $script:Outcomes.Enqueue({
                param($StateFolder)
                # While the first push is at work, another is started.
                $script:Second = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath
                New-Outcome
            })
        $first = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath

        $first.Pushed | Should -BeTrue
        $script:Second.Pushed | Should -BeFalse
        $script:Second.Problem | Should -Be 'Another push of this configuration is running.'
        $script:Rounds.Count | Should -Be 1
        Get-ShownText | Should -BeLike '*Another push of this configuration is running on this computer. This one does nothing.*'

        $script:Outcomes.Enqueue((New-Outcome))
        (Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath).Pushed | Should -BeTrue
    }

    It 'lets the next push run after one that ended in an error' {
        $script:Outcomes.Enqueue({ throw 'The disk is full.' })
        { Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath } | Should -Throw '*The disk is full.*'
        $script:Outcomes.Enqueue((New-Outcome))
        (Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath).Pushed | Should -BeTrue
    }

    It 'does nothing for a configuration whose SSH was never set up, and says how to set it up' {
        $outcome = Invoke-PinnedSyncPush -Name 'fresh' -ConfigPath $script:ConfigPath -StatePath $script:StatePath
        $outcome.Pushed | Should -BeFalse
        $outcome.Problem | Should -Be 'SSH is not set up for this configuration.'
        Get-ShownText | Should -BeLike '*SSH is not set up for this configuration yet. Run:  pinned-sync ssh fresh'
        $script:Rounds.Count | Should -Be 0
        Test-Path -LiteralPath $script:StatePath | Should -BeFalse
    }

    It 'does nothing on a computer that is not Windows' {
        $script:OnWindowsNow = $false
        $outcome = Invoke-PinnedSyncPush -Name 'team' -ConfigPath $script:ConfigPath -StatePath $script:StatePath
        $outcome.Pushed | Should -BeFalse
        $outcome.Problem | Should -Be 'The push needs Windows.'
        $script:Rounds.Count | Should -Be 0
    }

    It 'fails for a configuration that does not exist' {
        { Invoke-PinnedSyncPush -Name 'nope' -ConfigPath $script:ConfigPath -StatePath $script:StatePath } | Should -Throw '*nope*'
        $script:Rounds.Count | Should -Be 0
    }
}

Describe 'What a push reports at its end' {
    It 'counts as pushed only when there was no problem and it was not a preview' {
        (InModuleScope OneDrivePinnedSync { New-PushOutcome -Name 'team' }).Pushed | Should -BeTrue
        (InModuleScope OneDrivePinnedSync { New-PushOutcome -Name 'team' -Preview }).Pushed | Should -BeFalse
        (InModuleScope OneDrivePinnedSync { New-PushOutcome -Name 'team' -Problem 'Something.' }).Pushed | Should -BeFalse
    }

    It 'shows a few paths and says how many more there are' {
        Use-ScriptedConsole
        InModuleScope OneDrivePinnedSync { Show-PathList -Path @('a', 'b', 'c', 'd', 'e') -Limit 3 }
        @($script:Shown) | Should -Be @('    a', '    b', '    c', '    ... and 2 more')
        $script:Shown.Clear()
        InModuleScope OneDrivePinnedSync { Show-PathList -Path @('a', 'b') -Limit 3 }
        @($script:Shown) | Should -Be @('    a', '    b')
    }
}
