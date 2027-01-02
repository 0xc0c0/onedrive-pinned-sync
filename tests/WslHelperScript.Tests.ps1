# The shell script that does the work inside WSL, run for real on a Linux computer with a
# scratch home folder. The tests that need a Linux host use a throwaway SSH server on
# localhost (see LabHelpers.ps1). Skipped where the tools are missing.

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:LabProblem = Get-LabProblem
    $script:ServerProblem = Get-LabProblem -WithServer
    # One test is about an account that is not root.
    $script:IsRoot = $false
    if ($script:LabProblem -eq '') { $script:IsRoot = ([string](& id -u) -eq '0') }

    # The shells a Linux distribution may have as /bin/sh.
    $script:Shells = @(
        @{ Shell = 'dash'; Program = 'dash'; Option = @() }
        @{ Shell = 'bash as sh'; Program = 'bash'; Option = @('--posix') }
        @{ Shell = 'busybox sh'; Program = 'busybox'; Option = @('sh') }
    ) | Where-Object { Get-Command -Name $_.Program -CommandType Application -ErrorAction SilentlyContinue }
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    function Get-HelperInput {
        # What the module sends to the shell for one request: a line that sets the request
        # and its values, then the script.
        param([string] $Verb, [string[]] $Argument = @())
        InModuleScope OneDrivePinnedSync -Parameters @{ Verb = $Verb; Argument = $Argument } {
            Get-WslHelperInput -Verb $Verb -Argument $Argument
        }
    }

    function Set-OwnKnownHost {
        # Puts lines into the known_hosts file of the pretend Linux account: what ssh
        # would have recorded when the person connected to the host on their own.
        param([string[]] $Line, [switch] $Hashed)

        $folder = Join-Path -Path $script:WslHome -ChildPath '.ssh'
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
        $file = Join-Path -Path $folder -ChildPath 'known_hosts'
        Set-Content -LiteralPath $file -Value $Line
        if ($Hashed) {
            (Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-H', '-f', $file)).ExitCode | Should -Be 0
            Remove-Item -LiteralPath "$file.old" -Force -ErrorAction SilentlyContinue
            Get-Content -LiteralPath $file -Raw | Should -Not -BeLike '*127.0.0.1*'
        }
    }

    function Get-HostKeyLine {
        # The server's key of one type, as a known_hosts line for the lab's host and port.
        param([string] $KeyType)
        $parts = (Get-Content -LiteralPath "$(Get-LabHostKeyPath -KeyType $KeyType).pub").Split(' ')
        return "[127.0.0.1]:$($script:Port) $($parts[0]) $($parts[1])"
    }

    function Get-HostFingerprint {
        param([string] $KeyType)
        return @((Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-l', '-f', "$(Get-LabHostKeyPath -KeyType $KeyType).pub")).Output)[0].Split(' ')[1]
    }

    function Clear-LabState {
        # Back to a Linux account that has never used this tool or seen the host.
        Remove-Item -LiteralPath $script:StateRoot -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path -Path $script:WslHome -ChildPath '.ssh') -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'The helper script that runs inside WSL' -Skip:($script:LabProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')

        # A folder name with everything in it that a shell might act on.
        $script:OddFolder = Join-Path -Path $script:Lab -ChildPath ('Team Site - Documents (it''s "new"; $HOME `id` & more)')
        New-Item -Path $script:OddFolder -ItemType Directory -Force | Out-Null
    }

    BeforeEach {
        Use-LabWsl
        Clear-LabState
    }

    Context 'a request it cannot use' {
        It 'refuses <Case>, and creates nothing' -ForEach @(
            @{ Case = 'a request it does not know'; Verb = 'format'; Argument = @() }
            @{ Case = 'a name that climbs out of its folder'; Verb = 'key'; Argument = @('../x') }
            @{ Case = 'a name that looks like an option'; Verb = 'key'; Argument = @('-rf') }
            @{ Case = 'a name with a space in it'; Verb = 'key'; Argument = @('my team') }
            @{ Case = 'a name with shell text in it'; Verb = 'remove'; Argument = @('$(id)') }
            @{ Case = 'a host with shell text in it'; Verb = 'scan'; Argument = @('team', 'h;id', '22') }
            @{ Case = 'a host that looks like an option'; Verb = 'scan'; Argument = @('team', '-oProxyCommand=id', '22') }
            @{ Case = 'a port that is not a number'; Verb = 'scan'; Argument = @('team', 'linux-host.example.org', '22;id') }
            @{ Case = 'an account with shell text in it'; Verb = 'login'; Argument = @('team', 'linux-host.example.org', '22', 'you;id') }
            @{ Case = 'an account that looks like an option'; Verb = 'login'; Argument = @('team', 'linux-host.example.org', '22', '-oProxyCommand=id') }
            @{ Case = 'too few values'; Verb = 'scan'; Argument = @('team') }
            @{ Case = 'too many values'; Verb = 'key'; Argument = @('team', 'extra') }
            @{ Case = 'a push request without its working folder'; Verb = 'compare'; Argument = @('team', 'linux-host.example.org', '22', 'you') }
            @{ Case = 'a push request for a name that climbs out of its folder'; Verb = 'mark'; Argument = @('../x', 'linux-host.example.org', '22', 'you', '/tmp') }
            @{ Case = 'a push request for a host that looks like an option'; Verb = 'finish'; Argument = @('team', '-oProxyCommand=id', '22', 'you', '/tmp') }
            @{ Case = 'a limit on deleting that is not a number'; Verb = 'delete'; Argument = @('team', 'linux-host.example.org', '22', 'you', '/tmp', '5;id', 'real') }
            @{ Case = 'a limit on deleting that is missing'; Verb = 'delete'; Argument = @('team', 'linux-host.example.org', '22', 'you', '/tmp', '', 'real') }
            @{ Case = 'a way of deleting it does not know'; Verb = 'delete'; Argument = @('team', 'linux-host.example.org', '22', 'you', '/tmp', '5', 'really') }
            @{ Case = 'a list to send that it does not know'; Verb = 'send'; Argument = @('team', 'linux-host.example.org', '22', 'you', '/tmp', '/tmp', 'everything', 'real') }
            @{ Case = 'a way of sending it does not know'; Verb = 'send'; Argument = @('team', 'linux-host.example.org', '22', 'you', '/tmp', '/tmp', 'files', '') }
            @{ Case = 'a way of checking it does not know'; Verb = 'audit'; Argument = @('team', 'linux-host.example.org', '22', 'you', '/tmp', '/tmp', 'thorough') }
            @{ Case = 'a push request with a value too many'; Verb = 'extras'; Argument = @('team', 'linux-host.example.org', '22', 'you', '/tmp', '/tmp', 'more') }
            @{ Case = 'a package that is not one of its own'; Verb = 'install'; Argument = @('rsync', 'curl') }
            @{ Case = 'a package name with shell text in it'; Verb = 'install'; Argument = @('rsync;id') }
            @{ Case = 'a package name that looks like an option'; Verb = 'install'; Argument = @('--allow-unauthenticated') }
            @{ Case = 'an installation of nothing'; Verb = 'install'; Argument = @() }
            @{ Case = 'a tunnel to an address that is a name'; Verb = 'vpn-hold'; Argument = @('team', 'linux-host.example.org', '60') }
            @{ Case = 'a tunnel to an address with shell text in it'; Verb = 'vpn-hold'; Argument = @('team', '192.0.2.10;id', '60') }
            @{ Case = 'a tunnel to an address that looks like an option'; Verb = 'vpn-hold'; Argument = @('team', '-oProxyCommand=id', '60') }
            @{ Case = 'a tunnel for a time that is not a number'; Verb = 'vpn-hold'; Argument = @('team', '192.0.2.10', 'long') }
            @{ Case = 'a tunnel without an address'; Verb = 'vpn-hold'; Argument = @('team') }
            @{ Case = 'a VPN profile for a name that climbs out of its folder'; Verb = 'vpn-store'; Argument = @('../x', 'YQ==', '-', '-') }
            @{ Case = 'a VPN profile with a value too few'; Verb = 'vpn-store'; Argument = @('team', 'YQ==') }
            @{ Case = 'a look at the VPN of a name that cannot be one'; Verb = 'vpn-probe'; Argument = @('my team') }
        ) {
            $run = Invoke-LabHelper -Verb $Verb -Argument $Argument
            $run.ExitCode | Should -Be 64
            Get-LabValue $run 'error' | Should -Not -BeNullOrEmpty
            Test-Path -LiteralPath $script:StateRoot | Should -BeFalse
        }
    }

    Context 'the values of a request' {
        It 'arrive exactly as they were given, whatever is in them' {
            $run = Invoke-LabHelper -Verb 'inspect' -Argument @('team', '127.0.0.1', [string]$script:Port, 'you', $script:OddFolder)
            $run.ExitCode | Should -Be 0
            Get-LabValue $run 'path' | Should -BeExactly $script:OddFolder
            Get-LabValue $run 'visible' | Should -Be 'yes'
        }

        It 'never travel on the command line of wsl.exe' {
            Invoke-LabHelper -Verb 'inspect' -Argument @('team', '127.0.0.1', [string]$script:Port, 'you', $script:OddFolder) | Out-Null
            Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -Times 1 -Exactly -ParameterFilter {
                ($ArgumentList -join ' ') -ceq '--distribution Ubuntu --exec sh -s'
            }
        }
    }

    Context 'the tools it needs' {
        It 'names the ones that are installed, then says that it got to the end' {
            $run = Invoke-LabHelper -Verb 'probe'
            $run.ExitCode | Should -Be 0
            $run.Values['tool'] | Should -Contain 'ssh'
            $run.Values['tool'] | Should -Contain 'ssh-keygen'
            Get-LabValue $run 'probe' | Should -Be 'complete'
        }

        It 'says that it can install with apt-get, where there is one' {
            $expected = ''
            if (Get-Command -Name 'apt-get' -CommandType Application -ErrorAction SilentlyContinue) { $expected = 'apt-get' }
            Get-LabValue (Invoke-LabHelper -Verb 'probe') 'manager' | Should -Be $expected
        }

        It 'says what there is for a VPN tunnel, and writes nothing' {
            $run = Invoke-LabHelper -Verb 'vpn-probe' -Argument @('team')
            $run.ExitCode | Should -Be 0
            Get-LabValue $run 'probe' | Should -Be 'complete'
            Get-LabValue $run 'conf' | Should -Be 'no'
            Get-LabValue $run 'root' | Should -BeIn @('yes', 'no')
            Get-LabValue $run 'tun' | Should -BeIn @('yes', 'no')
            Test-Path -LiteralPath $script:StateRoot | Should -BeFalse
        }

        It 'does nothing about a VPN tunnel for an account that is not root: <Verb>' -Skip:($script:IsRoot) -ForEach @(
            @{ Verb = 'vpn-store'; Argument = @('team', 'YQ==', '-', '-') }
            @{ Verb = 'vpn-hold'; Argument = @('team', '192.0.2.10', '60') }
            @{ Verb = 'vpn-remove'; Argument = @('team') }
        ) {
            $run = Invoke-LabHelper -Verb $Verb -Argument $Argument
            $run.ExitCode | Should -Be 1
            Get-LabValue $run 'error' | Should -Be 'The VPN tunnel is handled as root inside the Linux distribution.'
            Test-Path -LiteralPath $script:StateRoot | Should -BeFalse
        }

        It 'installs nothing for an account that is not root' -Skip:($script:IsRoot) {
            $run = Invoke-LabHelper -Verb 'install' -Argument @('rsync')
            $run.ExitCode | Should -Be 1
            Get-LabValue $run 'error' | Should -Be 'Packages can only be installed as root inside the Linux distribution.'
            # apt-get was not started: it would have left notes.
            $run.Values.ContainsKey('note') | Should -BeFalse
        }

        It 'leaves out the ones that are not' {
            $bare = Join-Path -Path $TestDrive -ChildPath 'bare-bin'
            New-Item -Path $bare -ItemType Directory -Force | Out-Null
            $shell = (Get-Command -Name 'sh' -CommandType Application | Select-Object -First 1).Source
            $run = Invoke-Lab -FilePath $shell -ArgumentList @('-s') -InputText (Get-HelperInput -Verb 'probe') -Environment @{ PATH = $bare }
            $run.ExitCode | Should -Be 0
            @($run.Output) | Should -Be @('@@probe=complete')
        }

        It 'runs in <Shell>' -ForEach $script:Shells {
            $run = Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -InputText (Get-HelperInput -Verb 'probe') -Environment $script:WslEnvironment
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Contain '@@probe=complete'

            $run = Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -InputText (Get-HelperInput -Verb 'key' -Argument '../x') -Environment $script:WslEnvironment
            $run.ExitCode | Should -Be 64

            # A folder name with everything in it that a shell might act on.
            $run = Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -Environment $script:WslEnvironment `
                -InputText (Get-HelperInput -Verb 'inspect' -Argument @('team', '127.0.0.1', [string]$script:Port, 'you', $script:OddFolder))
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Contain "@@path=$($script:OddFolder)"
            $run.Output | Should -Contain '@@visible=yes'
        }

        It 'is not put off in <Shell> by a byte order mark in front of everything, as Windows PowerShell can send one' -ForEach $script:Shells {
            $mark = [string][char]0xFEFF
            $plain = Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -InputText (Get-HelperInput -Verb 'probe') -Environment $script:WslEnvironment
            $marked = Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -InputText ($mark + (Get-HelperInput -Verb 'probe')) -Environment $script:WslEnvironment
            $marked.ExitCode | Should -Be 0
            # The same answer, and not a line more: the shell's complaint about the mark goes nowhere.
            $marked.Output | Should -Be $plain.Output
            $marked.Output | Should -Contain '@@probe=complete'

            # The values of a request still arrive exactly.
            $run = Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -Environment $script:WslEnvironment `
                -InputText ($mark + (Get-HelperInput -Verb 'inspect' -Argument @('team', '127.0.0.1', [string]$script:Port, 'you', $script:OddFolder)))
            $run.ExitCode | Should -Be 0
            $run.Output | Should -Contain "@@path=$($script:OddFolder)"
            @($run.Output | Where-Object { $_ -notlike '@@*' }) | Should -BeNullOrEmpty

            # And a refused request is still refused with its own exit code.
            $run = Invoke-Lab -FilePath $Program -ArgumentList ($Option + @('-s')) -InputText ($mark + (Get-HelperInput -Verb 'key' -Argument '../x')) -Environment $script:WslEnvironment
            $run.ExitCode | Should -Be 64
        }

        It 'reads nothing but the request from its input: what follows the script is not run' {
            $marker = Join-Path -Path $TestDrive -ChildPath 'must-not-exist'
            $text = (Get-HelperInput -Verb 'probe') + "`ntouch '$marker'`n"
            $run = Invoke-Lab -FilePath 'sh' -ArgumentList @('-s') -InputText $text -Environment $script:WslEnvironment
            $run.ExitCode | Should -Be 0
            Test-Path -LiteralPath $marker | Should -BeFalse
        }
    }

    Context 'the key of a configuration' {
        It 'is made once, in a folder of its own that only its owner can read' {
            $first = Invoke-LabHelper -Verb 'key' -Argument @('team')
            $first.ExitCode | Should -Be 0
            Get-LabValue $first 'created' | Should -Be 'yes'
            Get-LabValue $first 'public' | Should -Match '^ssh-ed25519 [A-Za-z0-9+/]+={0,2} onedrive-pinned-sync:team$'
            Get-LabValue $first 'fingerprint' | Should -BeLike 'SHA256:*'

            $folder = Join-Path -Path $script:StateRoot -ChildPath 'team'
            Get-LabFileMode -Path $script:StateRoot | Should -Be '700'
            Get-LabFileMode -Path $folder | Should -Be '700'
            Get-LabFileMode -Path (Join-Path -Path $folder -ChildPath 'id_ed25519') | Should -Be '600'

            $second = Invoke-LabHelper -Verb 'key' -Argument @('team')
            Get-LabValue $second 'created' | Should -Be 'no'
            Get-LabValue $second 'public' | Should -Be (Get-LabValue $first 'public')
            Get-LabValue $second 'fingerprint' | Should -Be (Get-LabValue $first 'fingerprint')
        }

        It 'has no passphrase, so that the push can run unattended' {
            Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
            $private = Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'id_ed25519'
            # -P '' fails when the key has a passphrase.
            (Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-y', '-P', '', '-f', $private)).ExitCode | Should -Be 0
        }

        It 'gets its public half back when that was lost or changed' {
            $first = Invoke-LabHelper -Verb 'key' -Argument @('team')
            $public = Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'id_ed25519.pub'
            Set-Content -LiteralPath $public -Value 'ssh-ed25519 AAAAsomethingelse someone'
            $second = Invoke-LabHelper -Verb 'key' -Argument @('team')
            Get-LabValue $second 'created' | Should -Be 'no'
            Get-Content -LiteralPath $public | Should -Be (Get-LabValue $first 'public')
        }

        It 'is separate for each configuration' {
            $team = Invoke-LabHelper -Verb 'key' -Argument @('team')
            $notes = Invoke-LabHelper -Verb 'key' -Argument @('notes')
            Get-LabValue $notes 'created' | Should -Be 'yes'
            Get-LabValue $notes 'fingerprint' | Should -Not -Be (Get-LabValue $team 'fingerprint')
            Get-LabValue $notes 'public' | Should -BeLike '* onedrive-pinned-sync:notes'
        }

        It 'goes when the configuration is removed, and only that one' {
            Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
            $notes = Invoke-LabHelper -Verb 'key' -Argument @('notes')

            $run = Invoke-LabHelper -Verb 'remove' -Argument @('notes')
            $run.ExitCode | Should -Be 0
            Get-LabValue $run 'removed' | Should -Be 'yes'
            Get-LabValue $run 'public' | Should -Be (Get-LabValue $notes 'public')
            Test-Path -LiteralPath (Join-Path -Path $script:StateRoot -ChildPath 'notes') | Should -BeFalse
            Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'id_ed25519') | Should -BeTrue

            Get-LabValue (Invoke-LabHelper -Verb 'remove' -Argument @('notes')) 'removed' | Should -Be 'absent'
        }
    }

    Context 'steps taken out of order' {
        It 'does not test a sign-in before there is a key' {
            $run = Invoke-LabHelper -Verb 'login' -Argument @('team', '127.0.0.1', '22', 'you')
            $run.ExitCode | Should -Be 1
            Get-LabValue $run 'error' | Should -BeLike '*no key*'
        }

        It 'does not test a sign-in before the identity of the Linux host has been accepted' {
            Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
            $run = Invoke-LabHelper -Verb 'login' -Argument @('team', '127.0.0.1', '22', 'you')
            $run.ExitCode | Should -Be 1
            Get-LabValue $run 'error' | Should -BeLike '*identity has not been accepted*'
        }

        It 'accepts no identity when none was fetched' {
            Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
            $run = Invoke-LabHelper -Verb 'trust' -Argument @('team')
            $run.ExitCode | Should -Be 1
            Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'known_hosts') | Should -BeFalse
        }
    }

    Context 'a Linux host that does not answer' {
        It 'says so, and passes on what ssh said about it' {
            # Nothing listens on the port the lab chose: no server was started here.
            $run = Invoke-LabHelper -Verb 'scan' -Argument @('team', '127.0.0.1', [string]$script:Port)
            $run.ExitCode | Should -Be 3
            Get-LabValue $run 'error' | Should -BeLike "No SSH server answered at 127.0.0.1 port $($script:Port)."
            ($run.Values['detail'] -join ' ') | Should -BeLike '*Connection refused*'
            Test-Path -LiteralPath (Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'known_hosts.new') | Should -BeFalse
        }

        It 'is reported by the check as not reachable, without creating anything' {
            $run = Invoke-LabHelper -Verb 'inspect' -Argument @('team', '127.0.0.1', [string]$script:Port, 'you', $script:Lab)
            $run.ExitCode | Should -Be 0
            Get-LabValue $run 'visible' | Should -Be 'yes'
            Get-LabValue $run 'key' | Should -Be 'no'
            Get-LabValue $run 'identity' | Should -Be 'no'
            Get-LabValue $run 'reach' | Should -Be 'no'
            Get-LabValue $run 'login' | Should -Be 'skipped'
            ($run.Values['detail'] -join ' ') | Should -BeLike '*Connection refused*'
            Test-Path -LiteralPath $script:StateRoot | Should -BeFalse
        }
    }
}

Describe 'The helper script and the push, before anything is sent' -Skip:($script:LabProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        $script:Work = Join-Path -Path $script:Lab -ChildPath 'run'
        $script:Folder = Join-Path -Path $script:Lab -ChildPath 'source'
        foreach ($folder in $script:Work, $script:Folder) { New-Item -Path $folder -ItemType Directory -Force | Out-Null }
        # A host nothing listens on: if a request got as far as connecting, it would fail
        # in another way than the one each test expects.
        $script:Nowhere = @('team', '127.0.0.1', '9', $script:Account)

        function Set-AcceptedIdentity {
            # As if the identity of the Linux host had been fetched and accepted.
            Set-Content -LiteralPath (Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'known_hosts') -Value '[127.0.0.1]:9 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBmDLIhlG0SqTLK2pBf0rLnDFxAFmrmQSjrQ7FB62mIh'
        }
    }

    BeforeEach {
        Use-LabWsl
        Clear-LabState
    }

    It 'does not start before the configuration has a key' {
        $run = Invoke-LabHelper -Verb 'compare' -Argument ($script:Nowhere + $script:Work)
        $run.ExitCode | Should -Be 1
        Get-LabValue $run 'error' | Should -Be 'There is no key for this configuration inside WSL yet.'
        $run.Values.ContainsKey('rsync') | Should -BeFalse
    }

    It 'does not start before the identity of the Linux host has been accepted' {
        Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
        $run = Invoke-LabHelper -Verb 'send' -Argument ($script:Nowhere + @($script:Work, $script:Folder, 'files', 'real'))
        $run.ExitCode | Should -Be 1
        Get-LabValue $run 'error' | Should -Be "The Linux host's identity has not been accepted yet."
        $run.Values.ContainsKey('rsync') | Should -BeFalse
    }

    It 'does not start without <Case>' -ForEach @(
        @{ Case = 'the folder of working files'; Verb = 'mark'; Tail = { @((Join-Path -Path $script:Lab -ChildPath 'no such folder')) }; Expect = 'The Linux distribution cannot see the folder this tool keeps its working files in: *no such folder' }
        @{ Case = 'the folder to copy'; Verb = 'extras'; Tail = { @($script:Work, (Join-Path -Path $script:Lab -ChildPath 'no such source')) }; Expect = 'The Linux distribution cannot see the folder to copy: *no such source' }
        @{ Case = 'the marker file to compare with'; Verb = 'compare'; Tail = { @($script:Work) }; Expect = 'A working file for this step is missing: *check/.pinned-sync/target' }
        @{ Case = 'the record that a push has started'; Verb = 'mark'; Tail = { @($script:Work) }; Expect = 'A working file for this step is missing: *begin/.pinned-sync/status' }
        @{ Case = 'the rules that say what to delete'; Verb = 'delete'; Tail = { @($script:Work, '3', 'real') }; Expect = 'A working file for this step is missing: *gone.rules' }
        @{ Case = 'the list of files to send'; Verb = 'send'; Tail = { @($script:Work, $script:Folder, 'files', 'real') }; Expect = 'A working file for this step is missing: *files.list' }
        @{ Case = 'the list of files to send again'; Verb = 'send'; Tail = { @($script:Work, $script:Folder, 'again', 'real') }; Expect = 'A working file for this step is missing: *again.list' }
        @{ Case = 'the list of files to check'; Verb = 'audit'; Tail = { @($script:Work, $script:Folder, 'quick') }; Expect = 'A working file for this step is missing: *files.list' }
        @{ Case = 'the names to skip'; Verb = 'extras'; Tail = { @($script:Work, $script:Folder) }; Expect = 'A working file for this step is missing: *skip.rules' }
        @{ Case = 'the list to leave at the destination'; Verb = 'finish'; Tail = { @($script:Work) }; Expect = 'A working file for this step is missing: *finish/.pinned-sync/manifest' }
    ) {
        Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
        Set-AcceptedIdentity
        $run = Invoke-LabHelper -Verb $Verb -Argument ($script:Nowhere + (& $Tail))
        $run.ExitCode | Should -Be 1
        Get-LabValue $run 'error' | Should -BeLike $Expect
        $run.Values.ContainsKey('rsync') | Should -BeFalse
    }

    It 'does not delete when the folder it hands rsync as an empty source is not empty' {
        Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
        Set-AcceptedIdentity
        Set-Content -LiteralPath (Join-Path -Path $script:Work -ChildPath 'gone.rules') -Value '+ /a.txt'
        $empty = Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'empty'
        New-Item -Path $empty -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $empty -ChildPath 'stray.txt') -Value 'should not be here'
        try {
            $run = Invoke-LabHelper -Verb 'delete' -Argument ($script:Nowhere + @($script:Work, '1', 'real'))
        }
        finally {
            Remove-Item -LiteralPath (Join-Path -Path $script:Work -ChildPath 'gone.rules') -Force
        }
        $run.ExitCode | Should -Be 1
        Get-LabValue $run 'error' | Should -BeLike '*empty is not empty. Delete what is in it, then try again.'
        $run.Values.ContainsKey('rsync') | Should -BeFalse
    }

    It 'reports what rsync made of a host that does not answer, as a result and not as a failure of its own' {
        Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
        Set-AcceptedIdentity
        $check = Join-Path -Path (Join-Path -Path $script:Work -ChildPath 'check') -ChildPath '.pinned-sync'
        New-Item -Path $check -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $check -ChildPath 'target') -Value 'team'
        try {
            $run = Invoke-LabHelper -Verb 'compare' -Argument ($script:Nowhere + $script:Work)
        }
        finally {
            Remove-Item -LiteralPath (Join-Path -Path $script:Work -ChildPath 'check') -Recurse -Force
        }
        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'rsync' | Should -Be '255'
        ($run.Values['note'] -join "`n") | Should -BeLike '*Connection refused*'
        @($run.Other).Count | Should -Be 0
    }
}

Describe 'The helper script and the push, at the destination' -Skip:($script:ServerProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        Start-LabServer -NoPenalty
        $script:ConfigPath = Join-Path -Path $script:Lab -ChildPath 'config.json'
        $script:Number = 0

        function Set-TestFile {
            param([string] $Root, [string] $RelativePath, [string] $Content = 'content')
            $full = Join-Path -Path $Root -ChildPath $RelativePath
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
            [System.IO.File]::WriteAllText($full, $Content)
        }

        function Set-WorkFile {
            # A working file of a push, written the way the module writes it.
            param([string] $Name, [string] $Text)
            InModuleScope OneDrivePinnedSync -Parameters @{ Path = (Join-Path -Path $script:Work -ChildPath $Name); Text = $Text } { Write-TextFile -Path $Path -Text $Text }
        }

        function Invoke-PushRequest {
            param([string] $Verb, [string[]] $Value = @())
            Invoke-LabHelper -Verb $Verb -Argument (@($script:Name, '127.0.0.1', [string]$script:Port, $script:Account, $script:Work) + $Value)
        }

        function Get-Reported {
            # What rsync said about each path, as "Kind Change Path".
            param($Run, [string] $Under = 'item')
            if (-not $Run.Values.ContainsKey($Under)) { return @() }
            @(InModuleScope OneDrivePinnedSync -Parameters @{ Line = $Run.Values[$Under].ToArray() } { ConvertFrom-RsyncItem -Line $Line } |
                    ForEach-Object { "$($_.Kind) $($_.Change) $($_.Path)".Replace('  ', ' ') })
        }
    }

    AfterAll {
        Stop-LabServer
    }

    BeforeEach {
        # Each test gets a destination of its own, prepared the way the setup prepares it,
        # with things in it that a push put there and things somebody else did.
        Use-LabWsl
        $script:Number++
        $script:Name = "push$($script:Number)"
        $script:Source = Join-Path -Path $script:Lab -ChildPath "source $($script:Number)"
        foreach ($path in 'General/a.txt', 'General/b.txt', 'top.txt') { Set-TestFile -Root $script:Source -RelativePath $path -Content "source $path" }
        $null = New-LabConfiguration -Name $script:Name -Source $script:Source -ConfigPath $script:ConfigPath
        $script:Destination = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath $script:Name
        foreach ($path in 'ours/a.txt', 'ours/b.txt', 'ours/deep/c.txt', 'shared/ours.txt', 'shared/not ours.txt', 'not ours.txt', '.pinned-sync/manifest') {
            Set-TestFile -Root $script:Destination -RelativePath $path -Content "destination $path"
        }
        $script:Work = InModuleScope OneDrivePinnedSync -Parameters @{ State = (Join-Path -Path $script:Lab -ChildPath "state $($script:Number)") } { Initialize-PushRunFolder -StateFolder $State }
        $script:Gone = @('ours/a.txt', 'ours/b.txt', 'ours/deep/c.txt', 'shared/ours.txt')
        $script:Rules = InModuleScope OneDrivePinnedSync -Parameters @{ Gone = $script:Gone } { ConvertTo-DeletionRuleText -GonePath $Gone }
        $script:Unsigned = Get-ConnectionCount
    }

    It 'delete: removes the files the rules name, a folder only when that leaves it empty, and nothing else' {
        Set-WorkFile -Name 'gone.rules' -Text $script:Rules
        $run = Invoke-PushRequest -Verb 'delete' -Value @('7', 'real')

        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'rsync' | Should -Be '0'
        @(Get-Reported $run | Where-Object { $_ -like 'Deleted*' -and $_ -notlike '*ours' -and $_ -notlike '*deep' } | Sort-Object) | Should -Be @('Deleted ours/a.txt', 'Deleted ours/b.txt', 'Deleted ours/deep/c.txt', 'Deleted shared/ours.txt')
        Get-LabTree -Path $script:Destination | Should -Be @(
            ".pinned-sync/host`t$((Get-FileHash -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/host') -Algorithm SHA256).Hash.ToLowerInvariant())"
            ".pinned-sync/manifest`t$((Get-FileHash -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/manifest') -Algorithm SHA256).Hash.ToLowerInvariant())"
            ".pinned-sync/target`t$((Get-FileHash -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/target') -Algorithm SHA256).Hash.ToLowerInvariant())"
            "not ours.txt`t$((Get-FileHash -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'not ours.txt') -Algorithm SHA256).Hash.ToLowerInvariant())"
            "shared/not ours.txt`t$((Get-FileHash -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'shared/not ours.txt') -Algorithm SHA256).Hash.ToLowerInvariant())"
        )
        Get-ConnectionCount | Should -Be $script:Unsigned
    }

    It 'delete: stops at the limit it was given' {
        Set-WorkFile -Name 'gone.rules' -Text $script:Rules
        $run = Invoke-PushRequest -Verb 'delete' -Value @('2', 'real')

        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'rsync' | Should -Be '25'
        ($run.Values['note'] -join "`n") | Should -BeLike '*Deletions stopped due to --max-delete limit*'
        $left = @($script:Gone | Where-Object { Test-Path -LiteralPath (Join-Path -Path $script:Destination -ChildPath $_) })
        $left.Count | Should -Be 2
        Test-Path -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'not ours.txt') | Should -BeTrue
    }

    It 'delete: deletes nothing when the rules <Case>' -ForEach @(
        @{ Case = 'are empty'; Text = '' }
        @{ Case = 'end in line breaks where rsync is told to expect NUL characters'; Text = "+ /ours/`n+ /ours/a.txt`n+ /not ours.txt`n" }
        @{ Case = 'are not rules at all'; Text = "PK$([char]3)$([char]4) this is some other file" }
    ) {
        $before = Get-LabSnapshot -Path $script:Destination
        Set-WorkFile -Name 'gone.rules' -Text $Text
        $run = Invoke-PushRequest -Verb 'delete' -Value @('100', 'real')

        $run.ExitCode | Should -Be 0
        @(Get-Reported $run | Where-Object { $_ -like 'Deleted*' }).Count | Should -Be 0
        Get-LabSnapshot -Path $script:Destination | Should -Be $before
    }

    It 'delete: cannot be made to touch the folder the tool keeps at the destination' {
        $before = Get-LabSnapshot -Path $script:Destination
        Set-WorkFile -Name 'gone.rules' -Text ("+ /.pinned-sync/$([char]0)+ /.pinned-sync/target$([char]0)+ /.pinned-sync/manifest$([char]0)+ /.pinned-sync/**$([char]0)")
        $run = Invoke-PushRequest -Verb 'delete' -Value @('100', 'real')

        Get-LabValue $run 'rsync' | Should -Be '0'
        Get-LabSnapshot -Path $script:Destination | Should -Be $before
    }

    It 'the requests that only look change nothing at the destination' {
        $before = Get-LabSnapshot -Path $script:Destination
        Set-WorkFile -Name 'gone.rules' -Text $script:Rules
        Set-WorkFile -Name 'files.list' -Text (InModuleScope OneDrivePinnedSync { ConvertTo-FileListText -Path @('General/a.txt', 'General/b.txt', 'top.txt') })
        Set-WorkFile -Name 'again.list' -Text (InModuleScope OneDrivePinnedSync { ConvertTo-FileListText -Path @('top.txt') })
        Set-WorkFile -Name 'skip.rules' -Text (InModuleScope OneDrivePinnedSync { ConvertTo-SkipRuleText -Pattern @('~$*') })
        Set-WorkFile -Name 'check/.pinned-sync/target' -Text "$($script:Name)`n"
        Set-WorkFile -Name 'check/.pinned-sync/manifest' -Text 'not what is there'

        $compare = Invoke-PushRequest -Verb 'compare'
        Get-Reported $compare | Should -Contain 'File Same .pinned-sync/target'
        Get-Reported $compare | Should -Contain 'File Content .pinned-sync/manifest'

        $delete = Invoke-PushRequest -Verb 'delete' -Value @('7', 'dry')
        @(Get-Reported $delete | Where-Object { $_ -like 'Deleted*.txt' } | Sort-Object) | Should -Be @('Deleted ours/a.txt', 'Deleted ours/b.txt', 'Deleted ours/deep/c.txt', 'Deleted shared/ours.txt')

        foreach ($list in 'files', 'content') {
            @(Get-Reported (Invoke-PushRequest -Verb 'send' -Value @($script:Source, $list, 'dry')) | Where-Object { $_ -like 'File*' } | Sort-Object) | Should -Be @('File New General/a.txt', 'File New General/b.txt', 'File New top.txt')
        }
        @(Get-Reported (Invoke-PushRequest -Verb 'send' -Value @($script:Source, 'again', 'dry')) | Where-Object { $_ -like 'File*' }) | Should -Be @('File New top.txt')
        foreach ($depth in 'quick', 'content') {
            @(Get-Reported (Invoke-PushRequest -Verb 'audit' -Value @($script:Source, $depth)) | Where-Object { $_ -like 'File*' } | Sort-Object) | Should -Be @('File New General/a.txt', 'File New General/b.txt', 'File New top.txt')
        }
        $extras = Invoke-PushRequest -Verb 'extras' -Value @($script:Source)
        @(Get-Reported $extras -Under 'extra' | Where-Object { $_ -like 'Deleted*.txt' } | Sort-Object) | Should -Be @('Deleted not ours.txt', 'Deleted ours/a.txt', 'Deleted ours/b.txt', 'Deleted ours/deep/c.txt', 'Deleted shared/not ours.txt', 'Deleted shared/ours.txt')
        @(Get-Reported $extras -Under 'extra' | Where-Object { $_ -like '*.pinned-sync*' }).Count | Should -Be 0

        foreach ($run in $compare, $delete, $extras) { Get-LabValue $run 'rsync' | Should -Be '0' }
        Get-LabSnapshot -Path $script:Destination | Should -Be $before
        Get-ConnectionCount | Should -Be $script:Unsigned
    }

    It 'send: copies the files in the list, and no other file of the source' {
        Set-WorkFile -Name 'files.list' -Text (InModuleScope OneDrivePinnedSync { ConvertTo-FileListText -Path @('General/a.txt', 'top.txt') })
        Set-WorkFile -Name 'begin/.pinned-sync/status' -Text "state=pushing`n"
        # "mark" comes first in a push: it makes the folder that arriving files are kept in.
        Get-LabValue (Invoke-PushRequest -Verb 'mark') 'rsync' | Should -Be '0'
        $run = Invoke-PushRequest -Verb 'send' -Value @($script:Source, 'files', 'real')

        Get-LabValue $run 'rsync' | Should -Be '0' -Because ($run.Values['note'] -join "`n")
        @(Get-Reported $run | Where-Object { $_ -like 'File*' } | Sort-Object) | Should -Be @('File New General/a.txt', 'File New top.txt')
        @(Get-ChildItem -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/tmp') -Force).Count | Should -Be 0
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'General/a.txt') | Should -Be 'source General/a.txt'
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'top.txt') | Should -Be 'source top.txt'
        Test-Path -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'General/b.txt') | Should -BeFalse
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'not ours.txt') | Should -Be 'destination not ours.txt'
    }

    It 'send: reports a file of the list that is not there, and copies the others' {
        Set-WorkFile -Name 'files.list' -Text (InModuleScope OneDrivePinnedSync { ConvertTo-FileListText -Path @('General/a.txt', 'General/gone.txt', 'top.txt') })
        Set-WorkFile -Name 'begin/.pinned-sync/status' -Text "state=pushing`n"
        Get-LabValue (Invoke-PushRequest -Verb 'mark') 'rsync' | Should -Be '0'
        $run = Invoke-PushRequest -Verb 'send' -Value @($script:Source, 'files', 'real')

        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'rsync' | Should -Be '23' -Because ($run.Values['note'] -join "`n")
        ($run.Values['note'] -join "`n") | Should -BeLike '*General/gone.txt*No such file or directory*'
        Test-Path -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'top.txt') | Should -BeTrue
    }

    It 'send: does not start where the folder for arriving files was not made first' {
        Set-WorkFile -Name 'files.list' -Text (InModuleScope OneDrivePinnedSync { ConvertTo-FileListText -Path @('top.txt') })
        $before = Get-LabSnapshot -Path $script:Destination
        $run = Invoke-PushRequest -Verb 'send' -Value @($script:Source, 'files', 'real')

        Get-LabValue $run 'rsync' | Should -Not -Be '0'
        Get-LabSnapshot -Path $script:Destination | Should -Be $before
    }

    It 'mark and finish: write the record and the list, and touch nothing else' {
        Set-TestFile -Root $script:Destination -RelativePath '.pinned-sync/tmp/.half.Xy12' -Content 'left by a transfer that was cut short'
        $others = Get-LabSnapshot -Path $script:Destination | Where-Object { $_ -notlike '*/.pinned-sync/tmp*' -and $_ -notlike '*/.pinned-sync/status *' -and $_ -notlike '*/.pinned-sync *' }
        Set-WorkFile -Name 'begin/.pinned-sync/status' -Text "state=pushing`n"

        $mark = Invoke-PushRequest -Verb 'mark'

        Get-LabValue $mark 'rsync' | Should -Be '0'
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/status') | Should -Be 'state=pushing'
        @(Get-ChildItem -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/tmp') -Force).Count | Should -Be 0
        Get-LabSnapshot -Path $script:Destination | Where-Object { $_ -notlike '*/.pinned-sync/tmp*' -and $_ -notlike '*/.pinned-sync/status *' -and $_ -notlike '*/.pinned-sync *' } | Should -Be $others

        Set-WorkFile -Name 'finish/.pinned-sync/manifest' -Text "$('a' * 64)  top.txt`n"
        Set-WorkFile -Name 'finish/.pinned-sync/status' -Text "state=complete`n"
        $finish = Invoke-PushRequest -Verb 'finish'

        Get-LabValue $finish 'rsync' | Should -Be '0'
        Get-LabValue $finish 'proved' | Should -Be '0'
        @(Get-Reported $finish -Under 'proof' | Where-Object { $_ -like 'File*' }) | Should -Be @('File Same .pinned-sync/manifest', 'File Same .pinned-sync/status')
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/status') | Should -Be 'state=complete'
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/manifest') | Should -Be "$('a' * 64)  top.txt"
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath '.pinned-sync/target') | Should -Be $script:Name
        Get-Content -LiteralPath (Join-Path -Path $script:Destination -ChildPath 'not ours.txt') | Should -Be 'destination not ours.txt'
        Get-ConnectionCount | Should -Be $script:Unsigned
    }
}

Describe "The helper script and the Linux host's identity" -Skip:($script:ServerProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        # A host with a key of each type, as most have. These tests fetch its identity a
        # dozen times within seconds, each as if it were a setup of its own.
        Start-LabServer -KeyType 'ed25519', 'ecdsa', 'rsa' -NoPenalty
        $script:Target = @('127.0.0.1', [string]$script:Port)
    }

    AfterAll {
        Stop-LabServer
    }

    BeforeEach {
        Use-LabWsl
        Clear-LabState
        $script:Before = Get-ConnectionCount
    }

    It 'puts forward the ED25519 key of a host it knows nothing about, with one connection' {
        $run = Invoke-LabHelper -Verb 'scan' -Argument (@('team') + $script:Target)
        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'hostkey' | Should -Be "ED25519 $(Get-HostFingerprint -KeyType 'ed25519')"
        Get-LabValue $run 'known' | Should -Be 'none'
        Get-LabValue $run 'accepted' | Should -Be 'none'
        (Get-ConnectionCount) - $script:Before | Should -Be 1
    }

    It 'keeps only the one key it put forward, and only once it is accepted' {
        Invoke-LabStep -Verb 'scan' -Argument (@('team') + $script:Target) | Out-Null
        $folder = Join-Path -Path $script:StateRoot -ChildPath 'team'
        Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath 'known_hosts') | Should -BeFalse

        $run = Invoke-LabHelper -Verb 'trust' -Argument @('team')
        Get-LabValue $run 'trusted' | Should -Be 'yes'
        $lines = @(Get-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'known_hosts'))
        $lines | Should -Be @(Get-HostKeyLine -KeyType 'ed25519')
        Get-LabFileMode -Path (Join-Path -Path $folder -ChildPath 'known_hosts') | Should -Be '600'
        Test-Path -LiteralPath (Join-Path -Path $folder -ChildPath 'known_hosts.new') | Should -BeFalse
    }

    It 'recognises the identity that was accepted before, with one connection' {
        Invoke-LabStep -Verb 'scan' -Argument (@('team') + $script:Target) | Out-Null
        Invoke-LabStep -Verb 'trust' -Argument @('team') | Out-Null
        $script:Before = Get-ConnectionCount

        $run = Invoke-LabHelper -Verb 'scan' -Argument (@('team') + $script:Target)
        Get-LabValue $run 'accepted' | Should -Be 'same'
        Get-LabValue $run 'hostkey' | Should -Be "ED25519 $(Get-HostFingerprint -KeyType 'ed25519')"
        (Get-ConnectionCount) - $script:Before | Should -Be 1
    }

    It 'prefers a key the Linux account already trusts, even where the host name is stored hashed' {
        Set-OwnKnownHost -Line (Get-HostKeyLine -KeyType 'ecdsa') -Hashed
        $run = Invoke-LabHelper -Verb 'scan' -Argument (@('team') + $script:Target)
        Get-LabValue $run 'known' | Should -Be 'match'
        Get-LabValue $run 'hostkey' | Should -Be "ECDSA $(Get-HostFingerprint -KeyType 'ecdsa')"
        # Only the type of key on record was asked for.
        (Get-ConnectionCount) - $script:Before | Should -Be 1

        Invoke-LabStep -Verb 'trust' -Argument @('team') | Out-Null
        @(Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'known_hosts')) |
            Should -Be @(Get-HostKeyLine -KeyType 'ecdsa')
    }

    It 'says so when the Linux account has another key on record for the host' {
        $other = Join-Path -Path $TestDrive -ChildPath 'other_key'
        (Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-q', '-t', 'ed25519', '-N', '', '-f', $other)).ExitCode | Should -Be 0
        $parts = (Get-Content -LiteralPath "$other.pub").Split(' ')
        Set-OwnKnownHost -Line "[127.0.0.1]:$($script:Port) $($parts[0]) $($parts[1])"

        $run = Invoke-LabHelper -Verb 'scan' -Argument (@('team') + $script:Target)
        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'known' | Should -Be 'differ'
        Get-LabValue $run 'hostkey' | Should -Be "ED25519 $(Get-HostFingerprint -KeyType 'ed25519')"
    }

    It 'is not misled by what the Linux account has on record for another host or port' {
        Set-OwnKnownHost -Line @(
            (Get-HostKeyLine -KeyType 'ecdsa').Replace("[127.0.0.1]:$($script:Port)", '127.0.0.1')
            (Get-HostKeyLine -KeyType 'rsa').Replace('127.0.0.1', 'linux-host.example.org')
        )
        $run = Invoke-LabHelper -Verb 'scan' -Argument (@('team') + $script:Target)
        Get-LabValue $run 'known' | Should -Be 'none'
        Get-LabValue $run 'hostkey' | Should -BeLike 'ED25519 *'
    }

    It 'still recognises the accepted identity when the Linux account has since recorded another type of key' {
        Invoke-LabStep -Verb 'scan' -Argument (@('team') + $script:Target) | Out-Null
        Invoke-LabStep -Verb 'trust' -Argument @('team') | Out-Null
        Set-OwnKnownHost -Line (Get-HostKeyLine -KeyType 'rsa')

        $run = Invoke-LabHelper -Verb 'scan' -Argument (@('team') + $script:Target)
        Get-LabValue $run 'accepted' | Should -Be 'same'
        Get-LabValue $run 'known' | Should -Be 'match'
        Get-LabValue $run 'hostkey' | Should -BeLike 'ED25519 *'
    }

    It 'reports a host that answers, before anything is set up, with one connection and without creating anything' {
        $run = Invoke-LabHelper -Verb 'inspect' -Argument (@('team') + $script:Target + @('you', $script:Lab))
        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'reach' | Should -Be 'yes'
        Get-LabValue $run 'login' | Should -Be 'skipped'
        (Get-ConnectionCount) - $script:Before | Should -Be 1
        Test-Path -LiteralPath $script:StateRoot | Should -BeFalse
        @(Get-ChildItem -LiteralPath $script:WslTemp -Force).Count | Should -Be 0
    }

    It 'tests a sign-in without writing anything, once the setup has been made' {
        Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
        Invoke-LabStep -Verb 'scan' -Argument (@('team') + $script:Target) | Out-Null
        Invoke-LabStep -Verb 'trust' -Argument @('team') | Out-Null
        $before = Get-LabSnapshot -Path $script:WslHome, $script:WslTemp

        $run = Invoke-LabHelper -Verb 'inspect' -Argument (@('team') + $script:Target + @($script:Account, $script:Lab))
        Get-LabValue $run 'login' | Should -Be 'denied'
        Get-LabSnapshot -Path $script:WslHome, $script:WslTemp | Should -Be $before
    }

    It 'says that the setup is not complete when its probe folder is gone, and login puts it back' {
        Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
        Invoke-LabStep -Verb 'scan' -Argument (@('team') + $script:Target) | Out-Null
        Invoke-LabStep -Verb 'trust' -Argument @('team') | Out-Null
        $probe = Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'probe'
        Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path $probe -ChildPath '.pinned-sync') -ChildPath 'target') | Should -Be 'team'
        Remove-Item -LiteralPath $probe -Recurse -Force

        # The key has to be let in for the test to get as far as the probe folder.
        $hostSsh = Join-Path -Path $script:HostHome -ChildPath '.ssh'
        New-Item -Path $hostSsh -ItemType Directory -Force | Out-Null
        $public = Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'team') -ChildPath 'id_ed25519.pub')
        Set-Content -LiteralPath (Join-Path -Path $hostSsh -ChildPath 'authorized_keys') -Value ('command="/bin/false",restrict ' + $public)
        try {
            $run = Invoke-LabHelper -Verb 'inspect' -Argument (@('team') + $script:Target + @($script:Account, $script:Lab))
            Get-LabValue $run 'login' | Should -Be 'failed'
            ($run.Values['detail'] -join ' ') | Should -BeLike '*setup inside WSL is not complete*'
            Test-Path -LiteralPath $probe | Should -BeFalse

            Invoke-LabHelper -Verb 'login' -Argument (@('team') + $script:Target + @($script:Account)) | Out-Null
            Get-Content -LiteralPath (Join-Path -Path (Join-Path -Path $probe -ChildPath '.pinned-sync') -ChildPath 'target') | Should -Be 'team'
        }
        finally {
            Remove-Item -LiteralPath (Join-Path -Path $hostSsh -ChildPath 'authorized_keys') -Force
        }
    }

    It 'reports a key that the Linux host refuses' {
        Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
        Invoke-LabStep -Verb 'scan' -Argument (@('team') + $script:Target) | Out-Null
        Invoke-LabStep -Verb 'trust' -Argument @('team') | Out-Null

        $run = Invoke-LabHelper -Verb 'login' -Argument (@('team') + $script:Target + @($script:Account))
        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'login' | Should -Be 'denied'
        ($run.Values['detail'] -join ' ') | Should -BeLike '*Permission denied*'
    }

    It 'uses nothing but its own key and the accepted identity: not the keys or settings of the Linux account' {
        # A key of the account's own that the host would accept, and a settings file that
        # would send the connection elsewhere. Neither may play a part.
        $own = Join-Path -Path $script:WslHome -ChildPath '.ssh'
        New-Item -Path $own -ItemType Directory -Force | Out-Null
        (Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-q', '-t', 'ed25519', '-N', '', '-f', (Join-Path -Path $own -ChildPath 'id_ed25519'))).ExitCode | Should -Be 0
        $hostSsh = Join-Path -Path $script:HostHome -ChildPath '.ssh'
        New-Item -Path $hostSsh -ItemType Directory -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path -Path $own -ChildPath 'id_ed25519.pub') -Destination (Join-Path -Path $hostSsh -ChildPath 'authorized_keys')
        Set-Content -LiteralPath (Join-Path -Path $own -ChildPath 'config') -Value @('Host *', '    Port 1', '    StrictHostKeyChecking no')
        try {
            Invoke-LabStep -Verb 'key' -Argument @('team') | Out-Null
            Invoke-LabStep -Verb 'scan' -Argument (@('team') + $script:Target) | Out-Null
            Invoke-LabStep -Verb 'trust' -Argument @('team') | Out-Null
            $run = Invoke-LabHelper -Verb 'login' -Argument (@('team') + $script:Target + @($script:Account))
            Get-LabValue $run 'login' | Should -Be 'denied'
        }
        finally {
            Remove-Item -LiteralPath (Join-Path -Path $hostSsh -ChildPath 'authorized_keys') -Force
        }
    }
}

Describe 'The helper script and a Linux host with only an RSA key' -Skip:($script:ServerProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        Start-LabServer -KeyType 'rsa' -NoPenalty
    }

    AfterAll {
        Stop-LabServer
    }

    It 'asks for the other types of key when the host has no ED25519 key' {
        Use-LabWsl
        $run = Invoke-LabHelper -Verb 'scan' -Argument @('team', '127.0.0.1', [string]$script:Port)
        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'hostkey' | Should -Be "RSA $(Get-HostFingerprint -KeyType 'rsa')"
    }

    It 'says that the identity changed when the accepted key is of a type the host no longer has' {
        Use-LabWsl
        # As if an ED25519 key had been accepted for this host before it was reinstalled.
        $other = Join-Path -Path $TestDrive -ChildPath 'old_host_key'
        (Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-q', '-t', 'ed25519', '-N', '', '-f', $other)).ExitCode | Should -Be 0
        $parts = (Get-Content -LiteralPath "$other.pub").Split(' ')
        $folder = Join-Path -Path $script:StateRoot -ChildPath 'team'
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'known_hosts') -Value "[127.0.0.1]:$($script:Port) $($parts[0]) $($parts[1])"

        $run = Invoke-LabHelper -Verb 'scan' -Argument @('team', '127.0.0.1', [string]$script:Port)
        $run.ExitCode | Should -Be 0
        Get-LabValue $run 'accepted' | Should -Be 'changed'
        Get-LabValue $run 'hostkey' | Should -BeLike 'RSA *'
        # The accepted key stays as it is until the new one is accepted.
        Get-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'known_hosts') | Should -BeLike '* ssh-ed25519 *'
    }
}
