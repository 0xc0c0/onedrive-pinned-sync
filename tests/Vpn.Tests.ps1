# The VPN add-on, apart from the tunnel itself (which is in Tunnel.Tests.ps1): the
# setting, the questions of "pinned-sync vpn", the check, and a push that goes through
# the tunnel.
#
# The first parts stand in for the Linux distribution. The last part is a real push on a
# Linux computer (see PushEndToEnd.Tests.ps1), to a host whose name cannot be looked up,
# so that it is only reached at its address: the tunnel is stood in for, and everything
# that depends on it is real, the check of the host's identity under its name above all.

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:LabProblem = Get-LabProblem -WithServer
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    function Add-Vpn {
        # The configuration, with the address of its host on the VPN.
        param($Configuration, [string] $Address)
        $Configuration | Add-Member -NotePropertyName 'VpnAddress' -NotePropertyValue $Address -Force
        return $Configuration
    }

    function Read-Saved {
        param([string] $Path)
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $Path } { Read-PinnedSyncConfigFile -Path $Path }
    }

    function ConvertFrom-Stored {
        # What was handed to the Linux distribution for storing, as the text it stands for.
        param([string] $Value)
        if ($Value -eq '-') { return '' }
        return [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Value))
    }

    function Use-PretendDistribution {
        # A Linux distribution that answers what the tests set, and a tunnel that comes up
        # or does not, as they say.
        $script:Vpn = @{ root = 'yes'; openvpn = '/usr/sbin/openvpn'; version = 'OpenVPN 2.6.12 x86_64-pc-linux-gnu'; tun = 'yes'; conf = 'no'; auth = 'no'; keypass = 'no'; probe = 'complete' }
        $script:Manager = 'apt-get'
        $script:Logins = New-Object -TypeName 'System.Collections.Generic.Queue[string]'
        $script:Secrets = New-Object -TypeName 'System.Collections.Generic.Queue[string]'
        $script:SecretPrompts = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:HelperCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:StoredValues = $null
        $script:LoginVia = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:TunnelUp = $true
        $script:TunnelStarts = 0
        $script:TunnelStops = 0
        $script:Candidates = @()
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-VpnProfileCandidate -MockWith { $script:Candidates }
        Mock -ModuleName OneDrivePinnedSync -CommandName Read-ConsoleSecret -MockWith {
            $script:SecretPrompts.Add($Prompt)
            if ($script:Secrets.Count -eq 0) { return $null }
            return $script:Secrets.Dequeue()
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Start-PushTunnel -MockWith {
            $script:TunnelStarts++
            if ($script:TunnelUp) { return [pscustomobject]@{ Up = $true; Held = [pscustomobject]@{ Ended = $false }; Address = [string]$Configuration.VpnAddress; Problem = @() } }
            return [pscustomobject]@{ Up = $false; Held = $null; Address = ''; Problem = @('The VPN server refused the user name or the password.', 'To set the VPN up again, or to test it on its own:  pinned-sync vpn team') }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Stop-PushTunnel -MockWith { $script:TunnelStops++ }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -MockWith {
            $call = (@($Distribution, $Verb) + @($Argument | Select-Object -First 1)) -join ' '
            if ($AsRoot) { $call += ' (as root)' }
            $script:HelperCalls.Add($call)
            switch ($Verb) {
                'vpn-probe' { return (New-HelperResult -Value $script:Vpn) }
                'vpn-store' {
                    $script:StoredValues = @($Argument)
                    $script:Vpn['conf'] = 'yes'
                    return (New-HelperResult -Value @{ stored = 'yes' })
                }
                'vpn-remove' { $script:Vpn['conf'] = 'no'; return (New-HelperResult -Value @{ removed = 'yes' }) }
                'probe' {
                    $value = @{ tool = @('rsync', 'ssh', 'ssh-keygen', 'ssh-keyscan'); probe = 'complete' }
                    if ($script:Manager -ne '') { $value['manager'] = $script:Manager }
                    return (New-HelperResult -Value $value)
                }
                'install' { $script:Vpn['openvpn'] = '/usr/sbin/openvpn'; return (New-HelperResult -Value @{ installed = '0' }) }
                'login' {
                    $via = ''
                    if ($null -ne $Setting -and $Setting.ContainsKey('PINNED_SYNC_VIA')) { $via = [string]$Setting['PINNED_SYNC_VIA'] }
                    $script:LoginVia.Add($via)
                    $state = 'ok'
                    if ($script:Logins.Count -gt 0) { $state = $script:Logins.Dequeue() }
                    return (New-HelperResult -Value @{ login = $state })
                }
                default { return (New-HelperResult -ExitCode 64 -Value @{ error = "Unknown request: $Verb" }) }
            }
        }
    }
}

Describe 'The setting of the VPN add-on' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("vpn-{0}.json" -f [guid]::NewGuid().ToString('N'))
    }

    It 'is one address, kept with the configuration, and nothing else' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
            Add-Vpn (New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu') '192.0.2.10'
            New-TestConfiguration -Name 'notes' -RemotePath 'pinned-sync/notes'
        )
        $data = Get-Content -LiteralPath $script:ConfigPath -Raw | ConvertFrom-Json
        $data.configurations[0].vpn.address | Should -Be '192.0.2.10'
        @($data.configurations[0].vpn.PSObject.Properties.Name) | Should -Be @('address')
        # A configuration without the add-on has nothing about it.
        $data.configurations[1].PSObject.Properties['vpn'] | Should -BeNullOrEmpty

        $file = Read-Saved -Path $script:ConfigPath
        $file.IsValid | Should -BeTrue
        $file.Configurations[0].VpnAddress | Should -Be '192.0.2.10'
        $file.Configurations[1].VpnAddress | Should -Be ''
    }

    It 'is not taken from a file when it is not an address' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(Add-Vpn (New-TestConfiguration -Name 'team') '192.0.2.10')
        (Get-Content -LiteralPath $script:ConfigPath -Raw).Replace('192.0.2.10', 'vpn-host; id') | Set-Content -LiteralPath $script:ConfigPath
        $file = Read-Saved -Path $script:ConfigPath
        $file.IsValid | Should -BeFalse
        $file.Problems | Should -Be @("Configuration 'team' has no usable address for its Linux host on the VPN.")
    }

    It 'is shown with the configuration' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(Add-Vpn (New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu') '192.0.2.10')
        Use-ScriptedConsole
        Invoke-PinnedSyncCommand -Command 'list' -ConfigPath $script:ConfigPath | Should -Be 0
        Get-ShownText | Should -BeLike '*VPN           a tunnel inside WSL when the host does not answer (the host is at 192.0.2.10 on it)*'
    }

    It 'stays when the configuration is changed' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(Add-Vpn (New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu') '192.0.2.10')
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
            [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
        }
        # keep the folder: Enter; host, port, account, folder, names to skip: Enter each; save it: Enter
        Use-ScriptedConsole -Answer '', '', '', '', '', '', ''
        Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath | Out-Null
        (Read-Saved -Path $script:ConfigPath).Configurations[0].VpnAddress | Should -Be '192.0.2.10'
    }
}

Describe 'pinned-sync vpn' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("vpn-{0}.json" -f [guid]::NewGuid().ToString('N'))
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team' -RemoteHost 'linux-host.example.org' -WslDistribution 'Ubuntu')
        Use-PretendDistribution

        $script:Profile = Join-Path -Path $TestDrive -ChildPath 'home.ovpn'
        Set-Content -LiteralPath $script:Profile -Value @(
            'client', 'dev tun', 'remote vpn.example.org 1194', 'auth-user-pass', 'redirect-gateway def1', 'up /etc/openvpn/up.sh'
            '<ca>', 'made-up certificate', '</ca>'
        )

        function Invoke-Vpn {
            param([switch] $Off)
            Invoke-PinnedSyncCommand -Command 'vpn' -Name 'team' -ConfigPath $script:ConfigPath -Off:$Off
        }
    }

    It 'stores the profile it makes and what it signs in with, for root, saves the address, and tests the tunnel' {
        $script:Logins.Enqueue('unreachable')
        $script:Secrets.Enqueue('the secret pass word')
        # the profile: its path; user name; address of the host
        Use-ScriptedConsole -Answer $script:Profile, 'vpn-user', '192.0.2.10'
        Invoke-Vpn | Should -Be 0

        $script:Asked | Should -Be @('Path of the OpenVPN profile (a file that ends in .ovpn)', 'VPN user name', 'Address of linux-host.example.org on the VPN')
        $script:SecretPrompts | Should -Be @('VPN password')
        $script:HelperCalls | Should -Be @(
            'Ubuntu vpn-probe team (as root)'
            'Ubuntu vpn-store team (as root)'
            'Ubuntu login team'
            'Ubuntu login team'
        )
        # What went to the Linux distribution: the profile without what it leaves out,
        # and the sign-in as two lines.
        $script:StoredValues[0] | Should -Be 'team'
        ConvertFrom-Stored $script:StoredValues[1] | Should -Be "client`ndev tun`nremote vpn.example.org 1194`n<ca>`nmade-up certificate`n</ca>`n"
        ConvertFrom-Stored $script:StoredValues[2] | Should -Be "vpn-user`nthe secret pass word`n"
        $script:StoredValues[3] | Should -Be '-'

        (Read-Saved -Path $script:ConfigPath).Configurations[0].VpnAddress | Should -Be '192.0.2.10'
        # Tried without the tunnel first, then through it, at the address.
        $script:LoginVia | Should -Be @('', '192.0.2.10')
        $script:TunnelStarts | Should -Be 1
        $script:TunnelStops | Should -Be 1

        $text = Get-ShownText
        $text | Should -BeLike "*Step 1 of 4: OpenVPN inside 'Ubuntu'*OpenVPN is there: OpenVPN 2.6.12*Step 2 of 4: the VPN profile*Left out of the copy this tool uses (your profile is not changed):*lines that run a program: nothing of the kind is run here (up)*routes and name servers: only the push goes through this tunnel (redirect-gateway)*Stored inside 'Ubuntu', readable by root only.*Step 3 of 4*Step 4 of 4: the test*The tunnel is up. Testing the sign-in through it, at 192.0.2.10...*The tunnel is closed again.*The VPN add-on is ready.*"
        # The password is never shown.
        $text | Should -Not -BeLike '*the secret pass word*'
        ($script:Asked -join ' ') | Should -Not -BeLike '*the secret pass word*'
    }

    It 'does not try the tunnel while the Linux host answers without it, and keeps the settings' {
        $script:Secrets.Enqueue('x')
        Use-ScriptedConsole -Answer $script:Profile, 'vpn-user', '192.0.2.10'
        Invoke-Vpn | Should -Be 0
        $script:TunnelStarts | Should -Be 0
        (Read-Saved -Path $script:ConfigPath).Configurations[0].VpnAddress | Should -Be '192.0.2.10'
        Get-ShownText | Should -BeLike '*The Linux host answers without the tunnel right now*two connections with one profile*would cut each other off. The settings are saved.*pinned-sync vpn team'
    }

    It 'says why when the tunnel does not come up, keeps the settings, and says how to switch it off' {
        $script:Logins.Enqueue('unreachable')
        $script:Secrets.Enqueue('x')
        $script:TunnelUp = $false
        Use-ScriptedConsole -Answer $script:Profile, 'vpn-user', '192.0.2.10'
        Invoke-Vpn | Should -Be 1
        Get-ShownText | Should -BeLike '*Starting the tunnel...*The VPN server refused the user name or the password.*The settings are kept. To stop using the VPN add-on:  pinned-sync vpn team -Off'
        (Read-Saved -Path $script:ConfigPath).Configurations[0].VpnAddress | Should -Be '192.0.2.10'
        $script:TunnelStops | Should -Be 0
    }

    It 'says so when nothing answers at the address through the tunnel' {
        foreach ($state in 'unreachable', 'unreachable') { $script:Logins.Enqueue($state) }
        $script:Secrets.Enqueue('x')
        Use-ScriptedConsole -Answer $script:Profile, 'vpn-user', '192.0.2.99'
        Invoke-Vpn | Should -Be 1
        Get-ShownText | Should -BeLike "*The tunnel is closed again.*The tunnel came up, but nothing answered at 192.0.2.99. If that is not the host's address on the VPN, run this again."
        $script:TunnelStops | Should -Be 1
    }

    It 'asks for the password of a key that has one, and stores it' {
        (Get-Content -LiteralPath $script:Profile | Where-Object { $_ -ne 'auth-user-pass' }) + @('<key>', 'Proc-Type: 4,ENCRYPTED', 'made-up key text', '</key>') | Set-Content -LiteralPath $script:Profile
        $script:Secrets.Enqueue('the key word')
        Use-ScriptedConsole -Answer $script:Profile, '192.0.2.10'
        Invoke-Vpn | Should -Be 0
        $script:SecretPrompts | Should -Be @('Password of the key')
        $script:StoredValues[2] | Should -Be '-'
        ConvertFrom-Stored $script:StoredValues[3] | Should -Be "the key word`n"
        Get-ShownText | Should -Not -BeLike '*the key word*'
    }

    It 'stops when no password is given' {
        Use-ScriptedConsole -Answer $script:Profile, 'vpn-user'
        Invoke-Vpn | Should -Be 1
        $script:StoredValues | Should -BeNullOrEmpty
        Get-ShownText | Should -BeLike '*Stopped. No password was given.*'
    }

    It 'offers the profiles of the OpenVPN client on this computer' {
        $script:Candidates = @($script:Profile)
        $script:Secrets.Enqueue('x')
        Use-ScriptedConsole -Answer '1', 'vpn-user', '192.0.2.10'
        Invoke-Vpn | Should -Be 0
        $script:Asked[0] | Should -BeLike 'Which one connects to the network the Linux host is on?*'
        Get-ShownText | Should -BeLike "*OpenVPN profiles on this computer:*1) $($script:Profile)*2) Another file (type its path)*"
        $script:StoredValues | Should -Not -BeNullOrEmpty
    }

    It 'keeps the profile that is stored, when asked to, and only asks for the address' {
        $script:Vpn['conf'] = 'yes'
        Use-ScriptedConsole -Answer '', '192.0.2.10'
        Invoke-Vpn | Should -Be 0
        $script:Asked | Should -Be @('Keep it? [Y/n]', 'Address of linux-host.example.org on the VPN')
        $script:StoredValues | Should -BeNullOrEmpty
    }

    It 'refuses a profile that cannot sign in without a person, and stores nothing' {
        Add-Content -LiteralPath $script:Profile -Value 'static-challenge "Enter the code" 1'
        Use-ScriptedConsole -Answer $script:Profile
        Invoke-Vpn | Should -Be 1
        $script:StoredValues | Should -BeNullOrEmpty
        Get-ShownText | Should -BeLike '*This profile cannot be used:*one-time code at every sign-in*pinned-sync vpn team'
        (Read-Saved -Path $script:ConfigPath).Configurations[0].VpnAddress | Should -Be ''
    }

    It 'says that WSL 2 is needed where the distribution has no tunnel device' {
        $script:Vpn['tun'] = 'no'
        Use-ScriptedConsole
        Invoke-Vpn | Should -Be 1
        Get-ShownText | Should -BeLike "*'Ubuntu' has no tunnel device, which means it runs as WSL 1. The VPN add-on needs WSL 2.*wsl --set-version Ubuntu 2*"
        $script:Asked.Count | Should -Be 0
    }

    It 'offers to install OpenVPN where it is missing, as root, and carries on' {
        $script:Vpn['openvpn'] = ''
        $script:Secrets.Enqueue('x')
        # install it: Enter
        Use-ScriptedConsole -Answer '', $script:Profile, 'vpn-user', '192.0.2.10'
        Invoke-Vpn | Should -Be 0
        $script:Asked[0] | Should -Be 'Install it now? [Y/n]'
        $script:HelperCalls | Should -Contain 'Ubuntu install openvpn (as root)'
        Get-ShownText | Should -BeLike "*OpenVPN is not installed inside 'Ubuntu'.*Installing openvpn in 'Ubuntu'.*Installed.*OpenVPN is there:*"
    }

    It 'says how to install OpenVPN by hand where it cannot do that itself' {
        $script:Vpn['openvpn'] = ''
        $script:Manager = ''
        Use-ScriptedConsole
        Invoke-Vpn | Should -Be 1
        Get-ShownText | Should -BeLike "*Start 'Ubuntu' and install the package openvpn*"
        $script:Asked.Count | Should -Be 0
    }

    It 'wants SSH to be set up first' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team')
        Use-ScriptedConsole
        Invoke-Vpn | Should -Be 1
        Get-ShownText | Should -BeLike '*SSH is not set up for this configuration yet. Do that first:  pinned-sync ssh team*'
        $script:HelperCalls.Count | Should -Be 0
    }

    It 'switches the add-on off: the stored profile is deleted as root, and the address is gone' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(Add-Vpn (New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu') '192.0.2.10')
        Use-ScriptedConsole
        Invoke-Vpn -Off | Should -Be 0
        $script:HelperCalls | Should -Be @('Ubuntu vpn-remove team (as root)')
        (Read-Saved -Path $script:ConfigPath).Configurations[0].VpnAddress | Should -Be ''
        Get-ShownText | Should -BeLike "*The VPN add-on is off for 'team'.*"
    }

    It 'deletes the stored profile with the configuration' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(Add-Vpn (New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu') '192.0.2.10')
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -ParameterFilter { $Verb -eq 'remove' } -MockWith { New-HelperResult -Value @{ removed = 'yes' } }
        # remove it: y; its key too: Enter
        Use-ScriptedConsole -Answer 'y', ''
        Invoke-PinnedSyncCommand -Command 'remove' -Name 'team' -ConfigPath $script:ConfigPath | Should -Be 0
        $script:HelperCalls | Should -Contain 'Ubuntu vpn-remove team (as root)'
        Get-ShownText | Should -BeLike '*The key was deleted.*Its VPN profile was deleted.*'
    }
}

Describe 'The check, about the VPN add-on' {
    BeforeEach {
        $script:Source = Join-Path -Path $TestDrive -ChildPath 'Team Site - Documents'
        New-Item -Path $script:Source -ItemType Directory -Force | Out-Null
        $script:Configuration = Add-Vpn (New-TestConfiguration -Name 'team' -Source $script:Source -Library $script:Source -WslDistribution 'Ubuntu') '192.0.2.10'
        Use-PretendDistribution
        $script:Vpn['conf'] = 'yes'
        $script:Reach = 'no'
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
            [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'a.docx'; Attributes = 525344; Message = '' }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -ParameterFilter { $Verb -eq 'inspect' } -MockWith {
            $through = ($null -ne $Setting -and $Setting.ContainsKey('PINNED_SYNC_VIA'))
            $script:HelperCalls.Add("inspect through=$through")
            if ($through -or $script:Reach -eq 'yes') {
                return (New-HelperResult -Value @{ path = '/mnt/c/x'; visible = 'yes'; key = 'yes'; identity = 'yes'; reach = 'yes'; login = 'ok' })
            }
            return (New-HelperResult -Value @{ path = '/mnt/c/x'; visible = 'yes'; key = 'yes'; identity = 'yes'; reach = 'no'; login = 'skipped'; detail = 'ssh: connect to host linux-host.example.org port 22: Connection timed out' })
        }

        function Get-Checks {
            $tools = @{ Ubuntu = [pscustomobject]@{ Answered = $true; Missing = @(); Manager = $script:Manager } }
            $results = @(InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $script:Configuration; ToolState = $tools } {
                    Get-ConfigurationPrerequisite -Configuration $Configuration -Library @() -WslUsable $true -DistributionName @('Ubuntu') -ToolState $ToolState
                })
            $table = @{}
            foreach ($item in $results) { $table[[string]$item.Id] = $item }
            $table['order'] = @($results | ForEach-Object { [string]$_.Id })
            return $table
        }
    }

    It 'has nothing to say about it for a configuration that does not use it' {
        $script:Configuration.VpnAddress = ''
        (Get-Checks)['order'] | Should -Be @('source-folder', 'pinned-files', 'wsl-source', 'remote-host', 'ssh-setup', 'ssh-login')
        $script:TunnelStarts | Should -Be 0
    }

    It 'brings the tunnel up when the host does not answer, makes its checks through it, and closes it' {
        $checks = Get-Checks
        $checks['order'] | Should -Be @('source-folder', 'pinned-files', 'wsl-source', 'vpn-tunnel', 'remote-host', 'ssh-setup', 'ssh-login')
        $checks['vpn-tunnel'].Status | Should -Be 'OK'
        $checks['vpn-tunnel'].Name | Should -Be 'VPN tunnel inside WSL'
        ($checks['vpn-tunnel'].Detail -join ' ') | Should -BeLike '*does not answer from here, so the tunnel was tried: it came up, and was closed again*at 192.0.2.10.'
        $checks['remote-host'].Status | Should -Be 'OK'
        ($checks['remote-host'].Detail -join ' ') | Should -Be 'An SSH server answers at linux-host.example.org port 22, through the VPN tunnel.'
        $checks['ssh-login'].Status | Should -Be 'OK'
        $script:TunnelStarts | Should -Be 1
        $script:TunnelStops | Should -Be 1
        @($script:HelperCalls | Where-Object { $_ -like 'inspect*' }) | Should -Be @('inspect through=False', 'inspect through=True')
    }

    It 'does not try the tunnel when the host answers without it' {
        $script:Reach = 'yes'
        $checks = Get-Checks
        $checks['vpn-tunnel'].Status | Should -Be 'OK'
        ($checks['vpn-tunnel'].Detail -join ' ') | Should -BeLike 'Not needed right now: the Linux host answers without it.*'
        ($checks['remote-host'].Detail -join ' ') | Should -Be 'An SSH server answers at linux-host.example.org port 22.'
        $script:TunnelStarts | Should -Be 0
    }

    It 'says why when the tunnel does not come up' {
        $script:TunnelUp = $false
        $checks = Get-Checks
        $checks['vpn-tunnel'].Status | Should -Be 'ActionNeeded'
        ($checks['vpn-tunnel'].Detail -join ' ') | Should -BeLike 'The Linux host does not answer from here, and the tunnel did not come up.*The VPN server refused the user name or the password.*'
        $checks['vpn-tunnel'].Fix | Should -Be 'Run:  pinned-sync vpn team'
        $checks['remote-host'].Status | Should -Be 'ActionNeeded'
        $script:TunnelStops | Should -Be 0
    }

    It 'wants <Case>' -ForEach @(
        @{ Case = 'a profile, where none is stored'; Key = 'conf'; Value = 'no'; Like = "No VPN profile is stored for this configuration inside 'Ubuntu'."; Fix = 'Run:  pinned-sync vpn team' }
        @{ Case = 'WSL 2, where there is no tunnel device'; Key = 'tun'; Value = 'no'; Like = "*runs as WSL 1. The VPN add-on needs WSL 2."; Fix = 'In a terminal run:  wsl --set-version Ubuntu 2' }
        @{ Case = 'OpenVPN, where it is not installed'; Key = 'openvpn'; Value = ''; Like = "OpenVPN is not installed inside 'Ubuntu'."; Fix = "Start 'Ubuntu' and install the package openvpn*" }
    ) {
        $script:Vpn[$Key] = $Value
        $check = (Get-Checks)['vpn-tunnel']
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike $Like
        $check.Fix | Should -BeLike $Fix
        $script:TunnelStarts | Should -Be 0
    }

    It 'offers to install OpenVPN where it can' {
        $script:Vpn['openvpn'] = ''
        $check = (Get-Checks)['vpn-tunnel']
        @($check.Repair).Count | Should -Be 1
        $check.Repair[0].Kind | Should -Be 'Packages'
        $check.Repair[0].Package | Should -Be @('openvpn')
        $script:Manager = ''
        @((Get-Checks)['vpn-tunnel'].Repair).Count | Should -Be 0
    }
}

Describe 'A push through the VPN tunnel' -Skip:($script:LabProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        $script:ConfigPath = Join-Path -Path $script:Lab -ChildPath 'config.json'
        Start-LabServer -NoPenalty
        $script:Verifier = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'linux') -ChildPath 'pinned-sync-verify'
        # A name that is certain not to be found, as the name of a host is not that only
        # the VPN knows.
        $script:HiddenName = 'linux-host.invalid'

        function Use-PushComputer {
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
            Use-LabWsl
            Use-LabSource
            Use-ScriptedConsole
            $script:TunnelUp = $true
            $script:TunnelStarts = 0
            $script:TunnelStops = 0
            Mock -ModuleName OneDrivePinnedSync -CommandName Start-PushTunnel -MockWith {
                $script:TunnelStarts++
                if ($script:TunnelUp) { return [pscustomobject]@{ Up = $true; Held = [pscustomobject]@{ Ended = $false }; Address = [string]$Configuration.VpnAddress; Problem = @() } }
                return [pscustomobject]@{ Up = $false; Held = $null; Address = ''; Problem = @('The VPN server did not answer:', '  TLS Error: TLS key negotiation failed to occur within 60 seconds') }
            }
            Mock -ModuleName OneDrivePinnedSync -CommandName Stop-PushTunnel -MockWith { $script:TunnelStops++ }
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-PushTunnel -MockWith { $true }
        }

        function New-HiddenSetup {
            # A configuration that is ready to push, and whose host is then known by a
            # name that cannot be looked up: it is only reached at its address.
            param([string] $Name, [switch] $Reachable)
            $source = Join-Path -Path (Join-Path -Path $script:Lab -ChildPath 'Contoso') -ChildPath "$Name - Documents"
            foreach ($path in 'General/minutes.txt', 'General/notes.txt') {
                $full = Join-Path -Path $source -ChildPath $path
                [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
                [System.IO.File]::WriteAllText($full, "content of $path")
            }
            $configuration = New-LabConfiguration -Name $Name -Source $source -ConfigPath $script:ConfigPath
            if (-not $Reachable) {
                # The identity that was accepted, under the name instead of the address.
                $known = Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath $Name) -ChildPath 'known_hosts'
                $line = [string](Get-Content -LiteralPath $known | Select-Object -First 1)
                $line | Should -BeLike "``[127.0.0.1``]:$($script:Port) *"
                Set-Content -LiteralPath $known -Value ($line -replace '^\[127\.0\.0\.1\]', "[$($script:HiddenName)]")
                $configuration.RemoteHost = $script:HiddenName
            }
            $configuration = Add-Vpn $configuration '127.0.0.1'
            $others = @(Get-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Where-Object { $_.Name -ne $Name })
            Save-TestConfiguration -Path $script:ConfigPath -Configuration (@($others) + @($configuration))
            return $source
        }

        function Invoke-LabPush {
            param([string] $Name)
            $script:Shown.Clear()
            Invoke-PinnedSyncPush -Name $Name -ConfigPath $script:ConfigPath
        }

        function Assert-Copied {
            param([string] $Name, [string] $Source)
            $destination = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath $Name
            foreach ($path in 'General/minutes.txt', 'General/notes.txt') {
                Get-Content -LiteralPath (Join-Path -Path $destination -ChildPath $path) -Raw | Should -Be "content of $path"
            }
            $verify = Invoke-Lab -FilePath 'python3' -ArgumentList @($script:Verifier, $destination)
            $verify.ExitCode | Should -Be 0 -Because ($verify.Output -join "`n")
        }
    }

    AfterAll {
        Stop-LabServer
    }

    It 'starts the tunnel when the host does not answer, goes through it at the address, and closes it' {
        Use-PushComputer
        $source = New-HiddenSetup -Name 'hidden'
        $outcome = Invoke-LabPush -Name 'hidden'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        $script:TunnelStarts | Should -Be 1
        $script:TunnelStops | Should -Be 1
        $text = Get-ShownText
        $text | Should -BeLike '*Connecting to the Linux host...*It does not answer from here. Starting the VPN tunnel inside WSL...*The tunnel is up. The Linux host is reached through it, at 127.0.0.1.*Done. The copy holds what the source holds*The VPN tunnel is closed.'
        Assert-Copied -Name 'hidden' -Source $source

        # Every request after the first went to the address, and none to the name.
        $log = Get-Content -LiteralPath (Join-Path -Path $script:Lab -ChildPath 'sshd.log') -Raw
        $log | Should -Not -BeLike "*$($script:HiddenName)*"
    }

    It 'holds the host to the identity that was accepted under its name' {
        Use-PushComputer
        $null = New-HiddenSetup -Name 'strict'
        # Another host at that address: the identity on record is for another name.
        $known = Join-Path -Path (Join-Path -Path $script:StateRoot -ChildPath 'strict') -ChildPath 'known_hosts'
        (Get-Content -LiteralPath $known) -replace [regex]::Escape("[$($script:HiddenName)]"), '[another-host.invalid]' | Set-Content -LiteralPath $known
        $outcome = Invoke-LabPush -Name 'strict'
        $outcome.Pushed | Should -BeFalse
        Get-ShownText | Should -BeLike '*The tunnel is up.*does not show the identity that was accepted during setup*pinned-sync ssh strict*Nothing was changed at the destination.*'
        # The tunnel is closed all the same.
        $script:TunnelStops | Should -Be 1
    }

    It 'does not start the tunnel when the host answers without it' {
        Use-PushComputer
        $source = New-HiddenSetup -Name 'direct' -Reachable
        $outcome = Invoke-LabPush -Name 'direct'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        $script:TunnelStarts | Should -Be 0
        $script:TunnelStops | Should -Be 0
        Get-ShownText | Should -Not -BeLike '*tunnel*'
        Assert-Copied -Name 'direct' -Source $source
    }

    It 'says why when the tunnel does not come up, and changes nothing' {
        Use-PushComputer
        $null = New-HiddenSetup -Name 'down'
        $script:TunnelUp = $false
        $outcome = Invoke-LabPush -Name 'down'
        $outcome.Pushed | Should -BeFalse
        $outcome.Problem | Should -Be 'The Linux host does not answer, and the VPN tunnel did not come up.'
        Get-ShownText | Should -BeLike '*Starting the VPN tunnel inside WSL...*The VPN server did not answer:*TLS key negotiation failed*Nothing was changed at the destination.*Not pushed: The Linux host does not answer, and the VPN tunnel did not come up.'
        $script:TunnelStops | Should -Be 0
    }

    It 'uses the tunnel that is up for a second attempt, and closes it once' {
        Use-PushComputer
        $source = New-HiddenSetup -Name 'twice'
        # A file changes while the first attempt copies, so the push starts again.
        $script:LabBeforeListing = {
            param($Count)
            if ($Count -eq 2) { [System.IO.File]::WriteAllText((Join-Path -Path $source -ChildPath 'General/notes.txt'), 'content of General/notes.txt') ; [System.IO.File]::AppendAllText((Join-Path -Path $source -ChildPath 'General/late.txt'), 'late') }
        }
        $outcome = Invoke-LabPush -Name 'twice'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        Get-ShownText | Should -BeLike '*Files in the source were changing. Starting again, once.*Done.*The VPN tunnel is closed.'
        $script:TunnelStarts | Should -Be 1
        $script:TunnelStops | Should -Be 1
    }

    It 'tests the sign-in through the tunnel, at the address' {
        Use-PushComputer
        $null = New-HiddenSetup -Name 'signin'
        $configuration = @(Get-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Where-Object { $_.Name -eq 'signin' })[0]
        $direct = InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration } { Test-RemoteLogin -Distribution 'Ubuntu' -Configuration $Configuration }
        $direct.State | Should -Be 'unreachable'
        $through = InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration } { Test-RemoteLogin -Distribution 'Ubuntu' -Configuration $Configuration -Via '127.0.0.1' }
        $through.State | Should -Be 'ok' -Because ($through.Detail -join ' | ')
    }
}
