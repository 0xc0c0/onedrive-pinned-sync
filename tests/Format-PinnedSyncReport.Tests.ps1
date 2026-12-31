BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force
    $script:BootstrapPath = Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'bootstrap.ps1'

    function New-TestResult {
        param([string] $Id, [string] $Status, [string[]] $Detail = @(), [string] $Fix = '', [string[]] $Sensitive = @())
        [pscustomobject]@{ Id = $Id; Name = "Check $Id"; Status = $Status; Detail = $Detail; Fix = $Fix; Sensitive = $Sensitive }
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
}

Describe 'bootstrap.ps1' {
    It 'runs to the end on this computer and reports a result' {
        $shell = (Get-Process -Id $PID).Path
        $config = Join-Path -Path $TestDrive -ChildPath 'no-such-config.json'
        $output = @(& $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script:BootstrapPath -ConfigPath $config 2>&1)
        $code = $LASTEXITCODE
        $text = $output -join "`n"

        $text | Should -BeLike '*prerequisite check*'
        $text | Should -BeLike '*Summary:*'
        $text | Should -BeLike '*Result:*'
        $code | Should -BeIn @(0, 1, 2)
    }
}
