BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force

    $script:Pinned = 525344
    $script:OnlineOnly = 5248544
    $script:Pending = 0x00480020
    $script:Local = 32
    $script:PinnedFolder = 0x00080010

    function New-TestEntry {
        param([string] $Kind, [string] $RelativePath, [int] $Attributes = 0, [string] $Message = '')
        [pscustomobject]@{ Kind = $Kind; RelativePath = $RelativePath; Attributes = $Attributes; Message = $Message }
    }

    # The folder only has to exist; what it "contains" comes from the mocked listing.
    $script:Folder = Join-Path -Path $TestDrive -ChildPath 'library'
    New-Item -Path $script:Folder -ItemType Directory -Force | Out-Null
}

Describe 'Test-OneDrivePinned' {
    BeforeEach {
        $script:Entries = @()
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith { $script:Entries }
    }

    It 'passes when every file is kept on this device' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry Directory 'Plans' $script:PinnedFolder
            New-TestEntry File 'Plans\a.docx' $script:Pinned
            New-TestEntry File 'b.xlsx' $script:Pinned
        )
        $result = Test-OneDrivePinned -Path $script:Folder
        $result.Passed | Should -BeTrue
        $result.FileCount | Should -Be 2
        $result.Pinned | Should -Be 2
        $result.DirectoryCount | Should -Be 1
        $result.Reasons | Should -BeNullOrEmpty
        $result.Warnings | Should -BeNullOrEmpty
        $result.Offenders | Should -BeNullOrEmpty
    }

    It 'fails when one file is <State>' -ForEach @(
        @{ State = 'OnlineOnly'; Attributes = 5248544 }
        @{ State = 'PinnedPending'; Attributes = 0x00480020 }
        @{ State = 'NotPinned'; Attributes = 32 }
    ) {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry File 'good.docx' $script:Pinned
            New-TestEntry File 'bad.docx' $Attributes
        )
        $result = Test-OneDrivePinned -Path $script:Folder
        $result.Passed | Should -BeFalse
        $result.$State | Should -Be 1
        $result.Reasons.Count | Should -Be 1
        $result.Offenders.Count | Should -Be 1
        $result.Offenders[0].RelativePath | Should -Be 'bad.docx'
        $result.Offenders[0].State | Should -Be $State
    }

    It 'fails when the folder has no files' {
        $script:Entries = @(New-TestEntry Root '' $script:PinnedFolder)
        $result = Test-OneDrivePinned -Path $script:Folder
        $result.Passed | Should -BeFalse
        $result.Reasons | Should -Contain 'The folder contains no files to push.'
    }

    It 'fails when a folder could not be read, even if every visible file is fine' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry File 'good.docx' $script:Pinned
            New-TestEntry Error 'Locked' 0 'Access is denied.'
        )
        $result = Test-OneDrivePinned -Path $script:Folder
        $result.Passed | Should -BeFalse
        $result.Unreadable | Should -Be 1
        $result.Offenders[0].State | Should -Be 'Unreadable'
        $result.Offenders[0].Detail | Should -Be 'Access is denied.'
    }

    It 'skips excluded names, including everything under an excluded folder' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry File 'good.docx' $script:Pinned
            New-TestEntry File '~$good.docx' $script:Local
            New-TestEntry Directory 'cache.tmp' $script:Local
            New-TestEntry File 'cache.tmp\thin.bin' $script:OnlineOnly
            New-TestEntry File 'Sub/desktop.ini' $script:Local
        )
        $result = Test-OneDrivePinned -Path $script:Folder -Exclude '~$*', '*.tmp', 'desktop.ini'
        $result.Passed | Should -BeTrue
        $result.FileCount | Should -Be 1
        $result.Excluded | Should -Be 3
    }

    It 'returns no list of files unless asked' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry File 'b.xlsx' $script:Pinned
        )
        @((Test-OneDrivePinned -Path $script:Folder).Files).Count | Should -Be 0
    }

    It 'lists, when asked, each file that is to be copied with its size and the time of its last change' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry Directory 'Plans' $script:PinnedFolder
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'Plans\a.docx'; Attributes = $script:Pinned; Length = [long]5000000000; LastWriteTicks = [long]638712345678901234; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'b.xlsx'; Attributes = $script:Pinned; Length = [long]0; LastWriteTicks = [long]638700000000000000; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = '~$b.xlsx'; Attributes = $script:Local; Length = [long]165; LastWriteTicks = [long]1; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'cache.tmp\inside.bin'; Attributes = $script:OnlineOnly; Length = [long]9; LastWriteTicks = [long]1; Message = '' }
        )
        $result = Test-OneDrivePinned -Path $script:Folder -Exclude '~$*', '*.tmp' -IncludeFiles
        $result.Passed | Should -BeTrue
        $result.FileCount | Should -Be 2
        @($result.Files).Count | Should -Be 2
        $result.Files[0].RelativePath | Should -Be 'Plans\a.docx'
        $result.Files[0].Length | Should -Be 5000000000
        $result.Files[0].LastWriteTicks | Should -Be 638712345678901234
        $result.Files[1].RelativePath | Should -Be 'b.xlsx'
        $result.Files[1].Length | Should -Be 0
    }

    It 'lists only the files that passed: a file that is not kept on this device is an offender, not a file to copy' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'here.docx'; Attributes = $script:Pinned; Length = [long]10; LastWriteTicks = [long]1; Message = '' }
            [pscustomobject]@{ Kind = 'File'; RelativePath = 'cloud.docx'; Attributes = $script:OnlineOnly; Length = [long]10; LastWriteTicks = [long]1; Message = '' }
        )
        $result = Test-OneDrivePinned -Path $script:Folder -IncludeFiles
        $result.Passed | Should -BeFalse
        @($result.Files | ForEach-Object { $_.RelativePath }) | Should -Be @('here.docx')
    }

    It 'matches exclude patterns case-sensitively, as rsync will' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry File 'THUMBS.DB' $script:Local
        )
        $result = Test-OneDrivePinned -Path $script:Folder -Exclude 'Thumbs.db'
        $result.Passed | Should -BeFalse
        $result.Excluded | Should -Be 0
    }

    It 'warns, without failing, when the folder itself is not pinned' {
        $script:Entries = @(
            New-TestEntry Root '' 16
            New-TestEntry File 'good.docx' $script:Pinned
        )
        $result = Test-OneDrivePinned -Path $script:Folder
        $result.Passed | Should -BeTrue
        $result.RootPinned | Should -BeFalse
        $result.Warnings.Count | Should -Be 1
    }

    It 'does not count links as files and says they were skipped' {
        $script:Entries = @(
            New-TestEntry Root '' $script:PinnedFolder
            New-TestEntry File 'good.docx' $script:Pinned
            New-TestEntry Link 'shortcut' 1040
        )
        $result = Test-OneDrivePinned -Path $script:Folder
        $result.Passed | Should -BeTrue
        $result.LinksSkipped | Should -Be 1
        $result.FileCount | Should -Be 1
    }

    It 'lists at most MaxOffenders items but counts them all' {
        $script:Entries = @(New-TestEntry Root '' $script:PinnedFolder) + @(
            1..30 | ForEach-Object { New-TestEntry File "thin$_.bin" $script:OnlineOnly }
        )
        $result = Test-OneDrivePinned -Path $script:Folder -MaxOffenders 4
        $result.OnlineOnly | Should -Be 30
        $result.Offenders.Count | Should -Be 4
    }

    It 'throws for a folder that does not exist' {
        { Test-OneDrivePinned -Path (Join-Path -Path $TestDrive -ChildPath 'missing') } | Should -Throw '*not found*'
    }

    It 'rejects the exclude pattern <Pattern>' -ForEach @(
        @{ Pattern = 'a/b' }
        @{ Pattern = 'a\b' }
        @{ Pattern = '[ab].txt' }
        @{ Pattern = '**' }
        @{ Pattern = ' padded' }
        @{ Pattern = '!' }
    ) {
        { Test-OneDrivePinned -Path $script:Folder -Exclude $Pattern } | Should -Throw
    }
}
