BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    # A synced library with a few folders in it.
    $script:Library = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath 'Contoso') -ChildPath 'Team Site - Documents'
    foreach ($folder in 'General', 'Projects', (Join-Path -Path 'Projects' -ChildPath '2026'), (Join-Path -Path 'Projects' -ChildPath 'Archive'), 'u') {
        New-Item -Path (Join-Path -Path $script:Library -ChildPath $folder) -ItemType Directory -Force | Out-Null
    }
    Set-Content -LiteralPath (Join-Path -Path $script:Library -ChildPath 'readme.txt') -Value 'a file, not a folder'
    $script:OneDrive = Join-Path -Path $TestDrive -ChildPath 'OneDrive - Contoso'
    New-Item -Path $script:OneDrive -ItemType Directory -Force | Out-Null
}

Describe 'Get-SubfolderName' {
    It 'lists folders only, in name order' {
        $names = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:Library } { Get-SubfolderName -Path $Path }
        @($names) | Should -Be @('General', 'Projects', 'u')
    }

    It 'leaves out links to folders' {
        $link = Join-Path -Path $script:Library -ChildPath 'Shortcut'
        try {
            New-Item -ItemType SymbolicLink -Path $link -Target $script:OneDrive -ErrorAction Stop | Out-Null
        }
        catch {
            Set-ItResult -Skipped -Because 'this account may not create symbolic links'
            return
        }
        try {
            $names = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:Library } { Get-SubfolderName -Path $Path }
            @($names) | Should -Not -Contain 'Shortcut'
        }
        finally {
            (Get-Item -LiteralPath $link).Delete()
        }
    }
}

Describe 'Select-Subfolder' {
    BeforeAll {
        function Select-TestSubfolder {
            InModuleScope OneDrivePinnedSync -Parameters @{ Root = $script:Library } { Select-Subfolder -Root $Root }
        }
    }

    It 'chooses the folder shown when Enter is pressed' {
        Use-ScriptedConsole -Answer ''
        Select-TestSubfolder | Should -Be $script:Library
    }

    It 'opens a folder by its number, then chooses it' {
        Use-ScriptedConsole -Answer '1', ''
        Select-TestSubfolder | Should -Be (Join-Path -Path $script:Library -ChildPath 'General')
        Get-ShownText | Should -BeLike '*1) General*2) Projects*'
    }

    It 'opens folders by name, whatever the capitals, several levels down' {
        Use-ScriptedConsole -Answer 'projects', '2026', ''
        Select-TestSubfolder | Should -Be (Join-Path -Path (Join-Path -Path $script:Library -ChildPath 'Projects') -ChildPath '2026')
    }

    It 'goes back up with u, but not above the synced folder' {
        Use-ScriptedConsole -Answer 'u', '2', 'u', '1', ''
        Select-TestSubfolder | Should -Be (Join-Path -Path $script:Library -ChildPath 'General')
        Get-ShownText | Should -BeLike '*top of the synced folder*'
    }

    It 'can still reach a folder that is called u, by its number' {
        Use-ScriptedConsole -Answer '3', ''
        Select-TestSubfolder | Should -Be (Join-Path -Path $script:Library -ChildPath 'u')
    }

    It 'says so when a folder has no folders inside' {
        Use-ScriptedConsole -Answer '1', ''
        Select-TestSubfolder | Out-Null
        Get-ShownText | Should -BeLike '*(no folders inside)*'
    }

    It 'asks again for a folder that is not there, then gives up' {
        Use-ScriptedConsole -Answer 'Nope', '9', 'x', 'y', 'z'
        { Select-TestSubfolder } | Should -Throw -ExceptionType ([System.OperationCanceledException])
        Get-ShownText | Should -BeLike "*There is no folder 'Nope' here.*"
    }

    It 'cancels on q' {
        Use-ScriptedConsole -Answer '2', 'q'
        { Select-TestSubfolder } | Should -Throw -ExceptionType ([System.OperationCanceledException])
    }

    It 'shows only the first folders of a very long list, and opens the others by name' {
        $big = Join-Path -Path $TestDrive -ChildPath 'Big'
        1..45 | ForEach-Object { New-Item -Path (Join-Path -Path $big -ChildPath ('folder-{0:d2}' -f $_)) -ItemType Directory -Force | Out-Null }
        Use-ScriptedConsole -Answer 'folder-45', ''
        $picked = InModuleScope OneDrivePinnedSync -Parameters @{ Root = $big } { Select-Subfolder -Root $Root }
        $picked | Should -Be (Join-Path -Path $big -ChildPath 'folder-45')
        Get-ShownText | Should -BeLike '*and 5 more*'
        Get-ShownText | Should -Not -BeLike '*) folder-41*'
    }
}

Describe 'Select-SourceFolder' {
    BeforeEach {
        $script:Entries = @(
            [pscustomobject]@{ MountPoint = $script:Library; LibraryType = 'teamsite'; UrlNamespace = 'https://contoso.sharepoint.com/sites/team/Shared Documents/' }
            [pscustomobject]@{ MountPoint = $script:OneDrive; LibraryType = 'mysite'; UrlNamespace = '' }
            [pscustomobject]@{ MountPoint = (Join-Path -Path $TestDrive -ChildPath 'No Longer There'); LibraryType = 'teamsite'; UrlNamespace = '' }
        )
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-OneDriveSyncEngineEntry -MockWith { $script:Entries }
        function Select-TestSource {
            InModuleScope OneDrivePinnedSync { Select-SourceFolder }
        }
    }

    It 'offers the folders OneDrive syncs that exist, and says what each is' {
        Use-ScriptedConsole -Answer '1', '1'
        Select-TestSource | Out-Null
        $text = Get-ShownText
        $text | Should -BeLike "*1) $($script:Library)   (SharePoint or Teams library)*"
        $text | Should -BeLike "*2) $($script:OneDrive)   (your OneDrive)*"
        $text | Should -Not -BeLike '*No Longer There*'
    }

    It 'takes the whole synced folder' {
        Use-ScriptedConsole -Answer '1', '1'
        $picked = Select-TestSource
        $picked.Source | Should -Be $script:Library
        $picked.Library | Should -Be $script:Library
    }

    It 'takes the whole synced folder when Enter is pressed at "all or one folder"' {
        Use-ScriptedConsole -Answer '2', ''
        (Select-TestSource).Source | Should -Be $script:OneDrive
    }

    It 'takes a folder inside the synced folder, and remembers which synced folder it is in' {
        Use-ScriptedConsole -Answer '1', '2', 'Projects', 'Archive', ''
        $picked = Select-TestSource
        $picked.Source | Should -Be (Join-Path -Path (Join-Path -Path $script:Library -ChildPath 'Projects') -ChildPath 'Archive')
        $picked.Library | Should -Be $script:Library
    }

    It 'lets a path be typed, insisting that the folder exists' {
        $typed = Join-Path -Path $script:Library -ChildPath 'General'
        Use-ScriptedConsole -Answer '3', (Join-Path -Path $TestDrive -ChildPath 'absent'), $typed, '1'
        $picked = Select-TestSource
        $picked.Source | Should -Be $typed
        $picked.Library | Should -Be ''
        Get-ShownText | Should -BeLike '*That folder does not exist.*'
    }

    It 'takes a path the way File Explorer copies it, between double quotes' {
        $typed = Join-Path -Path $script:Library -ChildPath 'General'
        Use-ScriptedConsole -Answer '3', ('  "' + $typed + '"  '), '1'
        (Select-TestSource).Source | Should -Be $typed
    }

    It 'takes a path that starts from an environment variable' {
        $env:PINNED_SYNC_TEST_LIBRARY = $script:Library
        try {
            Use-ScriptedConsole -Answer '3', (Join-Path -Path '%PINNED_SYNC_TEST_LIBRARY%' -ChildPath 'General'), '1'
            (Select-TestSource).Source | Should -Be (Join-Path -Path $script:Library -ChildPath 'General')
        }
        finally {
            Remove-Item -Path 'Env:PINNED_SYNC_TEST_LIBRARY' -ErrorAction SilentlyContinue
        }
    }

    It 'does not take a pair of quotes with nothing between them for a folder' {
        Use-ScriptedConsole -Answer '3', '""', $script:OneDrive, '1'
        (Select-TestSource).Source | Should -Be $script:OneDrive
        Get-ShownText | Should -BeLike '*That folder does not exist.*'
    }

    It 'explains how to sync a library when OneDrive syncs nothing, and still lets a path be typed' {
        $script:Entries = @()
        Use-ScriptedConsole -Answer $script:OneDrive, '1'
        (Select-TestSource).Source | Should -Be $script:OneDrive
        Get-ShownText | Should -BeLike '*is not syncing any folder*Add shortcut*type its path*'
        $script:Asked[0] | Should -BeLike 'Folder path*'
    }
}

Describe 'Get-SuggestedName' {
    It 'suggests <Expected> for the folder <Leaf>' -ForEach @(
        @{ Leaf = 'Team Site - Documents'; Taken = @(); Expected = 'team-site-documents' }
        @{ Leaf = 'General'; Taken = @(); Expected = 'general' }
        @{ Leaf = 'General'; Taken = @('general'); Expected = 'general-2' }
        @{ Leaf = 'General'; Taken = @('General', 'general-2'); Expected = 'general-3' }
        @{ Leaf = '---'; Taken = @(); Expected = 'copy' }
        @{ Leaf = ('Long Name ' * 10); Taken = @(); Expected = 'long-name-long-name-long-name-long-name' }
    ) {
        $source = Join-Path -Path $TestDrive -ChildPath $Leaf
        $name = InModuleScope OneDrivePinnedSync -Parameters @{ Source = $source; Taken = $Taken } { Get-SuggestedName -Source $Source -Taken $Taken }
        $name | Should -BeExactly $Expected
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $name } { Get-NameProblem -Value $Value } | Should -BeNullOrEmpty
    }
}

Describe 'Get-DestinationClash' {
    BeforeAll {
        function Test-Clash {
            param([string] $RemoteHost = 'linux-host.example.org', [string] $RemoteUser = 'you', [string] $RemotePath, [object[]] $Other)
            InModuleScope OneDrivePinnedSync -Parameters @{ RemoteHost = $RemoteHost; RemoteUser = $RemoteUser; RemotePath = $RemotePath; Other = $Other } {
                Get-DestinationClash -RemoteHost $RemoteHost -RemoteUser $RemoteUser -RemotePath $RemotePath -Other $Other
            }
        }
        $script:Other = @(
            New-TestConfiguration -Name 'team' -RemotePath 'pinned-sync/team'
            New-TestConfiguration -Name 'shared' -RemotePath '/srv/copies/shared'
        )
    }

    It 'finds <Path> to clash: <Clash>' -ForEach @(
        @{ Path = 'pinned-sync/team'; Clash = $true }
        @{ Path = '~/pinned-sync/team/'; Clash = $true }
        @{ Path = 'pinned-sync/team/inner'; Clash = $true }
        @{ Path = 'pinned-sync'; Clash = $true }
        @{ Path = '/srv/copies'; Clash = $true }
        @{ Path = '/srv/copies/shared/x'; Clash = $true }
        @{ Path = 'pinned-sync/team2'; Clash = $false }
        @{ Path = 'pinned-sync/Team'; Clash = $false }
        @{ Path = 'other/team'; Clash = $false }
        @{ Path = '/srv/copies/shared2'; Clash = $false }
    ) {
        $message = Test-Clash -RemotePath $Path -Other $script:Other
        ($message -ne '') | Should -Be $Clash
    }

    It 'names the configuration that is in the way' {
        Test-Clash -RemotePath 'pinned-sync/team' -Other $script:Other | Should -BeLike "*'team'*delete each other*"
    }

    It 'sees no clash on another host' {
        Test-Clash -RemoteHost 'other-host.example.org' -RemotePath 'pinned-sync/team' -Other $script:Other | Should -BeNullOrEmpty
    }

    It 'sees no clash between the home folders of two accounts, but does for a full path' {
        Test-Clash -RemoteUser 'someone' -RemotePath 'pinned-sync/team' -Other $script:Other | Should -BeNullOrEmpty
        Test-Clash -RemoteUser 'someone' -RemotePath '/srv/copies/shared' -Other $script:Other | Should -Not -BeNullOrEmpty
    }

    It 'sees no clash when there are no other configurations' {
        Test-Clash -RemotePath 'pinned-sync/team' -Other @() | Should -BeNullOrEmpty
    }
}
