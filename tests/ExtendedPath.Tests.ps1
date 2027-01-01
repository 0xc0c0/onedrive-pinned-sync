# Paths longer than 260 characters on Windows. On most computers Windows refuses such a
# path unless it is written as "\\?\C:\...". The module writes the paths it reads the
# source through in that form itself, so a push depends neither on the setting of Windows
# that lifts the limit nor on which PowerShell runs it. CI turns that setting off before
# these tests, so that they show what happens on most computers.

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    $script:OnWindows = ([System.IO.Path]::DirectorySeparatorChar -eq [char]'\')

    function ConvertTo-Long {
        param([string] $Path)
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $Path } { ConvertTo-ExtendedLengthPath -Path $Path }
    }

    function ConvertFrom-Long {
        param([string] $Text)
        InModuleScope OneDrivePinnedSync -Parameters @{ Text = $Text } { ConvertFrom-ExtendedLengthPath -Text $Text }
    }
}

Describe 'The form of a path that Windows does not limit in length' {
    It 'is given to a full path: <Path>' -ForEach @(
        @{ Path = 'C:\Users\you\Contoso\Team Site - Documents'; Expected = '\\?\C:\Users\you\Contoso\Team Site - Documents' }
        @{ Path = 'C:/Users/you/Contoso'; Expected = '\\?\C:\Users\you\Contoso' }
        @{ Path = 'C:\Users\you\Contoso\General\..\Plans\.\a.txt'; Expected = '\\?\C:\Users\you\Contoso\Plans\a.txt' }
        @{ Path = 'C:\'; Expected = '\\?\C:\' }
        @{ Path = '\\server.example.org\share\Team Site'; Expected = '\\?\UNC\server.example.org\share\Team Site' }
    ) {
        if (-not $script:OnWindows) {
            Set-ItResult -Skipped -Because 'only Windows has that form'
            return
        }
        ConvertTo-Long -Path $Path | Should -BeExactly $Expected
    }

    It 'leaves alone what is in that form already, and what is not a full path: <Path>' -ForEach @(
        @{ Path = '\\?\C:\Users\you\Contoso' }
        @{ Path = '\\?\UNC\server.example.org\share\Team Site' }
        @{ Path = '\\.\pipe\something' }
        @{ Path = 'Contoso\Team Site - Documents' }
        @{ Path = 'C:Contoso' }
        @{ Path = '\Users\you' }
        @{ Path = '' }
    ) {
        ConvertTo-Long -Path $Path | Should -BeExactly $Path
    }

    It 'leaves every path alone where folders are not separated by \: <Path>' -ForEach @(
        @{ Path = '/home/you/Contoso/Team Site - Documents' }
        @{ Path = 'C:\Users\you\Contoso' }
        @{ Path = '\\server.example.org\share' }
    ) {
        if ($script:OnWindows) {
            Set-ItResult -Skipped -Because 'this is about the other systems'
            return
        }
        ConvertTo-Long -Path $Path | Should -BeExactly $Path
    }

    It 'is taken out again of a path, and of what the system said about one' -ForEach @(
        @{ Text = '\\?\C:\Users\you\Contoso\a.txt'; Expected = 'C:\Users\you\Contoso\a.txt' }
        @{ Text = '\\?\UNC\server.example.org\share\a.txt'; Expected = '\\server.example.org\share\a.txt' }
        @{ Text = "Access to the path '\\?\C:\Users\you\Contoso\Locked' is denied."; Expected = "Access to the path 'C:\Users\you\Contoso\Locked' is denied." }
        @{ Text = 'C:\Users\you\Contoso\a.txt'; Expected = 'C:\Users\you\Contoso\a.txt' }
        @{ Text = ''; Expected = '' }
    ) {
        ConvertFrom-Long -Text $Text | Should -BeExactly $Expected
    }
}

Describe 'A source with a path longer than 260 characters (Windows)' {
    BeforeAll {
        $script:LongRoot = ''
        if ($script:OnWindows) {
            # Made and removed with .NET, through the long form: the commands of PowerShell
            # itself cannot be relied on for such a path, which is what this is about.
            $script:LongRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('pinned-sync-long-' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
            $folders = @(
                ('A folder with a long name ' + ('a' * 70))
                ('and another inside it ' + ('b' * 70))
                ('and a third one ' + ('c' * 70))
            )
            $script:LongRelative = ($folders -join '\') + '\a file at the very end of it.txt'
            $script:LongLength = $script:LongRoot.Length + 1 + $script:LongRelative.Length
            [void][System.IO.Directory]::CreateDirectory('\\?\' + $script:LongRoot + '\' + ($folders -join '\'))
            [System.IO.File]::WriteAllText('\\?\' + $script:LongRoot + '\' + $script:LongRelative, 'deep down')
            [System.IO.File]::WriteAllText('\\?\' + $script:LongRoot + '\near the top.txt', 'abc')

            $setting = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name 'LongPathsEnabled' -ErrorAction SilentlyContinue).LongPathsEnabled
            Write-Host "      The longest path is $($script:LongLength) characters long. The long-path setting of Windows (LongPathsEnabled) is: $setting"

            $script:LongListing = InModuleScope OneDrivePinnedSync -Parameters @{ Root = $script:LongRoot } {
                @(Get-CloudFileEntry -Path $Root)
            }
        }
    }

    AfterAll {
        if ($script:LongRoot -ne '' -and [System.IO.Directory]::Exists('\\?\' + $script:LongRoot)) {
            [System.IO.Directory]::Delete('\\?\' + $script:LongRoot, $true)
        }
    }

    It 'has such a path to work on' {
        if (-not $script:OnWindows) { Set-ItResult -Skipped -Because 'the limit is one of Windows'; return }
        $script:LongLength | Should -BeGreaterThan 300
    }

    It 'lists the file at the end of it, with its size, and no folder as unreadable' {
        if (-not $script:OnWindows) { Set-ItResult -Skipped -Because 'the limit is one of Windows'; return }
        $problems = @($script:LongListing | Where-Object { $_.Kind -eq 'Error' })
        $problems.Count | Should -Be 0 -Because (@($problems | ForEach-Object { "$($_.RelativePath): $($_.Message)" }) -join ' | ')

        $files = @($script:LongListing | Where-Object { $_.Kind -eq 'File' })
        @($files | ForEach-Object { $_.RelativePath } | Sort-Object) | Should -BeExactly @($script:LongRelative, 'near the top.txt')
        $deep = @($files | Where-Object { $_.RelativePath -ceq $script:LongRelative })[0]
        $deep.Length | Should -Be 9
        $deep.LastWriteTicks | Should -BeGreaterThan 0
        @($script:LongListing | Where-Object { $_.Kind -eq 'Directory' }).Count | Should -Be 3
    }

    It 'lets the check see every file in it' {
        if (-not $script:OnWindows) { Set-ItResult -Skipped -Because 'the limit is one of Windows'; return }
        $result = Test-OneDrivePinned -Path $script:LongRoot
        $result.Unreadable | Should -Be 0
        $result.FileCount | Should -Be 2
        $result.DirectoryCount | Should -Be 3
        # Without the long form, as the person gave it.
        $result.Path | Should -Not -BeLike '\\?\*'
    }

    It 'reads the file at the end of it for the list, and gets its SHA-256 right' {
        if (-not $script:OnWindows) { Set-ItResult -Skipped -Because 'the limit is one of Windows'; return }
        $files = @($script:LongListing | Where-Object { $_.Kind -eq 'File' })
        $manifest = InModuleScope OneDrivePinnedSync -Parameters @{ Source = $script:LongRoot; File = $files } {
            New-PushManifest -Source $Source -File $File
        }

        $manifest.Problems | Should -BeNullOrEmpty
        $manifest.FileCount | Should -Be 2
        $byPath = @{}
        foreach ($entry in @($manifest.Entries)) { $byPath[[string]$entry.Path] = $entry }
        # The SHA-256 of "deep down" and of "abc".
        $byPath[$script:LongRelative.Replace('\', '/')].Hash | Should -Be '12ce100854fa31ea8a940e768b03aafbbda1374d2eb42d980aee0a494ba0ce06'
        $byPath['near the top.txt'].Hash | Should -Be 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    }

    It 'says of a file that went away what it says of any other, without the long form in it' {
        if (-not $script:OnWindows) { Set-ItResult -Skipped -Because 'the limit is one of Windows'; return }
        $gone = [pscustomobject]@{ RelativePath = 'General\not there.txt'; Length = [long]3; LastWriteTicks = [long]1 }
        $manifest = InModuleScope OneDrivePinnedSync -Parameters @{ Source = $script:LongRoot; File = @($gone) } {
            New-PushManifest -Source $Source -File $File
        }
        @($manifest.Problems).Count | Should -Be 1
        $manifest.Problems[0] | Should -Be 'A file disappeared before it could be read: General/not there.txt'
        $manifest.InFlux | Should -Be 1
    }
}

Describe 'A folder that cannot be read' {
    It 'is reported with what the system said, and the rest is still listed' {
        $root = Join-Path -Path $TestDrive -ChildPath 'locked-walk'
        $locked = Join-Path -Path $root -ChildPath 'Locked'
        New-Item -Path $locked -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $root -ChildPath 'fine.txt') -Value 'fine'
        Set-Content -LiteralPath (Join-Path -Path $locked -ChildPath 'hidden.txt') -Value 'hidden'

        # Take away the right to list the folder, in the way of each system.
        $closed = $false
        if ($script:OnWindows) {
            & icacls.exe $locked /deny '*S-1-1-0:(RD)' | Out-Null
            $closed = ($LASTEXITCODE -eq 0)
        }
        elseif ((& id -u) -ne '0') {
            & chmod 000 $locked
            $closed = ($LASTEXITCODE -eq 0)
        }
        if (-not $closed) {
            Set-ItResult -Skipped -Because 'this account reads every folder, or the folder could not be closed to it'
            return
        }

        try {
            $found = InModuleScope OneDrivePinnedSync -Parameters @{ Root = $root } {
                @(Get-CloudFileEntry -Path $Root)
            }
            $result = Test-OneDrivePinned -Path $root
        }
        finally {
            if ($script:OnWindows) { & icacls.exe $locked /remove:d '*S-1-1-0' | Out-Null }
            else { & chmod 755 $locked }
        }

        $problems = @($found | Where-Object { $_.Kind -eq 'Error' })
        $problems.Count | Should -Be 1
        $problems[0].RelativePath | Should -Be 'Locked'
        $problems[0].Message | Should -Not -BeNullOrEmpty
        # What the system said, not what PowerShell says about the call that failed.
        $problems[0].Message | Should -Not -BeLike '*Exception calling*'
        $problems[0].Message | Should -Not -BeLike '*\\?\*'
        @($found | Where-Object { $_.Kind -eq 'File' } | ForEach-Object { $_.RelativePath }) | Should -Be @('fine.txt')

        $result.Passed | Should -BeFalse
        $result.Unreadable | Should -Be 1
        $unreadable = @($result.Offenders | Where-Object { $_.State -eq 'Unreadable' })
        $unreadable.Count | Should -Be 1
        $unreadable[0].RelativePath | Should -Be 'Locked'
        $unreadable[0].Detail | Should -Be $problems[0].Message
    }
}
