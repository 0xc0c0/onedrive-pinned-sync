# The whole setup, for real, on a Linux computer: the helper script that normally runs
# inside WSL is run here with sh, and a throwaway SSH server on localhost, running as the
# current account and reading its keys from a scratch folder, stands in for the Linux
# host. Only two things are pretended: that this computer is Windows with OneDrive, and
# wsl.exe itself (what would be run inside the Linux distribution is run directly).
#
# Nothing outside the test folder is touched: both "home folders" are scratch folders.
# It needs sshd, ssh, ssh-keygen, ssh-keyscan, rsync and rrsync, and is skipped elsewhere.
#
# The server is left to count refused and unfinished connections as it does out of the
# box (OpenSSH 9.8 and later turn a computer away for a while after too many). A change
# that makes the setup or the check connect more than it must will show up here.

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:LabProblem = Get-LabProblem -WithServer
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    function Use-LabComputer {
        # Everything a test in this file pretends. Call it at the start of each test.
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OsBuild -MockWith { 22631 }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-PowerShellInfo -MockWith { [pscustomobject]@{ Major = 5; Minor = 1; LanguageMode = 'FullLanguage' } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-ExecutionPolicyList -MockWith { @{ Process = 'Bypass' } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveInstalled -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveRunning -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OneDriveSyncEngineEntry -MockWith {
            [pscustomobject]@{ MountPoint = $script:Library; LibraryType = 'teamsite'; UrlNamespace = '' }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
            [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'minutes.docx'; Attributes = 525344; Message = '' }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $false }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Set-ClipboardText -MockWith {
            $script:Clipboard = $Text
            return $true
        }
        Use-LabWsl
    }

    # What the person does when shown the commands for the Linux host: pastes them into a
    # shell there, then presses Enter back in the setup.
    $script:RunOnLinuxHost = {
        $script:HostRun = Invoke-Lab -FilePath 'sh' -ArgumentList @('-s') -InputText $script:Clipboard -Environment @{ HOME = $script:HostHome }
        ''
    }

    function Get-AuthorizedKey {
        $path = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') -ChildPath 'authorized_keys'
        if (-not (Test-Path -LiteralPath $path)) { return @() }
        return @(Get-Content -LiteralPath $path | Where-Object { $_.Trim() -ne '' })
    }

    function Get-LabCheck {
        param([string] $Id)
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        return @($result | Where-Object { $_.Id -eq $Id })[0]
    }

    function Invoke-WithKey {
        # Runs ssh or rsync the way the push will: with the configuration's own key and
        # the host identity accepted during setup, and nothing else.
        param([string] $Program, [string[]] $ArgumentList)
        $options = @('-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes', '-o', "IdentityFile=$($script:KeyFolder)/id_ed25519",
            '-o', "UserKnownHostsFile=$($script:KeyFolder)/known_hosts", '-o', 'GlobalKnownHostsFile=/dev/null', '-o', 'StrictHostKeyChecking=yes',
            '-o', 'ConnectTimeout=15', '-p', [string]$script:Port, '-l', $script:Account)
        if ($Program -eq 'ssh') {
            return Invoke-Lab -FilePath 'ssh' -ArgumentList (@('-n') + $options + $ArgumentList)
        }
        return Invoke-Lab -FilePath 'rsync' -ArgumentList (@('-e', ('ssh ' + ($options -join ' '))) + $ArgumentList)
    }
}

Describe 'Setting up a configuration from start to finish' -Skip:($script:LabProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        $script:ConfigPath = Join-Path -Path $script:Lab -ChildPath 'config.json'
        $script:KeyFolder = Join-Path -Path $script:StateRoot -ChildPath 'general'
        $script:Destination = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath 'general'
        $script:Library = Join-Path -Path (Join-Path -Path $script:Lab -ChildPath 'Contoso') -ChildPath 'Team Site - Documents'
        $script:General = Join-Path -Path $script:Library -ChildPath 'General'
        foreach ($folder in $script:General, (Join-Path -Path $script:Library -ChildPath 'Projects')) {
            New-Item -Path $folder -ItemType Directory -Force | Out-Null
        }
        Set-Content -LiteralPath (Join-Path -Path $script:General -ChildPath 'minutes.docx') -Value 'minutes of the meeting'
        Start-LabServer
    }

    AfterAll {
        Stop-LabServer
    }

    It 'add: asks what to copy and where to, saves it, sets up SSH, and ends with a sign-in that works' {
        Use-LabComputer
        Use-ScriptedConsole -Answer @(
            '1'                       # the synced library
            '2'                       # one folder inside it
            'General'                 # open it
            ''                        # choose it
            ''                        # name: the suggestion, 'general'
            '127.0.0.1'               # Linux host
            [string]$script:Port      # SSH port
            $script:Account           # account
            ''                        # folder: the suggestion, pinned-sync/general
            ''                        # save
            ''                        # set up SSH now
            'y'                       # the host's identity is the same
            ''                        # put the commands on the clipboard
            $script:RunOnLinuxHost    # run them on the Linux host, then press Enter
        )

        $code = Invoke-PinnedSyncCommand -Command 'add' -ConfigPath $script:ConfigPath

        $text = Get-ShownText
        $code | Should -Be 0 -Because $text
        $script:Answers.Count | Should -Be 0
        $text | Should -BeLike '*Made a new key*'
        $text | Should -BeLike '*SSH is ready.*'
        $script:HostRun.ExitCode | Should -Be 0 -Because ($script:HostRun.Output -join "`n")
        ($script:HostRun.Output -join "`n") | Should -BeLike "*Ready. This key can now only write into $($script:Destination)*"

        $saved = Get-PinnedSyncConfiguration -Name 'general' -ConfigPath $script:ConfigPath
        $saved.Source | Should -Be $script:General
        $saved.RemotePath | Should -Be 'pinned-sync/general'
        $saved.WslDistribution | Should -Be 'Ubuntu'
        @($script:WslCalls | Select-Object -Unique) | Should -Be @('--distribution Ubuntu')
    }

    It 'gets there with one connection that does not sign in, and without a single refused sign-in' {
        Get-ServerLogCount -Text 'Accepted publickey for' | Should -BeGreaterThan 0
        Get-ServerLogCount -Text 'Failed publickey for' | Should -Be 0
        Get-ConnectionCount | Should -Be 1
    }

    It 'shows the fingerprint that the Linux host really has' {
        $expected = @((Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-l', '-f', "$(Get-LabHostKeyPath).pub")).Output)[0].Split(' ')[1]
        $expected | Should -BeLike 'SHA256:*'
        Get-ShownText | Should -BeLike "*ED25519  $expected*"
    }

    It 'keeps the key inside the Linux distribution, readable by its owner only' {
        Get-LabFileMode -Path (Join-Path -Path $script:KeyFolder -ChildPath 'id_ed25519') | Should -Be '600'
        Get-LabFileMode -Path $script:KeyFolder | Should -Be '700'
        Get-Content -LiteralPath (Join-Path -Path $script:KeyFolder -ChildPath 'id_ed25519.pub') | Should -BeLike 'ssh-ed25519 * onedrive-pinned-sync:general'
        @(Get-Content -LiteralPath (Join-Path -Path $script:KeyFolder -ChildPath 'known_hosts')).Count | Should -Be 1
    }

    It 'leaves on the Linux host one restricted line for the key, and a destination folder marked for the configuration' {
        $lines = @(Get-AuthorizedKey)
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match ('^command="/bin/sh /[^" ]*/\.local/share/onedrive-pinned-sync/receive general ' + [regex]::Escape($script:Destination) + ' /[^" ]*rrsync pinned-sync-key-[A-Za-z0-9]{20}",restrict ssh-ed25519 [A-Za-z0-9+/=]+ onedrive-pinned-sync:general$')
        Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path $script:Destination -ChildPath '.pinned-sync') -ChildPath 'target') | Should -Be 'general'
        Get-LabFileMode -Path $script:Destination | Should -Be '700'
    }

    It 'lets the key copy files into the destination folder' {
        $run = Invoke-WithKey -Program 'rsync' -ArgumentList @('-r', "$($script:General)/", '127.0.0.1:')
        $run.ExitCode | Should -Be 0 -Because ($run.Output -join "`n")
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'minutes.docx') | Should -Be 'minutes of the meeting'
    }

    It 'does not let the key run a command' {
        $run = Invoke-WithKey -Program 'ssh' -ArgumentList @('127.0.0.1', 'echo it-ran-$((40+2))')
        $run.ExitCode | Should -Not -Be 0
        ($run.Output -join "`n") | Should -Not -BeLike '*it-ran-42*'
    }

    It 'does not let the key write outside the destination folder' {
        $outside = Join-Path -Path $script:HostHome -ChildPath 'outside'
        New-Item -Path $outside -ItemType Directory -Force | Out-Null
        foreach ($target in '127.0.0.1:../outside/', "127.0.0.1:$outside/", '127.0.0.1:../../.ssh/') {
            $run = Invoke-WithKey -Program 'rsync' -ArgumentList @('-r', "$($script:General)/", $target)
            $run.ExitCode | Should -Not -Be 0 -Because "writing to $target must be refused"
        }
        @(Get-ChildItem -LiteralPath $outside -Force).Count | Should -Be 0
        @(Get-ChildItem -LiteralPath (Join-Path -Path $script:HostHome -ChildPath '.ssh') -Force | ForEach-Object { $_.Name }) | Should -Be @('authorized_keys')
    }

    It 'does not let the key read the copy back' {
        $back = Join-Path -Path $script:Lab -ChildPath 'read-back'
        $run = Invoke-WithKey -Program 'rsync' -ArgumentList @('-r', '127.0.0.1:', "$back/")
        $run.ExitCode | Should -Not -Be 0
        Test-Path -LiteralPath (Join-Path -Path $back -ChildPath 'minutes.docx') | Should -BeFalse
    }

    It 'check: reports this computer and the configuration as ready' {
        Use-LabComputer
        Use-ScriptedConsole
        $code = Invoke-PinnedSyncCommand -Command 'check' -ConfigPath $script:ConfigPath
        $text = Get-ShownText
        $code | Should -Be 0 -Because $text
        $text | Should -BeLike '*Configuration: general*`[  OK   `] Sign-in to the Linux host*Result: ready.*'
        $text | Should -Not -BeLike '*`[ACTION `]*'
    }

    It 'check: changes nothing, on the Linux host or inside WSL' {
        Use-LabComputer
        $before = Get-LabSnapshot -Path $script:HostHome, $script:WslHome, $script:WslTemp
        Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Out-Null
        $after = Get-LabSnapshot -Path $script:HostHome, $script:WslHome, $script:WslTemp
        $after | Should -Be $before
        @($before | Where-Object { $_ -like '*id_ed25519 *' }).Count | Should -Be 1
    }

    It 'check: makes no connection that does not sign in, however often it runs' {
        Use-LabComputer
        $before = Get-ConnectionCount
        $signedIn = Get-ServerLogCount -Text 'Accepted publickey for'
        foreach ($round in 1..6) {
            (Get-LabCheck -Id 'ssh-login').Status | Should -Be 'OK' -Because "of round $round"
        }
        Get-ServerLogCount -Text 'Accepted publickey for' | Should -BeGreaterThan $signedIn
        Get-ConnectionCount | Should -Be $before
    }

    It 'ssh: run again, it finds everything in place and asks nothing' {
        Use-LabComputer
        Use-ScriptedConsole
        $before = Get-ConnectionCount
        Invoke-PinnedSyncCommand -Command 'ssh' -Name 'general' -ConfigPath $script:ConfigPath | Should -Be 0
        $text = Get-ShownText
        $text | Should -BeLike '*Using the key made earlier*identity that was accepted before*SSH is ready.*'
        $script:Asked.Count | Should -Be 0
        # One look at the host's identity; everything else signs in.
        (Get-ConnectionCount) - $before | Should -Be 1
    }

    It 'check: notices a destination folder that was not prepared for the configuration' {
        Use-LabComputer
        $marker = Join-Path -Path (Join-Path -Path $script:Destination -ChildPath '.pinned-sync') -ChildPath 'target'
        Set-Content -LiteralPath $marker -Value 'another-configuration'
        try {
            $check = Get-LabCheck -Id 'ssh-login'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike "*was not prepared for the configuration 'general'*"
        }
        finally {
            Set-Content -LiteralPath $marker -Value 'general'
        }
        (Get-LabCheck -Id 'ssh-login').Status | Should -Be 'OK'
    }

    It 'check: notices a key that is on the Linux host without its restriction, and ssh puts that right' {
        Use-LabComputer
        $list = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') -ChildPath 'authorized_keys'
        $bare = Get-Content -LiteralPath (Join-Path -Path $script:KeyFolder -ChildPath 'id_ed25519.pub')
        Set-Content -LiteralPath $list -Value @('ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIexamplekeyexamplekeyexamplekeyexamplekeyexa someone-else', $bare)

        $check = Get-LabCheck -Id 'ssh-login'
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike '*let this key run an ordinary command*'

        # clipboard: Enter; then the person runs the commands and presses Enter
        Use-ScriptedConsole -Answer '', $script:RunOnLinuxHost
        Invoke-PinnedSyncCommand -Command 'ssh' -Name 'general' -ConfigPath $script:ConfigPath | Should -Be 0 -Because (Get-ShownText)
        Get-ShownText | Should -BeLike '*let this key run an ordinary command*SSH is ready.*'

        $lines = @(Get-AuthorizedKey)
        $lines.Count | Should -Be 2
        $lines[0] | Should -BeLike '* someone-else'
        $lines[1] | Should -BeLike 'command="/bin/sh */receive general * */rrsync pinned-sync-key-*",restrict ssh-ed25519 * onedrive-pinned-sync:general'
        (Get-LabCheck -Id 'ssh-login').Status | Should -Be 'OK'
    }

    It 'add: needs no question about the host when the Linux distribution already trusts it' {
        Use-LabComputer
        $own = Join-Path -Path $script:WslHome -ChildPath '.ssh'
        New-Item -Path $own -ItemType Directory -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $script:KeyFolder -ChildPath 'known_hosts') -Destination (Join-Path -Path $own -ChildPath 'known_hosts')

        Use-ScriptedConsole -Answer @(
            '1', '2', 'Projects', '', '', '127.0.0.1', [string]$script:Port, $script:Account, '', '', ''
            ''                        # put the commands on the clipboard
            $script:RunOnLinuxHost
        )
        Invoke-PinnedSyncCommand -Command 'add' -ConfigPath $script:ConfigPath | Should -Be 0 -Because (Get-ShownText)
        Get-ShownText | Should -BeLike "*identity that 'Ubuntu' already trusts*SSH is ready.*"
        @($script:Asked | Where-Object { $_ -like 'Is it the same*' }).Count | Should -Be 0
        @(Get-AuthorizedKey).Count | Should -Be 3
        @(Get-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | ForEach-Object { $_.Name }) | Should -Be @('general', 'projects')
    }

    It 'add: refuses the destination folder of the first configuration for the second' {
        Use-LabComputer
        Use-ScriptedConsole -Answer @('1', '1', 'again', '127.0.0.1', [string]$script:Port, $script:Account, 'pinned-sync/general', 'pinned-sync/again', 'n')
        Invoke-PinnedSyncCommand -Command 'add' -ConfigPath $script:ConfigPath | Should -Be 1
        Get-ShownText | Should -BeLike "*'general' already copies into pinned-sync/general*Stopped. Nothing was saved.*"
    }

    It 'check and ssh: notice when the Linux host has a new identity, and accept it only on a yes' {
        Use-LabComputer
        Stop-LabServer
        Start-LabServer -NewIdentity
        Remove-Item -LiteralPath (Join-Path -Path (Join-Path -Path $script:WslHome -ChildPath '.ssh') -ChildPath 'known_hosts') -Force

        $check = Get-LabCheck -Id 'ssh-login'
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike '*does not show the identity that was accepted*'

        Use-ScriptedConsole -Answer 'n'
        Invoke-PinnedSyncCommand -Command 'ssh' -Name 'general' -ConfigPath $script:ConfigPath | Should -Be 1
        Get-ShownText | Should -BeLike '*WARNING: this is not the identity that was accepted*Nothing was accepted.*'
        (Get-LabCheck -Id 'ssh-login').Status | Should -Be 'ActionNeeded'

        Use-ScriptedConsole -Answer 'y'
        Invoke-PinnedSyncCommand -Command 'ssh' -Name 'general' -ConfigPath $script:ConfigPath | Should -Be 0 -Because (Get-ShownText)
        (Get-LabCheck -Id 'ssh-login').Status | Should -Be 'OK'
    }

    It 'check: says so when the Linux host cannot be reached' {
        Use-LabComputer
        Stop-LabServer
        try {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath -Name 'general')
            @($result | Where-Object { $_.Id -eq 'remote-host' })[0].Status | Should -Be 'ActionNeeded'
            @($result | Where-Object { $_.Id -eq 'ssh-login' })[0].Status | Should -Be 'Skipped'
        }
        finally {
            Start-LabServer
        }
    }

    It 'remove: takes the configuration away with its key, and leaves the copy on the Linux host alone' {
        Use-LabComputer
        Use-ScriptedConsole -Answer 'y', ''
        Invoke-PinnedSyncCommand -Command 'remove' -Name 'general' -ConfigPath $script:ConfigPath | Should -Be 0 -Because (Get-ShownText)

        @(Get-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | ForEach-Object { $_.Name }) | Should -Be @('projects')
        Test-Path -LiteralPath $script:KeyFolder | Should -BeFalse
        Test-Path -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'minutes.docx') | Should -BeTrue
        Get-ShownText | Should -BeLike '*The key was deleted.*onedrive-pinned-sync:general*'
    }
}
