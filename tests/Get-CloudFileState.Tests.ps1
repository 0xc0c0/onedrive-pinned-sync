BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force
}

Describe 'Get-CloudFileState' {
    It 'reads <Value> as <Expected> (<Why>)' -ForEach @(
        @{ Value = 525344; Expected = 'Pinned'; Why = 'the value Windows shows for "Always keep on this device"' }
        @{ Value = 0x00080020; Expected = 'Pinned'; Why = 'pinned, placeholder details hidden from the program' }
        @{ Value = 5248544; Expected = 'OnlineOnly'; Why = 'the value Windows shows for an online-only file' }
        @{ Value = 0x00400000; Expected = 'OnlineOnly'; Why = 'content is fetched when read' }
        @{ Value = 0x00040010; Expected = 'OnlineOnly'; Why = 'folder is fetched when opened' }
        @{ Value = 0x00001020; Expected = 'OnlineOnly'; Why = 'offline attribute' }
        @{ Value = 0x00480020; Expected = 'PinnedPending'; Why = 'pinned but still downloading' }
        @{ Value = 32; Expected = 'NotPinned'; Why = 'ordinary local file' }
        @{ Value = 1056; Expected = 'NotPinned'; Why = 'downloaded but free to be removed' }
        @{ Value = 0x00100020; Expected = 'NotPinned'; Why = 'marked to free up space, still on disk' }
    ) {
        Get-CloudFileState -Attributes $Value | Should -Be $Expected
    }

    It 'accepts values from the pipeline' {
        $states = 525344, 5248544 | Get-CloudFileState
        $states | Should -Be @('Pinned', 'OnlineOnly')
    }
}
