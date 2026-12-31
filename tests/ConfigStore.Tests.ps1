BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule
}

Describe 'Rules for the values in a configuration' {
    It 'accepts the name <Value>' -ForEach @(
        @{ Value = 'team' }
        @{ Value = 'Team-Site_2.docs' }
        @{ Value = '2026' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-NameProblem -Value $Value } | Should -BeNullOrEmpty
    }

    It 'refuses the name <Value>' -ForEach @(
        @{ Value = '' }
        @{ Value = 'two words' }
        @{ Value = '.hidden' }
        @{ Value = '-dash' }
        @{ Value = '../up' }
        @{ Value = 'a/b' }
        @{ Value = 'semi;colon' }
        @{ Value = ('x' * 64) }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-NameProblem -Value $Value } | Should -Not -BeNullOrEmpty
    }

    It 'accepts the host <Value>' -ForEach @(
        @{ Value = 'linux-host.example.org' }
        @{ Value = '192.0.2.10' }
        @{ Value = '2001:db8::10' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-HostProblem -Value $Value } | Should -BeNullOrEmpty
    }

    It 'refuses the host <Value>' -ForEach @(
        @{ Value = '' }
        @{ Value = 'you@linux-host.example.org' }
        @{ Value = '-oProxyCommand=x' }
        @{ Value = 'host name' }
        @{ Value = 'host;id' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-HostProblem -Value $Value } | Should -Not -BeNullOrEmpty
    }

    It 'treats the port <Value> as usable: <Usable>' -ForEach @(
        @{ Value = '22'; Usable = $true }
        @{ Value = '65535'; Usable = $true }
        @{ Value = '0'; Usable = $false }
        @{ Value = '65536'; Usable = $false }
        @{ Value = 'ssh'; Usable = $false }
        @{ Value = ''; Usable = $false }
    ) {
        $problem = InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-PortProblem -Value $Value }
        ($problem -eq '') | Should -Be $Usable
    }

    It 'treats the account <Value> as usable: <Usable>' -ForEach @(
        @{ Value = 'you'; Usable = $true }
        @{ Value = '_svc-copy.1'; Usable = $true }
        @{ Value = '1st'; Usable = $false }
        @{ Value = '-l'; Usable = $false }
        @{ Value = 'you@host'; Usable = $false }
        @{ Value = ''; Usable = $false }
    ) {
        $problem = InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-UserProblem -Value $Value }
        ($problem -eq '') | Should -Be $Usable
    }

    It 'accepts the destination folder <Value>' -ForEach @(
        @{ Value = 'pinned-sync/team' }
        @{ Value = 'copies' }
        @{ Value = '~/copies/team/' }
        @{ Value = '/srv/copies' }
        @{ Value = '/srv/copies/team.2026' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-RemotePathProblem -Value $Value } | Should -BeNullOrEmpty
    }

    It 'refuses the destination folder <Value>' -ForEach @(
        @{ Value = '' }
        @{ Value = '~' }
        @{ Value = '~/' }
        @{ Value = '/' }
        @{ Value = '/srv' }
        @{ Value = '.ssh' }
        @{ Value = '.config/copies' }
        @{ Value = 'copies/../../etc' }
        @{ Value = './copies' }
        @{ Value = 'my copies' }
        @{ Value = 'copies;id' }
        @{ Value = 'copies/$HOME' }
        @{ Value = 'a//b' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-RemotePathProblem -Value $Value } | Should -Not -BeNullOrEmpty
    }

    It 'writes the destination folder <Value> as <Expected>' -ForEach @(
        @{ Value = '~/copies/team/'; Expected = 'copies/team' }
        @{ Value = ' copies/team '; Expected = 'copies/team' }
        @{ Value = '/srv/copies/'; Expected = '/srv/copies' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { ConvertTo-RemotePath -Value $Value } | Should -BeExactly $Expected
    }
}

Describe 'The settings file' {
    BeforeEach {
        $script:Path = Join-Path -Path $TestDrive -ChildPath ("settings-{0}.json" -f [guid]::NewGuid().ToString('N'))
        function Read-TestFile {
            InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:Path } { Read-PinnedSyncConfigFile -Path $Path }
        }
    }

    It 'is simply empty, and valid, when it does not exist' {
        $file = Read-TestFile
        $file.Exists | Should -BeFalse
        $file.IsValid | Should -BeTrue
        @($file.Configurations).Count | Should -Be 0
    }

    It 'gives back exactly what was saved' {
        $first = New-TestConfiguration -Name 'team' -RemotePort 2222 -WslDistribution 'Ubuntu'
        $second = New-TestConfiguration -Name 'mine' -Source 'C:\Users\you\OneDrive - Contoso\Notes' -RemotePath '/srv/copies/mine' -Exclude @('*.bak')
        Save-TestConfiguration -Path $script:Path -Configuration @($first, $second)

        $file = Read-TestFile
        $file.IsValid | Should -BeTrue
        @($file.Configurations).Count | Should -Be 2
        foreach ($expected in @($first, $second)) {
            $actual = @($file.Configurations | Where-Object { $_.Name -eq $expected.Name })[0]
            foreach ($property in 'Source', 'Library', 'RemoteHost', 'RemotePort', 'RemoteUser', 'RemotePath', 'WslDistribution') {
                $actual.$property | Should -Be $expected.$property
            }
            @($actual.Exclude) | Should -Be @($expected.Exclude)
        }
    }

    It 'keeps a single configuration, and an empty skip list, as lists' {
        Save-TestConfiguration -Path $script:Path -Configuration @(New-TestConfiguration -Exclude @())
        $text = Get-Content -LiteralPath $script:Path -Raw
        $text | Should -Match '"configurations":\s*\['
        $text | Should -Match '"exclude":\s*\[\s*\]'
        $file = Read-TestFile
        $file.IsValid | Should -BeTrue
        @($file.Configurations).Count | Should -Be 1
        @($file.Configurations[0].Exclude).Count | Should -Be 0
    }

    It 'can be saved over, and can be emptied' {
        Save-TestConfiguration -Path $script:Path -Configuration @(New-TestConfiguration)
        Save-TestConfiguration -Path $script:Path -Configuration @()
        $file = Read-TestFile
        $file.Exists | Should -BeTrue
        $file.IsValid | Should -BeTrue
        @($file.Configurations).Count | Should -Be 0
        Test-Path -LiteralPath "$($script:Path).new" | Should -BeFalse
    }

    It 'creates the folder it lives in' {
        $deep = Join-Path -Path (Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))) -ChildPath 'config.json'
        Save-TestConfiguration -Path $deep -Configuration @(New-TestConfiguration)
        Test-Path -LiteralPath $deep -PathType Leaf | Should -BeTrue
    }

    It 'is written as plain UTF-8 without a byte order mark' {
        Save-TestConfiguration -Path $script:Path -Configuration @(New-TestConfiguration)
        $bytes = [System.IO.File]::ReadAllBytes($script:Path)
        $bytes[0] | Should -Be ([byte][char]'{')
    }

    It 'reports a file that is not JSON, without throwing' {
        Set-Content -LiteralPath $script:Path -Value 'not json {'
        $file = Read-TestFile
        $file.IsValid | Should -BeFalse
        @($file.Problems).Count | Should -BeGreaterThan 0
    }

    It 'reports a file from another version of the tool' {
        Set-Content -LiteralPath $script:Path -Value '{ "version": 99, "configurations": [] }'
        $file = Read-TestFile
        $file.IsValid | Should -BeFalse
        ($file.Problems -join ' ') | Should -BeLike '*different version*'
    }

    It 'reports the old single-configuration layout as unusable' {
        Set-Content -LiteralPath $script:Path -Value '{ "source": "C:\\Data", "remote": { "host": "linux-host.example.org", "user": "you" } }'
        (Read-TestFile).IsValid | Should -BeFalse
    }

    It 'reports <Case>, and does not hand out that configuration' -ForEach @(
        @{ Case = 'a destination that climbs out of its folder'; Json = '{ "name": "bad", "source": "C:\\Data", "remote": { "host": "linux-host.example.org", "port": 22, "user": "you", "path": "copies/../.." } }' }
        @{ Case = 'a host that carries an option'; Json = '{ "name": "bad", "source": "C:\\Data", "remote": { "host": "-oProxyCommand=x", "port": 22, "user": "you", "path": "copies" } }' }
        @{ Case = 'a name that is a path'; Json = '{ "name": "../bad", "source": "C:\\Data", "remote": { "host": "linux-host.example.org", "port": 22, "user": "you", "path": "copies" } }' }
        @{ Case = 'a skip pattern in rsync filter syntax'; Json = '{ "name": "bad", "source": "C:\\Data", "remote": { "host": "linux-host.example.org", "port": 22, "user": "you", "path": "copies" }, "exclude": ["+ *.docx"] }' }
        @{ Case = 'a missing source'; Json = '{ "name": "bad", "remote": { "host": "linux-host.example.org", "port": 22, "user": "you", "path": "copies" } }' }
    ) {
        Set-Content -LiteralPath $script:Path -Value ('{ "version": 1, "configurations": [ ' + $Json + ' ] }')
        $file = Read-TestFile
        $file.IsValid | Should -BeFalse
        @($file.Configurations).Count | Should -Be 0
    }

    It 'reports two configurations with the same name, whatever the capitals' {
        $one = '{ "name": "team", "source": "C:\\A", "remote": { "host": "linux-host.example.org", "port": 22, "user": "you", "path": "a" } }'
        $two = '{ "name": "TEAM", "source": "C:\\B", "remote": { "host": "linux-host.example.org", "port": 22, "user": "you", "path": "b" } }'
        Set-Content -LiteralPath $script:Path -Value ('{ "version": 1, "configurations": [ ' + $one + ', ' + $two + ' ] }')
        $file = Read-TestFile
        $file.IsValid | Should -BeFalse
        @($file.Configurations).Count | Should -Be 1
    }

    It 'fills in the port and the skip list when they are left out' {
        Set-Content -LiteralPath $script:Path -Value '{ "version": 1, "configurations": [ { "name": "team", "source": "C:\\Data", "remote": { "host": "linux-host.example.org", "user": "you", "path": "copies" } } ] }'
        $file = Read-TestFile
        $file.IsValid | Should -BeTrue
        $file.Configurations[0].RemotePort | Should -Be 22
        @($file.Configurations[0].Exclude) | Should -Contain 'desktop.ini'
        $file.Configurations[0].WslDistribution | Should -Be ''
    }

    It 'refuses to be changed while it cannot be read, and says what to do' {
        Set-Content -LiteralPath $script:Path -Value 'not json {'
        { InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:Path } { Get-ValidConfigFile -ConfigPath $Path } } |
            Should -Throw -ExpectedMessage '*pinned-sync add*'
    }
}

Describe 'Finding a configuration' {
    BeforeEach {
        $script:Path = Join-Path -Path $TestDrive -ChildPath ("find-{0}.json" -f [guid]::NewGuid().ToString('N'))
        function Resolve-TestName {
            param([string] $Name = '')
            InModuleScope OneDrivePinnedSync -Parameters @{ Path = $script:Path; Name = $Name } {
                Resolve-ConfigurationName -File (Get-ValidConfigFile -ConfigPath $Path) -Name $Name
            }
        }
    }

    It 'finds a name whatever the capitals, and gives back the stored spelling' {
        Save-TestConfiguration -Path $script:Path -Configuration @(New-TestConfiguration -Name 'Team')
        Resolve-TestName -Name 'team' | Should -BeExactly 'Team'
    }

    It 'names the configurations there are when the name is wrong' {
        Save-TestConfiguration -Path $script:Path -Configuration @(New-TestConfiguration -Name 'team'; New-TestConfiguration -Name 'mine' -RemotePath 'pinned-sync/mine')
        { Resolve-TestName -Name 'nope' } | Should -Throw -ExpectedMessage '*team, mine*'
    }

    It 'uses the only configuration when no name is given' {
        Save-TestConfiguration -Path $script:Path -Configuration @(New-TestConfiguration -Name 'team')
        Resolve-TestName | Should -Be 'team'
    }

    It 'asks which one when there are several' {
        Save-TestConfiguration -Path $script:Path -Configuration @(New-TestConfiguration -Name 'team'; New-TestConfiguration -Name 'mine' -RemotePath 'pinned-sync/mine')
        Use-ScriptedConsole -Answer '2'
        Resolve-TestName | Should -Be 'mine'
    }

    It 'says how to start when there are none' {
        { Resolve-TestName } | Should -Throw -ExpectedMessage '*pinned-sync add*'
    }
}

Describe 'Get-PinnedSyncConfiguration' {
    It 'lists the configurations, or one by name' {
        $path = Join-Path -Path $TestDrive -ChildPath 'public.json'
        Save-TestConfiguration -Path $path -Configuration @(New-TestConfiguration -Name 'team'; New-TestConfiguration -Name 'mine' -RemotePath 'pinned-sync/mine')
        @(Get-PinnedSyncConfiguration -ConfigPath $path).Count | Should -Be 2
        (Get-PinnedSyncConfiguration -Name 'mine' -ConfigPath $path).RemotePath | Should -Be 'pinned-sync/mine'
    }

    It 'returns nothing when there is no settings file yet' {
        @(Get-PinnedSyncConfiguration -ConfigPath (Join-Path -Path $TestDrive -ChildPath 'absent.json')).Count | Should -Be 0
    }
}
