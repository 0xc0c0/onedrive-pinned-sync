# The VPN add-on: starting and stopping the tunnel.
#
# The first part stands in for the Linux distribution and tests what is made of its
# answers. It runs everywhere.
#
# The second part is the real thing, on Linux: an OpenVPN server that tests/vpn-lab.sh
# sets up in a network of its own on this computer, and the helper script run as root
# (through sudo, where wsl.exe --user root would run it) to bring a tunnel to it up and
# down. It needs root without a password, openvpn, ip, openssl and python3, and changes
# this computer's network while it runs: one network namespace, one pair of virtual
# network cards, and the tunnel. So it runs only where PINNED_SYNC_VPN_TESTS is 1, as in
# CI. What it makes as root is under /tmp and is removed again.
#
# The same on Windows, through wsl.exe, is in Wsl.Tests.ps1.

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:RealProblem = 'PINNED_SYNC_VPN_TESTS is not 1'
    if ($env:PINNED_SYNC_VPN_TESTS -eq '1') {
        $script:RealProblem = ''
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
            # On Windows the real tunnel is tested through wsl.exe, in Wsl.Tests.ps1.
            $script:RealProblem = 'it needs a Linux computer'
        }
        else {
            foreach ($tool in 'sudo', 'openvpn', 'ip', 'openssl', 'python3', 'pgrep') {
                if ($script:RealProblem -eq '' -and -not (Get-Command -Name $tool -CommandType Application -ErrorAction SilentlyContinue)) {
                    $script:RealProblem = "$tool is not installed"
                }
            }
            if ($script:RealProblem -eq '') {
                & sudo -n true 2>$null
                if ($LASTEXITCODE -ne 0) { $script:RealProblem = 'sudo asks for a password' }
            }
            if ($script:RealProblem -ne '') {
                throw "PINNED_SYNC_VPN_TESTS is set, but the tests of a real tunnel cannot run here: $($script:RealProblem)."
            }
        }
    }
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    function New-VpnConfiguration {
        param([string] $Name = 'team', [string] $Address = '192.0.2.10')
        $configuration = New-TestConfiguration -Name $Name -WslDistribution 'Ubuntu'
        $configuration | Add-Member -NotePropertyName 'VpnAddress' -NotePropertyValue $Address
        return $configuration
    }

    function Start-Tunnel {
        param($Configuration, [int] $LimitSeconds = 120)
        InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $Configuration; LimitSeconds = $LimitSeconds } {
            Start-PushTunnel -Configuration $Configuration -LimitSeconds $LimitSeconds
        }
    }

    function Stop-Tunnel {
        param($Tunnel)
        InModuleScope OneDrivePinnedSync -Parameters @{ Tunnel = $Tunnel } { Stop-PushTunnel -Tunnel $Tunnel }
    }
}

Describe 'Starting the tunnel, with the Linux distribution stood in for' {
    BeforeEach {
        # What the helper script prints, a line at a time, then silence.
        $script:Lines = New-Object -TypeName 'System.Collections.Generic.Queue[string]'
        $script:StartedWith = $null
        $script:Stopped = 0
        Mock -ModuleName OneDrivePinnedSync -CommandName Start-HeldWsl -MockWith {
            $script:StartedWith = [pscustomobject]@{ Distribution = $Distribution; AsRoot = [bool]$AsRoot; InputText = $InputText }
            return [pscustomobject]@{ Process = $null; Input = $null; Errors = $null; Pending = $null; Ended = $false }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Read-HeldLine -MockWith {
            if ($script:Lines.Count -eq 0) {
                $Held.Ended = $true
                return $null
            }
            return $script:Lines.Dequeue()
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Stop-HeldProcess -MockWith { $script:Stopped++ }
    }

    It 'asks for the tunnel as root, for the configuration, with a route to the address and nothing else' {
        foreach ($line in '@@vpn=up', '@@waited=4') { $script:Lines.Enqueue($line) }
        $tunnel = Start-Tunnel -Configuration (New-VpnConfiguration) -LimitSeconds 600
        $tunnel.Up | Should -BeTrue
        $tunnel.Address | Should -Be '192.0.2.10'
        $tunnel.Problem | Should -BeNullOrEmpty
        $script:StartedWith.Distribution | Should -Be 'Ubuntu'
        $script:StartedWith.AsRoot | Should -BeTrue
        $lines = $script:StartedWith.InputText -split "`n"
        $lines[1] | Should -BeExactly "set -- 'vpn-hold' 'team' '192.0.2.10' '600'"
        # The script is told that this side holds its input: that is what the tunnel hangs on.
        $lines[2] | Should -BeExactly "PINNED_SYNC_GUARD='1'"
        # It is kept: nothing was stopped.
        $script:Stopped | Should -Be 0
    }

    It 'says why the tunnel did not come up: <Cause>' -ForEach @(
        @{ Cause = 'login'; Like = 'The VPN server refused the user name or the password.*pinned-sync vpn team' }
        @{ Cause = 'keypass'; Like = 'The password for the key in the VPN profile is not the right one.*' }
        @{ Cause = 'asks'; Like = 'The VPN asked a question, for a password or a code*' }
        @{ Cause = 'device'; Like = 'The Linux distribution could not make a tunnel device. The VPN add-on needs WSL 2.*what OpenVPN said' }
        @{ Cause = 'profile'; Like = 'OpenVPN does not accept the profile:*what OpenVPN said*pinned-sync vpn team' }
        @{ Cause = 'server'; Like = 'The VPN server did not answer:*what OpenVPN said' }
        @{ Cause = 'unknown'; Like = 'OpenVPN did not connect:*what OpenVPN said*pinned-sync vpn team' }
    ) {
        foreach ($line in '@@vpn=failed', '@@ended=ended', "@@cause=$Cause", '@@detail=what OpenVPN said') { $script:Lines.Enqueue($line) }
        $tunnel = Start-Tunnel -Configuration (New-VpnConfiguration)
        $tunnel.Up | Should -BeFalse
        ($tunnel.Problem -join ' ') | Should -BeLike $Like
        # What was started is ended again.
        $script:Stopped | Should -Be 1
    }

    It 'passes on what the helper script said when it could not start OpenVPN at all' {
        $script:Lines.Enqueue('@@error=No VPN profile is stored for this configuration inside the Linux distribution.')
        $tunnel = Start-Tunnel -Configuration (New-VpnConfiguration)
        $tunnel.Up | Should -BeFalse
        $tunnel.Problem | Should -Be @('No VPN profile is stored for this configuration inside the Linux distribution.', 'To set the VPN up again, or to test it on its own:  pinned-sync vpn team')
    }

    It 'does not take silence for a tunnel' {
        $tunnel = Start-Tunnel -Configuration (New-VpnConfiguration)
        $tunnel.Up | Should -BeFalse
        $tunnel.Problem[0] | Should -Be 'The Linux distribution did not say whether the VPN tunnel came up.'
        $script:Stopped | Should -Be 1
    }

    It 'says so when wsl.exe could not be started' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Start-HeldWsl -MockWith { $null }
        $tunnel = Start-Tunnel -Configuration (New-VpnConfiguration)
        $tunnel.Up | Should -BeFalse
        $tunnel.Problem[0] | Should -Be 'wsl.exe could not be started for the VPN tunnel.'
    }

    It 'lets go of the tunnel with the word the helper script waits for' {
        $script:Final = $null
        Mock -ModuleName OneDrivePinnedSync -CommandName Stop-HeldProcess -MockWith { $script:Final = $FinalText }
        foreach ($line in '@@vpn=up') { $script:Lines.Enqueue($line) }
        $tunnel = Start-Tunnel -Configuration (New-VpnConfiguration)
        Stop-Tunnel -Tunnel $tunnel
        $script:Final | Should -Be "release`n"
        # And nothing happens for a tunnel that never was.
        { Stop-Tunnel -Tunnel $null } | Should -Not -Throw
    }
}

Describe 'A program whose input is held open' {
    BeforeAll {
        $script:Shell = (Get-Process -Id $PID).Path
        $script:Waiter = Join-Path -Path $TestDrive -ChildPath 'waiter.ps1'
        Set-Content -LiteralPath $script:Waiter -Value @'
[Console]::Out.WriteLine('ready')
while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ($line -eq 'release') { [Console]::Out.WriteLine('released'); exit 0 }
    [Console]::Out.WriteLine("heard=$line")
}
[Console]::Out.WriteLine('closed')
exit 0
'@

        function Start-Waiter {
            param([string] $InputText = '')
            InModuleScope OneDrivePinnedSync -Parameters @{ Shell = $script:Shell; Script = $script:Waiter; InputText = $InputText } {
                Start-HeldProcess -FilePath $Shell -ArgumentList @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Script) -InputText $InputText
            }
        }

        function Read-Line {
            param($Held, [int] $Milliseconds = 30000)
            InModuleScope OneDrivePinnedSync -Parameters @{ Held = $Held; Milliseconds = $Milliseconds } { Read-HeldLine -Held $Held -TimeoutMilliseconds $Milliseconds }
        }
    }

    It 'gets what it is sent at the start, answers line by line, and goes on running' {
        $held = Start-Waiter -InputText "first`n"
        try {
            Read-Line $held | Should -Be 'ready'
            Read-Line $held | Should -Be 'heard=first'
            # Nothing more comes, and it is still there.
            Read-Line $held -Milliseconds 500 | Should -BeNullOrEmpty
            InModuleScope OneDrivePinnedSync -Parameters @{ Held = $held } { Test-HeldProcess -Held $Held } | Should -BeTrue
        }
        finally {
            $said = @(InModuleScope OneDrivePinnedSync -Parameters @{ Held = $held } { Stop-HeldProcess -Held $Held -FinalText "release`n" -WaitSeconds 30 })
        }
        $said | Should -Contain 'released'
    }

    It 'sees its input close when it is let go of without a word' {
        $held = Start-Waiter
        Read-Line $held | Should -Be 'ready'
        $said = @(InModuleScope OneDrivePinnedSync -Parameters @{ Held = $held } { Stop-HeldProcess -Held $Held -WaitSeconds 30 })
        $said | Should -Contain 'closed'
    }

    It 'returns nothing for a program that cannot be started' {
        $held = InModuleScope OneDrivePinnedSync { Start-HeldProcess -FilePath 'no-such-program-for-pinned-sync' }
        $held | Should -BeNullOrEmpty
    }
}

Describe 'A real tunnel, to an OpenVPN server on this computer (Linux, as root)' -Skip:($script:RealProblem -ne '') {
    BeforeAll {
        $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
        # Below /tmp, not in the test folder: what root makes there, only root removes.
        $script:LabFolder = "/tmp/pinned-sync-vpn-lab-$id"
        $script:RootHome = "/tmp/pinned-sync-vpn-root-$id"
        $script:Name = "zz-vpn-test-$id"
        $script:LabScript = Join-Path -Path $PSScriptRoot -ChildPath 'vpn-lab.sh'
        $script:Stored = "$($script:RootHome)/.config/onedrive-pinned-sync/$($script:Name)"

        function Invoke-AsRoot {
            # A program run as root, with root's home folder for these tests.
            param([string[]] $ArgumentList, [string] $InputText = '', [int] $TimeoutSeconds = 120)
            Invoke-Lab -FilePath 'sudo' -ArgumentList (@('-n', 'env', "HOME=$($script:RootHome)") + $ArgumentList) -InputText $InputText -TimeoutSeconds $TimeoutSeconds
        }

        function Use-RootLab {
            # In place of wsl.exe --user root: the helper script is run here, as root.
            Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -MockWith {
                if (($ArgumentList -join ' ') -notlike '*--user root*') { throw "A request that is not made as root: $($ArgumentList -join ' ')" }
                $limit = 120
                if ($TimeoutSeconds) { $limit = $TimeoutSeconds }
                Invoke-Lab -FilePath 'sudo' -ArgumentList @('-n', 'env', "HOME=$($script:RootHome)", 'sh', '-s') -InputText ([string]$InputText) -TimeoutSeconds $limit -HoldInput:([bool]$HoldInput)
            }
            Mock -ModuleName OneDrivePinnedSync -CommandName Start-HeldWsl -MockWith {
                & (Get-Module -Name OneDrivePinnedSync) {
                    param($Text, $RootHome)
                    Start-HeldProcess -FilePath 'sudo' -ArgumentList @('-n', 'env', "HOME=$RootHome", 'sh', '-s') -InputText $Text
                } $InputText $script:RootHome
            }
        }

        function Test-Reached {
            # Whether what stands in for the Linux host answers, from this computer.
            $probe = "import socket, sys`ns = socket.socket()`ns.settimeout(3)`nsys.exit(0 if s.connect_ex(('$($script:Address)', $($script:Port))) == 0 else 1)`n"
            return ((Invoke-Lab -FilePath 'python3' -ArgumentList @('-c', $probe) -TimeoutSeconds 30).ExitCode -eq 0)
        }

        function Get-ClientCount {
            # OpenVPN processes that run the profile stored for these tests.
            $found = Invoke-Lab -FilePath 'pgrep' -ArgumentList @('-f', '--', "openvpn --config $($script:Stored)/vpn.conf")
            return @($found.Output | Where-Object { $_ -match '^[0-9]+$' }).Count
        }

        function Save-Profile {
            # What "pinned-sync vpn" does with a profile: make the one to use, store it as root.
            param([string] $Text)
            $made = InModuleScope OneDrivePinnedSync -Parameters @{ Text = $Text } { ConvertTo-TunnelProfile -Text $Text }
            $made.Problems | Should -BeNullOrEmpty
            $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($made.Text))
            $run = InModuleScope OneDrivePinnedSync -Parameters @{ Name = $script:Name; Profile = $encoded } {
                Invoke-WslHelper -Distribution 'Ubuntu' -AsRoot -Verb 'vpn-store' -Argument @($Name, $Profile, '-', '-') -TimeoutSeconds 60
            }
            $run.ExitCode | Should -Be 0 -Because (($run.Values['error'] + $run.Other) -join ' | ')
            return $made
        }

        $up = Invoke-Lab -FilePath 'sudo' -ArgumentList @('-n', 'sh', $script:LabScript, 'up', $script:LabFolder, [System.Environment]::UserName) -TimeoutSeconds 120
        $values = @{}
        foreach ($line in @($up.Output)) { if ([string]$line -cmatch '^([a-z]+)=(.*)$') { $values[$Matches[1]] = $Matches[2] } }
        if ($values['ready'] -ne 'yes') { throw "The VPN for the tests could not be set up: $($up.Output -join ' | ')" }
        $script:Address = [string]$values['address']
        $script:Port = [int]$values['port']
        $script:ProfileText = [System.IO.File]::ReadAllText([string]$values['profile'])
        $script:Configuration = New-VpnConfiguration -Name $script:Name -Address $script:Address
    }

    AfterAll {
        if ($script:LabFolder -like '/tmp/pinned-sync-vpn-lab-*') {
            $null = Invoke-Lab -FilePath 'sudo' -ArgumentList @('-n', 'sh', $script:LabScript, 'down', $script:LabFolder) -TimeoutSeconds 120
        }
        if ($script:RootHome -like '/tmp/pinned-sync-vpn-root-*') {
            $null = Invoke-Lab -FilePath 'sudo' -ArgumentList @('-n', 'rm', '-rf', $script:RootHome)
        }
    }

    BeforeEach {
        Use-RootLab
    }

    It 'cannot reach what is behind the VPN without a tunnel' {
        Test-Reached | Should -BeFalse
    }

    It 'stores the profile it made for root only, without the lines it leaves out' {
        $made = Save-Profile -Text $script:ProfileText
        @($made.LeftOut | ForEach-Object { $_.Name }) | Should -Be @('redirect-gateway', 'dhcp-option', 'script-security', 'up', 'block-outside-dns', 'verb')

        $look = Invoke-AsRoot -ArgumentList @('sh', '-c', "stat -c '%a %U' '$($script:Stored)/vpn.conf' '$($script:Stored)'; grep -c -e redirect-gateway -e '^up ' -e script-security '$($script:Stored)/vpn.conf'")
        $look.Output | Should -Be @('600 root', '700 root', '0')

        $state = InModuleScope OneDrivePinnedSync -Parameters @{ Name = $script:Name } { Get-VpnState -Distribution 'Ubuntu' -Name $Name }
        $state.Answered | Should -BeTrue
        $state.Root | Should -BeTrue
        $state.OpenVpn | Should -BeTrue
        $state.Tunnel | Should -BeTrue
        $state.Profile | Should -BeTrue
        $state.Login | Should -BeFalse
    }

    It 'brings the tunnel up, reaches the host through it and nothing else, and takes it down again' {
        $null = Save-Profile -Text $script:ProfileText
        $routeBefore = (Invoke-Lab -FilePath 'ip' -ArgumentList @('route', 'show', 'default')).Output -join ' | '

        $tunnel = Start-Tunnel -Configuration $script:Configuration
        try {
            $tunnel.Up | Should -BeTrue -Because ($tunnel.Problem -join ' | ')
            Test-Reached | Should -BeTrue
            Get-ClientCount | Should -Be 1
            # The profile asked for all traffic to go through the VPN. It does not: the way
            # out of this computer is what it was, and the one route is to the host.
            ((Invoke-Lab -FilePath 'ip' -ArgumentList @('route', 'show', 'default')).Output -join ' | ') | Should -Be $routeBefore
            ((Invoke-Lab -FilePath 'ip' -ArgumentList @('route', 'show', '0.0.0.0/1')).Output -join '') | Should -Be ''
            ((Invoke-Lab -FilePath 'ip' -ArgumentList @('route', 'get', $script:Address)).Output -join ' ') | Should -Match ' dev tun'
        }
        finally {
            Stop-Tunnel -Tunnel $tunnel
        }
        Get-ClientCount | Should -Be 0
        Test-Reached | Should -BeFalse
    }

    It 'takes the tunnel down when the side that holds it goes away without a word' {
        $null = Save-Profile -Text $script:ProfileText
        $tunnel = Start-Tunnel -Configuration $script:Configuration
        $tunnel.Up | Should -BeTrue -Because ($tunnel.Problem -join ' | ')
        Test-Reached | Should -BeTrue

        # What the helper script sees when the tool is stopped, or its window is closed:
        # its input closes. No "release" is said.
        $tunnel.Held.Input.Close()
        $gone = $false
        for ($waited = 0; $waited -lt 40 -and -not $gone; $waited++) {
            Start-Sleep -Milliseconds 500
            $gone = ((Get-ClientCount) -eq 0)
        }
        $gone | Should -BeTrue
        Test-Reached | Should -BeFalse
        Stop-Tunnel -Tunnel $tunnel
    }

    It 'takes the tunnel down by itself when the time it was given is up' {
        $null = Save-Profile -Text $script:ProfileText
        $tunnel = Start-Tunnel -Configuration $script:Configuration -LimitSeconds 30
        try {
            $tunnel.Up | Should -BeTrue -Because ($tunnel.Problem -join ' | ')
            $gone = $false
            for ($waited = 0; $waited -lt 50 -and -not $gone; $waited++) {
                Start-Sleep -Seconds 1
                $gone = ((Get-ClientCount) -eq 0)
            }
            $gone | Should -BeTrue
        }
        finally {
            Stop-Tunnel -Tunnel $tunnel
        }
    }

    It 'says that OpenVPN does not accept a profile, and leaves nothing running' {
        $null = Save-Profile -Text ($script:ProfileText + "`nno-such-setting-of-openvpn 1`n")
        $tunnel = Start-Tunnel -Configuration $script:Configuration
        $tunnel.Up | Should -BeFalse
        ($tunnel.Problem -join ' ') | Should -BeLike 'OpenVPN does not accept the profile:*no-such-setting-of-openvpn*'
        Get-ClientCount | Should -Be 0
    }

    It 'says so when no profile is stored, and removes what it stored when asked' {
        $null = Save-Profile -Text $script:ProfileText
        $removed = InModuleScope OneDrivePinnedSync -Parameters @{ Name = $script:Name } { Invoke-WslHelper -Distribution 'Ubuntu' -AsRoot -Verb 'vpn-remove' -Argument @($Name) }
        $removed.Values['removed'][0] | Should -Be 'yes'
        (Invoke-AsRoot -ArgumentList @('sh', '-c', "ls '$($script:Stored)' 2>/dev/null | wc -l")).Output | Should -Be @('0')

        $tunnel = Start-Tunnel -Configuration $script:Configuration
        $tunnel.Up | Should -BeFalse
        $tunnel.Problem[0] | Should -Be 'No VPN profile is stored for this configuration inside the Linux distribution.'
    }
}
