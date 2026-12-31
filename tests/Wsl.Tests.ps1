# The calls into WSL, for real: Windows, wsl.exe and a Linux distribution. Everything else
# about the work inside the distribution is tested on Linux (EndToEnd.Tests.ps1 and
# WslHelperScript.Tests.ps1); what only Windows can show is whether the request, its
# values and the script get into the distribution, and the answer and exit code get back.
#
# Runs only when PINNED_SYNC_WSL_TESTS is 1, because it works inside the distribution: it
# creates one folder, ~/.config/onedrive-pinned-sync/zz-bridge-test-<random>, and removes
# it again. It also creates and removes one folder under your Windows temporary folder.
# It connects to nothing but port 1 on localhost, where nothing listens.

BeforeDiscovery {
    $script:Enabled = ($env:PINNED_SYNC_WSL_TESTS -eq '1')
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    function Invoke-Helper {
        param([Parameter(Mandatory = $true)] [string] $Verb, [string[]] $Argument = @())
        InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution; Verb = $Verb; Argument = $Argument } {
            Invoke-WslHelper -Distribution $Distribution -Verb $Verb -Argument $Argument -TimeoutSeconds 120
        }
    }

    function Get-Value {
        param([Parameter(Mandatory = $true)] $Result, [Parameter(Mandatory = $true)] [string] $Name)
        if ($Result.Values.ContainsKey($Name)) { return [string]$Result.Values[$Name][0] }
        return ''
    }

    function Get-Said {
        # Everything a request printed, for the message of a failed test.
        param([Parameter(Mandatory = $true)] $Result)
        $parts = @("exit code $($Result.ExitCode)")
        foreach ($key in @($Result.Values.Keys)) { $parts += "$key=$($Result.Values[$key] -join ';')" }
        return (($parts + @($Result.Other)) -join ' | ')
    }
}

Describe 'Calls into a Linux distribution in WSL' -Skip:(-not $script:Enabled) {
    BeforeAll {
        $usable = @(InModuleScope OneDrivePinnedSync { Get-UsableDistribution })
        if ($usable.Count -eq 0) {
            throw 'PINNED_SYNC_WSL_TESTS is set, but WSL has no Linux distribution for this Windows account.'
        }
        $script:Distribution = [string]$usable[0].Name
        $script:Name = 'zz-bridge-test-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8)

        # Spelled with the long names of its folders: a temporary folder is often given in
        # the short 8.3 form, which is one more thing that could go wrong on the way.
        $script:Root = Join-Path -Path (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Temp') -ChildPath "pinned-sync-$($script:Name)"
        # A folder name with what the names of synced folders have (spaces, dashes,
        # brackets), letters beyond ASCII, and everything a shell might act on.
        $script:Leaf = 'Team Site - Documents (it''s new; 100% & more $HOME `id`) ' + [char]0x00FC + [char]0x2013 + [char]0x00E9
        $script:Folder = Join-Path -Path $script:Root -ChildPath $script:Leaf
        New-Item -Path $script:Folder -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $script:Folder -ChildPath 'minutes.txt') -Value 'minutes of the meeting'
    }

    AfterAll {
        if ($script:Distribution) { Invoke-Helper -Verb 'remove' -Argument @($script:Name) | Out-Null }
        if ($script:Root -and (Test-Path -LiteralPath $script:Root)) {
            Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'finds in the registry the distribution that wsl.exe knows' {
        $list = InModuleScope OneDrivePinnedSync { Invoke-Wsl -ArgumentList @('--list', '--quiet') -TimeoutSeconds 60 }
        $list.ExitCode | Should -Be 0 -Because ($list.Output -join ' | ')
        $list.Output | Should -Contain $script:Distribution
    }

    It 'gets the helper script into the distribution, and its answer back' {
        $status = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution } { Get-WslToolStatus -Distribution $Distribution }
        $status.Answered | Should -BeTrue -Because ($status.Output -join ' | ')
        $status.Missing | Should -BeNullOrEmpty
    }

    It 'gets the exit code of a refused request back' {
        $run = Invoke-Helper -Verb 'key' -Argument @('../x')
        $run.ExitCode | Should -Be 64 -Because (Get-Said $run)
        Get-Value $run 'error' | Should -BeLike '*cannot be used*'
    }

    It 'hands over a Windows folder whose name has spaces, quotes and letters beyond ASCII, and WSL finds it' {
        $run = Invoke-Helper -Verb 'inspect' -Argument @($script:Name, '127.0.0.1', '1', 'you', $script:Folder)
        $run.ExitCode | Should -Be 0 -Because (Get-Said $run)
        Get-Value $run 'visible' | Should -Be 'yes' -Because (Get-Said $run)
        $path = Get-Value $run 'path'
        $path | Should -BeLike '/*'
        $path.Substring($path.LastIndexOf('/') + 1) | Should -BeExactly $script:Leaf
        Get-Value $run 'key' | Should -Be 'no'
        Get-Value $run 'reach' | Should -Be 'no'
        Get-Value $run 'login' | Should -Be 'skipped'
    }

    It 'says that a Linux host does not answer' {
        $run = Invoke-Helper -Verb 'scan' -Argument @($script:Name, '127.0.0.1', '1')
        $run.ExitCode | Should -Be 3 -Because (Get-Said $run)
        Get-Value $run 'error' | Should -Be 'No SSH server answered at 127.0.0.1 port 1.'
    }

    It 'makes a key inside the distribution once, and removes it again' {
        $first = Invoke-Helper -Verb 'key' -Argument @($script:Name)
        $first.ExitCode | Should -Be 0 -Because (Get-Said $first)
        Get-Value $first 'created' | Should -Be 'yes'
        Get-Value $first 'public' | Should -Match ('^ssh-ed25519 [A-Za-z0-9+/]+={0,2} onedrive-pinned-sync:' + [regex]::Escape($script:Name) + '$')

        $second = Invoke-Helper -Verb 'key' -Argument @($script:Name)
        Get-Value $second 'created' | Should -Be 'no'
        Get-Value $second 'public' | Should -Be (Get-Value $first 'public')

        $removed = Invoke-Helper -Verb 'remove' -Argument @($script:Name)
        Get-Value $removed 'removed' | Should -Be 'yes' -Because (Get-Said $removed)
        Get-Value (Invoke-Helper -Verb 'remove' -Argument @($script:Name)) 'removed' | Should -Be 'absent'
    }

    It 'reports the WSL side of a configuration through the check' {
        $config = Join-Path -Path $script:Root -ChildPath 'config.json'
        Save-TestConfiguration -Path $config -Configuration @(
            New-TestConfiguration -Name $script:Name -Source $script:Folder -Library $script:Folder -RemoteHost '127.0.0.1' -RemotePort 1 `
                -RemotePath "pinned-sync/$($script:Name)" -WslDistribution $script:Distribution
        )
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $config)
        $status = @{}
        foreach ($item in $result) { $status[[string]$item.Id] = [string]$item.Status }
        $report = (@($result | Format-PinnedSyncReport) -join "`n")

        $status['wsl'] | Should -Be 'OK' -Because $report
        $status['wsl-tools'] | Should -Be 'OK' -Because $report
        $status['wsl-source'] | Should -Be 'OK' -Because $report
        $status['remote-host'] | Should -Be 'ActionNeeded' -Because $report
        $status['ssh-setup'] | Should -Be 'ActionNeeded' -Because $report
        $status['ssh-login'] | Should -Be 'Skipped' -Because $report
    }

    It 'runs the check from the starter script, in a console of its own' {
        $config = Join-Path -Path $script:Root -ChildPath 'config.json'
        $starter = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'windows') -ChildPath 'pinned-sync.cmd'
        $output = @(& $starter check $script:Name -ConfigPath $config 2>&1)
        $text = $output -join "`n"
        # Not ready (there is no Linux host), but it got to the end and said so.
        $LASTEXITCODE | Should -BeIn @(1, 2) -Because $text
        $text | Should -BeLike "*Configuration: $($script:Name)*``[  OK   ``] Source folder visible from WSL*Result: *"
    }
}
