# The push, for real, on a Linux computer: the helper script that normally runs inside
# WSL is run here with sh and a real rsync, against a throwaway SSH server on localhost
# whose key for each configuration is restricted the way the setup restricts it (rrsync,
# write only, one folder). Three things are pretended: that this computer is Windows,
# wsl.exe itself, and the listing of a OneDrive-synced folder (an ordinary folder is
# listed as it is, every file counting as kept on this device unless a test says not).
#
# After each push the copy is checked in ways that do not go through the tool: the files
# at the destination are read and compared with the source, the list it left there is put
# to sha256sum, and linux/pinned-sync-verify is run on the folder.
#
# Nothing outside the test folder is touched. It needs sshd, ssh, ssh-keygen,
# ssh-keyscan, rsync, rrsync, sha256sum and python3, and is skipped elsewhere.

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:LabProblem = Get-LabProblem -WithServer
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    $script:Verifier = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'linux') -ChildPath 'pinned-sync-verify'

    function Use-PushComputer {
        # Everything a test in this file pretends. Call it at the start of each test.
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Use-LabWsl
        Use-LabSource
        Use-ScriptedConsole
    }

    function Set-LabFile {
        # Writes a file below a folder, with exactly the given text in it.
        param([string] $Root, [string] $RelativePath, [string] $Content = '')
        $full = Join-Path -Path $Root -ChildPath $RelativePath
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
        [System.IO.File]::WriteAllText($full, $Content)
    }

    function Set-LabFileQuietly {
        # Gives a file other content of the same length, and puts back the time of its
        # last change: the kind of change a comparison by size and time cannot see.
        param([string] $Root, [string] $RelativePath, [string] $Content)
        $full = Join-Path -Path $Root -ChildPath $RelativePath
        $before = [System.IO.File]::GetLastWriteTimeUtc($full)
        ([System.IO.File]::ReadAllBytes($full)).Length | Should -Be $Content.Length -Because 'the test means to keep the size'
        [System.IO.File]::WriteAllText($full, $Content)
        [System.IO.File]::SetLastWriteTimeUtc($full, $before)
    }

    function New-PushSetup {
        # A source folder holding the given files, and a configuration ready to push it.
        # Returns the source folder.
        param([string] $Name, [System.Collections.IDictionary] $File, [string[]] $Exclude = @('~$*', '*.tmp', 'desktop.ini', 'Thumbs.db'))
        $source = Join-Path -Path (Join-Path -Path $script:Lab -ChildPath 'Contoso') -ChildPath "$Name - Documents"
        foreach ($key in @($File.Keys)) { Set-LabFile -Root $source -RelativePath $key -Content $File[$key] }
        $null = New-LabConfiguration -Name $Name -Source $source -ConfigPath $script:ConfigPath -Exclude $Exclude
        return $source
    }

    function Invoke-LabPush {
        # Pushes, and leaves in Get-ShownText only what this push had to say.
        param([string] $Name, [switch] $Preview, [switch] $Thorough, [switch] $AllowLargeDeletion)
        $script:Shown.Clear()
        $script:LabRequests.Clear()
        Invoke-PinnedSyncPush -Name $Name -ConfigPath $script:ConfigPath -Preview:$Preview -Thorough:$Thorough -AllowLargeDeletion:$AllowLargeDeletion
    }

    function Get-Destination {
        param([string] $Name)
        return (Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath $Name)
    }

    function Get-StateFolder {
        # Where this computer keeps its record of the pushes of a configuration.
        param([string] $Name)
        return (Join-Path -Path (Join-Path -Path $script:Lab -ChildPath 'state') -ChildPath $Name)
    }

    function Get-CopyTree {
        # What the destination holds, apart from the folder the tool keeps there.
        param([string] $Name)
        return @(Get-LabTree -Path (Get-Destination $Name) -Except '.pinned-sync')
    }

    function Get-DestinationStatus {
        # The record of the push at the destination, as a table of its values.
        param([string] $Name)
        $values = @{}
        foreach ($line in @(Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path (Get-Destination $Name) -ChildPath '.pinned-sync') -ChildPath 'status'))) {
            if ($line -cmatch '^([a-z_0-9]+)=(.*)$') { $values[$Matches[1]] = $Matches[2] }
        }
        return $values
    }

    function Invoke-Verify {
        # Runs the checker for the Linux host on the copy.
        param([string] $Name, [string[]] $Option = @())
        return (Invoke-Lab -FilePath 'python3' -ArgumentList (@($script:Verifier) + $Option + @((Get-Destination $Name))))
    }

    function Assert-CopyIsVerified {
        # The three checks that do not go through the tool.
        param([string] $Name, [string] $Source, [string[]] $NotCopied = @(), [string[]] $AlsoThere = @())

        # 1. The files, read from both folders.
        $expected = @(Get-LabTree -Path $Source | Where-Object { -not $_.EndsWith('/') } | Where-Object { $NotCopied -cnotcontains ($_ -split "`t")[0] })
        $expected = [string[]]@($expected + $AlsoThere)
        [System.Array]::Sort([System.Array]$expected, [System.Collections.IComparer][System.StringComparer]::Ordinal)
        Get-CopyTree $Name | Should -BeExactly $expected

        # 2. The list the push left, put to a tool that knows nothing of this one.
        $check = Invoke-Lab -FilePath 'sh' -ArgumentList @('-c', 'cd "$1" && sha256sum --check --quiet --strict .pinned-sync/manifest', 'sh', (Get-Destination $Name))
        $check.ExitCode | Should -Be 0 -Because ($check.Output -join "`n")
        $listed = @(Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path (Get-Destination $Name) -ChildPath '.pinned-sync') -ChildPath 'manifest'))
        $listed.Count | Should -Be ($expected.Count - $AlsoThere.Count)

        # 3. The checker for the Linux host.
        $options = @()
        if ($AlsoThere.Count -gt 0) { $options = @('--allow-extra') }
        $verify = Invoke-Verify -Name $Name -Option $options
        $verify.ExitCode | Should -Be 0 -Because ($verify.Output -join "`n")
        ($verify.Output -join "`n") | Should -BeLike '*VERIFIED by content*'
    }
}

Describe 'A push from start to finish' -Skip:($script:LabProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        $script:ConfigPath = Join-Path -Path $script:Lab -ChildPath 'config.json'
        # Many configurations are set up here within seconds, each fetching the server's
        # identity once; the server is told not to hold that against this computer.
        Start-LabServer -NoPenalty
    }

    AfterAll {
        Stop-LabServer
    }

    Context 'The first push, and the ones after it' {
        BeforeAll {
            $script:Smile = [char]::ConvertFromUtf32(0x1F600)
            $script:Accent = 'r' + [char]0xE9 + 'sum' + [char]0xE9 + ' ' + [char]0x2013 + ' draft [v2].txt'
            $script:Files = [ordered]@{
                'General/minutes.docx'                   = 'minutes of the meeting'
                'General/Minutes 2026/notes.txt'         = 'notes'
                'General/Minutes 2026/January/plan.txt'  = 'a plan'
                '#starts with a hash.txt'                = 'hash'
                ';starts with a semicolon.txt'           = 'semicolon'
                '-starts with a dash.txt'                = 'dash'
                ' starts and ends with a space .txt'     = 'space'
                "General/$($script:Accent)"              = 'accents and brackets'
                "General/smile $($script:Smile).txt"     = 'outside the basic plane'
                'General/100% & more (final)!.txt'       = 'punctuation'
                "General/it's `"quoted`" `$HOME.txt"     = 'quotes and a dollar'
                'General/empty.txt'                      = ''
                'Projects/big.bin'                       = ('0123456789abcdef' * 40000)
                # Names this configuration skips.
                'General/~$minutes.docx'                 = 'a lock file'
                'Projects/draft.tmp'                     = 'temporary'
                'desktop.ini'                            = 'windows'
            }
            $script:Skipped = @('General/~$minutes.docx', 'Projects/draft.tmp', 'desktop.ini')
        }

        It 'copies every file, and only the files of the source' {
            Use-PushComputer
            $script:Source = New-PushSetup -Name 'first' -File $script:Files
            [void][System.IO.Directory]::CreateDirectory((Join-Path -Path $script:Source -ChildPath 'A folder with nothing in it'))
            $unsigned = Get-ConnectionCount

            $outcome = Invoke-LabPush -Name 'first'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeTrue -Because $text
            $outcome.Problem | Should -Be ''
            $outcome.FileCount | Should -Be 13
            $outcome.ByteCount | Should -Be (640000 + 22 + 5 + 6 + 4 + 9 + 4 + 5 + 20 + 23 + 11 + 19)
            $outcome.Copied | Should -Be 13
            $outcome.Deleted | Should -Be 0
            @($outcome.Extra).Count | Should -Be 0
            $outcome.Checked | Should -Be 'quick'
            $text | Should -BeLike '*13 files, all kept on this device.*13 files copied.*13 files checked*Done.*'
            # It ends by saying how to check the copy without this computer, and shows the
            # number the checker will show for the list.
            $list = Join-Path -Path (Join-Path -Path (Get-Destination 'first') -ChildPath '.pinned-sync') -ChildPath 'manifest'
            $outcome.ManifestSha256 | Should -Be (Get-FileHash -LiteralPath $list -Algorithm SHA256).Hash.ToLowerInvariant()
            $text | Should -BeLike "*SHA-256 of the list:  $($outcome.ManifestSha256)*To check the copy on the Linux host at any time:  pinned-sync-verify ~/pinned-sync/first"
            (Invoke-Verify -Name 'first').Output | Should -Contain "  its SHA-256    $($outcome.ManifestSha256)"

            Assert-CopyIsVerified -Name 'first' -Source $script:Source -NotCopied $script:Skipped
            # Every connection of a push signs in: none of them counts against this computer.
            Get-ConnectionCount | Should -Be $unsigned
        }

        It 'leaves at the destination the list of what the copy holds, with the SHA-256 of each file' {
            $folder = Join-Path -Path (Get-Destination 'first') -ChildPath '.pinned-sync'
            $lines = @(Get-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'manifest') -Encoding UTF8)

            $expected = @(Get-LabTree -Path $script:Source | Where-Object { -not $_.EndsWith('/') } | ForEach-Object {
                    $parts = $_ -split "`t"
                    if ($script:Skipped -cnotcontains $parts[0]) { "$($parts[1])  $($parts[0])" }
                })
            $lines | Should -BeExactly $expected
            # In the order of the paths, capitals before small letters.
            $lines[0] | Should -BeLike '*   starts and ends with a space .txt'
            $lines[1] | Should -BeLike '*  #starts with a hash.txt'
            [array]::IndexOf($lines, @($lines -clike '*  General/Minutes 2026/notes.txt')[0]) | Should -BeLessThan ([array]::IndexOf($lines, @($lines -clike '*  General/minutes.docx')[0]))
        }

        It 'leaves at the destination a record that the push completed, which names that list' {
            $status = Get-DestinationStatus 'first'
            $status['state'] | Should -Be 'complete'
            $status['configuration'] | Should -Be 'first'
            $status['files'] | Should -Be '13'
            $status['bytes'] | Should -Be '640128'
            $status['copied'] | Should -Be '13'
            $status['deleted'] | Should -Be '0'
            $status['extra'] | Should -Be '0'
            $status['checked'] | Should -Be 'quick'
            $status['started'] | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'
            $status['finished'] | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'
            $status['tool'] | Should -BeLike 'onedrive-pinned-sync *'
            $manifest = Join-Path -Path (Join-Path -Path (Get-Destination 'first') -ChildPath '.pinned-sync') -ChildPath 'manifest'
            $status['manifest_sha256'] | Should -Be (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash.ToLowerInvariant()
        }

        It 'gives the files the time of their last change, and permissions that let others read them' {
            $destination = Get-Destination 'first'
            foreach ($path in 'General/minutes.docx', 'Projects/big.bin', 'General/empty.txt') {
                $there = [System.IO.File]::GetLastWriteTimeUtc((Join-Path -Path $destination -ChildPath $path))
                $here = [System.IO.File]::GetLastWriteTimeUtc((Join-Path -Path $script:Source -ChildPath $path))
                [System.Math]::Abs(($there - $here).TotalSeconds) | Should -BeLessThan 1
                Get-LabFileMode -Path (Join-Path -Path $destination -ChildPath $path) | Should -Be '644'
            }
            Get-LabFileMode -Path (Join-Path -Path $destination -ChildPath 'General/Minutes 2026') | Should -Be '755'
            Get-LabFileMode -Path (Join-Path -Path (Join-Path -Path $destination -ChildPath '.pinned-sync') -ChildPath 'manifest') | Should -Be '644'
        }

        It 'leaves nothing half-copied behind, and keeps its own record of what it put there' {
            @(Get-ChildItem -LiteralPath (Join-Path -Path (Join-Path -Path (Get-Destination 'first') -ChildPath '.pinned-sync') -ChildPath 'tmp') -Force).Count | Should -Be 0
            $state = Get-StateFolder 'first'
            Test-Path -LiteralPath (Join-Path -Path $state -ChildPath 'record.txt') | Should -BeTrue
            Test-Path -LiteralPath (Join-Path -Path $state -ChildPath 'attempt.txt') | Should -BeFalse
            # Nothing of it is kept inside the source, which OneDrive would upload.
            @(Get-ChildItem -LiteralPath $script:Source -Recurse -Force | Where-Object { $_.Name -like '*pinned-sync*' }).Count | Should -Be 0
        }

        It 'copies nothing the second time, and checks everything again' {
            Use-PushComputer
            $before = Get-LabSnapshot -Path (Get-Destination 'first') | Where-Object { $_ -notlike '*/.pinned-sync*' }

            $outcome = Invoke-LabPush -Name 'first'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Copied | Should -Be 0
            $outcome.Deleted | Should -Be 0
            Get-ShownText | Should -BeLike '*0 new, 0 changed, 0 no longer in the source.*Nothing to copy: every file was there already*13 files checked*'
            Get-LabSnapshot -Path (Get-Destination 'first') | Where-Object { $_ -notlike '*/.pinned-sync*' } | Should -Be $before
            $script:LabRequests | Should -Be @('compare', 'mark', 'send', 'audit', 'extras', 'finish')
            Assert-CopyIsVerified -Name 'first' -Source $script:Source -NotCopied $script:Skipped
        }

        It 'copies what is new or changed, deletes what has gone, and leaves alone what it did not put there' {
            Use-PushComputer
            $destination = Get-Destination 'first'
            # In the source: one changed, one new, one moved, one deleted with its folder.
            Set-LabFile -Root $script:Source -RelativePath 'General/minutes.docx' -Content 'minutes of the meeting, with an addition'
            Set-LabFile -Root $script:Source -RelativePath 'Projects/New folder/new.txt' -Content 'new'
            [System.IO.File]::Move((Join-Path -Path $script:Source -ChildPath 'Projects/big.bin'), (Join-Path -Path $script:Source -ChildPath 'Projects/New folder/big.bin'))
            [System.IO.Directory]::Delete((Join-Path -Path $script:Source -ChildPath 'General/Minutes 2026'), $true)
            # At the destination: things somebody else put there.
            Set-LabFile -Root $destination -RelativePath 'not ours.txt' -Content 'somebody else put this here'
            Set-LabFile -Root $destination -RelativePath 'General/not ours either.txt' -Content 'and this'
            Set-LabFile -Root $destination -RelativePath 'General/~$someone.docx' -Content 'a name this configuration skips'
            [void][System.IO.Directory]::CreateDirectory((Join-Path -Path $destination -ChildPath 'Not ours/nothing in it'))

            $outcome = Invoke-LabPush -Name 'first'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeTrue -Because $text
            $outcome.FileCount | Should -Be 12
            $outcome.Copied | Should -Be 3
            $outcome.Deleted | Should -Be 3
            $text | Should -BeLike '*2 new, 1 changed, 3 no longer in the source.*3 files deleted.*3 files copied; the other 9 were there already*'
            $outcome.Extra | Should -BeExactly @('General/not ours either.txt', 'General/~$someone.docx', 'Not ours/nothing in it/', 'not ours.txt')
            $text | Should -BeLike '*also holds 4 things that are not in the source*leaves them alone*not ours.txt*'

            # The folders that held only what was deleted are gone with it.
            Test-Path -LiteralPath (Join-Path -Path $destination -ChildPath 'General/Minutes 2026') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path -Path $destination -ChildPath 'Projects/big.bin') | Should -BeFalse
            $others = @(
                "General/not ours either.txt`t$((Get-FileHash -LiteralPath (Join-Path -Path $destination -ChildPath 'General/not ours either.txt') -Algorithm SHA256).Hash.ToLowerInvariant())"
                "General/~`$someone.docx`t$((Get-FileHash -LiteralPath (Join-Path -Path $destination -ChildPath 'General/~$someone.docx') -Algorithm SHA256).Hash.ToLowerInvariant())"
                'Not ours/nothing in it/'
                "not ours.txt`t$((Get-FileHash -LiteralPath (Join-Path -Path $destination -ChildPath 'not ours.txt') -Algorithm SHA256).Hash.ToLowerInvariant())"
            )
            Get-Content -LiteralPath (Join-Path -Path $destination -ChildPath 'not ours.txt') | Should -Be 'somebody else put this here'
            Assert-CopyIsVerified -Name 'first' -Source $script:Source -NotCopied $script:Skipped -AlsoThere $others
            (Get-DestinationStatus 'first')['extra'] | Should -Be '4'
        }

        It 'has the checker on the Linux host name what does not belong in the copy' {
            $verify = Invoke-Verify -Name 'first'
            $said = $verify.Output -join "`n"
            $verify.ExitCode | Should -Be 1 -Because $said
            $said | Should -BeLike '*missing        0*changed        0*extra          4*General/not ours either.txt*Not ours/nothing in it/*not ours.txt*NOT VERIFIED: 4 extra*'

            foreach ($path in 'not ours.txt', 'General/not ours either.txt', 'General/~$someone.docx', 'Not ours') {
                Remove-Item -LiteralPath (Join-Path -Path (Get-Destination 'first') -ChildPath $path) -Recurse -Force
            }
            (Invoke-Verify -Name 'first').ExitCode | Should -Be 0
        }

        It 'sends a file whose content changed although its size and time did not' {
            Use-PushComputer
            Set-LabFileQuietly -Root $script:Source -RelativePath 'General/minutes.docx' -Content 'MINUTES OF THE MEETING, WITH AN ADDITION'

            $outcome = Invoke-LabPush -Name 'first'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Copied | Should -Be 1
            Get-ShownText | Should -BeLike '*0 new, 1 changed, 0 no longer in the source.*'
            $script:LabRequests | Should -Be @('compare', 'mark', 'send', 'send', 'audit', 'extras', 'finish')
            Get-Content -LiteralPath (Join-Path -Path (Get-Destination 'first') -ChildPath 'General/minutes.docx') | Should -BeExactly 'MINUTES OF THE MEETING, WITH AN ADDITION'
            Assert-CopyIsVerified -Name 'first' -Source $script:Source -NotCopied $script:Skipped
        }

        It 'with -Preview says what a push would do, and changes nothing anywhere' {
            Use-PushComputer
            Set-LabFile -Root $script:Source -RelativePath 'General/minutes.docx' -Content 'a third version'
            Set-LabFile -Root $script:Source -RelativePath 'General/added.txt' -Content 'added'
            Set-LabFileQuietly -Root $script:Source -RelativePath 'General/100% & more (final)!.txt' -Content 'PUNCTUATION'
            Remove-Item -LiteralPath (Join-Path -Path $script:Source -ChildPath 'General/empty.txt')
            Remove-Item -LiteralPath (Join-Path -Path $script:Source -ChildPath '#starts with a hash.txt')
            $there = Get-LabSnapshot -Path (Get-Destination 'first')
            $record = Get-FileHash -LiteralPath (Join-Path -Path (Get-StateFolder 'first') -ChildPath 'record.txt')

            $outcome = Invoke-LabPush -Name 'first' -Preview

            $text = Get-ShownText
            $outcome.Preview | Should -BeTrue -Because $text
            $outcome.Pushed | Should -BeFalse
            $outcome.Problem | Should -Be ''
            $outcome.Copied | Should -Be 3
            $outcome.Deleted | Should -Be 2
            $text | Should -BeLike '*A push now would copy 3 files and delete 2 files.*To copy:*General/100% & more (final)!.txt*General/added.txt*General/minutes.docx*To delete at the destination:*#starts with a hash.txt*General/empty.txt*This was a preview. Nothing was changed.'
            # Every request it made of the Linux host was one that only looks.
            $script:LabRequests | Should -Be @('compare', 'delete', 'send', 'send')
            Get-LabSnapshot -Path (Get-Destination 'first') | Should -Be $there
            (Get-FileHash -LiteralPath (Join-Path -Path (Get-StateFolder 'first') -ChildPath 'record.txt')).Hash | Should -Be $record.Hash
            Test-Path -LiteralPath (Join-Path -Path (Get-StateFolder 'first') -ChildPath 'attempt.txt') | Should -BeFalse
        }

        It 'then does exactly what the preview said' {
            Use-PushComputer
            $outcome = Invoke-LabPush -Name 'first'
            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Copied | Should -Be 3
            $outcome.Deleted | Should -Be 2
            Assert-CopyIsVerified -Name 'first' -Source $script:Source -NotCopied $script:Skipped
        }

        It 'says now and then how far it has got' {
            Use-PushComputer
            Set-LabFile -Root $script:Source -RelativePath 'General/one more.txt' -Content 'one more'
            Set-LabFile -Root $script:Source -RelativePath 'General/and another.txt' -Content 'and another'
            InModuleScope OneDrivePinnedSync { $script:ProgressEverySeconds = 0 }
            try {
                $outcome = Invoke-LabPush -Name 'first'
            }
            finally {
                InModuleScope OneDrivePinnedSync { $script:ProgressEverySeconds = 20 }
            }
            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Copied | Should -Be 2
            Get-ShownText | Should -BeLike "*... 1 of $($outcome.FileCount) read*... $($outcome.FileCount) of $($outcome.FileCount) read*... 1 copied so far*... 2 copied so far*2 files copied*"
        }

        It 'clears out what a transfer that was cut short left in the folder for arriving files' {
            Use-PushComputer
            $stale = Join-Path -Path (Join-Path -Path (Join-Path -Path (Get-Destination 'first') -ChildPath '.pinned-sync') -ChildPath 'tmp') -ChildPath '.big.bin.Xq3f9a'
            Set-Content -LiteralPath $stale -Value 'half of a file'

            $outcome = Invoke-LabPush -Name 'first'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            Test-Path -LiteralPath $stale | Should -BeFalse
            @($outcome.Extra).Count | Should -Be 0
        }
    }

    Context 'What stops a push before it changes anything' {
        BeforeAll {
            $script:StopFiles = [ordered]@{
                'General/minutes.docx' = 'minutes'
                'General/agenda.docx'  = 'agenda'
                'budget.xlsx'          = 'budget'
            }
        }

        BeforeEach {
            if (-not (Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'stops') -ChildPath '.pinned-sync'))) {
                Use-PushComputer
                $script:StopSource = New-PushSetup -Name 'stops' -File $script:StopFiles
                (Invoke-LabPush -Name 'stops').Pushed | Should -BeTrue -Because (Get-ShownText)
            }
            $script:StopBefore = Get-LabSnapshot -Path (Get-Destination 'stops')
        }

        It 'a file that is not kept on this device: nothing is copied, and the Linux host is not even contacted' {
            Use-PushComputer
            Set-LabFile -Root $script:StopSource -RelativePath 'General/newer.docx' -Content 'newer'
            $script:LabThin = @('General/agenda.docx')

            $outcome = Invoke-LabPush -Name 'stops'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeFalse
            $outcome.Problem | Should -Be 'Not every file in the source is kept on this device.'
            $outcome.Touched | Should -BeFalse
            $text | Should -BeLike '*General/agenda.docx*(OnlineOnly)*Always keep on this device*Nothing was changed at the destination.*'
            $script:LabRequests.Count | Should -Be 0
            Get-LabSnapshot -Path (Get-Destination 'stops') | Should -Be $script:StopBefore
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'stops') -ChildPath 'General/newer.docx') | Should -BeFalse
        }

        It 'a folder that cannot be read: nothing is copied, and the push says which folder and why, not how to keep files on the device' {
            Use-PushComputer
            $script:LabUnreadable = @{ 'General' = "Access to the path 'General' is denied." }

            $outcome = Invoke-LabPush -Name 'stops'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeFalse
            $outcome.Problem | Should -Be 'Not every folder in the source could be read.'
            $outcome.Touched | Should -BeFalse
            $text | Should -BeLike "*1 folder(s) could not be read*General  (Unreadable: Access to the path 'General' is denied.)*So nothing is copied: a copy made now would be missing files.*Nothing was changed at the destination.*Not pushed: Not every folder in the source could be read."
            $text | Should -Not -BeLike '*Always keep on this device*'
            $script:LabRequests.Count | Should -Be 0
            Get-LabSnapshot -Path (Get-Destination 'stops') | Should -Be $script:StopBefore
        }

        It 'a source with no files left in it: nothing is copied and nothing is deleted' {
            Use-PushComputer
            $source = New-PushSetup -Name 'emptied' -File ([ordered]@{ 'a.txt' = 'a'; 'General/b.txt' = 'b' })
            (Invoke-LabPush -Name 'emptied').Pushed | Should -BeTrue -Because (Get-ShownText)
            $before = Get-LabSnapshot -Path (Get-Destination 'emptied')
            Remove-Item -LiteralPath (Join-Path -Path $source -ChildPath 'a.txt') -Force
            Remove-Item -LiteralPath (Join-Path -Path $source -ChildPath 'General') -Recurse -Force

            $outcome = Invoke-LabPush -Name 'emptied'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeFalse
            $outcome.Problem | Should -Be 'The source folder has no files in it.'
            $outcome.Touched | Should -BeFalse
            $text | Should -BeLike '*The folder contains no files to push.*Nothing was changed at the destination.*Not pushed: The source folder has no files in it.'
            $text | Should -Not -BeLike '*Always keep on this device*'
            $text | Should -Not -BeLike '*would be missing files*'
            $script:LabRequests.Count | Should -Be 0
            Get-LabSnapshot -Path (Get-Destination 'emptied') | Should -Be $before
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'emptied') -ChildPath 'General/b.txt') | Should -BeTrue
        }

        It 'a file that cannot be read: nothing is copied' {
            Use-PushComputer
            if ((Invoke-Lab -FilePath 'id' -ArgumentList @('-u')).Output -eq '0') {
                Set-ItResult -Skipped -Because 'the administrator can read every file'
                return
            }
            $locked = Join-Path -Path $script:StopSource -ChildPath 'budget.xlsx'
            (Invoke-Lab -FilePath 'chmod' -ArgumentList @('000', $locked)).ExitCode | Should -Be 0
            try {
                $outcome = Invoke-LabPush -Name 'stops'
            }
            finally {
                (Invoke-Lab -FilePath 'chmod' -ArgumentList @('644', $locked)).ExitCode | Should -Be 0
            }

            $outcome.Problem | Should -Be 'Not every file in the source could be read.'
            $outcome.Retry | Should -BeFalse
            Get-ShownText | Should -BeLike '*could not be read*budget.xlsx*Nothing was changed at the destination.*'
            $script:LabRequests.Count | Should -Be 0
            Get-LabSnapshot -Path (Get-Destination 'stops') | Should -Be $script:StopBefore
        }

        It 'a source folder that holds a folder named like the one the tool keeps at the destination' {
            Use-PushComputer
            Set-LabFile -Root $script:StopSource -RelativePath '.pinned-sync/manifest' -Content 'not a list'
            try {
                $outcome = Invoke-LabPush -Name 'stops'
            }
            finally {
                Remove-Item -LiteralPath (Join-Path -Path $script:StopSource -ChildPath '.pinned-sync') -Recurse -Force
            }
            $outcome.Problem | Should -Be 'Not every file in the source could be read.'
            $script:LabRequests.Count | Should -Be 0
            Get-LabSnapshot -Path (Get-Destination 'stops') | Should -Be $script:StopBefore
        }

        It 'a destination folder that is marked for another configuration' {
            Use-PushComputer
            $marker = Join-Path -Path (Join-Path -Path (Get-Destination 'stops') -ChildPath '.pinned-sync') -ChildPath 'target'
            $was = [System.IO.File]::ReadAllText($marker)
            [System.IO.File]::WriteAllText($marker, "another`n")
            $before = Get-LabSnapshot -Path (Get-Destination 'stops')
            try {
                $outcome = Invoke-LabPush -Name 'stops'
            }
            finally {
                [System.IO.File]::WriteAllText($marker, $was)
            }

            $outcome.Problem | Should -Be 'The destination folder was not prepared for this configuration.'
            $outcome.Touched | Should -BeFalse
            Get-ShownText | Should -BeLike '*pinned-sync ssh stops*Nothing was changed at the destination.*'
            $script:LabRequests | Should -Be @('compare')
            [System.IO.File]::WriteAllText($marker, "another`n")
            Get-LabSnapshot -Path (Get-Destination 'stops') | ForEach-Object { ($_ -split ' ')[0] } | Should -Be @($before | ForEach-Object { ($_ -split ' ')[0] })
            [System.IO.File]::WriteAllText($marker, $was)
        }

        It 'a destination folder that has lost its marker' {
            Use-PushComputer
            $marker = Join-Path -Path (Join-Path -Path (Get-Destination 'stops') -ChildPath '.pinned-sync') -ChildPath 'target'
            $was = [System.IO.File]::ReadAllText($marker)
            Remove-Item -LiteralPath $marker
            try {
                $outcome = Invoke-LabPush -Name 'stops'
                Test-Path -LiteralPath $marker | Should -BeFalse -Because 'a push never creates the marker: only the setup on the Linux host does'
            }
            finally {
                [System.IO.File]::WriteAllText($marker, $was)
            }
            $outcome.Problem | Should -Be 'The destination folder was not prepared for this configuration.'
            $script:LabRequests | Should -Be @('compare')
        }

        It 'a Linux host that cannot be reached' {
            Use-PushComputer
            Stop-LabServer
            try {
                $outcome = Invoke-LabPush -Name 'stops'
            }
            finally {
                Start-LabServer -NoPenalty
            }

            $outcome.Pushed | Should -BeFalse
            $outcome.Problem | Should -Be 'The Linux host could not be asked about the destination folder.'
            $outcome.Touched | Should -BeFalse
            Get-ShownText | Should -BeLike '*Nothing was changed at the destination.*'
            Get-LabSnapshot -Path (Get-Destination 'stops') | Should -Be $script:StopBefore
        }

        It 'another push of the same configuration that is still running' {
            Use-PushComputer
            $lock = InModuleScope OneDrivePinnedSync -Parameters @{ State = (Get-StateFolder 'stops') } { Enter-PushLock -StateFolder $State }
            try {
                $outcome = Invoke-LabPush -Name 'stops'
            }
            finally {
                $lock.Dispose()
            }
            $outcome.Problem | Should -Be 'Another push of this configuration is running.'
            $script:LabRequests.Count | Should -Be 0
            (Invoke-LabPush -Name 'stops').Pushed | Should -BeTrue -Because (Get-ShownText)
        }
    }

    Context 'Deleting' {
        It 'stops a push that would delete most of the copy, until it is told that this is meant' {
            Use-PushComputer
            $files = [ordered]@{}
            foreach ($number in 1..12) { $files["Reports/report $number.txt"] = "report number $number" }
            $files['keep.txt'] = 'kept'
            $source = New-PushSetup -Name 'cap' -File $files
            (Invoke-LabPush -Name 'cap').Pushed | Should -BeTrue -Because (Get-ShownText)
            $before = Get-LabSnapshot -Path (Get-Destination 'cap')

            [System.IO.Directory]::Delete((Join-Path -Path $source -ChildPath 'Reports'), $true)
            $outcome = Invoke-LabPush -Name 'cap'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeFalse
            $outcome.Problem | Should -Be 'The push would delete more than half of the copy.'
            $outcome.Touched | Should -BeFalse
            $text | Should -BeLike '*Stopped before changing anything. This push would delete 12 files*more than half*13 files*pinned-sync push cap -AllowLargeDeletion*'
            $script:LabRequests.Count | Should -Be 0
            Get-LabSnapshot -Path (Get-Destination 'cap') | Should -Be $before

            $outcome = Invoke-LabPush -Name 'cap' -AllowLargeDeletion
            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Deleted | Should -Be 12
            $outcome.FileCount | Should -Be 1
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'cap') -ChildPath 'Reports') | Should -BeFalse
            Assert-CopyIsVerified -Name 'cap' -Source $source
        }

        It 'does not take a folder that was renamed for a large deletion' {
            Use-PushComputer
            $files = [ordered]@{}
            foreach ($number in 1..12) { $files["Old name/report $number.txt"] = "report number $number" }
            $source = New-PushSetup -Name 'renamed' -File $files
            (Invoke-LabPush -Name 'renamed').Pushed | Should -BeTrue -Because (Get-ShownText)

            [System.IO.Directory]::Move((Join-Path -Path $source -ChildPath 'Old name'), (Join-Path -Path $source -ChildPath 'New name'))
            $outcome = Invoke-LabPush -Name 'renamed'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Deleted | Should -Be 12
            $outcome.Copied | Should -Be 12
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'renamed') -ChildPath 'Old name') | Should -BeFalse
            Assert-CopyIsVerified -Name 'renamed' -Source $source
        }

        It 'follows a file that became a folder, and a folder that became a file' {
            Use-PushComputer
            $source = New-PushSetup -Name 'shapes' -File ([ordered]@{ 'thing' = 'a file'; 'other/inner.txt' = 'in a folder'; 'stays.txt' = 'stays' })
            (Invoke-LabPush -Name 'shapes').Pushed | Should -BeTrue -Because (Get-ShownText)

            Remove-Item -LiteralPath (Join-Path -Path $source -ChildPath 'thing')
            Set-LabFile -Root $source -RelativePath 'thing/inner.txt' -Content 'now in a folder'
            [System.IO.Directory]::Delete((Join-Path -Path $source -ChildPath 'other'), $true)
            Set-LabFile -Root $source -RelativePath 'other' -Content 'now a file'
            $outcome = Invoke-LabPush -Name 'shapes'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Deleted | Should -Be 2
            $outcome.Copied | Should -Be 2
            Assert-CopyIsVerified -Name 'shapes' -Source $source
        }

        It 'deletes names with characters that mean something to rsync, and nothing that merely resembles them' {
            Use-PushComputer
            $source = New-PushSetup -Name 'patterns' -File ([ordered]@{
                    'plan [v2].txt'  = 'in brackets'
                    'plan v.txt'     = 'what [v2] would match as a set of characters'
                    'plan 2.txt'     = 'and this'
                    'Set [a-c]/x.txt' = 'in a folder with brackets'
                    'Set a/x.txt'    = 'what that folder would match'
                })
            (Invoke-LabPush -Name 'patterns').Pushed | Should -BeTrue -Because (Get-ShownText)

            Remove-Item -LiteralPath (Join-Path -Path $source -ChildPath 'plan [v2].txt')
            [System.IO.Directory]::Delete((Join-Path -Path $source -ChildPath 'Set [a-c]'), $true)
            $outcome = Invoke-LabPush -Name 'patterns'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Deleted | Should -Be 2
            $outcome.Copied | Should -Be 0
            Assert-CopyIsVerified -Name 'patterns' -Source $source
        }

        It 'does not delete a file of that name that somebody else put there after the source lost it' {
            Use-PushComputer
            $source = New-PushSetup -Name 'twice' -File ([ordered]@{ 'a.txt' = 'a'; 'b.txt' = 'b' })
            (Invoke-LabPush -Name 'twice').Pushed | Should -BeTrue -Because (Get-ShownText)
            Remove-Item -LiteralPath (Join-Path -Path $source -ChildPath 'b.txt')
            (Invoke-LabPush -Name 'twice').Deleted | Should -Be 1

            # It is not in the record any more, so it is not this computer's to delete.
            Set-LabFile -Root (Get-Destination 'twice') -RelativePath 'b.txt' -Content 'put back by somebody else'
            $outcome = Invoke-LabPush -Name 'twice'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Deleted | Should -Be 0
            $outcome.Extra | Should -Be @('b.txt')
            Get-Content -LiteralPath (Join-Path -Path (Get-Destination 'twice') -ChildPath 'b.txt') | Should -Be 'put back by somebody else'
        }
    }

    Context 'A copy that is not what this computer left there' {
        BeforeAll {
            $script:TamperFiles = [ordered]@{
                'General/minutes.docx' = 'minutes of the meeting'
                'General/agenda.docx'  = 'agenda'
                'budget.xlsx'          = 'budget 2027'
            }
        }

        It 'a file changed at the destination, size and time kept: an ordinary push does not see it, the checker on the Linux host does' {
            Use-PushComputer
            $script:TamperSource = New-PushSetup -Name 'tamper' -File $script:TamperFiles
            (Invoke-LabPush -Name 'tamper').Pushed | Should -BeTrue -Because (Get-ShownText)
            Set-LabFileQuietly -Root (Get-Destination 'tamper') -RelativePath 'budget.xlsx' -Content 'BUDGET 1999'

            $outcome = Invoke-LabPush -Name 'tamper'
            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Copied | Should -Be 0

            $verify = Invoke-Verify -Name 'tamper'
            $verify.ExitCode | Should -Be 1
            ($verify.Output -join "`n") | Should -BeLike '*changed        1*budget.xlsx*NOT VERIFIED: 1 changed*'
            # A look at names and sizes is as blind to it as rsync is.
            (Invoke-Verify -Name 'tamper' -Option '--quick').ExitCode | Should -Be 0
        }

        It 'with -Thorough the push compares by content, and puts the file right' {
            Use-PushComputer
            $outcome = Invoke-LabPush -Name 'tamper' -Thorough

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Copied | Should -Be 1
            $outcome.Checked | Should -Be 'content'
            Get-ShownText | Should -BeLike '*Copying, comparing by content.*1 file copied; the other 2 were there already, with the same content.*3 files checked: each is at the destination, with the same content as in the source.*'
            (Get-DestinationStatus 'tamper')['checked'] | Should -Be 'content'
            Assert-CopyIsVerified -Name 'tamper' -Source $script:TamperSource
        }

        It 'a file deleted at the destination is copied again' {
            Use-PushComputer
            Remove-Item -LiteralPath (Join-Path -Path (Get-Destination 'tamper') -ChildPath 'General/agenda.docx')
            (Invoke-Verify -Name 'tamper').ExitCode | Should -Be 1

            $outcome = Invoke-LabPush -Name 'tamper'
            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Copied | Should -Be 1
            Assert-CopyIsVerified -Name 'tamper' -Source $script:TamperSource
        }

        It 'a list at the destination that is not the one this computer left: everything is compared by content' {
            Use-PushComputer
            $list = Join-Path -Path (Join-Path -Path (Get-Destination 'tamper') -ChildPath '.pinned-sync') -ChildPath 'manifest'
            Add-Content -LiteralPath $list -Value "$('0' * 64)  added by somebody.txt"
            Set-LabFileQuietly -Root (Get-Destination 'tamper') -RelativePath 'budget.xlsx' -Content 'BUDGET 1999'
            (Invoke-Verify -Name 'tamper').ExitCode | Should -Be 1

            $outcome = Invoke-LabPush -Name 'tamper'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            Get-ShownText | Should -BeLike '*the list at the destination is not the one this computer left there*So this time every file is compared by content*'
            $outcome.Checked | Should -Be 'content'
            $outcome.Copied | Should -Be 1
            Assert-CopyIsVerified -Name 'tamper' -Source $script:TamperSource
        }

        It 'a list that has gone from the destination: everything is compared by content, and the list is put back' {
            Use-PushComputer
            Remove-Item -LiteralPath (Join-Path -Path (Join-Path -Path (Get-Destination 'tamper') -ChildPath '.pinned-sync') -ChildPath 'manifest')
            (Invoke-Verify -Name 'tamper').ExitCode | Should -Be 2

            $outcome = Invoke-LabPush -Name 'tamper'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            Get-ShownText | Should -BeLike '*the list that the last push left at the destination is not there any more*'
            $outcome.Checked | Should -Be 'content'
            Assert-CopyIsVerified -Name 'tamper' -Source $script:TamperSource
        }

        It 'a computer that has lost its record: it deletes nothing, compares by content, and names what it finds besides' {
            Use-PushComputer
            Remove-Item -LiteralPath (Get-StateFolder 'tamper') -Recurse -Force
            Remove-Item -LiteralPath (Join-Path -Path $script:TamperSource -ChildPath 'General/agenda.docx')
            Set-LabFileQuietly -Root (Get-Destination 'tamper') -RelativePath 'budget.xlsx' -Content 'BUDGET 1999'

            $outcome = Invoke-LabPush -Name 'tamper'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeTrue -Because $text
            $text | Should -BeLike '*This computer has no record of a push to this destination.*already holds a copy that this computer has no record of*'
            $outcome.Deleted | Should -Be 0
            $outcome.Copied | Should -Be 1
            $outcome.Checked | Should -Be 'content'
            # What the source lost while there was no record stays, and is named.
            $outcome.Extra | Should -Be @('General/agenda.docx')
            (Invoke-Verify -Name 'tamper').ExitCode | Should -Be 1
            (Invoke-Verify -Name 'tamper' -Option '--allow-extra').ExitCode | Should -Be 0
        }

        It 'a record of its own that cannot be read is not used' {
            Use-PushComputer
            [System.IO.File]::WriteAllText((Join-Path -Path (Get-StateFolder 'tamper') -ChildPath 'record.txt'), 'not a record')

            $outcome = Invoke-LabPush -Name 'tamper'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            Get-ShownText | Should -BeLike '*the record this computer kept of its last push cannot be read, and is not used*'
            $outcome.Deleted | Should -Be 0
            $outcome.Checked | Should -Be 'content'
            $record = InModuleScope OneDrivePinnedSync -Parameters @{ Path = (Join-Path -Path (Get-StateFolder 'tamper') -ChildPath 'record.txt') } { Read-PushRecord -Path $Path }
            $record.Damaged | Should -BeFalse
        }
    }

    Context 'A push that does not get to the end' {
        It 'leaves the copy marked as being changed, and says so' {
            Use-PushComputer
            $script:CutSource = New-PushSetup -Name 'cut' -File ([ordered]@{ 'General/minutes.docx' = 'minutes'; 'budget.xlsx' = 'budget' })
            (Invoke-LabPush -Name 'cut').Pushed | Should -BeTrue -Because (Get-ShownText)
            $listBefore = Get-FileHash -LiteralPath (Join-Path -Path (Join-Path -Path (Get-Destination 'cut') -ChildPath '.pinned-sync') -ChildPath 'manifest')

            Set-LabFile -Root $script:CutSource -RelativePath 'fresh.txt' -Content 'fresh'
            Set-LabFile -Root $script:CutSource -RelativePath 'second.txt' -Content 'second'
            # The files arrive; then the Linux host is gone before they can be checked.
            $script:LabBeforeRequest = { param($Request) if ($Request -eq 'audit') { Stop-LabServer } }
            try {
                $outcome = Invoke-LabPush -Name 'cut'
            }
            finally {
                $script:LabBeforeRequest = $null
                Start-LabServer -NoPenalty
            }

            $text = Get-ShownText
            $outcome.Pushed | Should -BeFalse
            $outcome.Problem | Should -Be 'The copy could not be checked.'
            $outcome.Touched | Should -BeTrue
            $outcome.Copied | Should -Be 2
            $text | Should -BeLike '*The push is not complete. The copy is marked as being changed until a push completes; run the push again.*'

            $status = Get-DestinationStatus 'cut'
            $status['state'] | Should -Be 'pushing'
            $status.ContainsKey('finished') | Should -BeFalse
            # The list of the last complete push is still the one at the destination.
            (Get-FileHash -LiteralPath (Join-Path -Path (Join-Path -Path (Get-Destination 'cut') -ChildPath '.pinned-sync') -ChildPath 'manifest')).Hash | Should -Be $listBefore.Hash
            Test-Path -LiteralPath (Join-Path -Path (Get-StateFolder 'cut') -ChildPath 'attempt.txt') | Should -BeTrue
        }

        It 'has the checker on the Linux host refuse to vouch for the copy meanwhile' {
            $verify = Invoke-Verify -Name 'cut'
            $verify.ExitCode | Should -Be 3
            ($verify.Output -join "`n") | Should -BeLike '*has not completed: it is under way, or it was cut short*NOT CHECKED*'
            # Given a limit on how old a copy may be, a push that never ended is a failure.
            (Invoke-Verify -Name 'cut' -Option '--max-age', '0').ExitCode | Should -Be 1
        }

        It 'is made good by the next push, which also deals with what the unfinished one left' {
            Use-PushComputer
            # What only the unfinished push put there: one file has since left the source,
            # and the other has other content of the same size, under the same time.
            Remove-Item -LiteralPath (Join-Path -Path $script:CutSource -ChildPath 'fresh.txt')
            Set-LabFileQuietly -Root $script:CutSource -RelativePath 'second.txt' -Content 'SECOND'

            $outcome = Invoke-LabPush -Name 'cut'

            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            $outcome.Deleted | Should -Be 1
            $outcome.Copied | Should -Be 1
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'cut') -ChildPath 'fresh.txt') | Should -BeFalse
            Get-Content -LiteralPath (Join-Path -Path (Get-Destination 'cut') -ChildPath 'second.txt') | Should -BeExactly 'SECOND'
            Test-Path -LiteralPath (Join-Path -Path (Get-StateFolder 'cut') -ChildPath 'attempt.txt') | Should -BeFalse
            (Get-DestinationStatus 'cut')['state'] | Should -Be 'complete'
            Assert-CopyIsVerified -Name 'cut' -Source $script:CutSource
        }

        It 'starts again when a file changes while it runs, and then copies the file as it now is' {
            Use-PushComputer
            $source = New-PushSetup -Name 'moving' -File ([ordered]@{ 'General/minutes.docx' = 'first version'; 'budget.xlsx' = 'budget' })
            $script:MovingFile = Join-Path -Path $source -ChildPath 'General/minutes.docx'
            # The second listing is the look at the source after the files were copied.
            $script:LabBeforeListing = { param($Count) if ($Count -eq 2) { [System.IO.File]::WriteAllText($script:MovingFile, 'second version, saved while the push was running') } }

            $outcome = Invoke-LabPush -Name 'moving'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeTrue -Because $text
            $text | Should -BeLike '*The source changed while the push was running*Files in the source were changing. Starting again, once.*Done.*'
            $script:LabListed | Should -Be 4
            Get-Content -LiteralPath (Join-Path -Path (Get-Destination 'moving') -ChildPath 'General/minutes.docx') | Should -Be 'second version, saved while the push was running'
            Assert-CopyIsVerified -Name 'moving' -Source $source
        }

        It 'starts again when a file disappears between the list and the copying' {
            Use-PushComputer
            $source = New-PushSetup -Name 'vanish' -File ([ordered]@{ 'General/minutes.docx' = 'minutes'; 'General/going.docx' = 'going'; 'budget.xlsx' = 'budget' })
            $script:GoingFile = Join-Path -Path $source -ChildPath 'General/going.docx'
            $script:LabBeforeRequest = { param($Request) if ($Request -eq 'send' -and (Test-Path -LiteralPath $script:GoingFile)) { Remove-Item -LiteralPath $script:GoingFile } }

            $outcome = Invoke-LabPush -Name 'vanish'

            $text = Get-ShownText
            $outcome.Pushed | Should -BeTrue -Because $text
            $text | Should -BeLike '*rsync could not copy everything:*Starting again, once.*Done.*'
            $outcome.FileCount | Should -Be 2
            Assert-CopyIsVerified -Name 'vanish' -Source $source
        }

        It 'gives up when the source will not hold still, and leaves the copy marked as being changed' {
            Use-PushComputer
            $source = New-PushSetup -Name 'restless' -File ([ordered]@{ 'General/minutes.docx' = 'first version'; 'budget.xlsx' = 'budget' })
            $script:RestlessFile = Join-Path -Path $source -ChildPath 'General/minutes.docx'
            $script:LabBeforeListing = { param($Count) if ($Count % 2 -eq 0) { [System.IO.File]::AppendAllText($script:RestlessFile, ' and more') } }

            $outcome = Invoke-LabPush -Name 'restless'

            $outcome.Pushed | Should -BeFalse
            $outcome.Retry | Should -BeTrue
            $outcome.Problem | Should -Be 'The source changed while the push was running.'
            Get-ShownText | Should -BeLike '*Starting again, once.*The source is still changing. Push again when OneDrive has finished syncing*'
            (Get-DestinationStatus 'restless')['state'] | Should -Be 'pushing'
            (Invoke-Verify -Name 'restless').ExitCode | Should -Be 3

            $script:LabBeforeListing = $null
            (Invoke-LabPush -Name 'restless').Pushed | Should -BeTrue -Because (Get-ShownText)
            Assert-CopyIsVerified -Name 'restless' -Source $source
        }
    }

    Context 'The push command' {
        It 'pushes every configuration when none is named, and says how it went' {
            Use-PushComputer
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @()
            $script:OneSource = New-PushSetup -Name 'one' -File ([ordered]@{ 'a.txt' = 'a' })
            $script:TwoSource = New-PushSetup -Name 'two' -File ([ordered]@{ 'b.txt' = 'b'; 'c.txt' = 'c' })

            $code = Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath

            $text = Get-ShownText
            $code | Should -Be 0 -Because $text
            $text | Should -BeLike "*Push 'one':*Done.*Push 'two':*Done.*All 2 configurations are done."
            Assert-CopyIsVerified -Name 'one' -Source $script:OneSource
            Assert-CopyIsVerified -Name 'two' -Source $script:TwoSource
        }

        It 'goes on to the next configuration when one cannot be pushed, and ends with an error code' {
            Use-PushComputer
            Set-LabFile -Root $script:OneSource -RelativePath 'thin.txt' -Content 'only in the cloud'
            Set-LabFile -Root $script:TwoSource -RelativePath 'd.txt' -Content 'd'
            $script:LabThin = @('thin.txt')

            $code = Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath

            $text = Get-ShownText
            $code | Should -Be 1 -Because $text
            $text | Should -BeLike "*Push 'one':*Nothing was changed at the destination.*Push 'two':*Done.*Not done: one."
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'one') -ChildPath 'thin.txt') | Should -BeFalse
            Assert-CopyIsVerified -Name 'two' -Source $script:TwoSource
        }

        It 'pushes the one that is named, with the options given' {
            Use-PushComputer
            Set-LabFile -Root $script:TwoSource -RelativePath 'e.txt' -Content 'e'

            $code = Invoke-PinnedSyncCommand -Command 'push' -Name 'two' -ConfigPath $script:ConfigPath -Preview
            $code | Should -Be 0 -Because (Get-ShownText)
            Get-ShownText | Should -BeLike "Push 'two':*A push now would copy 1 file and delete 0 files.*This was a preview. Nothing was changed."
            Get-ShownText | Should -Not -BeLike "*Push 'one'*"
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'two') -ChildPath 'e.txt') | Should -BeFalse

            $script:Shown.Clear()
            Invoke-PinnedSyncCommand -Command 'push' -Name 'two' -ConfigPath $script:ConfigPath -Thorough | Should -Be 0 -Because (Get-ShownText)
            (Get-DestinationStatus 'two')['checked'] | Should -Be 'content'
        }

        It 'removing a configuration also removes what this computer remembered about its pushes' {
            Use-PushComputer
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
            Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true } }
            Test-Path -LiteralPath (Join-Path -Path (Get-StateFolder 'two') -ChildPath 'record.txt') | Should -BeTrue
            Use-ScriptedConsole -Answer 'y', ''

            Invoke-PinnedSyncCommand -Command 'remove' -Name 'two' -ConfigPath $script:ConfigPath | Should -Be 0 -Because (Get-ShownText)

            Test-Path -LiteralPath (Get-StateFolder 'two') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path -Path (Get-StateFolder 'one') -ChildPath 'record.txt') | Should -BeTrue
            # The copy on the Linux host is not this computer's to remove.
            Test-Path -LiteralPath (Join-Path -Path (Get-Destination 'two') -ChildPath 'b.txt') | Should -BeTrue
        }
    }
}
