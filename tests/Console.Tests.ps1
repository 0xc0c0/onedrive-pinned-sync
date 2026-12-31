BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule
}

Describe 'Read-UserText' {
    It 'returns what was typed, without the spaces around it' {
        Use-ScriptedConsole -Answer '  linux-host.example.org  '
        InModuleScope OneDrivePinnedSync { Read-UserText -Prompt 'Host' } | Should -BeExactly 'linux-host.example.org'
    }

    It 'shows the default and uses it when Enter is pressed' {
        Use-ScriptedConsole -Answer ''
        InModuleScope OneDrivePinnedSync { Read-UserText -Prompt 'SSH port' -Default '22' } | Should -Be '22'
        $script:Asked[0] | Should -Be 'SSH port [22]'
    }

    It 'asks again when nothing is typed and there is no default' {
        Use-ScriptedConsole -Answer '', 'you'
        InModuleScope OneDrivePinnedSync { Read-UserText -Prompt 'Account' } | Should -Be 'you'
    }

    It 'says what is wrong with an answer and asks again' {
        Use-ScriptedConsole -Answer 'abc', '2222'
        $value = InModuleScope OneDrivePinnedSync {
            Read-UserText -Prompt 'SSH port' -Validate { param($value) Get-PortProblem -Value $value }
        }
        $value | Should -Be '2222'
        Get-ShownText | Should -BeLike '*1 to 65535*'
    }

    It 'gives up after several answers that cannot be used' {
        Use-ScriptedConsole -Answer 'a', 'b', 'c', 'd', 'e', 'f'
        { InModuleScope OneDrivePinnedSync { Read-UserText -Prompt 'SSH port' -Validate { param($value) Get-PortProblem -Value $value } } } |
            Should -Throw -ExceptionType ([System.OperationCanceledException])
    }

    It 'stops when there is no more input' {
        Use-ScriptedConsole
        { InModuleScope OneDrivePinnedSync { Read-UserText -Prompt 'Host' } } |
            Should -Throw -ExceptionType ([System.OperationCanceledException])
    }
}

Describe 'Read-UserConfirm' {
    It 'takes <Answer> as <Expected> when the default is <Default>' -ForEach @(
        @{ Answer = 'y'; Default = $false; Expected = $true }
        @{ Answer = 'YES'; Default = $false; Expected = $true }
        @{ Answer = 'n'; Default = $true; Expected = $false }
        @{ Answer = 'No'; Default = $true; Expected = $false }
        @{ Answer = ''; Default = $true; Expected = $true }
        @{ Answer = ''; Default = $false; Expected = $false }
    ) {
        Use-ScriptedConsole -Answer $Answer
        InModuleScope OneDrivePinnedSync -Parameters @{ Default = $Default } { Read-UserConfirm -Prompt 'Save it?' -Default $Default } | Should -Be $Expected
    }

    It 'shows which answer Enter gives' {
        Use-ScriptedConsole -Answer '', ''
        InModuleScope OneDrivePinnedSync { Read-UserConfirm -Prompt 'Save it?' -Default $true } | Out-Null
        InModuleScope OneDrivePinnedSync { Read-UserConfirm -Prompt 'Remove it?' -Default $false } | Out-Null
        $script:Asked[0] | Should -Be 'Save it? [Y/n]'
        $script:Asked[1] | Should -Be 'Remove it? [y/N]'
    }

    It 'asks again after an answer that is neither yes nor no' {
        Use-ScriptedConsole -Answer 'maybe', 'y'
        InModuleScope OneDrivePinnedSync { Read-UserConfirm -Prompt 'Save it?' } | Should -BeTrue
    }

    It 'never takes silence for yes' {
        Use-ScriptedConsole
        { InModuleScope OneDrivePinnedSync { Read-UserConfirm -Prompt 'Remove it?' -Default $true } } |
            Should -Throw -ExceptionType ([System.OperationCanceledException])
    }
}

Describe 'Read-UserChoice' {
    It 'lists the options with numbers and returns the position of the one chosen' {
        Use-ScriptedConsole -Answer '2'
        InModuleScope OneDrivePinnedSync { Read-UserChoice -Option 'first', 'second', 'third' } | Should -Be 1
        Get-ShownText | Should -BeLike '*1) first*2) second*3) third*q) Cancel*'
    }

    It 'uses the default when Enter is pressed' {
        Use-ScriptedConsole -Answer ''
        InModuleScope OneDrivePinnedSync { Read-UserChoice -Option 'first', 'second' -Default 0 } | Should -Be 0
    }

    It 'asks again for a number that is not on the list, or for Enter without a default' {
        Use-ScriptedConsole -Answer '7', '0', '', 'two', '1'
        InModuleScope OneDrivePinnedSync { Read-UserChoice -Option 'first', 'second' } | Should -Be 0
    }

    It 'cancels on q' {
        Use-ScriptedConsole -Answer 'q'
        { InModuleScope OneDrivePinnedSync { Read-UserChoice -Option 'first', 'second' } } |
            Should -Throw -ExceptionType ([System.OperationCanceledException])
    }
}
