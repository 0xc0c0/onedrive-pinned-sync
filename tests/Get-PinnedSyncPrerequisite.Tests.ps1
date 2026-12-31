BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force

    $script:Source = Join-Path -Path $TestDrive -ChildPath 'Team Site - Documents'
    New-Item -Path $script:Source -ItemType Directory -Force | Out-Null

    $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath 'config.json'
    function Set-TestConfig {
        param([string] $Distribution = '')
        @{
            source = $script:Source
            remote = @{ host = 'linux-host.example.org'; port = 2222; user = 'you' }
            wsl    = @{ distribution = $Distribution }
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:ConfigPath
    }

    function Get-Check {
        param([object[]] $Result, [string] $Id)
        return @($Result | Where-Object { $_.Id -eq $Id })[0]
    }
}

Describe 'Get-PinnedSyncPrerequisite' {
    BeforeEach {
        # A healthy Windows computer. Each test changes only what it is about.
        Set-TestConfig
        $script:WslCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:Distributions = @([pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true })
        $script:ToolsResult = $null
        $script:ToolPaths = @('/usr/bin/rsync', '/usr/bin/ssh', '/usr/bin/ssh-keygen', '/usr/bin/ssh-keyscan')
        $script:ScanOutput = @('# linux-host.example.org:2222 SSH-2.0-OpenSSH_9.9', 'linux-host.example.org ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIexamplekeyexamplekeyexamplekeyexamplekeyexa')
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
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -MockWith {
            $joined = $ArgumentList -join ' '
            $script:WslCalls.Add($joined)
            if ($joined -match 'command -v') {
                if ($null -ne $script:ToolsResult) { return $script:ToolsResult }
                return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = $script:ToolPaths }
            }
            if ($joined -match 'wslpath') { return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = @('/mnt/c/Data/Team Site - Documents') } }
            if ($joined -match 'test -d') { return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = @() } }
            if ($joined -match 'ssh-keyscan') { return [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = $script:ScanOutput } }
            return [pscustomobject]@{ ExitCode = 1; TimedOut = $false; Output = @('unexpected call') }
        }
    }

    It 'reports every check as OK on a computer that is ready' {
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        $notOk = @($result | Where-Object { $_.Status -ne 'OK' } | ForEach-Object { "$($_.Id)=$($_.Status)" })
        $notOk | Should -BeNullOrEmpty
        $result.Count | Should -Be 12
    }

    It 'always returns the same checks in the same order' {
        $ready = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | ForEach-Object { $_.Id })
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $false }
        $notWindows = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | ForEach-Object { $_.Id })
        $notWindows | Should -Be $ready
    }

    It 'is blocked, and skips everything else, when the computer is not Windows' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $false }
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        (Get-Check $result 'os').Status | Should -Be 'Blocked'
        @($result | Where-Object { $_.Id -ne 'os' -and $_.Status -ne 'Skipped' }).Count | Should -Be 0
        Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -Times 0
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

    It 'warns when scripts only run with a bypass' {
        $script:Policy = @{ MachinePolicy = 'Undefined'; UserPolicy = 'Undefined'; Process = 'Undefined'; CurrentUser = 'Undefined'; LocalMachine = 'Undefined' }
        (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'script-policy').Status | Should -Be 'Warning'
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

    It 'accepts a source folder below a synced location' {
        $script:Libraries = @([pscustomobject]@{ MountPoint = $TestDrive; LibraryType = 'mysite'; UrlNamespace = '' })
        (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'source-folder').Status | Should -Be 'OK'
    }

    It 'skips what depends on the config file when there is none' {
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath (Join-Path -Path $TestDrive -ChildPath 'absent.json'))
        (Get-Check $result 'config').Status | Should -Be 'ActionNeeded'
        foreach ($id in 'source-folder', 'pinned-files', 'wsl-source', 'remote-host') {
            (Get-Check $result $id).Status | Should -Be 'Skipped'
        }
        # WSL itself does not depend on the config file.
        (Get-Check $result 'wsl').Status | Should -Be 'OK'
        (Get-Check $result 'wsl-tools').Status | Should -Be 'OK'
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

    It 'is blocked when policy turns WSL off' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $true }
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        (Get-Check $result 'wsl').Status | Should -Be 'Blocked'
        (Get-Check $result 'wsl-tools').Status | Should -Be 'Skipped'
        (Get-Check $result 'remote-host').Status | Should -Be 'Skipped'
        Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -Times 0
    }

    It 'asks for action when WSL is missing, and gives the install command' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $false }
        $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl'
        $check.Status | Should -Be 'ActionNeeded'
        $check.Fix | Should -BeLike '*wsl --install*'
        Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -Times 0
    }

    It 'never starts wsl.exe when no distribution is set up' {
        $script:Distributions = @()
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        (Get-Check $result 'wsl').Status | Should -Be 'ActionNeeded'
        (Get-Check $result 'wsl-tools').Status | Should -Be 'Skipped'
        Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -Times 0
    }

    It 'names the default distribution it will use' {
        $script:Distributions = @(
            [pscustomobject]@{ Name = 'docker-desktop'; IsDefault = $false }
            [pscustomobject]@{ Name = 'Debian'; IsDefault = $true }
        )
        $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl'
        $check.Status | Should -Be 'OK'
        ($check.Detail -join ' ') | Should -BeLike "*'Debian'*"
    }

    It 'asks for action, and stops asking WSL, when the distribution does not answer' {
        $script:ToolsResult = [pscustomobject]@{ ExitCode = -2; TimedOut = $true; Output = @() }
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        (Get-Check $result 'wsl-tools').Status | Should -Be 'ActionNeeded'
        (Get-Check $result 'wsl-source').Status | Should -Be 'Skipped'
        (Get-Check $result 'remote-host').Status | Should -Be 'Skipped'
        Should -Invoke -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -Times 1 -Exactly
    }

    It 'asks for action when the distribution cannot run a command' {
        $script:ToolsResult = [pscustomobject]@{ ExitCode = 1; TimedOut = $false; Output = @('The distribution is not responding.') }
        $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl-tools'
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike '*not responding*'
    }

    It 'asks for action when the configured distribution is not installed' {
        Set-TestConfig -Distribution 'Debian'
        (Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'wsl').Status | Should -Be 'ActionNeeded'
    }

    It 'runs every WSL command in the configured distribution' {
        Set-TestConfig -Distribution 'Ubuntu'
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        (Get-Check $result 'wsl').Status | Should -Be 'OK'
        $script:WslCalls.Count | Should -BeGreaterThan 0
        @($script:WslCalls | Where-Object { $_ -notlike '--distribution Ubuntu *' }).Count | Should -Be 0
    }

    It 'names the tools that are missing inside WSL' {
        $script:ToolPaths = @('/usr/bin/ssh', '/usr/bin/ssh-keygen', '/usr/bin/ssh-keyscan')
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        $check = Get-Check $result 'wsl-tools'
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike '*rsync*'
        ($check.Detail -join ' ') | Should -Not -BeLike '*ssh-keygen*'
        (Get-Check $result 'remote-host').Status | Should -Be 'Skipped'
    }

    It 'passes the source folder to WSL with forward slashes' {
        Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath | Out-Null
        $call = @($script:WslCalls | Where-Object { $_ -match 'wslpath' })[0]
        $call | Should -Not -BeLike '*\*'
    }

    It 'asks for action when the Linux host does not answer' {
        $script:ScanOutput = @()
        $check = Get-Check @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath) 'remote-host'
        $check.Status | Should -Be 'ActionNeeded'
        ($check.Detail -join ' ') | Should -BeLike '*port 2222*'
    }

    It 'marks the values that identify this computer as sensitive' {
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath)
        (Get-Check $result 'source-folder').Sensitive | Should -Contain $script:Source
        (Get-Check $result 'remote-host').Sensitive | Should -Contain 'linux-host.example.org'
        (Get-Check $result 'synced-locations').Sensitive | Should -Contain $script:Source
    }
}
