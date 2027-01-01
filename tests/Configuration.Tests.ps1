BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    $script:Library = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'Contoso') -ChildPath 'Team Site - Documents'
    foreach ($folder in 'General', 'Projects') {
        New-Item -Path (Join-Path -Path $script:Library -ChildPath $folder) -ItemType Directory -Force | Out-Null
    }
    $script:General = Join-Path -Path $script:Library -ChildPath 'General'
    $script:Projects = Join-Path -Path $script:Library -ChildPath 'Projects'

    function Read-SavedFile {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:ConfigPath } { Read-PinnedSyncConfigFile -Path $Path }
    }
}

Describe 'Adding, changing and removing configurations' {
    BeforeEach {
        $script:ConfigPath = Join-Path -Path $TestDrive -ChildPath ("config-{0}.json" -f [guid]::NewGuid().ToString('N'))
        $script:SshCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $script:HelperCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'

        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OneDriveSyncEngineEntry -MockWith {
            [pscustomobject]@{ MountPoint = $script:Library; LibraryType = 'teamsite'; UrlNamespace = '' }
        }
        # Every file pinned, so the status shown during setup is the good one.
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
            [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'a.docx'; Attributes = 525344; Message = '' }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Initialize-PinnedSyncSsh -MockWith {
            $script:SshCalls.Add($Name)
            return $true
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-WslHelper -MockWith {
            $script:HelperCalls.Add((@($Distribution, $Verb) + @($Argument | Where-Object { $_ })) -join ' ')
            return (New-HelperResult -Value @{ removed = 'yes' })
        }
    }

    Context 'Add-PinnedSyncConfiguration' {
        It 'saves the whole synced folder with the suggested name and folder, and hands over to SSH setup' {
            # library 1, all of it, name, host, port, account, folder, save, ssh
            Use-ScriptedConsole -Answer '1', '1', '', 'linux-host.example.org', '', 'you', '', '', ''
            $saved = Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath

            $saved.Name | Should -Be 'team-site-documents'
            $file = Read-SavedFile
            $file.IsValid | Should -BeTrue
            @($file.Configurations).Count | Should -Be 1
            $only = $file.Configurations[0]
            $only.Source | Should -Be $script:Library
            $only.Library | Should -Be $script:Library
            $only.RemoteHost | Should -Be 'linux-host.example.org'
            $only.RemotePort | Should -Be 22
            $only.RemoteUser | Should -Be 'you'
            $only.RemotePath | Should -Be 'pinned-sync/team-site-documents'
            $only.WslDistribution | Should -Be ''
            @($only.Exclude) | Should -Contain '~$*'
            $script:SshCalls | Should -Be @('team-site-documents')
        }

        It 'saves one folder inside the synced folder, with typed answers' {
            Use-ScriptedConsole -Answer '1', '2', 'General', '', 'minutes', '192.0.2.10', '2222', 'svc_copy', '/srv/copies/minutes/', 'y', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null

            $only = (Read-SavedFile).Configurations[0]
            $only.Name | Should -Be 'minutes'
            $only.Source | Should -Be $script:General
            $only.Library | Should -Be $script:Library
            $only.RemoteHost | Should -Be '192.0.2.10'
            $only.RemotePort | Should -Be 2222
            $only.RemoteUser | Should -Be 'svc_copy'
            $only.RemotePath | Should -Be '/srv/copies/minutes'
            $script:SshCalls.Count | Should -Be 0
            Get-ShownText | Should -BeLike '*pinned-sync ssh minutes*'
        }

        It 'shows whether the chosen folder would pass the check today' {
            Use-ScriptedConsole -Answer '1', '1', '', 'linux-host.example.org', '', 'you', '', '', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null
            Get-ShownText | Should -BeLike '*All 1 file(s) are kept on this device.*'
        }

        It 'carries on, with advice, when files in the chosen folder are not kept on this device' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
                [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
                [pscustomobject]@{ Kind = 'File'; RelativePath = 'thin.docx'; Attributes = 5248544; Message = '' }
            }
            Use-ScriptedConsole -Answer '1', '1', '', 'linux-host.example.org', '', 'you', '', '', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null
            Get-ShownText | Should -BeLike '*1 file(s) are online-only.*Always keep on this device*'
            @((Read-SavedFile).Configurations).Count | Should -Be 1
        }

        It 'carries on, without that advice, when a folder in the chosen folder cannot be read' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
                [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Message = '' }
                [pscustomobject]@{ Kind = 'File'; RelativePath = 'fine.docx'; Attributes = 525344; Message = '' }
                [pscustomobject]@{ Kind = 'Error'; RelativePath = 'Locked'; Attributes = 0; Message = 'Access is denied.' }
            }
            Use-ScriptedConsole -Answer '1', '1', '', 'linux-host.example.org', '', 'you', '', '', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null
            Get-ShownText | Should -BeLike '*1 folder(s) could not be read*The push will refuse to run until that is put right.*'
            Get-ShownText | Should -Not -BeLike '*Always keep on this device*'
            @((Read-SavedFile).Configurations).Count | Should -Be 1
        }

        It 'shows a summary and saves nothing when the answer is no' {
            Use-ScriptedConsole -Answer '1', '1', '', 'linux-host.example.org', '', 'you', '', 'n'
            { Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath } | Should -Throw -ExceptionType ([System.OperationCanceledException])
            Get-ShownText | Should -BeLike "*copies from   $($script:Library)*to            you@linux-host.example.org:pinned-sync/team-site-documents*"
            Test-Path -LiteralPath $script:ConfigPath | Should -BeFalse
        }

        It 'saves nothing when the questions are abandoned part-way' {
            Use-ScriptedConsole -Answer '1', '1', '', 'linux-host.example.org'
            { Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath } | Should -Throw -ExceptionType ([System.OperationCanceledException])
            Test-Path -LiteralPath $script:ConfigPath | Should -BeFalse
        }

        It 'asks again for answers that cannot be used' {
            Use-ScriptedConsole -Answer '1', '1', 'two words', 'docs', 'you@linux-host.example.org', 'linux-host.example.org', '99999', '22', 'you', '~', '.ssh', 'copies/docs', '', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null
            $only = (Read-SavedFile).Configurations[0]
            $only.Name | Should -Be 'docs'
            $only.RemoteHost | Should -Be 'linux-host.example.org'
            $only.RemotePort | Should -Be 22
            $only.RemotePath | Should -Be 'copies/docs'
        }

        It 'keeps the configurations that are already there, and suggests a name that is free' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'general' -RemotePath 'pinned-sync/general')
            Use-ScriptedConsole -Answer '1', '2', 'General', '', '', 'linux-host.example.org', '', 'you', '', '', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null
            @((Read-SavedFile).Configurations | ForEach-Object { $_.Name }) | Should -Be @('general', 'general-2')
        }

        It 'refuses a name that is taken, whatever the capitals' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team')
            Use-ScriptedConsole -Answer '1', '1', 'TEAM', 'docs', 'linux-host.example.org', '', 'you', '', '', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null
            Get-ShownText | Should -BeLike "*already a configuration called 'TEAM'*"
            @((Read-SavedFile).Configurations | ForEach-Object { $_.Name }) | Should -Be @('team', 'docs')
        }

        It 'refuses a destination folder that another configuration already copies into' {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(New-TestConfiguration -Name 'team' -RemotePath 'pinned-sync/team')
            Use-ScriptedConsole -Answer '1', '1', 'docs', 'linux-host.example.org', '', 'you', 'pinned-sync/team', 'pinned-sync', 'pinned-sync/docs', '', 'n'
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath | Out-Null
            Get-ShownText | Should -BeLike "*'team' already copies into pinned-sync/team*"
            ((Read-SavedFile).Configurations | Where-Object { $_.Name -eq 'docs' }).RemotePath | Should -Be 'pinned-sync/docs'
        }

        It 'does not offer SSH setup when asked not to' {
            Use-ScriptedConsole -Answer '1', '1', '', 'linux-host.example.org', '', 'you', '', ''
            Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath -SkipSsh | Out-Null
            $script:SshCalls.Count | Should -Be 0
            $script:Answers.Count | Should -Be 0
        }

        It 'will not touch a settings file it cannot read' {
            Set-Content -LiteralPath $script:ConfigPath -Value 'not json {'
            { Add-PinnedSyncConfiguration -ConfigPath $script:ConfigPath } | Should -Throw -ExpectedMessage '*cannot be used*'
            Get-Content -LiteralPath $script:ConfigPath -Raw | Should -BeLike 'not json {*'
        }
    }

    Context 'Edit-PinnedSyncConfiguration' {
        BeforeEach {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team' -Source $script:General -Library $script:Library -WslDistribution 'Ubuntu'
                New-TestConfiguration -Name 'other' -Source $script:Projects -Library $script:Library -RemotePath 'pinned-sync/other'
            )
        }

        It 'keeps everything when Enter is pressed at each question' {
            # keep folder, host, port, account, folder, names to skip, save
            Use-ScriptedConsole -Answer '', '', '', '', '', '', ''
            $saved = Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath
            $saved.Source | Should -Be $script:General
            $saved.RemotePath | Should -Be 'pinned-sync/team'
            $saved.WslDistribution | Should -Be 'Ubuntu'
            @($saved.Exclude) | Should -Be @('~$*', '*.tmp', 'desktop.ini', 'Thumbs.db')
            $script:SshCalls.Count | Should -Be 0
            @((Read-SavedFile).Configurations | ForEach-Object { $_.Name }) | Should -Be @('team', 'other')
        }

        It 'offers the current answers' {
            Use-ScriptedConsole -Answer '', '', '', '', '', '', 'n'
            { Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath } | Should -Throw -ExceptionType ([System.OperationCanceledException])
            ($script:Asked -join "`n") | Should -BeLike '*`[linux-host.example.org`]*`[22`]*`[you`]*`[pinned-sync/team`]*'
            ($script:Asked -join "`n") | Should -Not -BeLike '*Name*`[team`]*'
        }

        It 'changes the folder that is copied' {
            Use-ScriptedConsole -Answer 'n', '1', '2', 'Projects', '', '', '', '', '', '', ''
            $saved = Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath
            $saved.Source | Should -Be $script:Projects
            $saved.Name | Should -Be 'team'
            $script:SshCalls.Count | Should -Be 0
        }

        It 'offers SSH setup again when the destination changes' {
            Use-ScriptedConsole -Answer '', '', '', '', 'pinned-sync/team-new', '', '', ''
            $saved = Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath
            $saved.RemotePath | Should -Be 'pinned-sync/team-new'
            Get-ShownText | Should -BeLike '*key on the Linux host no longer fits*'
            $script:SshCalls | Should -Be @('team')
        }

        It 'does not offer SSH setup for a configuration that never had it' {
            Use-ScriptedConsole -Answer '', 'other-host.example.org', '', '', '', '', ''
            Edit-PinnedSyncConfiguration -Name 'other' -ConfigPath $script:ConfigPath | Out-Null
            $script:SshCalls.Count | Should -Be 0
            $script:Answers.Count | Should -Be 0
        }

        It 'changes the names to skip' {
            Use-ScriptedConsole -Answer '', '', '', '', '', '*.bak, ~$*,  Thumbs.db ', ''
            $saved = Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath
            @($saved.Exclude) | Should -Be @('*.bak', '~$*', 'Thumbs.db')
        }

        It 'can skip no names at all' {
            Use-ScriptedConsole -Answer '', '', '', '', '', 'none', ''
            $saved = Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath
            @($saved.Exclude).Count | Should -Be 0
        }

        It 'refuses names to skip that the copy could not honour' {
            Use-ScriptedConsole -Answer '', '', '', '', '', 'docs/*.tmp', '*.tmp', ''
            $saved = Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath
            @($saved.Exclude) | Should -Be @('*.tmp')
            Get-ShownText | Should -BeLike '*may only use `* and `?*'
        }

        It 'still refuses the destination folder of another configuration' {
            Use-ScriptedConsole -Answer '', '', '', '', 'pinned-sync/other', 'pinned-sync/team', '', ''
            $saved = Edit-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath
            $saved.RemotePath | Should -Be 'pinned-sync/team'
            Get-ShownText | Should -BeLike "*'other' already copies into pinned-sync/other*"
        }

        It 'fails for a name that does not exist' {
            { Edit-PinnedSyncConfiguration -Name 'nope' -ConfigPath $script:ConfigPath } | Should -Throw -ExpectedMessage '*team, other*'
        }
    }

    Context 'Remove-PinnedSyncConfiguration' {
        BeforeEach {
            Save-TestConfiguration -Path $script:ConfigPath -Configuration @(
                New-TestConfiguration -Name 'team' -WslDistribution 'Ubuntu'
                New-TestConfiguration -Name 'other' -RemotePath 'pinned-sync/other'
            )
        }

        It 'removes nothing unless the answer is yes' {
            Use-ScriptedConsole -Answer ''
            { Remove-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath } | Should -Throw -ExceptionType ([System.OperationCanceledException])
            @((Read-SavedFile).Configurations).Count | Should -Be 2
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'removes the configuration and, when agreed, its key inside WSL' {
            Use-ScriptedConsole -Answer 'y', ''
            Remove-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath | Should -BeTrue
            @((Read-SavedFile).Configurations | ForEach-Object { $_.Name }) | Should -Be @('other')
            $script:HelperCalls | Should -Be @('Ubuntu remove team')
            $text = Get-ShownText
            $text | Should -BeLike '*Files already copied to the Linux host are left as they are.*'
            $text | Should -BeLike '*onedrive-pinned-sync:team*'
        }

        It 'leaves the key inside WSL when asked to' {
            Use-ScriptedConsole -Answer 'y', 'n'
            Remove-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath | Out-Null
            $script:HelperCalls.Count | Should -Be 0
        }

        It 'does not ask about a key for a configuration that never had SSH set up' {
            Use-ScriptedConsole -Answer 'y'
            Remove-PinnedSyncConfiguration -Name 'other' -ConfigPath $script:ConfigPath | Out-Null
            $script:HelperCalls.Count | Should -Be 0
            @((Read-SavedFile).Configurations | ForEach-Object { $_.Name }) | Should -Be @('team')
        }

        It 'does not start WSL for a distribution that is no longer installed' {
            Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { }
            Use-ScriptedConsole -Answer 'y'
            Remove-PinnedSyncConfiguration -Name 'team' -ConfigPath $script:ConfigPath | Out-Null
            $script:HelperCalls.Count | Should -Be 0
        }
    }
}
