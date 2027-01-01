BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule
    $script:WindowsFolder = Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'windows'
    $script:EntryScript = Join-Path -Path $script:WindowsFolder -ChildPath 'pinned-sync.ps1'
    $script:Starter = Join-Path -Path $script:WindowsFolder -ChildPath 'pinned-sync.cmd'
    $script:OnWindows = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

Describe 'Invoke-PinnedSyncCommand' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("cli-{0}.json" -f [guid]::NewGuid().ToString('N'))
        $script:Calls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:SshWorks = $true
        $script:CheckStatuses = @('OK')

        Mock -ModuleName OneDrivePinnedSync -CommandName Add-PinnedSyncConfiguration -MockWith { $script:Calls.Add('add') }
        Mock -ModuleName OneDrivePinnedSync -CommandName Edit-PinnedSyncConfiguration -MockWith { $script:Calls.Add("edit $Name") }
        Mock -ModuleName OneDrivePinnedSync -CommandName Remove-PinnedSyncConfiguration -MockWith { $script:Calls.Add("remove $Name"); return $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Initialize-PinnedSyncSsh -MockWith { $script:Calls.Add("ssh $Name"); return $script:SshWorks }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-PinnedSyncPrerequisite -MockWith {
            $script:Calls.Add("check $Name".Trim())
            foreach ($status in $script:CheckStatuses) {
                [pscustomobject]@{ Id = 'os'; Name = 'Windows version'; Configuration = ''; Status = $status; Detail = @('C:\Users\you'); Fix = ''; Sensitive = @('C:\Users\you') }
            }
        }
        Use-ScriptedConsole
    }

    It 'shows the commands for help, and when no command is given' {
        Invoke-PinnedSyncCommand -Command 'help' | Should -Be 0
        Invoke-PinnedSyncCommand | Should -Be 0
        $text = Get-ShownText
        foreach ($command in 'add', 'list', 'edit', 'ssh', 'check', 'push', 'remove') {
            $text | Should -BeLike "*pinned-sync $command*"
        }
        $text | Should -BeLike '*not by editing the settings file*'
        $text | Should -BeLike '*-Preview*-Thorough*-AllowLargeDeletion*'
    }

    It 'says so, shows the commands and fails for a command that does not exist' {
        Invoke-PinnedSyncCommand -Command 'sync-everything' | Should -Be 1
        Get-ShownText | Should -BeLike "*There is no command 'sync-everything'.*pinned-sync add*"
    }

    It 'takes the command whatever the capitals' {
        Invoke-PinnedSyncCommand -Command 'ADD' | Should -Be 0
        $script:Calls | Should -Be @('add')
    }

    Context 'list' {
        It 'says how to start when there are no configurations' {
            Invoke-PinnedSyncCommand -Command 'list' -ConfigPath $script:ConfigPath | Should -Be 0
            Get-ShownText | Should -BeLike '*no configurations yet*pinned-sync add*'
        }

        It 'shows each configuration: what it copies, where to, and its SSH state' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu'
                New-TestConfiguration -Name 'shared' -RemotePath '/srv/copies/shared' -RemotePort 2222 -Exclude @()
            )
            Invoke-PinnedSyncCommand -Command 'list' -ConfigPath $script:ConfigPath | Should -Be 0
            $text = Get-ShownText
            $text | Should -BeLike '*2 configuration(s)*'
            $text | Should -BeLike "*team*copies from   C:\Users\you\Contoso\Team Site - Documents*you@linux-host.example.org:pinned-sync/team   (SSH port 22; inside the home folder there)*runs in the Linux distribution 'Ubuntu'*"
            $text | Should -BeLike '*shared*you@linux-host.example.org:/srv/copies/shared   (SSH port 2222; a full path)*skipping      nothing*SSH not set up yet*'
        }
    }

    Context 'commands about one configuration' {
        BeforeEach {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team'
                New-TestConfiguration -Name 'notes' -RemotePath 'pinned-sync/notes'
            )
        }

        It 'runs <Command> for the named configuration' -ForEach @(
            @{ Command = 'edit' }
            @{ Command = 'ssh' }
            @{ Command = 'remove' }
        ) {
            Invoke-PinnedSyncCommand -Command $Command -Name 'NOTES' -ConfigPath $script:ConfigPath | Should -Be 0
            $script:Calls | Should -Be @("$Command notes")
        }

        It 'asks which configuration when no name is given and there are several' {
            Use-ScriptedConsole -Answer '2'
            Invoke-PinnedSyncCommand -Command 'ssh' -ConfigPath $script:ConfigPath | Should -Be 0
            $script:Calls | Should -Be @('ssh notes')
        }

        It 'fails, naming the configurations, for a name that does not exist' {
            Invoke-PinnedSyncCommand -Command 'edit' -Name 'nope' -ConfigPath $script:ConfigPath | Should -Be 1
            Get-ShownText | Should -BeLike '*Could not finish:*team, notes*'
            $script:Calls.Count | Should -Be 0
        }

        It 'fails when SSH setup did not get to a working sign-in' {
            $script:SshWorks = $false
            Invoke-PinnedSyncCommand -Command 'ssh' -Name 'team' -ConfigPath $script:ConfigPath | Should -Be 1
        }

        It 'reports a cancelled command as stopped, not as an error' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Remove-PinnedSyncConfiguration -MockWith {
                throw (New-Object -TypeName System.OperationCanceledException -ArgumentList 'Nothing was removed.')
            }
            Invoke-PinnedSyncCommand -Command 'remove' -Name 'team' -ConfigPath $script:ConfigPath | Should -Be 1
            Get-ShownText | Should -BeLike '*Stopped. Nothing was removed.*'
            Get-ShownText | Should -Not -BeLike '*Could not finish*'
        }
    }

    Context 'push' {
        BeforeEach {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu'
                New-TestConfiguration -Name 'notes' -RemotePath 'pinned-sync/notes' -WslDistribution 'Ubuntu'
            )
            $script:Failing = @()
            Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-PinnedSyncPush -MockWith {
                $options = @(foreach ($option in 'Preview', 'Thorough', 'AllowLargeDeletion') { if ((Get-Variable -Name $option -ValueOnly)) { "-$option" } })
                $script:Calls.Add((@("push $Name") + $options) -join ' ')
                $ConfigPath | Should -Be $script:ConfigPath
                $problem = ''
                if ($script:Failing -contains $Name) { $problem = 'Not every file in the source is kept on this device.' }
                [pscustomobject]@{ Name = $Name; Pushed = ($problem -eq ''); Problem = $problem }
            }
        }

        It 'pushes the configuration that is named' {
            Invoke-PinnedSyncCommand -Command 'push' -Name 'NOTES' -ConfigPath $script:ConfigPath | Should -Be 0
            $script:Calls | Should -Be @('push notes')
            Get-ShownText | Should -Not -BeLike '*configurations are done*'
        }

        It 'pushes every configuration, in order, when none is named, and does not ask which' {
            Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath | Should -Be 0
            $script:Calls | Should -Be @('push team', 'push notes')
            $script:Asked.Count | Should -Be 0
            Get-ShownText | Should -BeLike '*All 2 configurations are done.'
        }

        It 'passes the options on' {
            Invoke-PinnedSyncCommand -Command 'push' -Name 'team' -ConfigPath $script:ConfigPath -Preview | Should -Be 0
            Invoke-PinnedSyncCommand -Command 'push' -Name 'team' -ConfigPath $script:ConfigPath -Thorough -AllowLargeDeletion | Should -Be 0
            Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath -Thorough | Should -Be 0
            $script:Calls | Should -Be @('push team -Preview', 'push team -Thorough -AllowLargeDeletion', 'push team -Thorough', 'push notes -Thorough')
        }

        It 'fails when the push did not complete' {
            $script:Failing = @('team')
            Invoke-PinnedSyncCommand -Command 'push' -Name 'team' -ConfigPath $script:ConfigPath | Should -Be 1
        }

        It 'goes on to the others when one did not complete, names it at the end, and fails' {
            $script:Failing = @('team')
            Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath | Should -Be 1
            $script:Calls | Should -Be @('push team', 'push notes')
            Get-ShownText | Should -BeLike '*Not done: team.'
        }

        It 'wants a name before it lets a push delete most of a copy' {
            Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath -AllowLargeDeletion | Should -Be 1
            $script:Calls.Count | Should -Be 0
            Get-ShownText | Should -BeLike '*Say which configuration may delete that much:  pinned-sync push <name> -AllowLargeDeletion'
        }

        It 'needs no name for that when there is only one configuration' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu')
            Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath -AllowLargeDeletion | Should -Be 0
            $script:Calls | Should -Be @('push team -AllowLargeDeletion')
        }

        It 'says how to start when there is nothing to push' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @()
            Invoke-PinnedSyncCommand -Command 'push' -ConfigPath $script:ConfigPath | Should -Be 1
            Get-ShownText | Should -BeLike '*There are no configurations yet. Add one with:  pinned-sync add'
            $script:Calls.Count | Should -Be 0
        }

        It 'fails, naming the configurations, for a name that does not exist' {
            Invoke-PinnedSyncCommand -Command 'push' -Name 'nope' -ConfigPath $script:ConfigPath | Should -Be 1
            Get-ShownText | Should -BeLike '*Could not finish:*team, notes*'
            $script:Calls.Count | Should -Be 0
        }
    }

    Context 'check' {
        It 'exits with <Code> when the statuses are <Statuses>' -ForEach @(
            @{ Statuses = @('OK', 'Warning', 'Skipped'); Code = 0 }
            @{ Statuses = @('OK', 'ActionNeeded'); Code = 1 }
            @{ Statuses = @('ActionNeeded', 'Blocked'); Code = 2 }
        ) {
            $script:CheckStatuses = $Statuses
            Invoke-PinnedSyncCommand -Command 'check' -ConfigPath $script:ConfigPath | Should -Be $Code
            Get-ShownText | Should -BeLike '*Summary:*Result:*'
        }

        It 'checks everything without a name, and one configuration with a name' {
            Invoke-PinnedSyncCommand -Command 'check' -ConfigPath $script:ConfigPath | Out-Null
            Invoke-PinnedSyncCommand -Command 'check' -Name 'team' -ConfigPath $script:ConfigPath | Out-Null
            $script:Calls | Should -Be @('check', 'check team')
        }

        It 'hides what identifies this computer when asked to redact' {
            Invoke-PinnedSyncCommand -Command 'check' -ConfigPath $script:ConfigPath -Redact | Out-Null
            Get-ShownText | Should -Not -BeLike '*C:\Users\you*'
            Get-ShownText | Should -BeLike '*<redacted>*'
        }

        It 'writes the results as JSON when asked' {
            Invoke-PinnedSyncCommand -Command 'check' -ConfigPath $script:ConfigPath -AsJson | Should -Be 0
            $data = (Get-ShownText) | ConvertFrom-Json
            $data.Id | Should -Be 'os'
            $data.Status | Should -Be 'OK'
            @($data.PSObject.Properties.Name) | Should -Not -Contain 'Sensitive'
        }
    }
}

Describe 'The pinned-sync script' {
    BeforeAll {
        $script:Shell = (Get-Process -Id $PID).Path
        function Invoke-EntryScript {
            param([string[]] $Arguments)
            $output = @(& $script:Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script:EntryScript @Arguments 2>&1)
            return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
        }
    }

    It 'shows the commands and succeeds for help' {
        $run = Invoke-EntryScript -Arguments @('help')
        $run.Code | Should -Be 0
        $run.Text | Should -BeLike '*pinned-sync add*pinned-sync check*'
    }

    It 'lists nothing, and succeeds, before any configuration exists' {
        $run = Invoke-EntryScript -Arguments @('list', '-ConfigPath', (Join-Path -Path $TestDrive -ChildPath 'none.json'))
        $run.Code | Should -Be 0
        $run.Text | Should -BeLike '*no configurations yet*'
    }

    It 'runs the check to the end on this computer and reports a result' {
        $run = Invoke-EntryScript -Arguments @('check', '-ConfigPath', (Join-Path -Path $TestDrive -ChildPath 'none.json'))
        $run.Text | Should -BeLike '*This computer*Summary:*Result:*'
        $run.Code | Should -BeIn @(1, 2)
    }

    It 'fails for a command that does not exist' {
        (Invoke-EntryScript -Arguments @('nonsense')).Code | Should -Be 1
    }

    It 'stops, saving nothing, when a question cannot be asked' {
        $config = Join-Path -Path $TestDrive -ChildPath 'unattended.json'
        $run = Invoke-EntryScript -Arguments @('add', '-ConfigPath', $config)
        $run.Code | Should -Be 1
        $run.Text | Should -BeLike '*Stopped.*'
        Test-Path -LiteralPath $config | Should -BeFalse
    }

    It 'can be started with pinned-sync.cmd, which passes the command and the exit code through' -Skip:(-not $script:OnWindows) {
        $output = @(& $script:Starter help 2>&1)
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -BeLike '*pinned-sync add*'

        & $script:Starter nonsense 2>&1 | Out-Null
        $LASTEXITCODE | Should -Be 1
    }

    It 'can be started from a PowerShell 7 window, whose module search path Windows PowerShell cannot use' -Skip:(-not $script:OnWindows) {
        # What a PowerShell 7 window hands down to the programs it starts: a search path
        # with a module of the same name as one of Windows PowerShell's own, which Windows
        # PowerShell cannot load. The check needs a command from that module.
        $modules = Join-Path -Path $TestDrive -ChildPath 'newer-modules'
        $folder = Join-Path -Path $modules -ChildPath 'Microsoft.PowerShell.Security'
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $folder -ChildPath 'Microsoft.PowerShell.Security.psd1') -Value @(
            '@{'
            "    ModuleVersion     = '7.0.0.0'"
            "    GUID              = 'b7a3c2de-5f10-4c7e-9d4b-2f6a8e1c0d35'"
            "    PowerShellVersion = '7.0'"
            "    CmdletsToExport   = @('Get-ExecutionPolicy')"
            '}'
        )

        $config = Join-Path -Path $TestDrive -ChildPath 'no-settings-yet.json'
        $before = $env:PSModulePath
        $env:PSModulePath = $modules + ';' + $before
        try {
            $output = @(& $script:Starter check -ConfigPath $config 2>&1)
            $code = $LASTEXITCODE
        }
        finally {
            $env:PSModulePath = $before
        }

        $text = $output -join "`n"
        $text | Should -Not -BeLike '*could not be loaded*'
        $text | Should -BeLike '*Script execution policy*Summary: *'
        $code | Should -BeIn @(0, 1, 2) -Because $text
    }
}
