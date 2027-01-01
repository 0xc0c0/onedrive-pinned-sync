BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force

    $script:OnWindows = ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)

    function Join-TestPath {
        param([string[]] $Part)
        $path = $Part[0]
        foreach ($item in $Part[1..($Part.Count - 1)]) { $path = Join-Path -Path $path -ChildPath $item }
        return $path
    }
}

Describe 'Get-CloudFileEntry (reads a real folder)' {
    BeforeAll {
        $script:Root = Join-Path -Path $TestDrive -ChildPath 'walk'
        New-Item -Path (Join-TestPath $script:Root, 'Plans', 'Deep') -ItemType Directory -Force | Out-Null
        New-Item -Path (Join-TestPath $script:Root, 'Empty') -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-TestPath $script:Root, 'top.txt') -Value 'top'
        Set-Content -LiteralPath (Join-TestPath $script:Root, 'Plans', 'plan.txt') -Value 'plan'
        Set-Content -LiteralPath (Join-TestPath $script:Root, 'Plans', 'Deep', 'deep.txt') -Value 'deep'

        $script:Found = InModuleScope OneDrivePinnedSync -Parameters @{ Root = $script:Root } {
            @(Get-CloudFileEntry -Path $Root)
        }
    }

    It 'reports the starting folder first, as the root' {
        $script:Found[0].Kind | Should -Be 'Root'
        $script:Found[0].RelativePath | Should -Be ''
    }

    It 'finds every file at every depth, with paths relative to the root' {
        $files = @($script:Found | Where-Object { $_.Kind -eq 'File' } | ForEach-Object { $_.RelativePath.Replace('\', '/') } | Sort-Object)
        $files | Should -Be @('Plans/Deep/deep.txt', 'Plans/plan.txt', 'top.txt')
    }

    It 'finds every folder, including empty ones' {
        $folders = @($script:Found | Where-Object { $_.Kind -eq 'Directory' } | ForEach-Object { $_.RelativePath.Replace('\', '/') } | Sort-Object)
        $folders | Should -Be @('Empty', 'Plans', 'Plans/Deep')
    }

    It 'reports no errors for a readable folder' {
        @($script:Found | Where-Object { $_.Kind -eq 'Error' }).Count | Should -Be 0
    }

    It 'gives for each file its size and the time of its last change, as the listing has them' {
        foreach ($entry in @($script:Found | Where-Object { $_.Kind -eq 'File' })) {
            $item = Get-Item -LiteralPath (Join-Path -Path $script:Root -ChildPath $entry.RelativePath)
            $entry.Length | Should -Be $item.Length
            $entry.Length | Should -BeOfType [long]
            $entry.LastWriteTicks | Should -Be $item.LastWriteTimeUtc.Ticks
        }
        @($script:Found | Where-Object { $_.Kind -eq 'File' -and $_.RelativePath -like '*deep.txt' })[0].Length | Should -BeGreaterThan 0
    }

    It 'gives no size or time for what is not a file' {
        foreach ($entry in @($script:Found | Where-Object { $_.Kind -ne 'File' })) {
            $entry.Length | Should -Be 0
            $entry.LastWriteTicks | Should -Be 0
        }
    }

    It 'reports a link without following it' {
        $linkRoot = Join-Path -Path $TestDrive -ChildPath 'links'
        $target = Join-Path -Path $TestDrive -ChildPath 'link-target'
        New-Item -Path $linkRoot -ItemType Directory -Force | Out-Null
        New-Item -Path $target -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $target -ChildPath 'inside.txt') -Value 'inside'

        $linkPath = Join-Path -Path $linkRoot -ChildPath 'jump'
        try {
            if ($script:OnWindows) {
                New-Item -Path $linkPath -ItemType Junction -Value $target -ErrorAction Stop | Out-Null
            }
            else {
                New-Item -Path $linkPath -ItemType SymbolicLink -Value $target -ErrorAction Stop | Out-Null
            }
        }
        catch {
            Set-ItResult -Skipped -Because "this account cannot create links: $($_.Exception.Message)"
            return
        }

        $found = InModuleScope OneDrivePinnedSync -Parameters @{ Root = $linkRoot } {
            @(Get-CloudFileEntry -Path $Root)
        }
        @($found | Where-Object { $_.Kind -eq 'Link' }).Count | Should -Be 1
        @($found | Where-Object { $_.RelativePath -like '*inside.txt' }).Count | Should -Be 0
    }
}

Describe 'Windows attributes, end to end' {
    It 'sees the pinned and offline attributes that Windows records on real files' {
        if (-not $script:OnWindows) {
            Set-ItResult -Skipped -Because 'these attributes only exist on Windows'
            return
        }

        $root = Join-Path -Path $TestDrive -ChildPath 'attributes'
        New-Item -Path $root -ItemType Directory -Force | Out-Null
        $pinned = Join-Path -Path $root -ChildPath 'pinned.txt'
        $offline = Join-Path -Path $root -ChildPath 'offline.txt'
        $plain = Join-Path -Path $root -ChildPath 'plain.txt'
        foreach ($file in $pinned, $offline, $plain) { Set-Content -LiteralPath $file -Value 'x' }

        & attrib.exe +P $pinned | Out-Null
        & attrib.exe +O $offline | Out-Null

        $pinnedBit = ([int](Get-Item -LiteralPath $pinned -Force).Attributes -band 0x00080000) -ne 0
        if (-not $pinnedBit) {
            Set-ItResult -Skipped -Because 'this file system did not keep the pinned attribute on an ordinary file'
            return
        }

        $result = Test-OneDrivePinned -Path $root
        $result.Passed | Should -BeFalse
        $result.Pinned | Should -Be 1
        $result.OnlineOnly | Should -Be 1
        $result.NotPinned | Should -Be 1
        @($result.Offenders | ForEach-Object { $_.RelativePath } | Sort-Object) | Should -Be @('offline.txt', 'plain.txt')
    }
}
