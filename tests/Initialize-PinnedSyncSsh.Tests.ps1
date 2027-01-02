BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    # Not a real key: the right shape, with a made-up body.
    $script:PublicKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIexamplekeyexamplekeyexamplekeyexamplekeyexa onedrive-pinned-sync:team'

    function Read-SavedFile {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:ConfigPath } { Read-PinnedSyncConfigFile -Path $Path }
    }
}

Describe 'Initialize-PinnedSyncSsh' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("ssh-{0}.json" -f [guid]::NewGuid().ToString('N'))
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team' -RemotePort 2222)

        # What the Linux distribution would answer. Each test changes what it is about.
        $script:Distributions = @([pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true })
        $script:Tools = @('rsync', 'ssh', 'ssh-keygen', 'ssh-keyscan')
        # The package manager the distribution reports; '' for one this tool cannot use.
        $script:Manager = ''
        $script:InstallCode = '0'
        $script:ProbeResult = $null
        $script:KeyCreated = 'yes'
        $script:Scan = New-HelperResult -Value @{ hostkey = 'ED25519 SHA256:examplefingerprintexamplefingerprintexample'; known = 'none'; accepted = 'none' }
        $script:Logins = New-Object -TypeName 'System.Collections.Generic.Queue[object]'
        $script:HelperCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:Clipboard = ''
        $script:ClipboardWorks = $true

        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $false }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { $script:Distributions }
        Mock -ModuleName OneDrivePinnedSync -CommandName Set-ClipboardText -MockWith {
            $script:Clipboard = $Text
            return $script:ClipboardWorks
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -MockWith {
            # A parameter that was not passed arrives as $null inside a mock.
            $call = (@($Distribution, $Verb) + @($Argument | Where-Object { $_ })) -join ' '
            if ($AsRoot) { $call += ' (as root)' }
            $script:HelperCalls.Add($call)
            switch ($Verb) {
                'probe' {
                    if ($null -ne $script:ProbeResult) { return $script:ProbeResult }
                    $value = @{ tool = $script:Tools; probe = 'complete' }
                    if ($script:Manager -ne '') { $value['manager'] = $script:Manager }
                    return (New-HelperResult -Value $value)
                }
                'install' {
                    if ($script:InstallCode -eq '0') { $script:Tools = @('rsync', 'ssh', 'ssh-keygen', 'ssh-keyscan') }
                    return (New-HelperResult -Value @{ refreshed = '0'; note = @('E: Unable to locate package rsync'); installed = $script:InstallCode })
                }
                'key' { return (New-HelperResult -Value @{ created = $script:KeyCreated; public = $script:PublicKey; fingerprint = 'SHA256:keyfingerprintkeyfingerprintkeyfingerprint' }) }
                'scan' { return $script:Scan }
                'trust' { return (New-HelperResult -Value @{ trusted = 'yes' }) }
                'login' {
                    if ($script:Logins.Count -eq 0) { return (New-HelperResult -Value @{ login = 'ok' }) }
                    return $script:Logins.Dequeue()
                }
                default { return (New-HelperResult -ExitCode 64 -Value @{ error = "Unknown request: $Verb" }) }
            }
        }

        function Add-Login {
            param([string] $State, [string[]] $Detail = @(), [string] $HostSetup = '')
            $value = @{ login = $State }
            if ($Detail.Count -gt 0) { $value['detail'] = $Detail }
            if ($HostSetup -ne '') { $value['hostsetup'] = $HostSetup }
            $script:Logins.Enqueue((New-HelperResult -Value $value))
        }
    }

    It 'makes a key, has the host identity confirmed, shows the commands for the Linux host, and tests the sign-in' {
        # identity is the same: y; clipboard: Enter; commands have run: Enter
        Use-ScriptedConsole -Answer 'y', '', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue

        # A key that was only just made is not tried before the commands have run: the
        # Linux host would refuse it, and it keeps count of refusals.
        $script:HelperCalls | Should -Be @(
            'Ubuntu probe'
            'Ubuntu key team'
            'Ubuntu scan team linux-host.example.org 2222'
            'Ubuntu trust team'
            'Ubuntu login team linux-host.example.org 2222 you'
        )
        $script:Asked[-1] | Should -BeLike 'Press Enter when they have run on the Linux host*'
        $text = Get-ShownText
        $text | Should -BeLike '*Made a new key*no passphrase*'
        $text | Should -BeLike '*ED25519  SHA256:examplefingerprintexamplefingerprintexample*'
        $text | Should -BeLike '*ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub*'
        $text | Should -BeLike '*command=\"/bin/sh %s %s %s %s %s\",restrict*'
        $text | Should -BeLike '*SSH is ready.*'
        $script:Clipboard | Should -BeLike "sh -c '*"
    }

    It 'records the Linux distribution that holds the key' {
        Use-ScriptedConsole -Answer 'y', 'n', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Out-Null
        (Read-SavedFile).Configurations[0].WslDistribution | Should -Be 'Ubuntu'
    }

    It 'needs no commands on the Linux host when the key made earlier already works' {
        $script:KeyCreated = 'no'
        Use-ScriptedConsole -Answer 'y'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        $text = Get-ShownText
        $text | Should -BeLike '*Using the key made earlier*'
        $text | Should -Not -BeLike '*copy from the next line*'
        $script:Answers.Count | Should -Be 0
    }

    It 'says that the Linux host refused the key made earlier, then shows the commands' {
        $script:KeyCreated = 'no'
        Add-Login 'denied'
        Use-ScriptedConsole -Answer 'y', 'n', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        Get-ShownText | Should -BeLike '*The Linux host refused the key.*copy from the next line*SSH is ready.*'
        @($script:HelperCalls | Where-Object { $_ -like '* login *' }).Count | Should -Be 2
    }

    It 'accepts nothing when the person says the identity is not the same' {
        Use-ScriptedConsole -Answer 'n'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        $script:HelperCalls | Should -Not -Contain 'Ubuntu trust team'
        @($script:HelperCalls | Where-Object { $_ -like '* login *' }).Count | Should -Be 0
        Get-ShownText | Should -BeLike '*Nothing was accepted.*pinned-sync ssh team*'
    }

    It 'takes Enter at the identity question as no' {
        Use-ScriptedConsole -Answer ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        $script:HelperCalls | Should -Not -Contain 'Ubuntu trust team'
    }

    It 'does not ask when the Linux distribution already trusts the host' {
        $script:KeyCreated = 'no'
        $script:Scan = New-HelperResult -Value @{ hostkey = 'ED25519 SHA256:examplefingerprintexamplefingerprintexample'; known = 'match'; accepted = 'none' }
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        $script:HelperCalls | Should -Contain 'Ubuntu trust team'
        Get-ShownText | Should -BeLike "*identity that 'Ubuntu' already trusts*"
        @($script:Asked | Where-Object { $_ -like 'Is it the same*' }).Count | Should -Be 0
    }

    It 'does not ask when the identity is the one accepted before' {
        $script:KeyCreated = 'no'
        $script:Scan = New-HelperResult -Value @{ hostkey = 'ED25519 SHA256:examplefingerprintexamplefingerprintexample'; known = 'match'; accepted = 'same' }
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        Get-ShownText | Should -BeLike '*identity that was accepted before*'
        @($script:Asked | Where-Object { $_ -like 'Is it the same*' }).Count | Should -Be 0
    }

    It 'warns, and asks, when the identity is <Case>' -ForEach @(
        @{ Case = 'not the one accepted before'; Known = 'none'; Accepted = 'changed'; Warning = '*WARNING: this is not the identity that was accepted*' }
        @{ Case = 'not the one the distribution has on record'; Known = 'differ'; Accepted = 'none'; Warning = '*WARNING: *different identity on record*' }
    ) {
        $script:Scan = New-HelperResult -Value @{ hostkey = 'ECDSA SHA256:examplefingerprintexamplefingerprintexample'; known = $Known; accepted = $Accepted }
        Use-ScriptedConsole -Answer ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike $Warning
        Get-ShownText | Should -BeLike '*ssh_host_ecdsa_key.pub*'
        $script:HelperCalls | Should -Not -Contain 'Ubuntu trust team'
    }

    It 'stops, with advice, when the Linux host does not answer' {
        $script:Scan = New-HelperResult -ExitCode 3 -Value @{
            error  = 'No SSH server answered at linux-host.example.org port 2222.'
            detail = 'ssh: connect to host linux-host.example.org port 2222: Connection timed out'
        }
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike '*No SSH server answered*Connection timed out*VPN*pinned-sync edit team*'
    }

    It 'says to wait when the Linux host answers by closing the connection' {
        $script:Scan = New-HelperResult -ExitCode 3 -Value @{
            error  = 'No SSH server answered at linux-host.example.org port 2222.'
            detail = 'Connection closed by 192.0.2.10 port 2222'
        }
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike '*refused several times in a row: wait a minute*'
        Get-ShownText | Should -Not -BeLike '*VPN*'
    }

    It 'says so when the name of the Linux host is not known inside WSL' {
        $script:Scan = New-HelperResult -ExitCode 3 -Value @{
            error  = 'No SSH server answered at linux-host.example.org port 2222.'
            detail = 'ssh: Could not resolve hostname linux-host.example.org: Name or service not known'
        }
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike "*The name 'linux-host.example.org' is not known inside WSL*pinned-sync edit team*"
    }

    It 'explains <State> and tests again after the commands have run' -ForEach @(
        @{ State = 'unrestricted'; Text = '*let this key run an ordinary command*' }
        @{ State = 'marker'; Text = "*was not prepared for the configuration 'team'*" }
        @{ State = 'failed'; Text = '*The sign-in test did not work:*rrsync: not found*' }
    ) {
        $script:KeyCreated = 'no'
        Add-Login $State -Detail 'sh: 1: rrsync: not found'
        Use-ScriptedConsole -Answer 'y', 'n', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        Get-ShownText | Should -BeLike $Text
        Get-ShownText | Should -BeLike '*copy from the next line*'
    }

    It 'says to wait when sign-ins were refused so often that the Linux host closes the connection' {
        Add-Login 'denied'
        Add-Login 'unreachable' -Detail 'Connection closed by 192.0.2.10 port 2222'
        Use-ScriptedConsole -Answer 'y', 'n', '', '', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        Get-ShownText | Should -BeLike '*The Linux host refused the key.*No connection to linux-host.example.org port 2222*Connection closed by*wait a minute*SSH is ready.*'
    }

    It 'keeps testing until the sign-in works, and shows the commands again on request' {
        Add-Login 'denied'
        Add-Login 'denied'
        # identity: y; clipboard: n; Enter (refused); Enter (refused); s; clipboard: n; Enter (works)
        Use-ScriptedConsole -Answer 'y', 'n', '', '', 's', 'n', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        @($script:Shown | Where-Object { $_ -like '*copy from the next line*' }).Count | Should -Be 2
        # Said once for each refusal, and not again when the commands are shown again.
        @($script:Shown | Where-Object { $_ -like 'The Linux host refused the key.*' }).Count | Should -Be 2
        $script:Answers.Count | Should -Be 0
    }

    It 'stops after three refusals, before the Linux host starts turning this computer away' {
        foreach ($round in 1..5) { Add-Login 'denied' }
        Use-ScriptedConsole -Answer 'y', 'n', '', '', '', '', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        @($script:HelperCalls | Where-Object { $_ -like '* login *' }).Count | Should -Be 3
        Get-ShownText | Should -BeLike "*That is three refusals.*signed in as 'you', run:  pinned-sync ssh team*"
        # The two answers that were never asked for are still waiting.
        $script:Answers.Count | Should -Be 2
    }

    It 'stops when the person types q, and says how to carry on' {
        Add-Login 'denied'
        Use-ScriptedConsole -Answer 'y', 'n', 'q'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike '*To carry on later, run:  pinned-sync ssh team*'
    }

    It 'stops when the host identity no longer matches at sign-in' {
        $script:KeyCreated = 'no'
        Add-Login 'hostkey'
        Use-ScriptedConsole -Answer 'y'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike '*does not show the identity that was accepted*'
        Get-ShownText | Should -Not -BeLike '*copy from the next line*'
    }

    It 'says so when the clipboard is not available' {
        Add-Login 'denied'
        $script:ClipboardWorks = $false
        Use-ScriptedConsole -Answer 'y', 'y', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Out-Null
        Get-ShownText | Should -BeLike '*clipboard is not available*'
    }

    It 'shows the commands again when the ones that were run on the Linux host are an earlier form, and is ready once they have run' {
        $script:KeyCreated = 'no'
        Add-Login 'ok' -HostSetup 'old'
        Add-Login 'ok' -HostSetup 'current'
        # identity is the same: y; clipboard: Enter; commands have run: Enter
        Use-ScriptedConsole -Answer 'y', '', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        $text = Get-ShownText
        $text | Should -BeLike '*The sign-in works. The commands for the Linux host have changed since they were run there.*a push takes over at once from a push that was cut off*Testing the sign-in...*SSH is ready.*'
        $script:Clipboard | Should -BeLike "sh -c '*"
        @($script:HelperCalls | Where-Object { $_ -like 'Ubuntu login *' }).Count | Should -Be 2
    }

    It 'is not ready while the earlier commands are left in place, and says how to carry on' {
        $script:KeyCreated = 'no'
        Add-Login 'ok' -HostSetup 'old'
        Use-ScriptedConsole -Answer 'y', '', 'q'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike '*The commands for the Linux host have changed*To carry on later, run:  pinned-sync ssh team*'
        Get-ShownText | Should -Not -BeLike '*SSH is ready.*'
    }

    It 'asks for nothing more where it cannot tell which form of the commands was run' {
        $script:KeyCreated = 'no'
        Add-Login 'ok' -HostSetup 'unknown'
        Use-ScriptedConsole -Answer 'y'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        Get-ShownText | Should -Not -BeLike '*have changed*'
    }

    It 'names the tools that are missing and how to install them, and makes no key' {
        $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike "*Missing inside 'Ubuntu': rsync.*apt-get install -y rsync openssh-client*"
        $script:HelperCalls | Should -Be @('Ubuntu probe')
        (Read-SavedFile).Configurations[0].WslDistribution | Should -Be ''
        # Nothing was offered: this distribution has no apt-get for the tool to use.
        $script:Asked.Count | Should -Be 0
    }

    It 'offers to install the tools that are missing, does it as root after a yes, and carries on' {
        $script:Tools = @('ssh-keyscan')
        $script:Manager = 'apt-get'
        # install them: Enter; identity is the same: y; clipboard: Enter; commands have run: Enter
        Use-ScriptedConsole -Answer '', 'y', '', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue

        $script:Asked[0] | Should -Be 'Install them now? [Y/n]'
        @($script:HelperCalls | Select-Object -First 4) | Should -Be @(
            'Ubuntu probe'
            'Ubuntu install rsync openssh-client (as root)'
            'Ubuntu probe'
            'Ubuntu key team'
        )
        Get-ShownText | Should -BeLike "*Missing inside 'Ubuntu': rsync, ssh, ssh-keygen.*This tool can install them: it runs apt-get as root inside 'Ubuntu'.*Installed.*Step 2 of 4*"
        (Read-SavedFile).Configurations[0].WslDistribution | Should -Be 'Ubuntu'
    }

    It 'installs nothing after a no, and says how to do it by hand' {
        $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
        $script:Manager = 'apt-get'
        Use-ScriptedConsole -Answer 'n'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        $script:HelperCalls | Should -Be @('Ubuntu probe')
        Get-ShownText | Should -BeLike '*sudo apt-get update && sudo apt-get install -y rsync openssh-client*pinned-sync ssh team*'
    }

    It 'stops, saying how to do it by hand, when installing did not work' {
        $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
        $script:Manager = 'apt-get'
        $script:InstallCode = '100'
        Use-ScriptedConsole -Answer 'y'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        $script:HelperCalls | Should -Be @('Ubuntu probe', 'Ubuntu install rsync (as root)')
        Get-ShownText | Should -BeLike '*That did not work:*E: Unable to locate package rsync*sudo apt-get update*'
        (Read-SavedFile).Configurations[0].WslDistribution | Should -Be ''
    }

    It 'stops when the Linux distribution does not answer' {
        $script:ProbeResult = New-HelperResult -ExitCode -2 -TimedOut $true
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike '*did not answer in time*wsl --shutdown*'
    }

    It 'asks which Linux distribution to use when there are several, default first' {
        $script:KeyCreated = 'no'
        $script:Distributions = @(
            [pscustomobject]@{ Name = 'docker-desktop'; IsDefault = $false }
            [pscustomobject]@{ Name = 'Debian'; IsDefault = $false }
            [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true }
        )
        Use-ScriptedConsole -Answer '2', 'y'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        $text = Get-ShownText
        $text | Should -BeLike '*1) Ubuntu  (the default)*2) Debian*'
        $text | Should -Not -BeLike '*) docker-desktop*'
        (Read-SavedFile).Configurations[0].WslDistribution | Should -Be 'Debian'
        $script:HelperCalls[0] | Should -Be 'Debian probe'
    }

    It 'keeps using the distribution chosen before' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team' -WslDistribution 'debian')
        $script:Distributions = @(
            [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true }
            [pscustomobject]@{ Name = 'Debian'; IsDefault = $false }
        )
        $script:KeyCreated = 'no'
        Use-ScriptedConsole -Answer 'y'
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        $script:HelperCalls[0] | Should -Be 'Debian probe'
        (Read-SavedFile).Configurations[0].WslDistribution | Should -BeExactly 'Debian'
    }

    It 'chooses again when the distribution chosen before is gone' {
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team' -WslDistribution 'Fedora')
        Use-ScriptedConsole -Answer 'y', 'n', ''
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
        Get-ShownText | Should -BeLike "*'Fedora', which is no longer installed*"
        (Read-SavedFile).Configurations[0].WslDistribution | Should -Be 'Ubuntu'
    }

    It 'never starts wsl.exe when <Case>' -ForEach @(
        @{ Case = 'WSL is turned off by policy'; Policy = $true; Command = $true; Names = @('Ubuntu'); Text = '*turned off by policy*' }
        @{ Case = 'WSL is not installed'; Policy = $false; Command = $false; Names = @('Ubuntu'); Text = '*WSL is not installed.*wsl --install -d Ubuntu*' }
        @{ Case = 'there is no Linux distribution'; Policy = $false; Command = $true; Names = @(); Text = '*no Linux distribution to work in*wsl --install -d Ubuntu*' }
        @{ Case = 'the only distributions belong to other programs'; Policy = $false; Command = $true; Names = @('docker-desktop', 'docker-desktop-data'); Text = '*no Linux distribution to work in*' }
    ) {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $Policy }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $Command }
        $script:Distributions = @($Names | ForEach-Object { [pscustomobject]@{ Name = $_; IsDefault = $false } })
        Use-ScriptedConsole
        Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath | Should -BeFalse
        Get-ShownText | Should -BeLike $Text
        $script:HelperCalls.Count | Should -Be 0
    }

    It 'refuses a key that is not in the form this tool creates' {
        Add-Login 'denied'
        $script:PublicKey = 'ssh-ed25519 AAAA"; rm -rf ~; echo " onedrive-pinned-sync:team'
        Use-ScriptedConsole -Answer 'y'
        try {
            { Initialize-PinnedSyncSsh -Name 'team' -ConfigPath $script:ConfigPath } | Should -Throw -ExpectedMessage '*not in the form this tool creates*'
            Get-ShownText | Should -Not -BeLike '*rm -rf*'
        }
        finally {
            $script:PublicKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIexamplekeyexamplekeyexamplekeyexamplekeyexa onedrive-pinned-sync:team'
        }
    }

    It 'fails for a name that does not exist' {
        { Initialize-PinnedSyncSsh -Name 'nope' -ConfigPath $script:ConfigPath } | Should -Throw -ExpectedMessage "*no configuration called 'nope'*"
    }
}

Describe 'The commands for the Linux host' {
    BeforeAll {
        function Get-TestScript {
            param([string] $RemotePath = 'pinned-sync/team', [string] $Name = 'team', [string] $PublicKey = $script:PublicKey)
            $configuration = New-TestConfiguration -Name $Name -RemotePath $RemotePath
            InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration; PublicKey = $PublicKey } {
                Get-RemoteSetupScript -Configuration $Configuration -PublicKey $PublicKey
            }
        }
    }

    It 'put a folder given without a leading slash inside the home folder' {
        Get-TestScript -RemotePath 'pinned-sync/team' | Should -BeLike '*dest="$HOME/pinned-sync/team"*'
    }

    It 'use a full path as it is' {
        Get-TestScript -RemotePath '/srv/copies/team' | Should -BeLike '*dest="/srv/copies/team"*'
    }

    It 'carry the key and the name of the configuration' {
        $text = Get-TestScript
        $text | Should -BeLike "*key=`"$($script:PublicKey)`"*"
        $text | Should -BeLike '*name="team"*'
    }

    It 'restrict the key to the script that runs rsync into the folder' {
        $text = Get-TestScript
        $text | Should -BeLike '*command=\"/bin/sh %s %s %s %s %s\",restrict %s\n" "$lib/receive" "$name" "$dest" "$tool" "$word" "$key"*'
        # What that script ends with: rrsync, for writing only, into the folder.
        $text | Should -BeLike '*"$tool" -wo "$dest"*'
    }

    It 'can be pasted into bash, zsh or fish: one quoted block, no single quote or exclamation mark inside, Unix line ends' {
        $text = Get-TestScript
        $text | Should -BeLike "sh -c '*"
        $text.TrimEnd("`n") | Should -BeLike "*`n'"
        $inner = $text.Substring(7, $text.TrimEnd("`n").Length - 8)
        $inner | Should -Not -Match "'"
        $text | Should -Not -Match '!'
        $text | Should -Not -Match "`r"
        # Between single quotes, fish takes a doubled backslash for one.
        $text.Contains('\\') | Should -BeFalse
    }

    It 'never replace the list of keys with something built from less than the whole of it' {
        # The order matters: copy, build beside it, count, and only then write.
        $text = Get-TestScript
        $copy = $text.IndexOf('cp -p "$list" "$old"')
        $build = $text.IndexOf('grep -vF -- "$blob" "$old" > "$new"')
        $count = $text.IndexOf('if [ "$after" -eq "$((before - same + 1))" ]')
        $write = $text.IndexOf('cat "$new" > "$list"')
        $copy | Should -BeGreaterThan 0
        $build | Should -BeGreaterThan $copy
        $count | Should -BeGreaterThan $build
        $write | Should -BeGreaterThan $count
        # Nothing else writes to the list.
        ([regex]::Matches($text, '>>? ?"\$list"')).Count | Should -Be 2
        $text | Should -BeLike '*else cat "$old" > "$list" || true;*'
    }

    It 'refuse <Case>' -ForEach @(
        @{ Case = 'a key with shell text in it'; Key = 'ssh-ed25519 AAAA$(id) onedrive-pinned-sync:team'; Path = 'pinned-sync/team'; Name = 'team' }
        @{ Case = 'a key of another kind'; Key = 'ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQexample onedrive-pinned-sync:team'; Path = 'pinned-sync/team'; Name = 'team' }
        @{ Case = 'a key with another comment'; Key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIexample someone@example.org'; Path = 'pinned-sync/team'; Name = 'team' }
        @{ Case = 'a destination with shell text in it'; Key = ''; Path = 'copies/$(id)'; Name = 'team' }
        @{ Case = 'a destination that climbs out'; Key = ''; Path = 'copies/../../etc'; Name = 'team' }
        @{ Case = 'a name with a quote in it'; Key = ''; Path = 'pinned-sync/team'; Name = 'te"am' }
    ) {
        $publicKey = $Key
        if ($publicKey -eq '') { $publicKey = $script:PublicKey }
        { Get-TestScript -RemotePath $Path -Name $Name -PublicKey $publicKey } | Should -Throw
    }
}
