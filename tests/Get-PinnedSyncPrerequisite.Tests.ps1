BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    $script:Source = Join-Path -Path $TestDrive -ChildPath 'Team Site - Documents'
    New-Item -Path $script:Source -ItemType Directory -Force | Out-Null
    $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath 'config.json'

    function Set-TestConfig {
        param([string] $Distribution = 'Ubuntu')
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
            New-TestConfiguration -Name 'team' -Source $script:Source -Library $script:Source -RemotePort 2222 -WslDistribution $Distribution
        )
    }

    function Get-Check {
        param([object[]] $Result, [string] $Id, [string] $Configuration = '')
        return @($Result | Where-Object { $_.Id -eq $Id -and ($Configuration -eq '' -or $_.Configuration -eq $Configuration) })[0]
    }

    $script:SystemIds = @('os', 'powershell', 'script-policy', 'onedrive-client', 'synced-locations', 'wsl', 'wsl-tools', 'config', 'schedule')
    $script:ConfigurationIds = @('source-folder', 'pinned-files', 'wsl-source', 'remote-host', 'ssh-setup', 'ssh-login')
}

Describe 'Get-PinnedSyncPrerequisite' {
    BeforeEach {
        # A healthy Windows computer with one configuration that is fully set up. Each test
        # changes only what it is about.
        Set-TestConfig
        $script:HelperCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:Distributions = @([pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true })
        $script:Tools = @('rsync', 'ssh', 'ssh-keygen', 'ssh-keyscan')
        $script:ProbeResult = $null
        $script:Inspect = @{ path = '/mnt/c/Data/Team Site - Documents'; visible = 'yes'; key = 'yes'; identity = 'yes'; reach = 'yes'; login = 'ok' }
        $script:InspectResult = $null
        $script:Entries = @(
            [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'a.docx'; Attributes = 525344; Message = '' }
        )
        $script:Libraries = @([pscustomobject]@{ MountPoint = $script:Source; LibraryType = 'teamsite'; UrlNamespace = 'https://contoso.sharepoint.com/sites/team/Shared Documents/' })
        $script:Policy = @{ MachinePolicy = 'Undefined'; UserPolicy = 'Undefined'; Process = 'Bypass'; CurrentUser = 'Undefined'; LocalMachine = 'Undefined' }

        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OsBuild -MockWith { 22631 }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-PowerShellInfo -MockWith { [pscustomobject]@{ Major = 5; Minor = 1; LanguageMode = 'FullLanguage' } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-ExecutionPolicyList -MockWith { $script:Policy }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveInstalled -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveRunning -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OneDriveSyncEngineEntry -MockWith { $script:Libraries }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith { $script:Entries }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $false }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { $script:Distributions }
        # Nothing may reach wsl.exe except through the helper, which is replaced below.
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -MockWith { throw 'wsl.exe must not be started in this test' }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -MockWith {
            # A parameter that was not passed arrives as $null inside a mock.
            $script:HelperCalls.Add((@($Distribution, $Verb) + @($Argument | Where-Object { $_ })) -join ' ')
            if ($Verb -eq 'probe') {
                if ($null -ne $script:ProbeResult) { return $script:ProbeResult }
                return (New-HelperResult -Value @{ tool = $script:Tools; probe = 'complete' })
            }
            if ($Verb -eq 'inspect') {
                if ($null -ne $script:InspectResult) { return $script:InspectResult }
                return (New-HelperResult -Value $script:Inspect)
            }
            return (New-HelperResult -ExitCode 64 -Value @{ error = "Unknown request: $Verb" })
        }
    }

    Context 'on a computer that is ready' {
        It 'reports every check as OK' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $notOk = @($result | Where-Object { $_.Status -ne 'OK' } | ForEach-Object { "$($_.Id)=$($_.Status)" })
            $notOk | Should -BeNullOrEmpty
            $result.Count | Should -Be 15
        }

        It 'reports the checks of the computer first, then those of the configuration, always in the same order' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            @($result | ForEach-Object { $_.Id }) | Should -Be ($script:SystemIds + $script:ConfigurationIds)
            @($result | Select-Object -First 9 | ForEach-Object { $_.Configuration } | Select-Object -Unique) | Should -Be @('')
            @($result | Select-Object -Skip 9 | ForEach-Object { $_.Configuration } | Select-Object -Unique) | Should -Be @('team')
        }

        It 'asks the Linux distribution twice in all: once for its tools, once for the configuration' {
            Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Out-Null
            $script:HelperCalls.Count | Should -Be 2
            $script:HelperCalls[0] | Should -Be 'Ubuntu probe'
            $script:HelperCalls[1] | Should -BeLike 'Ubuntu inspect team linux-host.example.org 2222 you *'
        }

        It 'hands the source folder to WSL as it is written, spaces and all' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team' -Source 'C:\Data\Team Site - Documents' -WslDistribution 'Ubuntu'
            )
            Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Out-Null
            $script:HelperCalls[1] | Should -BeLike '* C:\Data\Team Site - Documents'
        }

        It 'marks the values that identify this computer as sensitive' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            (Get-Check $result 'source-folder').Sensitive | Should -Contain $script:Source
            (Get-Check $result 'remote-host').Sensitive | Should -Contain 'linux-host.example.org'
            (Get-Check $result 'synced-locations').Sensitive | Should -Contain $script:Source
            (Get-Check $result 'ssh-login').Sensitive | Should -Contain 'you'
            (Get-Check $result 'wsl-source').Sensitive | Should -Contain '/mnt/c/Data/Team Site - Documents'
        }
    }

    Context 'the computer' {
        It 'is blocked, and skips everything else, when the computer is not Windows' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $false }
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            @($result | ForEach-Object { $_.Id }) | Should -Be $script:SystemIds
            (Get-Check $result 'os').Status | Should -Be 'Blocked'
            @($result | Where-Object { $_.Id -ne 'os' -and $_.Status -ne 'Skipped' }).Count | Should -Be 0
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'is blocked on a Windows build too old for WSL' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Get-OsBuild -MockWith { 17763 }
            (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'os').Status | Should -Be 'Blocked'
        }

        It 'is blocked when PowerShell is in constrained language mode' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Get-PowerShellInfo -MockWith { [pscustomobject]@{ Major = 5; Minor = 1; LanguageMode = 'ConstrainedLanguage' } }
            (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'powershell').Status | Should -Be 'Blocked'
        }

        It 'is blocked when Group Policy forbids unsigned scripts' {
            $script:Policy = @{ MachinePolicy = 'AllSigned'; UserPolicy = 'Undefined'; Process = 'Bypass'; CurrentUser = 'Undefined'; LocalMachine = 'Undefined' }
            (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'script-policy').Status | Should -Be 'Blocked'
        }

        It 'warns when scripts only run with a bypass, and points at the starter that does it' {
            $script:Policy = @{ MachinePolicy = 'Undefined'; UserPolicy = 'Undefined'; Process = 'Undefined'; CurrentUser = 'Undefined'; LocalMachine = 'Undefined' }
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'script-policy'
            $check.Status | Should -Be 'Warning'
            $check.Fix | Should -BeLike '*pinned-sync.cmd*'
        }

        It 'asks for action when OneDrive is not running' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveRunning -MockWith { $false }
            (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'onedrive-client').Status | Should -Be 'ActionNeeded'
        }

        It 'asks for action when OneDrive syncs nothing, and warns that the source is not a synced folder' {
            $script:Libraries = @()
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            (Get-Check $result 'synced-locations').Status | Should -Be 'ActionNeeded'
            (Get-Check $result 'source-folder').Status | Should -Be 'Warning'
        }
    }

    Context 'the settings file' {
        It 'asks for a configuration to be added when there is none, and still checks WSL' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath (Join-Path -Path $TestDrive -ChildPath 'absent.json'))
            @($result | ForEach-Object { $_.Id }) | Should -Be $script:SystemIds
            $check = Get-Check $result 'config'
            $check.Status | Should -Be 'ActionNeeded'
            $check.Fix | Should -BeLike '*pinned-sync add*'
            (Get-Check $result 'wsl').Status | Should -Be 'OK'
            (Get-Check $result 'wsl-tools').Status | Should -Be 'OK'
            $script:HelperCalls | Should -Be @('Ubuntu probe')
        }

        It 'never tells anyone to edit the file' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath (Join-Path -Path $TestDrive -ChildPath 'absent.json'))
            $text = @($result | ForEach-Object { $_.Fix; $_.Detail }) -join "`n"
            $text | Should -Not -BeLike '*config.example*'
            $text | Should -Not -BeLike '*fill it in*'
        }

        It 'asks for action when the file cannot be read, and says what to do with it' {
            $broken = Join-Path -Path $TestDrive -ChildPath 'broken.json'
            Set-Content -LiteralPath $broken -Value 'not json {'
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $broken) 'config'
            $check.Status | Should -Be 'ActionNeeded'
            $check.Fix | Should -BeLike '*not meant to be edited*pinned-sync add*'
        }

        It 'names the configurations it is about to check' {
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'config'
            $check.Status | Should -Be 'OK'
            ($check.Detail -join ' ') | Should -BeLike '*1 configuration(s) to check: team*'
        }
    }

    Context 'the source folder and its files' {
        It 'accepts a source folder below a synced location' {
            $script:Libraries = @([pscustomobject]@{ MountPoint = $TestDrive; LibraryType = 'mysite'; UrlNamespace = '' })
            (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'source-folder').Status | Should -Be 'OK'
        }

        It 'asks for action when the source folder is gone, and skips its files' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team' -Source (Join-Path -Path $TestDrive -ChildPath 'Moved Away') -WslDistribution 'Ubuntu'
            )
            $script:Inspect['visible'] = 'no'
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'source-folder'
            $check.Status | Should -Be 'ActionNeeded'
            $check.Fix | Should -BeLike '*pinned-sync edit team*'
            (Get-Check $result 'pinned-files').Status | Should -Be 'Skipped'
            (Get-Check $result 'wsl-source').Status | Should -Be 'Skipped'
        }

        It 'asks for action, with examples, when a file is online-only' {
            $script:Entries = @(
                [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
                [pscustomobject]@{ Kind = 'File'; RelativePath = 'thin.docx'; Attributes = 5248544; Message = '' }
            )
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'pinned-files'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join "`n") | Should -BeLike '*thin.docx*'
            $check.Fix | Should -BeLike '*Always keep on this device*'
        }

        It 'asks for action when a folder cannot be read, says which and why, and does not advise to keep files on the device' {
            $script:Entries = @(
                [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
                [pscustomobject]@{ Kind = 'File'; RelativePath = 'fine.docx'; Attributes = 525344; Message = '' }
                [pscustomobject]@{ Kind = 'Error'; RelativePath = 'Locked'; Attributes = 0; Message = 'Access is denied.' }
            )
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'pinned-files'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join "`n") | Should -BeLike '*1 folder(s) could not be read*Locked  (Unreadable: Access is denied.)*'
            $check.Fix | Should -Be ''
        }

        It 'asks for action when WSL cannot see the source folder' {
            $script:Inspect['visible'] = 'no'
            (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl-source').Status | Should -Be 'ActionNeeded'
        }
    }

    Context 'WSL' {
        It 'is blocked when policy turns WSL off, and never starts wsl.exe' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $true }
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            (Get-Check $result 'wsl').Status | Should -Be 'Blocked'
            (Get-Check $result 'wsl-tools').Status | Should -Be 'Skipped'
            foreach ($id in 'wsl-source', 'remote-host', 'ssh-setup', 'ssh-login') {
                (Get-Check $result $id).Status | Should -Be 'Skipped'
            }
            # What does not need WSL is still checked.
            (Get-Check $result 'pinned-files').Status | Should -Be 'OK'
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'asks for action when WSL is missing, gives the install command, and never starts wsl.exe' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $false }
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl'
            $check.Status | Should -Be 'ActionNeeded'
            $check.Fix | Should -BeLike '*wsl --install*'
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'never starts wsl.exe when no distribution is set up' {
            $script:Distributions = @()
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            (Get-Check $result 'wsl').Status | Should -Be 'ActionNeeded'
            (Get-Check $result 'wsl-tools').Status | Should -Be 'Skipped'
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'does not count the distributions other programs keep for themselves' {
            $script:Distributions = @(
                [pscustomobject]@{ Name = 'docker-desktop'; IsDefault = $true }
                [pscustomobject]@{ Name = 'docker-desktop-data'; IsDefault = $false }
            )
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath (Join-Path -Path $TestDrive -ChildPath 'absent.json'))
            $check = Get-Check $result 'wsl'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike '*docker-desktop*'
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'checks the tools in the distribution a configuration uses, not in the default one' {
            Set-TestConfig -Distribution 'Debian'
            $script:Distributions = @(
                [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true }
                [pscustomobject]@{ Name = 'Debian'; IsDefault = $false }
            )
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $script:HelperCalls[0] | Should -Be 'Debian probe'
            $script:HelperCalls[1] | Should -BeLike 'Debian inspect team *'
            ((Get-Check $result 'wsl-tools').Detail -join ' ') | Should -BeLike "*'Debian'*"
        }

        It 'checks the tools in the default distribution while no configuration uses one' {
            Set-TestConfig -Distribution ''
            $script:Distributions = @(
                [pscustomobject]@{ Name = 'docker-desktop'; IsDefault = $false }
                [pscustomobject]@{ Name = 'Debian'; IsDefault = $true }
                [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $false }
            )
            Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Out-Null
            $script:HelperCalls | Should -Be @('Debian probe')
        }

        It 'asks for action, and asks WSL nothing more, when the distribution does not answer' {
            $script:ProbeResult = New-HelperResult -ExitCode -2 -TimedOut $true
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'wsl-tools'
            $check.Status | Should -Be 'ActionNeeded'
            $check.Fix | Should -BeLike '*wsl --shutdown*'
            foreach ($id in 'wsl-source', 'remote-host', 'ssh-setup', 'ssh-login') {
                (Get-Check $result $id).Status | Should -Be 'Skipped'
            }
            $script:HelperCalls.Count | Should -Be 1
        }

        It 'asks for action when the distribution cannot run a command' {
            $script:ProbeResult = New-HelperResult -ExitCode 1 -Other @('The distribution is not responding.')
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl-tools'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike '*not responding*'
        }

        It 'names the tools that are missing inside WSL' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'wsl-tools'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike '*rsync*'
            ($check.Detail -join ' ') | Should -Not -BeLike '*ssh-keygen*'
            $check.Fix | Should -BeLike '*apt-get install -y rsync openssh-client*'
            (Get-Check $result 'remote-host').Status | Should -Be 'Skipped'
            $script:HelperCalls.Count | Should -Be 1
        }
    }

    Context 'SSH for a configuration' {
        It 'asks for SSH to be set up when it has not been' {
            Set-TestConfig -Distribution ''
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'ssh-setup'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike '*has not been set up*'
            $check.Fix | Should -BeLike '*pinned-sync ssh team*'
            foreach ($id in 'wsl-source', 'remote-host', 'ssh-login') {
                (Get-Check $result $id).Status | Should -Be 'Skipped'
            }
        }

        It 'asks for SSH to be set up again when its distribution is no longer installed' {
            Set-TestConfig -Distribution 'Fedora'
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'ssh-setup'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike "*'Fedora', which is no longer installed*"
            $check.Fix | Should -BeLike '*pinned-sync ssh team*'
            # The tools are then checked in the distribution a new setup would use.
            $script:HelperCalls | Should -Be @('Ubuntu probe')
        }

        It 'asks for action when there is no key, or no accepted host identity' {
            $script:Inspect['key'] = 'no'
            $script:Inspect['identity'] = 'no'
            $script:Inspect['login'] = 'skipped'
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'ssh-setup'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike '*no key*identity has not been accepted*'
            (Get-Check $result 'ssh-login').Status | Should -Be 'Skipped'
        }

        It 'asks for action when the Linux host does not answer, and passes on what ssh said' {
            $script:Inspect['reach'] = 'no'
            $script:Inspect['login'] = 'skipped'
            $script:Inspect['detail'] = 'ssh: connect to host linux-host.example.org port 2222: Connection timed out'
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'remote-host'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike '*No SSH server answered at linux-host.example.org port 2222*Connection timed out*'
            $check.Fix | Should -BeLike '*VPN*pinned-sync edit team*'
            # One cause is reported once.
            (Get-Check $result 'ssh-setup').Status | Should -Be 'OK'
            (Get-Check $result 'ssh-login').Status | Should -Be 'Skipped'
        }

        It 'says to wait when the Linux host answers by closing the connection' {
            $script:Inspect['reach'] = 'no'
            $script:Inspect['login'] = 'skipped'
            $script:Inspect['detail'] = 'Connection closed by 192.0.2.10 port 2222'
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'remote-host'
            $check.Fix | Should -BeLike '*refused several times in a row: wait a minute*'
        }

        It 'leaves out of a redacted report what ssh and rsync said, which can hold an address' {
            $script:Inspect['reach'] = 'no'
            $script:Inspect['login'] = 'skipped'
            $script:Inspect['detail'] = 'Connection closed by 192.0.2.10 port 2222'
            $text = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Format-PinnedSyncReport -Redact) -join "`n"
            $text | Should -Not -BeLike '*192.0.2.10*'
            $text | Should -Not -BeLike '*linux-host.example.org*'

            $script:Inspect['reach'] = 'yes'
            $script:Inspect['login'] = 'failed'
            $script:Inspect['detail'] = 'rsync: connection unexpectedly closed by 192.0.2.10'
            $text = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Format-PinnedSyncReport -Redact) -join "`n"
            $text | Should -Not -BeLike '*192.0.2.10*'
        }

        It 'asks for action when the sign-in result is <State>' -ForEach @(
            @{ State = 'denied'; Text = '*refused the key*'; Fix = '*pinned-sync ssh team*' }
            @{ State = 'unrestricted'; Text = '*let this key run an ordinary command*'; Fix = '*pinned-sync ssh team*' }
            @{ State = 'marker'; Text = "*not prepared for the configuration 'team'*"; Fix = '*pinned-sync ssh team*' }
            @{ State = 'hostkey'; Text = '*does not show the identity that was accepted*'; Fix = '*If the host was reinstalled*' }
            @{ State = 'failed'; Text = '*did not work:*rrsync: not found*'; Fix = '*pinned-sync ssh team*' }
        ) {
            $script:Inspect['login'] = $State
            $script:Inspect['detail'] = 'sh: 1: rrsync: not found'
            $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'ssh-login'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike $Text
            $check.Fix | Should -BeLike $Fix
        }

        It 'says so once, and skips the rest, when the distribution does not complete the check' {
            $script:InspectResult = New-HelperResult -ExitCode -2 -TimedOut $true
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $check = Get-Check $result 'ssh-setup'
            $check.Status | Should -Be 'ActionNeeded'
            ($check.Detail -join ' ') | Should -BeLike '*did not answer in time*'
            foreach ($id in 'wsl-source', 'remote-host', 'ssh-login') {
                (Get-Check $result $id).Status | Should -Be 'Skipped'
            }
        }
    }

    Context 'several configurations' {
        BeforeEach {
            $other = Join-Path -Path $TestDrive -ChildPath 'Notes'
            New-Item -Path $other -ItemType Directory -Force | Out-Null
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team' -Source $script:Source -Library $script:Source -WslDistribution 'Ubuntu'
                New-TestConfiguration -Name 'notes' -Source $other -Library $other -RemotePath 'pinned-sync/notes' -WslDistribution 'Ubuntu'
                New-TestConfiguration -Name 'later' -Source $other -Library $other -RemotePath 'pinned-sync/later'
            )
        }

        It 'checks each one, in the order they were added' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            $result.Count | Should -Be (9 + 3 * 6)
            @($result | Select-Object -Skip 9 | ForEach-Object { $_.Configuration } | Select-Object -Unique) | Should -Be @('team', 'notes', 'later')
            (Get-Check $result 'ssh-login' 'notes').Status | Should -Be 'OK'
            (Get-Check $result 'ssh-setup' 'later').Status | Should -Be 'ActionNeeded'
        }

        It 'asks a distribution for its tools once, however many configurations use it' {
            Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Out-Null
            @($script:HelperCalls | Where-Object { $_ -like '* probe' }).Count | Should -Be 1
            @($script:HelperCalls | Where-Object { $_ -like '* inspect *' }).Count | Should -Be 2
        }

        It 'checks only the named configuration when a name is given' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath -Name 'NOTES')
            $result.Count | Should -Be 15
            @($result | Select-Object -Skip 9 | ForEach-Object { $_.Configuration } | Select-Object -Unique) | Should -Be @('notes')
        }

        It 'fails for a name that does not exist' {
            { Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath -Name 'nope' } | Should -Throw -ExpectedMessage "*no configuration called 'nope'*"
        }
    }
}
