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
    'bytes' {
        $stream = [Console]::OpenStandardInput()
        $buffer = New-Object -TypeName byte[] -ArgumentList 65536
        $all = New-Object -TypeName System.IO.MemoryStream
        while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) { $all.Write($buffer, 0, $count) }
        $bytes = $all.ToArray()
        $first = @($bytes | Select-Object -First 4 | ForEach-Object { $_.ToString('x2') }) -join ' '
        [Console]::Out.WriteLine("count=$($bytes.Length) first=[$first] cr=$(@($bytes | Where-Object { $_ -eq 13 }).Count) lf=$(@($bytes | Where-Object { $_ -eq 10 }).Count)")
        exit 0
    }
    'sleep' { Start-Sleep -Seconds 60; exit 0 }
    'lines' { foreach ($number in 1..[int]$args[0]) { [Console]::Out.WriteLine("line $number") } ; exit 4 }
    'slow' { [Console]::Out.WriteLine('first'); Start-Sleep -Seconds 2; [Console]::Out.WriteLine('second'); exit 0 }
    'chatty' { [Console]::Out.WriteLine('before'); Start-Sleep -Seconds 60; exit 0 }
    'until-closed' {
        [Console]::Out.WriteLine('started')
        while ($null -ne [Console]::In.ReadLine()) { }
        [Console]::Out.WriteLine('closed')
        exit 0
    }
}
'@

        function Invoke-Helper {
            param([string[]] $HelperArguments, [hashtable] $Environment = @{}, [int] $TimeoutSeconds = 60, [string] $InputText = '', [scriptblock] $OnOutputLine = $null, [switch] $HoldInput)
            $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $script:Helper) + $HelperArguments
            InModuleScope OneDrivePinnedSync -Parameters @{ Shell = $script:Shell; Arguments = $arguments; Environment = $Environment; Timeout = $TimeoutSeconds; InputText = $InputText; OnOutputLine = $OnOutputLine; HoldInput = [bool]$HoldInput } {
                Invoke-NativeCommand -FilePath $Shell -ArgumentList $Arguments -Environment $Environment -InputText $InputText -TimeoutSeconds $Timeout -OnOutputLine $OnOutputLine -HoldInput:$HoldInput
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

    It 'hands the program the input text, then the end of input' {
        $result = Invoke-Helper -HelperArguments @('input') -InputText "first line`nsecond line`n"
        $result.TimedOut | Should -BeFalse
        $result.Output | Should -Contain 'read=[first line]'
    }

    It 'sends the input as UTF-8, byte for byte, with no changed line ends' {
        # 'e' with an acute accent is two bytes in UTF-8, so 9 characters make 10 bytes.
        $text = "#!/bin/sh`n" + [char]0xE9 + "`n" + ('x' * 5) + "`n"
        $result = Invoke-Helper -HelperArguments @('bytes') -InputText $text
        $result.ExitCode | Should -Be 0

        $exact = 'count=19 first=[23 21 2f 62] cr=0 lf=3'
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            $result.Output | Should -Contain $exact
        }
        else {
            # Windows PowerShell: the .NET Framework may have put a byte order mark first
            # (it does when the console's input code page is UTF-8). Nothing else differs.
            $marked = 'count=22 first=[ef bb bf 23] cr=0 lf=3'
            @($result.Output | Where-Object { $_ -eq $exact -or $_ -eq $marked }).Count | Should -Be 1 -Because "the program reported: $($result.Output -join ' | ')"
        }
    }

    It 'delivers input much larger than a pipe holds' {
        $text = ('0123456789abcdef' * 64 + "`n") * 300
        $result = Invoke-Helper -HelperArguments @('bytes') -InputText $text
        $result.TimedOut | Should -BeFalse
        $said = $result.Output -join ' '
        $said | Should -BeLike '* cr=0 lf=300'
        if ($PSVersionTable.PSVersion.Major -ge 6) {
            $said | Should -BeLike "*count=$($text.Length) *"
        }
        else {
            # With or without the three bytes of a byte order mark (see the test above).
            ($said -like "*count=$($text.Length) *") -or ($said -like "*count=$($text.Length + 3) first=``[ef bb bf *") | Should -BeTrue -Because "the program reported: $said"
        }
    }

    It 'does not wait for a program that never reads its input' {
        $started = Get-Date
        $result = Invoke-Helper -HelperArguments @('sleep') -TimeoutSeconds 3 -InputText (('0123456789abcdef' * 64 + "`n") * 2000)
        $elapsed = ((Get-Date) - $started).TotalSeconds
        $result.TimedOut | Should -BeTrue
        $elapsed | Should -BeLessThan 30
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

    Context 'with something to do for each line the program prints' {
        BeforeEach {
            $script:Seen = New-Object -TypeName 'System.Collections.Generic.List[object]'
            $script:Note = { param($Line) $script:Seen.Add([pscustomobject]@{ Line = $Line; At = [System.DateTime]::UtcNow }) }
        }

        It 'hands over every line, in order, and still returns them all with the exit code' {
            $result = Invoke-Helper -HelperArguments @('lines', '3000') -OnOutputLine $script:Note
            $result.ExitCode | Should -Be 4
            $result.TimedOut | Should -BeFalse
            $script:Seen.Count | Should -Be 3000
            $script:Seen[0].Line | Should -Be 'line 1'
            $script:Seen[2999].Line | Should -Be 'line 3000'
            @($script:Seen | ForEach-Object { $_.Line }) | Should -Be $result.Output
        }

        It 'hands a line over when it is printed, not when the program ends' {
            $result = Invoke-Helper -HelperArguments @('slow') -OnOutputLine $script:Note
            $result.ExitCode | Should -Be 0
            @($script:Seen | ForEach-Object { $_.Line }) | Should -Be @('first', 'second')
            ($script:Seen[1].At - $script:Seen[0].At).TotalSeconds | Should -BeGreaterThan 1
        }

        It 'hands over what the program prints as output; what it prints as errors is returned at the end' {
            $result = Invoke-Helper -HelperArguments @('fail') -OnOutputLine $script:Note
            $result.ExitCode | Should -Be 3
            @($script:Seen | ForEach-Object { $_.Line }) | Should -Be @('to output')
            $result.Output | Should -Contain 'to output'
            $result.Output | Should -Contain 'to error'
        }

        It 'goes on reading when handling a line fails' {
            $script:Handled = 0
            $result = Invoke-Helper -HelperArguments @('lines', '5') -OnOutputLine { param($Line) $script:Handled++; throw "cannot handle $Line" }
            $result.ExitCode | Should -Be 4
            $script:Handled | Should -Be 5
            $result.Output | Should -Be @('line 1', 'line 2', 'line 3', 'line 4', 'line 5')
        }

        It 'still stops a program that runs past the time limit, and returns what it printed until then' {
            $started = Get-Date
            $result = Invoke-Helper -HelperArguments @('chatty') -TimeoutSeconds 3 -OnOutputLine $script:Note
            $result.TimedOut | Should -BeTrue
            $result.ExitCode | Should -Be -2
            ((Get-Date) - $started).TotalSeconds | Should -BeLessThan 30
            @($script:Seen | ForEach-Object { $_.Line }) | Should -Be @('before')
            $result.Output | Should -Contain 'before'
        }

        It 'still hands the program its input' {
            $result = Invoke-Helper -HelperArguments @('input') -InputText "first line`n" -OnOutputLine $script:Note
            @($script:Seen | ForEach-Object { $_.Line }) | Should -Be @('read=[first line]')
            $result.ExitCode | Should -Be 0
        }
    }

    Context 'when it holds the input open' {
        It 'closes the input once it has been sent, when it does not hold it' {
            $result = Invoke-Helper -HelperArguments @('until-closed') -InputText "a line`n" -TimeoutSeconds 30
            $result.TimedOut | Should -BeFalse
            $result.Output | Should -Be @('started', 'closed')
        }

        It 'hands the program its input at once, without closing it' {
            $result = Invoke-Helper -HelperArguments @('input') -InputText "first line`n" -HoldInput -TimeoutSeconds 30
            $result.TimedOut | Should -BeFalse
            $result.ExitCode | Should -Be 0
            $result.Output | Should -Be @('read=[first line]')
        }

        It 'keeps the input open for as long as the program runs' {
            # The program waits for its input to close, which does not happen while it is
            # being waited for: so it is the time limit that ends it.
            $result = Invoke-Helper -HelperArguments @('until-closed') -InputText "a line`n" -HoldInput -TimeoutSeconds 4
            $result.TimedOut | Should -BeTrue
            $result.Output | Should -Contain 'started'
            $result.Output | Should -Not -Contain 'closed'
        }

        It 'holds an input that has nothing in it, too' {
            $result = Invoke-Helper -HelperArguments @('until-closed') -HoldInput -TimeoutSeconds 4
            $result.TimedOut | Should -BeTrue
            $result.Output | Should -Not -Contain 'closed'
        }
    }
}

Describe 'Invoke-WslHelper' {
    BeforeEach {
        $script:Sent = $null
        $script:Answer = [pscustomobject]@{ ExitCode = 0; TimedOut = $false; Output = @() }
        Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -MockWith {
            $script:Sent = [pscustomobject]@{ ArgumentList = @($ArgumentList); InputText = $InputText; TimeoutSeconds = $TimeoutSeconds; OnOutputLine = $OnOutputLine }
            return $script:Answer
        }

        function Invoke-TestHelper {
            param([string] $Distribution = 'Ubuntu', [string] $Verb = 'probe', [string[]] $Argument = @())
            InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $Distribution; Verb = $Verb; Argument = $Argument } {
                Invoke-WslHelper -Distribution $Distribution -Verb $Verb -Argument $Argument -TimeoutSeconds 30
            }
        }
    }

    It 'puts only fixed words on the command line of wsl.exe' {
        Invoke-TestHelper -Verb 'inspect' -Argument @('team', 'linux-host.example.org', '22', 'you', 'C:\Users\you\Contoso\Team Site - Documents') | Out-Null
        $script:Sent.ArgumentList | Should -Be @('--distribution', 'Ubuntu', '--exec', 'sh', '-s')
        $script:Sent.TimeoutSeconds | Should -Be 30
    }

    It 'leaves the choice of distribution to WSL when none is named' {
        Invoke-TestHelper -Distribution '' | Out-Null
        $script:Sent.ArgumentList | Should -Be @('--exec', 'sh', '-s')
    }

    It 'sends a line that does nothing, then the request and its values on one line, each between single quotes, then the script' {
        Invoke-TestHelper -Verb 'inspect' -Argument @('team', 'linux-host.example.org', '22', 'you', 'C:\Users\you\Contoso\Team Site - Documents') | Out-Null
        $lines = $script:Sent.InputText -split "`n"
        # The first line is the one a byte order mark may get stuck to (see Get-WslHelperInput).
        $lines[0] | Should -BeExactly ': 2>/dev/null'
        $lines[1] | Should -BeExactly "set -- 'inspect' 'team' 'linux-host.example.org' '22' 'you' 'C:\Users\you\Contoso\Team Site - Documents'"
        # Then what the script is told besides: that this side keeps its end of the
        # input open, and which form of the setup on the Linux host it expects.
        $lines[2] | Should -BeExactly "PINNED_SYNC_GUARD='1'"
        $lines[3] | Should -BeExactly "PINNED_SYNC_HOST_SETUP='2'"
        $lines[4] | Should -BeExactly '#!/bin/sh'
        $script:Sent.InputText | Should -Not -Match "`r"
        $script:Sent.InputText.TrimEnd("`n") | Should -BeLike '*exit "$?"'
    }

    It 'quotes a single quote inside a value so that the shell reads it as part of the value' {
        Invoke-TestHelper -Verb 'inspect' -Argument @("it's here") | Out-Null
        ($script:Sent.InputText -split "`n")[1] | Should -BeExactly "set -- 'inspect' 'it'\''s here'"
    }

    It 'keeps an empty value as a value' {
        Invoke-TestHelper -Verb 'key' -Argument @('') | Out-Null
        ($script:Sent.InputText -split "`n")[1] | Should -BeExactly "set -- 'key' ''"
    }

    It 'refuses a value with <Case> in it, and starts nothing' -ForEach @(
        @{ Case = 'a line break'; Value = "team`nrm -rf ~" }
        @{ Case = 'a carriage return'; Value = "team`r" }
        @{ Case = 'a NUL character'; Value = "team$([char]0)" }
    ) {
        { Invoke-TestHelper -Verb 'key' -Argument @($Value) } | Should -Throw -ExpectedMessage '*control character*'
        $script:Sent | Should -BeNullOrEmpty
    }

    It 'sorts the answer into named values, and keeps the other lines apart' {
        $script:Answer = [pscustomobject]@{
            ExitCode = 3
            TimedOut = $false
            Output   = @('@@tool=rsync', 'a line from somewhere else', '@@tool=ssh', '@@detail=a = b', '@@empty=', '@@Not=a value')
        }
        $run = Invoke-TestHelper
        $run.ExitCode | Should -Be 3
        $run.TimedOut | Should -BeFalse
        $run.Values['tool'] | Should -Be @('rsync', 'ssh')
        $run.Values['detail'] | Should -Be @('a = b')
        $run.Values['empty'] | Should -Be @('')
        $run.Other | Should -Be @('a line from somewhere else', '@@Not=a value')
    }

    It 'reports a request that ran out of time' {
        $script:Answer = [pscustomobject]@{ ExitCode = -2; TimedOut = $true; Output = @() }
        $run = Invoke-TestHelper
        $run.TimedOut | Should -BeTrue
        $run.Values.Count | Should -Be 0
    }

    It 'reads the answer in one piece unless it is asked to follow it line by line' {
        Invoke-TestHelper | Out-Null
        $script:Sent.OnOutputLine | Should -BeNullOrEmpty

        $follow = { param($Line) }
        InModuleScope OneDrivePinnedSync -Parameters @{ Follow = $follow } {
            Invoke-WslHelper -Distribution 'Ubuntu' -Verb 'send' -TimeoutSeconds 86400 -OnLine $Follow
        } | Out-Null
        $script:Sent.OnOutputLine | Should -Be $follow
        $script:Sent.TimeoutSeconds | Should -Be 86400
    }

    It 'allows a request up to a week, and no longer' {
        { InModuleScope OneDrivePinnedSync { Invoke-WslHelper -Verb 'send' -TimeoutSeconds 604800 } } | Should -Not -Throw
        { InModuleScope OneDrivePinnedSync { Invoke-WslHelper -Verb 'send' -TimeoutSeconds 604801 } } | Should -Throw
    }
}

Describe 'Get-UsableDistribution' {
    It 'puts the default first and leaves out what cannot be used' {
        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith {
            [pscustomobject]@{ Name = 'Debian'; IsDefault = $false }
            [pscustomobject]@{ Name = 'docker-desktop'; IsDefault = $false }
            [pscustomobject]@{ Name = 'Ubuntu-24.04'; IsDefault = $true }
            [pscustomobject]@{ Name = 'rancher-desktop-data'; IsDefault = $false }
            [pscustomobject]@{ Name = 'odd name'; IsDefault = $false }
            [pscustomobject]@{ Name = 'podman-machine-default'; IsDefault = $false }
        }
        $names = @(InModuleScope OneDrivePinnedSync { Get-UsableDistribution } | ForEach-Object { $_.Name })
        $names | Should -Be @('Ubuntu-24.04', 'Debian')
    }
}
