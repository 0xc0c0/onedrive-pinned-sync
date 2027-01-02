# What the tool can put right itself: which results of the check carry a repair, and what
# "pinned-sync fix" does with them. Nothing is installed here: the calls into WSL are
# stood in for. The real thing (apt-get, as root, in a Linux distribution) is in
# Wsl.Tests.ps1.

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    $script:Source = Join-Path -Path $TestDrive -ChildPath 'Team Site - Documents'
    New-Item -Path $script:Source -ItemType Directory -Force | Out-Null
    $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath 'config.json'

    function Get-Check {
        param([object[]] $Result, [string] $Id)
        return @($Result | Where-Object { $_.Id -eq $Id })[0]
    }

    function Invoke-Command {
        param([string] $Command, [switch] $AsJson)
        Invoke-PinnedSyncCommand -Command $Command -ConfigPath $script:ConfigPath -AsJson:$AsJson
    }
}

Describe 'The packages that hold the tools' {
    It 'names each package once, in a fixed order' {
        InModuleScope OneDrivePinnedSync {
            Get-WslPackageName -Tool @('ssh-keyscan', 'ssh', 'rsync', 'ssh-keygen') | Should -Be @('rsync', 'openssh-client')
            Get-WslPackageName -Tool @('openvpn') | Should -Be @('openvpn')
        }
    }

    It 'names nothing for a tool it does not know, or for none' {
        InModuleScope OneDrivePinnedSync {
            @(Get-WslPackageName -Tool @('curl')).Count | Should -Be 0
            @(Get-WslPackageName -Tool @()).Count | Should -Be 0
        }
    }
}

Describe 'Repairs' {
    BeforeEach {
        # A healthy Windows computer with one configuration that is fully set up. Each test
        # changes only what it is about.
        Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
            New-TestConfiguration -Name 'team' -Source $script:Source -Library $script:Source -RemotePort 2222 -WslDistribution 'Ubuntu'
        )
        $script:HelperCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:WslCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:ConsoleCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:Distributions = @([pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true })
        $script:AllTools = @('rsync', 'ssh', 'ssh-keygen', 'ssh-keyscan')
        $script:Tools = $script:AllTools
        $script:Manager = 'apt-get'
        $script:ProbeResult = $null
        # What apt-get ends with, and whether it then has the tools.
        $script:InstallCode = '0'
        $script:InstallNotes = @('Reading package lists...', 'Setting up rsync (3.2.7-1) ...')
        $script:InstallResult = $null
        $script:OneDriveRunning = $true
        $script:TerminateCode = 0
        $script:AfterWslInstall = @([pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true })
        $script:WslInstallCode = 0

        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OsBuild -MockWith { 22631 }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-PowerShellInfo -MockWith { [pscustomobject]@{ Major = 5; Minor = 1; LanguageMode = 'FullLanguage' } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-ExecutionPolicyList -MockWith { @{ Process = 'Bypass' } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveInstalled -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-OneDriveRunning -MockWith { $script:OneDriveRunning }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OneDriveSyncEngineEntry -MockWith {
            [pscustomobject]@{ MountPoint = $script:Source; LibraryType = 'teamsite'; UrlNamespace = 'https://contoso.sharepoint.com/sites/team/Shared Documents/' }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
            [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'a.docx'; Attributes = 525344; Message = '' }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $false }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { $script:Distributions }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -MockWith {
            $script:WslCalls.Add($ArgumentList -join ' ')
            return [pscustomobject]@{ ExitCode = $script:TerminateCode; TimedOut = $false; Output = @('said by wsl.exe') }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-ConsoleProgram -MockWith {
            $script:ConsoleCalls.Add((@($FilePath) + @($ArgumentList)) -join ' ')
            $script:Distributions = $script:AfterWslInstall
            return $script:WslInstallCode
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -MockWith {
            # A parameter that was not passed arrives as $null inside a mock.
            $who = ''
            if ($AsRoot) { $who = 'as-root ' }
            $script:HelperCalls.Add($who + ((@($Distribution, $Verb) + @($Argument | Where-Object { $_ })) -join ' '))
            switch ($Verb) {
                'probe' {
                    if ($null -ne $script:ProbeResult) { return $script:ProbeResult }
                    $value = @{ tool = $script:Tools; probe = 'complete' }
                    if ($script:Manager -ne '') { $value['manager'] = $script:Manager }
                    return (New-HelperResult -Value $value)
                }
                'inspect' {
                    return (New-HelperResult -Value @{ path = '/mnt/c/Data/Team Site - Documents'; visible = 'yes'; key = 'yes'; identity = 'yes'; reach = 'yes'; login = 'ok' })
                }
                'install' {
                    if ($null -ne $script:InstallResult) { return $script:InstallResult }
                    if ($script:InstallCode -eq '0') { $script:Tools = $script:AllTools }
                    return (New-HelperResult -Value @{ refreshed = '0'; note = $script:InstallNotes; installed = $script:InstallCode })
                }
                default { return (New-HelperResult -ExitCode 64 -Value @{ error = "Unknown request: $Verb" }) }
            }
        }
    }

    Context 'what the check says can be put right' {
        It 'offers nothing on a computer that is ready' {
            $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
            @($result | Where-Object { @($_.Repair).Count -gt 0 }).Count | Should -Be 0
        }

        It 'offers to install the packages of the tools that are missing, where the distribution has apt-get' {
            $script:Tools = @('ssh-keygen')
            $check = Get-Check (Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl-tools'
            $check.Status | Should -Be 'ActionNeeded'
            @($check.Repair).Count | Should -Be 1
            $check.Repair[0].Kind | Should -Be 'Packages'
            $check.Repair[0].Distribution | Should -Be 'Ubuntu'
            $check.Repair[0].Package | Should -Be @('rsync', 'openssh-client')
            $check.Repair[0].Title | Should -Be "Install rsync and openssh-client in the Linux distribution 'Ubuntu'"
        }

        It 'offers nothing for missing tools where the distribution has another package manager, and still says what to do' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            $script:Manager = ''
            $check = Get-Check (Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl-tools'
            $check.Status | Should -Be 'ActionNeeded'
            @($check.Repair).Count | Should -Be 0
            $check.Fix | Should -BeLike '*other distributions have their own package manager*'
        }

        It 'offers to stop a distribution that does not answer' {
            $script:ProbeResult = New-HelperResult -ExitCode -2 -TimedOut $true
            $check = Get-Check (Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl-tools'
            @($check.Repair).Count | Should -Be 1
            $check.Repair[0].Kind | Should -Be 'Terminate'
            $check.Repair[0].Distribution | Should -Be 'Ubuntu'
        }

        It 'offers to install WSL with Ubuntu where there is no Linux distribution' {
            $script:Distributions = @()
            $check = Get-Check (Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl'
            $check.Status | Should -Be 'ActionNeeded'
            @($check.Repair).Count | Should -Be 1
            $check.Repair[0].Kind | Should -Be 'InstallWsl'
        }

        It 'offers nothing where WSL is turned off by policy' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $true }
            $check = Get-Check (Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl'
            $check.Status | Should -Be 'Blocked'
            @($check.Repair).Count | Should -Be 0
        }

        It 'leaves the repairs out of the JSON, which keeps the shape it had' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            Use-ScriptedConsole
            Invoke-Command -Command 'check' -AsJson | Should -Be 1
            $json = Get-ShownText | ConvertFrom-Json
            @($json[0].PSObject.Properties.Name) | Should -Be @('Id', 'Name', 'Configuration', 'Status', 'Detail', 'Fix')
            Get-ShownText | Should -Not -BeLike '*pinned-sync fix*'
        }
    }

    Context 'pinned-sync check' {
        It 'ends by saying that pinned-sync fix can put something right' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            Use-ScriptedConsole
            Invoke-Command -Command 'check' | Should -Be 1
            Get-ShownText | Should -BeLike '*Result: not ready.*This tool can put 1 thing right itself, if you agree. Run:  pinned-sync fix'
            # The check itself installs nothing and asks nothing.
            $script:Asked.Count | Should -Be 0
            @($script:HelperCalls | Where-Object { $_ -like '*install*' }).Count | Should -Be 0
        }

        It 'says nothing about it when there is nothing of the kind' {
            Use-ScriptedConsole
            Invoke-Command -Command 'check' | Should -Be 0
            Get-ShownText | Should -Not -BeLike '*pinned-sync fix*'
        }
    }

    Context 'pinned-sync fix' {
        It 'says so when everything is ready, and asks nothing' {
            Use-ScriptedConsole
            Invoke-Command -Command 'fix' | Should -Be 0
            Get-ShownText | Should -BeLike '*Everything is ready. There is nothing to put right.*'
            $script:Asked.Count | Should -Be 0
        }

        It 'installs what is missing, as root inside the distribution, after a yes, and checks again' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            Use-ScriptedConsole -Answer ''
            Invoke-Command -Command 'fix' | Should -Be 0

            $script:Asked | Should -Be @('Do that now? [Y/n]')
            $script:HelperCalls | Should -Contain 'as-root Ubuntu install rsync'
            $text = Get-ShownText
            $text | Should -BeLike "*This tool can put 1 thing right itself:*1) Install rsync in the Linux distribution 'Ubuntu'*Runs apt-get as root inside 'Ubuntu'*"
            $text | Should -BeLike "*Installing rsync in 'Ubuntu'.*Installed.*Checking again...*Result: ready.*"
            # Nothing was installed before the question was answered.
            $script:HelperCalls[0] | Should -Be 'Ubuntu probe'
        }

        It 'changes nothing after a no' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            Use-ScriptedConsole -Answer 'n'
            Invoke-Command -Command 'fix' | Should -Be 1
            @($script:HelperCalls | Where-Object { $_ -like '*install*' }).Count | Should -Be 0
            Get-ShownText | Should -BeLike '*Stopped. Nothing was changed.*'
        }

        It 'changes nothing when the question cannot be asked' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            Use-ScriptedConsole
            Invoke-Command -Command 'fix' | Should -Be 1
            @($script:HelperCalls | Where-Object { $_ -like '*install*' }).Count | Should -Be 0
        }

        It 'shows what apt-get said when it did not work, and reports the check as it then stands' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            $script:InstallCode = '100'
            $script:InstallNotes = @('Reading package lists...', 'E: Unable to locate package rsync')
            Use-ScriptedConsole -Answer 'y'
            Invoke-Command -Command 'fix' | Should -Be 1
            $text = Get-ShownText
            $text | Should -BeLike '*That did not work:*E: Unable to locate package rsync*Checking again...*Result: not ready.*'
            $text | Should -Not -BeLike '*Installed.*'
        }

        It 'says why when the distribution would not run the request' {
            $script:Tools = @('ssh', 'ssh-keygen', 'ssh-keyscan')
            $script:InstallResult = New-HelperResult -ExitCode 1 -Value @{ error = 'Packages can only be installed as root inside the Linux distribution.' }
            Use-ScriptedConsole -Answer 'y'
            Invoke-Command -Command 'fix' | Should -Be 1
            Get-ShownText | Should -BeLike '*That did not work:*Packages can only be installed as root*'
        }

        It 'stops a distribution that does not answer' {
            $script:ProbeResult = New-HelperResult -ExitCode -2 -TimedOut $true
            Use-ScriptedConsole -Answer 'y'
            Invoke-Command -Command 'fix' | Out-Null
            $script:WslCalls | Should -Be @('--terminate Ubuntu')
            Get-ShownText | Should -BeLike "*Stop the Linux distribution 'Ubuntu', so that it starts afresh*Stopping 'Ubuntu'...*Stopped.*"
        }

        It 'says how to stop everything when stopping the one distribution did not work' {
            $script:ProbeResult = New-HelperResult -ExitCode -2 -TimedOut $true
            $script:TerminateCode = 1
            Use-ScriptedConsole -Answer 'y'
            Invoke-Command -Command 'fix' | Out-Null
            Get-ShownText | Should -BeLike '*That did not work:*said by wsl.exe*wsl --shutdown*'
        }

        It 'installs WSL with Ubuntu in this console window, where there is no distribution' {
            $script:Distributions = @()
            Use-ScriptedConsole -Answer 'y'
            Invoke-Command -Command 'fix' | Out-Null
            $script:ConsoleCalls | Should -Be @('wsl.exe --install -d Ubuntu')
            Get-ShownText | Should -BeLike '*Install WSL with the Linux distribution Ubuntu*Running:  wsl --install -d Ubuntu*Installed.*Checking again...*'
        }

        It 'says that Windows has to be restarted when WSL is installed and Ubuntu is not there yet' {
            $script:Distributions = @()
            $script:AfterWslInstall = @()
            Use-ScriptedConsole -Answer 'y'
            Invoke-Command -Command 'fix' | Should -Be 1
            Get-ShownText | Should -BeLike '*Restart Windows, then run this again.*'
        }

        It 'says so when wsl.exe could not install' {
            $script:Distributions = @()
            $script:AfterWslInstall = @()
            $script:WslInstallCode = 1
            Use-ScriptedConsole -Answer 'y'
            Invoke-Command -Command 'fix' | Should -Be 1
            Get-ShownText | Should -BeLike '*wsl.exe ended with code 1.*administrator PowerShell window*'
        }

        It 'lists what is left for the person when it can do nothing about it itself' {
            $script:OneDriveRunning = $false
            Use-ScriptedConsole
            Invoke-Command -Command 'fix' | Should -Be 1
            $text = Get-ShownText
            $text | Should -BeLike '*Nothing of what is wrong can be put right by this tool itself.*OneDrive client*OneDrive is installed but not running*Fix: Start OneDrive*'
            $script:Asked.Count | Should -Be 0
        }

        It 'does a repair once, though two distributions of one name could ask for it' {
            InModuleScope OneDrivePinnedSync {
                $repair = New-Repair -Kind 'Packages' -Distribution 'Ubuntu' -Package @('rsync')
                $same = New-Repair -Kind 'Packages' -Distribution 'Ubuntu' -Package @('rsync')
                $other = New-Repair -Kind 'Packages' -Distribution 'Debian' -Package @('rsync')
                $results = @(
                    [pscustomobject]@{ Repair = @($repair) }
                    [pscustomobject]@{ Repair = @($same, $other) }
                    [pscustomobject]@{ Status = 'OK' }
                )
                @(Get-PendingRepair -Result $results | ForEach-Object { $_.Distribution }) | Should -Be @('Ubuntu', 'Debian')
            }
        }
    }
}
