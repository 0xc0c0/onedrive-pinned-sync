BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force
    $script:ExamplePath = Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'config.example.json'

    function Write-TestConfig {
        param([string] $Name, $Content)
        $path = Join-Path -Path $TestDrive -ChildPath $Name
        if ($Content -is [string]) { $text = $Content } else { $text = $Content | ConvertTo-Json -Depth 5 }
        Set-Content -LiteralPath $path -Value $text
        return $path
    }
}

Describe 'Read-PinnedSyncConfig' {
    It 'accepts the example file shipped in the repository' {
        $config = Read-PinnedSyncConfig -Path $script:ExamplePath
        $config.Exists | Should -BeTrue
        $config.Problems | Should -BeNullOrEmpty
        $config.IsValid | Should -BeTrue
        $config.Source | Should -Be 'C:\Users\you\Contoso\Team Site - Documents'
        $config.RemoteHost | Should -Be 'linux-host.example.org'
        $config.RemotePort | Should -Be 22
        $config.RemoteUser | Should -Be 'you'
        $config.WslDistribution | Should -Be ''
        $config.Exclude | Should -Contain '~$*'
    }

    It 'reports a missing file without throwing' {
        $config = Read-PinnedSyncConfig -Path (Join-Path -Path $TestDrive -ChildPath 'absent.json')
        $config.Exists | Should -BeFalse
        $config.IsValid | Should -BeFalse
        $config.Problems.Count | Should -Be 1
    }

    It 'reports text that is not JSON' {
        $config = Read-PinnedSyncConfig -Path (Write-TestConfig 'broken.json' '{ "source": ')
        $config.Exists | Should -BeTrue
        $config.IsValid | Should -BeFalse
        $config.Problems[0] | Should -BeLike '*not valid JSON*'
    }

    It 'reports JSON that is not an object' {
        $config = Read-PinnedSyncConfig -Path (Write-TestConfig 'list.json' '[1, 2]')
        $config.IsValid | Should -BeFalse
    }

    It 'lists every problem at once' {
        $path = Write-TestConfig 'bad.json' @{
            source  = ''
            remote  = @{ host = 'bad host!'; port = 70000; user = '' }
            wsl     = @{ distribution = 'has space' }
            exclude = @('a/b')
        }
        $config = Read-PinnedSyncConfig -Path $path
        $config.IsValid | Should -BeFalse
        $config.Problems.Count | Should -Be 6
    }

    It 'fills in defaults for what is left out' {
        $path = Write-TestConfig 'minimal.json' @{
            source = 'D:\Data\Team'
            remote = @{ host = 'host.example.org'; user = 'me' }
        }
        $config = Read-PinnedSyncConfig -Path $path
        $config.IsValid | Should -BeTrue
        $config.RemotePort | Should -Be 22
        $config.WslDistribution | Should -Be ''
        $config.Exclude.Count | Should -BeGreaterThan 0
    }

    It 'removes a trailing slash from the source folder' {
        $path = Write-TestConfig 'slash.json' @{
            source = 'D:\Data\Team\'
            remote = @{ host = 'host.example.org'; user = 'me' }
        }
        (Read-PinnedSyncConfig -Path $path).Source | Should -Be 'D:\Data\Team'
    }

    It 'allows an empty exclude list' {
        $path = Write-TestConfig 'noexclude.json' '{ "source": "D:\\Data", "remote": { "host": "h.example.org", "user": "me" }, "exclude": [] }'
        $config = Read-PinnedSyncConfig -Path $path
        $config.IsValid | Should -BeTrue
        @($config.Exclude).Count | Should -Be 0
    }
}
