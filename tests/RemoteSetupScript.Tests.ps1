# The commands the setup shows for the Linux host, run for real in a scratch home folder
# with a stand-in for rrsync. They change ~/.ssh/authorized_keys, which decides who can
# sign in to an account, so what they must never do is tested here as well as what they
# do. Needs a Linux computer; skipped elsewhere.
#
# The pretend Linux host finds its programs in a folder that holds links to the few the
# commands use and nothing else, so that these tests do not depend on what this computer
# happens to have installed (rrsync, above all).

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:LabProblem = Get-LabProblem

    # The shells a person may paste the commands into. Those that are installed are tried.
    $known = @(
        @{ Shell = 'bash'; Program = 'bash'; Option = @() }
        @{ Shell = 'dash'; Program = 'dash'; Option = @() }
        @{ Shell = 'zsh'; Program = 'zsh'; Option = @() }
        @{ Shell = 'busybox sh'; Program = 'busybox'; Option = @('sh') }
    )
    $script:Shells = @($known | Where-Object { Get-Command -Name $_.Program -CommandType Application -ErrorAction SilentlyContinue })
    $script:HasShellcheck = [bool](Get-Command -Name 'shellcheck' -CommandType Application -ErrorAction SilentlyContinue)

    $script:IsRoot = $false
    if ($script:LabProblem -eq '') {
        $script:IsRoot = ((& id -u) -eq '0')

        # In CI a missing tool is an error, so that it cannot quietly switch a test off.
        $missing = @($known | ForEach-Object { $_.Program } | Where-Object { -not (Get-Command -Name $_ -CommandType Application -ErrorAction SilentlyContinue) })
        if (-not $script:HasShellcheck) { $missing += 'shellcheck' }
        if ($missing.Count -gt 0 -and $env:PINNED_SYNC_REQUIRE_LAB -eq '1') {
            throw "PINNED_SYNC_REQUIRE_LAB is set, but the tests of the commands for the Linux host cannot all run here: not installed: $($missing -join ', ')."
        }
    }
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    # Not real keys: the right shape, with made-up bodies.
    $script:Key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIexamplekeyexamplekeyexamplekeyexamplekeyexa onedrive-pinned-sync:team'
    $script:OtherLines = @(
        '# keys of people'
        'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIsomeoneelsesomeoneelsesomeoneelsesomeoneel someone@example.org'
        ''
        'command="/usr/local/bin/backup",restrict ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQexamplersakey backup'
    )

    function Get-Commands {
        param([string] $RemotePath = 'pinned-sync/team', [string] $Name = 'team', [string] $PublicKey = $script:Key)
        $configuration = New-TestConfiguration -Name $Name -RemotePath $RemotePath
        InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration; PublicKey = $PublicKey } {
            Get-RemoteSetupScript -Configuration $Configuration -PublicKey $PublicKey
        }
    }

    function Invoke-Commands {
        # Pastes the commands into a shell on the pretend Linux host.
        param([string] $Text, [string] $Program = 'sh', [string[]] $Option = @(), [string] $Path = $script:HostPath)
        Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -InputText $Text -Environment @{ HOME = $script:HostHome; PATH = $Path }
    }

    function Get-KeyList {
        $file = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') -ChildPath 'authorized_keys'
        if (-not (Test-Path -LiteralPath $file)) { return @() }
        return @(Get-Content -LiteralPath $file)
    }

    function Set-KeyList {
        # Writes authorized_keys byte for byte: with or without a line break at the end.
        param([string[]] $Line, [switch] $NoFinalLineBreak, [string] $Mode = '600')
        $folder = Join-Path -Path $script:HostHome -ChildPath '.ssh'
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
        $file = Join-Path -Path $folder -ChildPath 'authorized_keys'
        $text = $Line -join "`n"
        if (-not $NoFinalLineBreak) { $text += "`n" }
        [System.IO.File]::WriteAllText($file, $text)
        (Invoke-Lab -FilePath 'chmod' -ArgumentList @($Mode, $file)).ExitCode | Should -Be 0
        return $file
    }
}

Describe 'The commands for the Linux host, run there' -Skip:($script:LabProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')

        # The programs the commands use, and no others.
        $script:PlainTools = Join-Path -Path $script:Lab -ChildPath 'plain-bin'
        New-Item -Path $script:PlainTools -ItemType Directory -Force | Out-Null
        foreach ($tool in 'sh', 'cat', 'cp', 'cut', 'grep', 'mkdir', 'rm', 'touch', 'tr') {
            $found = Get-Command -Name $tool -CommandType Application -ErrorAction Stop | Select-Object -First 1
            (Invoke-Lab -FilePath 'ln' -ArgumentList @('-s', $found.Source, (Join-Path -Path $script:PlainTools -ChildPath $tool))).ExitCode | Should -Be 0
        }

        # A stand-in for rrsync: these tests only need it to exist and to start.
        $script:RrsyncFolder = Join-Path -Path $script:Lab -ChildPath 'host-bin'
        New-Item -Path $script:RrsyncFolder -ItemType Directory -Force | Out-Null
        $script:Rrsync = Join-Path -Path $script:RrsyncFolder -ChildPath 'rrsync'
        [System.IO.File]::WriteAllText($script:Rrsync, "#!$($script:PlainTools)/sh`nexit 0`n")
        (Invoke-Lab -FilePath 'chmod' -ArgumentList @('+x', $script:Rrsync)).ExitCode | Should -Be 0
        $script:HostPath = $script:RrsyncFolder + ':' + $script:PlainTools
        # What the key may run: the script the commands install, with the configuration,
        # its folder, rrsync, and a word made of a stretch of the key.
        $script:Receive = "$($script:HostHome)/.local/share/onedrive-pinned-sync/receive"
        $script:Line = 'command="/bin/sh {0} team {1}/pinned-sync/team {2} pinned-sync-key-examplekeyexamplekey",restrict {3}' -f $script:Receive, $script:HostHome, $script:Rrsync, $script:Key
    }

    BeforeEach {
        # A Linux account that has never been set up for anything.
        Remove-Item -LiteralPath $script:HostHome -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -Path $script:HostHome -ItemType Directory -Force | Out-Null
    }

    It 'prepare an account that has no keys yet' {
        $run = Invoke-Commands -Text (Get-Commands)
        $run.ExitCode | Should -Be 0 -Because ($run.Output -join ' | ')
        $run.Output | Should -Be @("Ready. This key can now only write into $($script:HostHome)/pinned-sync/team")

        Get-KeyList | Should -Be @($script:Line)
        Get-LabFileMode -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') | Should -Be '700'
        Get-LabFileMode -Path (Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') -ChildPath 'authorized_keys') | Should -Be '600'
        $destination = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath 'team'
        Get-LabFileMode -Path $destination | Should -Be '700'
        Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path $destination -ChildPath '.pinned-sync') -ChildPath 'target') | Should -Be 'team'
        # And which form of these commands was run, for a later check to find.
        $expected = InModuleScope OneDrivePinnedSync { [string]$script:HostSetupVersion }
        Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path $destination -ChildPath '.pinned-sync') -ChildPath 'host') | Should -Be $expected
    }

    It 'put the script the key runs where the key cannot write, exactly as this tool holds it' {
        (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
        $expected = InModuleScope OneDrivePinnedSync { Get-ReceiveScriptText }
        [System.IO.File]::ReadAllText($script:Receive) | Should -BeExactly ($expected + "`n")
        Get-LabFileMode -Path $script:Receive | Should -Be '600'
        Get-LabFileMode -Path (Split-Path -Parent $script:Receive) | Should -Be '700'
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:Receive) -Force | ForEach-Object { $_.Name }) | Should -Be @('receive')
    }

    It 'renew that script when they are run again' {
        (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
        [System.IO.File]::WriteAllText($script:Receive, "an earlier form of it`n")
        (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
        [System.IO.File]::ReadAllText($script:Receive) | Should -BeLike '# onedrive-pinned-sync: what a push key may run on this Linux host.*'
    }

    It 'leave nothing behind beside the list of keys' {
        Invoke-Commands -Text (Get-Commands) | Out-Null
        @(Get-ChildItem -LiteralPath (Join-Path -Path $script:HostHome -ChildPath '.ssh') -Force | ForEach-Object { $_.Name }) | Should -Be @('authorized_keys')
    }

    It 'keep every other line of the list exactly as it was, and its permissions' {
        $file = Set-KeyList -Line $script:OtherLines -Mode '644'
        $run = Invoke-Commands -Text (Get-Commands)
        $run.ExitCode | Should -Be 0 -Because ($run.Output -join ' | ')
        Get-KeyList | Should -Be ($script:OtherLines + $script:Line)
        Get-LabFileMode -Path $file | Should -Be '644'
    }

    It 'keep a last line that had no line break after it' {
        Set-KeyList -Line $script:OtherLines -NoFinalLineBreak | Out-Null
        Invoke-Commands -Text (Get-Commands) | Out-Null
        Get-KeyList | Should -Be ($script:OtherLines + $script:Line)
    }

    It 'add the key once, however often they are run' {
        Set-KeyList -Line $script:OtherLines | Out-Null
        foreach ($round in 1..3) {
            (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
        }
        Get-KeyList | Should -Be ($script:OtherLines + $script:Line)
    }

    It 'replace an earlier line for the same key, so that a changed destination folder takes effect' {
        $earlier = 'command="/usr/bin/rrsync -wo /srv/old-place",restrict ' + $script:Key
        Set-KeyList -Line ($script:OtherLines[0], $earlier, $script:OtherLines[1]) | Out-Null
        (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
        Get-KeyList | Should -Be @($script:OtherLines[0], $script:OtherLines[1], $script:Line)
    }

    It 'replace a line that let the same key in without any limit' {
        Set-KeyList -Line @($script:Key) | Out-Null
        (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
        Get-KeyList | Should -Be @($script:Line)
    }

    It 'keep the keys of other configurations' {
        $notes = $script:Key.Replace('examplekeyexamplekey', 'anotherkeyanotherkey').Replace(':team', ':notes')
        (Invoke-Commands -Text (Get-Commands -Name 'notes' -RemotePath 'pinned-sync/notes' -PublicKey $notes)).ExitCode | Should -Be 0
        (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
        $list = @(Get-KeyList)
        $list.Count | Should -Be 2
        $list[0] | Should -BeLike '*/receive notes */pinned-sync/notes * pinned-sync-key-anotherkeyanotherkey",restrict * onedrive-pinned-sync:notes'
        $list[1] | Should -Be $script:Line
    }

    It 'use a full path for the destination folder as it is' {
        $destination = Join-Path -Path $script:Lab -ChildPath 'srv-copies'
        $run = Invoke-Commands -Text (Get-Commands -RemotePath $destination)
        $run.ExitCode | Should -Be 0 -Because ($run.Output -join ' | ')
        Get-KeyList | Should -Be @('command="/bin/sh {0} team {1} {2} pinned-sync-key-examplekeyexamplekey",restrict {3}' -f $script:Receive, $destination, $script:Rrsync, $script:Key)
        Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $destination -ChildPath '.pinned-sync') -ChildPath 'target') | Should -BeTrue
    }

    It 'pass shellcheck' -Skip:(-not $script:HasShellcheck) {
        # What is between the first line (sh -c and a quote) and the last (the quote).
        $lines = @((Get-Commands).TrimEnd("`n") -split "`n")
        $lines[0] | Should -Be "sh -c '"
        $lines[-1] | Should -Be "'"
        $file = Join-Path -Path $script:Lab -ChildPath 'commands.sh'
        [System.IO.File]::WriteAllText($file, "#!/bin/sh`n" + (($lines[1..($lines.Count - 2)]) -join "`n") + "`n")

        $run = Invoke-Lab -FilePath 'shellcheck' -ArgumentList @('--shell=sh', $file)
        $run.ExitCode | Should -Be 0 -Because ($run.Output -join "`n")
    }

    It 'can be pasted into <Shell>' -ForEach $script:Shells {
        Set-KeyList -Line $script:OtherLines | Out-Null
        $run = Invoke-Commands -Text (Get-Commands) -Program $Program -Option $Option
        $run.ExitCode | Should -Be 0 -Because ($run.Output -join ' | ')
        Get-KeyList | Should -Be ($script:OtherLines + $script:Line)

        # And a second time, now that the folder is marked; then with a file in the way.
        (Invoke-Commands -Text (Get-Commands) -Program $Program -Option $Option).ExitCode | Should -Be 0
        $other = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath 'other'
        New-Item -Path $other -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path -Path $other -ChildPath 'notes.txt'), 'x')
        $refused = Invoke-Commands -Text (Get-Commands -RemotePath 'pinned-sync/other') -Program $Program -Option $Option
        $refused.ExitCode | Should -Be 1
        ($refused.Output -join ' ') | Should -BeLike '*already has files in it*'
    }

    Context 'when the destination folder is not free' {
        BeforeEach {
            $script:Destination = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath 'team'
            New-Item -Path $script:Destination -ItemType Directory -Force | Out-Null
            $script:Marker = Join-Path -Path (Join-Path -Path $script:Destination -ChildPath '.pinned-sync') -ChildPath 'target'
            Set-KeyList -Line $script:OtherLines | Out-Null
        }

        It 'take a folder that exists and is empty' {
            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 0 -Because ($run.Output -join ' | ')
            Get-Content -LiteralPath $script:Marker | Should -Be 'team'
        }

        It 'refuse a folder that already holds files, which the first push would delete' {
            Set-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'thesis.docx') -Value 'years of work'
            $before = Get-LabSnapshot -Path $script:HostHome

            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike "*$($script:Destination) already has files in it*pinned-sync edit team*"
            ($run.Output -join ' ') | Should -Not -BeLikeExactly '*Ready. This key*'
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
            Get-KeyList | Should -Be $script:OtherLines
        }

        It 'refuse a folder that holds nothing but <Case>' -ForEach @(
            @{ Case = 'a hidden file'; Entry = '.profile'; Kind = 'file' }
            @{ Case = 'an empty folder'; Entry = 'old'; Kind = 'folder' }
            @{ Case = 'a file called *'; Entry = '*'; Kind = 'file' }
            @{ Case = 'a link that leads nowhere'; Entry = 'gone'; Kind = 'link' }
        ) {
            $entry = Join-Path -Path $script:Destination -ChildPath $Entry
            switch ($Kind) {
                'file' { [System.IO.File]::WriteAllText($entry, 'x') }
                'folder' { New-Item -Path $entry -ItemType Directory | Out-Null }
                'link' { (Invoke-Lab -FilePath 'ln' -ArgumentList @('-s', '/nonexistent/place', $entry)).ExitCode | Should -Be 0 }
            }
            $before = Get-LabSnapshot -Path $script:HostHome
            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike '*already has files in it*'
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
        }

        It 'take a folder in which an earlier run got no further than the marker folder' {
            New-Item -Path (Split-Path -Parent $script:Marker) -ItemType Directory -Force | Out-Null
            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 0 -Because ($run.Output -join ' | ')
            Get-Content -LiteralPath $script:Marker | Should -Be 'team'
        }

        It 'take, again, the folder that holds the copy of this configuration' {
            (Invoke-Commands -Text (Get-Commands)).ExitCode | Should -Be 0
            Set-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'minutes.docx') -Value 'copied earlier'

            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 0 -Because ($run.Output -join ' | ')
            Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'minutes.docx') | Should -Be 'copied earlier'
            Get-KeyList | Should -Be ($script:OtherLines + $script:Line)
        }

        It 'refuse a folder that was prepared for another configuration, and say which' {
            New-Item -Path (Split-Path -Parent $script:Marker) -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath $script:Marker -Value 'notes'
            $before = Get-LabSnapshot -Path $script:HostHome

            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike "*$($script:Destination) is already the destination of another configuration (notes)*"
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
            Get-KeyList | Should -Be $script:OtherLines
        }

        It 'show only plain characters of a marker that someone else wrote' {
            New-Item -Path (Split-Path -Parent $script:Marker) -ItemType Directory -Force | Out-Null
            # Text with an escape sequence for a terminal, and with shell text.
            [System.IO.File]::WriteAllText($script:Marker, 'no' + [char]27 + "[31mtes; rm -rf`n")
            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike '*another configuration (no31mtesrm-rf)*'
        }

        It 'refuse the settings folder <Folder> of the home folder, given as a full path' -ForEach @(
            @{ Folder = '.ssh' }
            @{ Folder = '.config/copies' }
        ) {
            $before = Get-LabSnapshot -Path $script:HostHome
            $run = Invoke-Commands -Text (Get-Commands -RemotePath "$($script:HostHome)/$Folder")
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike '*is inside a settings folder of your home folder*'
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
        }
    }

    Context 'when something is not as it should be' {
        It 'change nothing when rrsync is not installed' {
            Set-KeyList -Line $script:OtherLines | Out-Null
            $before = Get-LabSnapshot -Path $script:HostHome
            $run = Invoke-Commands -Text (Get-Commands) -Path $script:PlainTools
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike '*rrsync was not found*'
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
        }

        It 'change nothing when rrsync is there but does not start' {
            $broken = Join-Path -Path $script:Lab -ChildPath 'broken-bin'
            New-Item -Path $broken -ItemType Directory -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path -Path $broken -ChildPath 'rrsync'), "#!/nonexistent/python3`n")
            (Invoke-Lab -FilePath 'chmod' -ArgumentList @('+x', (Join-Path -Path $broken -ChildPath 'rrsync'))).ExitCode | Should -Be 0
            Set-KeyList -Line $script:OtherLines | Out-Null
            $before = Get-LabSnapshot -Path $script:HostHome

            $run = Invoke-Commands -Text (Get-Commands) -Path ($broken + ':' + $script:PlainTools)
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike '*does not start*'
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
        }

        It 'refuse the home folder itself, or a folder that holds it, as the destination' {
            Set-KeyList -Line $script:OtherLines | Out-Null
            $before = Get-LabSnapshot -Path $script:HostHome
            foreach ($destination in $script:HostHome, (Split-Path -Parent $script:HostHome)) {
                $run = Invoke-Commands -Text (Get-Commands -RemotePath $destination)
                $run.ExitCode | Should -Be 1 -Because "the destination was $destination"
                ($run.Output -join ' ') | Should -BeLike '*is your home folder, or contains it*'
            }
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
        }

        It 'leave the list of keys as it was when it cannot be read' -Skip:$script:IsRoot {
            $file = Set-KeyList -Line $script:OtherLines -Mode '000'
            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Not -Be 0
            ($run.Output -join ' ') | Should -Not -BeLikeExactly '*Ready. This key*'
            (Invoke-Lab -FilePath 'chmod' -ArgumentList @('600', $file)).ExitCode | Should -Be 0
            Get-KeyList | Should -Be $script:OtherLines
        }

        It 'leave the list of keys as it was when it cannot be written, and say where the copy is' -Skip:$script:IsRoot {
            $file = Set-KeyList -Line $script:OtherLines -Mode '400'
            $run = Invoke-Commands -Text (Get-Commands)
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike "*Could not write $file. A copy of it as it was is in $file.pinned-sync-old*"
            ($run.Output -join ' ') | Should -Not -BeLikeExactly '*Ready. This key*'
            Get-KeyList | Should -Be $script:OtherLines
            Get-Content -LiteralPath "$file.pinned-sync-old" | Should -Be $script:OtherLines
            Test-Path -LiteralPath "$file.pinned-sync-new" | Should -BeFalse
        }

        It 'refuse rrsync in a place whose path has a space in it' {
            $odd = Join-Path -Path $script:Lab -ChildPath 'odd bin'
            New-Item -Path $odd -ItemType Directory -Force | Out-Null
            Copy-Item -LiteralPath $script:Rrsync -Destination (Join-Path -Path $odd -ChildPath 'rrsync')
            (Invoke-Lab -FilePath 'chmod' -ArgumentList @('+x', (Join-Path -Path $odd -ChildPath 'rrsync'))).ExitCode | Should -Be 0
            Set-KeyList -Line $script:OtherLines | Out-Null
            $before = Get-LabSnapshot -Path $script:HostHome

            $run = Invoke-Commands -Text (Get-Commands) -Path ($odd + ':' + $script:PlainTools)
            $run.ExitCode | Should -Be 1
            ($run.Output -join ' ') | Should -BeLike '*odd bin/rrsync has characters this setup cannot handle*'
            Get-LabSnapshot -Path $script:HostHome | Should -Be $before
        }
    }
}
