BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force
}

Describe 'ConvertTo-NativeArgument' {
    It 'writes <Value> as <Expected>' -ForEach @(
        @{ Value = 'plain'; Expected = 'plain' }
        @{ Value = 'back\slash'; Expected = 'back\slash' }
        @{ Value = ''; Expected = '""' }
        @{ Value = 'two words'; Expected = '"two words"' }
        @{ Value = 'C:/Data/Team Site - Documents'; Expected = '"C:/Data/Team Site - Documents"' }
        @{ Value = 'say "hi"'; Expected = '"say \"hi\""' }
        @{ Value = 'ends with \'; Expected = '"ends with \\"' }
    ) {
        $actual = InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } {
            ConvertTo-NativeArgument -Argument $Value
        }
        $actual | Should -BeExactly $Expected
    }
}

Describe 'Invoke-NativeCommand' {
    BeforeAll {
        # The running PowerShell is the one program certain to exist on every test machine.
        $script:Shell = (Get-Process -Id $PID).Path
        $script:Helper = Join-Path -Path $TestDrive -ChildPath 'helper.ps1'
        Set-Content -LiteralPath $script:Helper -Value @'
param([string] $Mode)
switch ($Mode) {
    'echo' { foreach ($item in $args) { [Console]::Out.WriteLine("arg=[$item]") } ; exit 0 }
    'fail' { [Console]::Out.WriteLine('to output'); [Console]::Error.WriteLine('to error'); exit 3 }
    'env' { [Console]::Out.WriteLine("value=$env:PINNED_SYNC_TEST_VALUE"); exit 0 }
    'input' { $line = [Console]::In.ReadLine(); [Console]::Out.WriteLine("read=[$line]"); exit 0 }
    'sleep' { Start-Sleep -Seconds 60; exit 0 }
}
'@

        function Invoke-Helper {
            param([string[]] $HelperArguments, [hashtable] $Environment = @{}, [int] $TimeoutSeconds = 60)
            $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script:Helper) + $HelperArguments
            InModuleScope OneDrivePinnedSync -Parameters @{ Shell = $script:Shell; Arguments = $arguments; Environment = $Environment; Timeout = $TimeoutSeconds } {
                Invoke-NativeCommand -FilePath $Shell -ArgumentList $Arguments -Environment $Environment -TimeoutSeconds $Timeout
            }
        }
    }

    It 'passes each argument through unchanged, including spaces and quotes' {
        $result = Invoke-Helper -HelperArguments @('echo', 'plain', 'two words', 'C:/Data/Team Site - Documents', 'say "hi"')
        $result.ExitCode | Should -Be 0
        $result.TimedOut | Should -BeFalse
        $result.Output | Should -Be @('arg=[plain]', 'arg=[two words]', 'arg=[C:/Data/Team Site - Documents]', 'arg=[say "hi"]')
    }

    It 'returns the exit code and collects both output and error text' {
        $result = Invoke-Helper -HelperArguments @('fail')
        $result.ExitCode | Should -Be 3
        $result.Output | Should -Contain 'to output'
        $result.Output | Should -Contain 'to error'
    }

    It 'sets extra environment variables for the program only' {
        $result = Invoke-Helper -HelperArguments @('env') -Environment @{ PINNED_SYNC_TEST_VALUE = 'from-test' }
        $result.Output | Should -Contain 'value=from-test'
        $env:PINNED_SYNC_TEST_VALUE | Should -BeNullOrEmpty
    }

    It 'gives a program that asks for input nothing, instead of waiting' {
        $result = Invoke-Helper -HelperArguments @('input')
        $result.TimedOut | Should -BeFalse
        $result.Output | Should -Contain 'read=[]'
    }

    It 'stops a program that runs past the time limit' {
        $started = Get-Date
        $result = Invoke-Helper -HelperArguments @('sleep') -TimeoutSeconds 3
        $elapsed = ((Get-Date) - $started).TotalSeconds
        $result.TimedOut | Should -BeTrue
        $result.ExitCode | Should -Be -2
        $elapsed | Should -BeLessThan 30
    }

    It 'reports a program that does not exist without throwing' {
        $result = InModuleScope OneDrivePinnedSync {
            Invoke-NativeCommand -FilePath 'no-such-program-pinned-sync' -ArgumentList @('x')
        }
        $result.ExitCode | Should -Be -1
        $result.TimedOut | Should -BeFalse
        ($result.Output -join ' ') | Should -BeLike '*Could not start*'
    }
}
