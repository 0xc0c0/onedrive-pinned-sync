BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force

    function New-TestResult {
        param([string] $Id, [string] $Status, [string[]] $Detail = @(), [string] $Fix = '', [string[]] $Sensitive = @(), [string] $Configuration = '')
        [pscustomobject]@{ Id = $Id; Name = "Check $Id"; Configuration = $Configuration; Status = $Status; Detail = $Detail; Fix = $Fix; Sensitive = $Sensitive }
    }
}

Describe 'Format-PinnedSyncReport' {
    It 'shows each check with its status, detail and fix' {
        $text = @(Format-PinnedSyncReport -Result @(
                New-TestResult 'a' 'OK' 'All good.'
                New-TestResult 'b' 'ActionNeeded' 'Something is missing.' 'Install it.'
            )) -join "`n"
        $text | Should -BeLike '*`[  OK   `] Check a*All good.*'
        $text | Should -BeLike '*`[ACTION `] Check b*Something is missing.*Fix: Install it.*'
    }

    It 'says <Verdict> for statuses <Statuses>' -ForEach @(
        @{ Statuses = @('OK', 'Warning', 'Skipped'); Verdict = 'Result: ready.' }
        @{ Statuses = @('OK', 'ActionNeeded'); Verdict = 'Result: not ready.*' }
        @{ Statuses = @('ActionNeeded', 'Blocked'); Verdict = 'Result: blocked.*' }
    ) {
        $results = @($Statuses | ForEach-Object { New-TestResult 'x' $_ })
        $lines = @(Format-PinnedSyncReport -Result $results)
        $lines[-1] | Should -BeLike $Verdict
    }

    It 'counts each status in the summary' {
        $results = @(
            New-TestResult 'a' 'OK'
            New-TestResult 'b' 'OK'
            New-TestResult 'c' 'Warning'
            New-TestResult 'd' 'Skipped'
        )
        @(Format-PinnedSyncReport -Result $results) -join "`n" | Should -BeLike '*Summary: 2 OK, 1 warning, 0 need action, 0 blocked, 1 skipped.*'
    }

    It 'accepts results from the pipeline' {
        $lines = @(@(New-TestResult 'a' 'OK'; New-TestResult 'b' 'OK') | Format-PinnedSyncReport)
        ($lines -join "`n") | Should -BeLike '*Summary: 2 OK*'
    }

    It 'puts the checks of the computer first, then each configuration under its own heading' {
        $lines = @(Format-PinnedSyncReport -Result @(
                New-TestResult 'a' 'OK'
                New-TestResult 'b' 'OK'
                New-TestResult 'c' 'OK' -Configuration 'team'
                New-TestResult 'd' 'ActionNeeded' -Configuration 'team'
                New-TestResult 'e' 'OK' -Configuration 'notes'
            ))
        $text = $lines -join "`n"
        $text | Should -BeLike '*This computer*Check a*Check b*Configuration: team*Check c*Check d*Configuration: notes*Check e*Summary:*'
        @($lines | Where-Object { $_ -like 'Configuration: *' }).Count | Should -Be 2
    }

    It 'has no configuration heading when there are only checks of the computer' {
        $lines = @(Format-PinnedSyncReport -Result @(New-TestResult 'a' 'OK'; New-TestResult 'b' 'Skipped'))
        @($lines | Where-Object { $_ -like 'Configuration: *' }).Count | Should -Be 0
    }

    It 'accepts results that say nothing about a configuration' {
        $bare = [pscustomobject]@{ Id = 'a'; Name = 'Check a'; Status = 'OK'; Detail = @('Fine.'); Fix = ''; Sensitive = @() }
        (@(Format-PinnedSyncReport -Result @($bare)) -join "`n") | Should -BeLike '*`[  OK   `] Check a*Fine.*'
    }

    It 'says that nothing is changed, here or on the Linux host' {
        @(Format-PinnedSyncReport -Result @(New-TestResult 'a' 'OK'))[0] | Should -BeLike '*nothing is changed on this computer or on the Linux host*'
    }

    It 'leaves values in place unless asked to redact' {
        $results = @(New-TestResult 'a' 'OK' 'Loaded D:\Private\Area\config.json.' '' 'D:\Private\Area\config.json')
        (@(Format-PinnedSyncReport -Result $results) -join "`n") | Should -BeLike '*D:\Private\Area\config.json*'
    }

    It 'replaces sensitive values everywhere when asked to redact' {
        $results = @(
            New-TestResult 'a' 'OK' 'Folder D:\Private\Area is synced.' '' 'D:\Private\Area'
            New-TestResult 'b' 'ActionNeeded' 'The file d:\private\area\x.docx is online-only.' 'Open D:\Private\Area in File Explorer.'
            New-TestResult 'c' 'OK' 'An SSH server answers at files.internal.example port 22.' '' 'files.internal.example'
        )
        $text = @(Format-PinnedSyncReport -Result $results -Redact) -join "`n"
        $text | Should -Not -BeLike '*Private*'
        $text | Should -Not -BeLike '*private*'
        $text | Should -Not -BeLike '*files.internal*'
        $text | Should -BeLike '*<redacted>*'
        $text | Should -BeLike '*online-only*'
    }

    It 'hides the names of configurations too, wherever they appear' {
        $results = @(
            New-TestResult 'a' 'OK' '1 configuration(s) to check: secret-project.' '' 'secret-project'
            New-TestResult 'b' 'ActionNeeded' 'SSH has not been set up for this configuration yet.' 'Run:  pinned-sync ssh secret-project' -Configuration 'secret-project'
        )
        $text = @(Format-PinnedSyncReport -Result $results -Redact) -join "`n"
        $text | Should -Not -BeLike '*secret-project*'
        $text | Should -BeLike '*Configuration: <redacted>*'
        $text | Should -BeLike '*pinned-sync ssh <redacted>*'
    }
}
