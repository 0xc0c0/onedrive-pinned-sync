# What this computer remembers about its pushes, and the working files of a push.

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    function New-Entry {
        param([string] $Path, [string] $Hash = ('a' * 64), [long] $Size = 10, [long] $Ticks = 1000)
        [pscustomobject]@{ Path = $Path; Size = $Size; Ticks = $Ticks; Hash = $Hash }
    }
}

Describe 'Where the record of pushes is kept' {
    It 'is the folder that was asked for, when one was' {
        $asked = Join-Path -Path $TestDrive -ChildPath 'my-state'
        InModuleScope OneDrivePinnedSync -Parameters @{ Asked = $asked } {
            Get-PinnedSyncStateRoot -ConfigPath 'ignored.json' -StatePath $Asked
        } | Should -Be $asked
    }

    It 'is the folder "state" beside a settings file of your own' {
        $settings = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'mine') -ChildPath 'config.json'
        InModuleScope OneDrivePinnedSync -Parameters @{ Settings = $settings } {
            Get-PinnedSyncStateRoot -ConfigPath $Settings
        } | Should -Be (Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'mine') -ChildPath 'state')
    }

    It 'is the same place with no settings file named as with the usual one named' {
        $results = InModuleScope OneDrivePinnedSync {
            @((Get-PinnedSyncStateRoot), (Get-PinnedSyncStateRoot -ConfigPath (Get-PinnedSyncDefaultConfigPath)))
        }
        $results[1] | Should -Be $results[0]
        $results[0] | Should -BeLike '*onedrive-pinned-sync*'
    }

    It 'is not the roaming folder the settings are in, on Windows' {
        $saved = @{ Local = $env:LOCALAPPDATA; Roaming = $env:APPDATA }
        try {
            $env:LOCALAPPDATA = Join-Path -Path $TestDrive -ChildPath 'Local'
            $env:APPDATA = Join-Path -Path $TestDrive -ChildPath 'Roaming'
            InModuleScope OneDrivePinnedSync { Get-PinnedSyncStateRoot } |
                Should -Be (Join-Path -Path (Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'Local') -ChildPath 'onedrive-pinned-sync') -ChildPath 'state')
        }
        finally {
            $env:LOCALAPPDATA = $saved.Local
            $env:APPDATA = $saved.Roaming
        }
    }

    It 'has one folder for each configuration, and refuses a name that is not one' {
        InModuleScope OneDrivePinnedSync { Get-PushStateFolder -StateRoot 'root' -Name 'team' } | Should -Be (Join-Path -Path 'root' -ChildPath 'team')
        { InModuleScope OneDrivePinnedSync { Get-PushStateFolder -StateRoot 'root' -Name '../elsewhere' } } | Should -Throw
    }
}

Describe 'The destination a record belongs to' {
    It 'is named by account, host, port and folder' {
        $configuration = New-TestConfiguration -RemoteHost 'Linux-Host.example.org' -RemotePort 2222 -RemoteUser 'you' -RemotePath 'pinned-sync/team'
        InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration } { Get-DestinationIdentity -Configuration $Configuration } |
            Should -BeExactly 'you@linux-host.example.org:2222:pinned-sync/team'
    }

    It 'differs when <Property> differs' -ForEach @(
        @{ Property = 'RemoteHost'; Value = 'other.example.org' }
        @{ Property = 'RemotePort'; Value = 2200 }
        @{ Property = 'RemoteUser'; Value = 'someone' }
        @{ Property = 'RemotePath'; Value = 'pinned-sync/other' }
    ) {
        $one = New-TestConfiguration
        $two = New-TestConfiguration
        $two.$Property = $Value
        $names = InModuleScope OneDrivePinnedSync -Parameters @{ One = $one; Two = $two } {
            @((Get-DestinationIdentity -Configuration $One), (Get-DestinationIdentity -Configuration $Two))
        }
        $names[0] | Should -Not -Be $names[1]
    }
}

Describe 'The record of the last push' {
    BeforeEach {
        $script:RecordPath = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath ([System.Guid]::NewGuid().ToString('N'))) -ChildPath 'record.txt'
    }

    It 'is read back as it was written' {
        $entries = @(
            New-Entry 'General/minutes.docx' ('1' * 64) 2048 638712345678901234
            New-Entry ' lead and trail .txt' ('2' * 64) 0 1
            New-Entry ('r' + [char]0xE9 + 'sum' + [char]0xE9 + '.txt') ('3' * 64) 5 2
        )
        $record = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath; Entry = $entries } {
            Save-PushRecord -Path $Path -Destination 'you@linux-host.example.org:22:pinned-sync/team' -Finished '2027-01-01T18:03:10Z' -Entry $Entry
            Read-PushRecord -Path $Path
        }
        $record.Damaged | Should -BeFalse
        $record.Destination | Should -Be 'you@linux-host.example.org:22:pinned-sync/team'
        $record.Finished | Should -Be '2027-01-01T18:03:10Z'
        @($record.Entries).Count | Should -Be 3
        for ($index = 0; $index -lt 3; $index++) {
            $record.Entries[$index].Path | Should -BeExactly $entries[$index].Path
            $record.Entries[$index].Hash | Should -Be $entries[$index].Hash
            $record.Entries[$index].Size | Should -Be $entries[$index].Size
            $record.Entries[$index].Ticks | Should -Be $entries[$index].Ticks
        }
    }

    It 'is written as UTF-8 without a byte order mark, with Unix line ends' {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath; Entry = @(New-Entry 'a.txt') } {
            Save-PushRecord -Path $Path -Destination 'd' -Finished 'f' -Entry $Entry
        }
        $bytes = [System.IO.File]::ReadAllBytes($script:RecordPath)
        $bytes[0] | Should -Be ([byte][char]'o')
        @($bytes | Where-Object { $_ -eq 13 }).Count | Should -Be 0
    }

    It 'can hold no files' {
        $record = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath } {
            Save-PushRecord -Path $Path -Destination 'd' -Finished 'f' -Entry @()
            Read-PushRecord -Path $Path
        }
        $record.Damaged | Should -BeFalse
        @($record.Entries).Count | Should -Be 0
    }

    It 'is nothing when there is no file' {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath } { Read-PushRecord -Path $Path } | Should -BeNullOrEmpty
    }

    It 'counts as damaged when <Case>' -ForEach @(
        @{ Case = 'it is empty'; Text = '' }
        @{ Case = 'it is something else'; Text = "{ `"version`": 1 }`n`n`n`n`n" }
        @{ Case = 'it is of a later layout'; Text = "onedrive-pinned-sync push record`t2`ndestination`td`nfinished`tf`nfiles`t0`n`n" }
        @{ Case = 'a line of the header is missing'; Text = "onedrive-pinned-sync push record`t1`ndestination`td`nfiles`t0`n`n`n" }
        @{ Case = 'it was cut short'; Text = "onedrive-pinned-sync push record`t1`ndestination`td`nfinished`tf`nfiles`t2`n`n$('a' * 64)`t1`t1`ta.txt`n" }
        @{ Case = 'a checksum is not one'; Text = "onedrive-pinned-sync push record`t1`ndestination`td`nfinished`tf`nfiles`t1`n`nnot-a-checksum`t1`t1`ta.txt`n" }
        @{ Case = 'a size is not a number'; Text = "onedrive-pinned-sync push record`t1`ndestination`td`nfinished`tf`nfiles`t1`n`n$('a' * 64)`tbig`t1`ta.txt`n" }
        @{ Case = 'an entry has no path'; Text = "onedrive-pinned-sync push record`t1`ndestination`td`nfinished`tf`nfiles`t1`n`n$('a' * 64)`t1`t1`t`n" }
    ) {
        New-Item -Path (Split-Path -Parent $script:RecordPath) -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllText($script:RecordPath, $Text)
        $record = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath } { Read-PushRecord -Path $Path }
        $record.Damaged | Should -BeTrue
        @($record.Entries).Count | Should -Be 0
    }

    It 'replaces the record in one step, leaving no half-written file behind' {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath; Entry = @(New-Entry 'a.txt') } {
            Save-PushRecord -Path $Path -Destination 'd' -Finished 'first' -Entry $Entry
            Save-PushRecord -Path $Path -Destination 'd' -Finished 'second' -Entry $Entry
        }
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:RecordPath) | ForEach-Object { $_.Name }) | Should -Be @('record.txt')
        (InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:RecordPath } { Read-PushRecord -Path $Path }).Finished | Should -Be 'second'
    }
}

Describe 'The note of a push that has not completed' {
    BeforeEach {
        $script:AttemptPath = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath ([System.Guid]::NewGuid().ToString('N'))) -ChildPath 'attempt.txt'
    }

    It 'gives back each path with the size and checksum of what was to be sent' {
        $entries = @((New-Entry 'General/a.txt' ('1' * 64) 12), (New-Entry ' lead.txt' ('2' * 64) 0), (New-Entry '#top.txt' ('3' * 64) 5000000000))
        $note = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:AttemptPath; Entry = $entries } {
            Save-PushAttempt -Path $Path -Destination 'you@host:22:folder' -Entry $Entry
            Read-PushAttempt -Path $Path -Destination 'you@host:22:folder'
        }
        $note.Damaged | Should -BeFalse
        @($note.Entries | ForEach-Object { $_.Path }) | Should -BeExactly @('General/a.txt', ' lead.txt', '#top.txt')
        @($note.Entries | ForEach-Object { $_.Hash }) | Should -Be @(('1' * 64), ('2' * 64), ('3' * 64))
        @($note.Entries | ForEach-Object { $_.Size }) | Should -Be @(12, 0, 5000000000)
    }

    It 'keeps every version of a path, and each only once' {
        $entries = @((New-Entry 'a.txt' ('1' * 64) 10), (New-Entry 'a.txt' ('2' * 64) 10), (New-Entry 'a.txt' ('1' * 64) 10))
        $note = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:AttemptPath; Entry = $entries } {
            Save-PushAttempt -Path $Path -Destination 'd' -Entry $Entry
            Read-PushAttempt -Path $Path -Destination 'd'
        }
        @($note.Entries | ForEach-Object { $_.Hash }) | Should -Be @(('1' * 64), ('2' * 64))
    }

    It 'says nothing about another destination' {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:AttemptPath; Entry = @(New-Entry 'a.txt') } {
            Save-PushAttempt -Path $Path -Destination 'you@host:22:folder' -Entry $Entry
            Read-PushAttempt -Path $Path -Destination 'you@host:22:another'
        } | Should -BeNullOrEmpty
    }

    It 'is nothing when there is no file' {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:AttemptPath } { Read-PushAttempt -Path $Path -Destination 'd' } | Should -BeNullOrEmpty
    }

    It 'counts as damaged when <Case>' -ForEach @(
        @{ Case = 'it is something else'; Text = "something else`na.txt`nb.txt`nc.txt`n" }
        @{ Case = 'it is empty'; Text = '' }
        @{ Case = 'a line is not a checksum, a size and a path'; Text = "onedrive-pinned-sync push attempt`t1`ndestination`td`n`njust-a-path.txt`n" }
        @{ Case = 'a size is not a number'; Text = "onedrive-pinned-sync push attempt`t1`ndestination`td`n`n$('a' * 64)`tbig`ta.txt`n" }
    ) {
        New-Item -Path (Split-Path -Parent $script:AttemptPath) -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllText($script:AttemptPath, $Text)
        $note = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:AttemptPath } { Read-PushAttempt -Path $Path -Destination 'd' }
        $note.Damaged | Should -BeTrue
        @($note.Entries).Count | Should -Be 0
    }
}

Describe 'The record of a push that goes into the copy' {
    It 'is name=value lines, in the order given' {
        $text = InModuleScope OneDrivePinnedSync {
            ConvertTo-StatusText -Value ([ordered]@{ state = 'complete'; configuration = 'team'; files = 12; bytes = [long]5000000000 })
        }
        $text | Should -Be "state=complete`nconfiguration=team`nfiles=12`nbytes=5000000000`n"
    }

    It 'cannot be made to hold a second line in a value' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-StatusText -Value ([ordered]@{ note = "one`nstate=complete" }) }
        $text | Should -Be "note=one state=complete`n"
    }

    It 'writes a point in time the same way on every computer' {
        $stamp = InModuleScope OneDrivePinnedSync { Get-UtcStamp -Time ([System.DateTime]::new(2027, 1, 2, 3, 4, 5, [System.DateTimeKind]::Utc)) }
        $stamp | Should -BeExactly '2027-01-02T03:04:05Z'
        InModuleScope OneDrivePinnedSync { Get-UtcStamp } | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'
    }
}

Describe 'The working files of a push' {
    It 'are written as UTF-8 without a byte order mark, exactly as given, NUL characters included' {
        $path = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'deep') -ChildPath 'files.list'
        $text = "./a.txt`0./r" + [char]0xE9 + ".txt`0"
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $path; Text = $text } { Write-TextFile -Path $Path -Text $Text }
        $bytes = [System.IO.File]::ReadAllBytes($path)
        ($bytes | ForEach-Object { $_.ToString('x2') }) -join ' ' | Should -Be '2e 2f 61 2e 74 78 74 00 2e 2f 72 c3 a9 2e 74 78 74 00'
    }

    It 'replace the file that was there, and leave nothing else behind' {
        $path = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'replaced') -ChildPath 'files.list'
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $path } {
            Write-TextFile -Path $Path -Text 'the first, which is the longer of the two'
            Write-TextFile -Path $Path -Text 'the second'
        }
        [System.IO.File]::ReadAllText($path) | Should -BeExactly 'the second'
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $path) -Force | ForEach-Object { $_.Name }) | Should -Be @('files.list')
    }

    It 'stop with an error when a file cannot be written: <Case>' -ForEach @(
        @{ Case = 'there is a file where its folder would be'; Kind = 'file'; Leaf = 'in-the-way/files.list' }
        @{ Case = 'there is a folder where it would be'; Kind = 'folder'; Leaf = 'in-the-way' }
    ) {
        # A push must never go on with what an earlier one left in a working file.
        $root = Join-Path -Path $TestDrive -ChildPath ([System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $root -ItemType Directory -Force | Out-Null
        $blocker = Join-Path -Path $root -ChildPath 'in-the-way'
        if ($Kind -eq 'file') { Set-Content -LiteralPath $blocker -Value 'not a folder' }
        else { New-Item -Path $blocker -ItemType Directory | Out-Null }
        $path = Join-Path -Path $root -ChildPath $Leaf

        { InModuleScope OneDrivePinnedSync -Parameters @{ Path = $path } { Write-TextFile -Path $Path -Text 'new' } } | Should -Throw
        # And nothing half-written is left lying about.
        @(Get-ChildItem -LiteralPath $root -Recurse -Force | ForEach-Object { $_.Name }) | Should -Be @('in-the-way')
    }

    It 'stop with an error when the working files of the last push cannot be removed' {
        $state = Join-Path -Path $TestDrive -ChildPath 'state-stuck'
        $stale = Join-Path -Path (Join-Path -Path $state -ChildPath 'run') -ChildPath 'gone.rules'
        New-Item -Path (Split-Path -Parent $stale) -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath $stale -Value 'from the push before'
        # As when another program has the folder open on Windows.
        Mock -ModuleName OneDrivePinnedSync -CommandName Remove-Item -MockWith { }

        { InModuleScope OneDrivePinnedSync -Parameters @{ State = $state } { Initialize-PushRunFolder -StateFolder $State } } |
            Should -Throw '*The working files of the last push could not be removed*'
        Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Remove-Item -Times 3 -Exactly
    }

    It 'start from an empty folder with the layout rsync is pointed at' {
        $state = Join-Path -Path $TestDrive -ChildPath 'state-team'
        $stale = Join-Path -Path (Join-Path -Path $state -ChildPath 'run') -ChildPath 'left-over.list'
        New-Item -Path (Split-Path -Parent $stale) -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath $stale -Value 'from the push before'

        $run = InModuleScope OneDrivePinnedSync -Parameters @{ State = $state } { Initialize-PushRunFolder -StateFolder $State }

        $run | Should -Be (Join-Path -Path $state -ChildPath 'run')
        Test-Path -LiteralPath $stale | Should -BeFalse
        foreach ($part in 'check', 'begin', 'finish') {
            Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $run -ChildPath $part) -ChildPath '.pinned-sync') -PathType Container | Should -BeTrue
        }
        $temporary = Join-Path -Path (Join-Path -Path (Join-Path -Path $run -ChildPath 'begin') -ChildPath '.pinned-sync') -ChildPath 'tmp'
        Test-Path -LiteralPath $temporary -PathType Container | Should -BeTrue
        @(Get-ChildItem -LiteralPath $temporary -Force).Count | Should -Be 0
        InModuleScope OneDrivePinnedSync -Parameters @{ Run = $run } { Get-RunFilePath $Run 'finish' 'status' } |
            Should -Be (Join-Path -Path (Join-Path -Path (Join-Path -Path $run -ChildPath 'finish') -ChildPath '.pinned-sync') -ChildPath 'status')
    }
}

Describe 'One push at a time' {
    It 'lets the first in, turns the second away, and lets the next in when the first is over' {
        $state = Join-Path -Path $TestDrive -ChildPath 'state-locked'
        $first = InModuleScope OneDrivePinnedSync -Parameters @{ State = $state } { Enter-PushLock -StateFolder $State }
        try {
            $first | Should -Not -BeNullOrEmpty
            InModuleScope OneDrivePinnedSync -Parameters @{ State = $state } { Enter-PushLock -StateFolder $State } | Should -BeNullOrEmpty
        }
        finally {
            $first.Dispose()
        }
        $next = InModuleScope OneDrivePinnedSync -Parameters @{ State = $state } { Enter-PushLock -StateFolder $State }
        $next | Should -Not -BeNullOrEmpty
        $next.Dispose()
    }
}

Describe 'Forgetting a configuration' {
    It 'removes its folder and no other' {
        $root = Join-Path -Path $TestDrive -ChildPath 'state-root'
        foreach ($name in 'team', 'other') {
            New-Item -Path (Join-Path -Path (Join-Path -Path $root -ChildPath $name) -ChildPath 'run') -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path -Path (Join-Path -Path $root -ChildPath $name) -ChildPath 'record.txt') -Value 'x'
        }
        InModuleScope OneDrivePinnedSync -Parameters @{ Root = $root } { Remove-PushState -StateRoot $Root -Name 'team' }
        Test-Path -LiteralPath (Join-Path -Path $root -ChildPath 'team') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $root -ChildPath 'other') -ChildPath 'record.txt') | Should -BeTrue
    }

    It 'does nothing when there is nothing to forget' {
        { InModuleScope OneDrivePinnedSync -Parameters @{ Root = (Join-Path -Path $TestDrive -ChildPath 'no-such-root') } { Remove-PushState -StateRoot $Root -Name 'team' } } | Should -Not -Throw
    }
}

Describe 'Numbers for people' {
    It 'writes <Bytes> bytes as <Expected>' -ForEach @(
        @{ Bytes = 0; Expected = '0 bytes' }
        @{ Bytes = 1023; Expected = '1023 bytes' }
        @{ Bytes = 1024; Expected = '1.0 KB' }
        @{ Bytes = 1536; Expected = '1.5 KB' }
        @{ Bytes = 567890123; Expected = '541.6 MB' }
        @{ Bytes = 5000000000; Expected = '4.7 GB' }
        @{ Bytes = 5000000000000000; Expected = '4547.5 TB' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Bytes = $Bytes } { Format-ByteCount -Bytes $Bytes } | Should -BeExactly $Expected
    }

    It 'writes the size with a point where the computer would use a comma' {
        $before = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('de-DE')
            InModuleScope OneDrivePinnedSync { Format-ByteCount -Bytes 1536 } | Should -BeExactly '1.5 KB'
        }
        finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $before
        }
    }

    It 'says 1 file and 2 files' {
        InModuleScope OneDrivePinnedSync { Format-Count 1 } | Should -Be '1 file'
        InModuleScope OneDrivePinnedSync { Format-Count 2 } | Should -Be '2 files'
        InModuleScope OneDrivePinnedSync { Format-Count 0 } | Should -Be '0 files'
        InModuleScope OneDrivePinnedSync { Format-Count 1 'thing' } | Should -Be '1 thing'
        InModuleScope OneDrivePinnedSync { Format-Count 3 'entry' 'entries' } | Should -Be '3 entries'
    }
}
