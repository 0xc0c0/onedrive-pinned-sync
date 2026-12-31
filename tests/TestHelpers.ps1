# Shared by the test files: dot-source it from BeforeAll.
#
# Use-ScriptedConsole replaces the two functions through which the module talks to a
# person. Answers are handed out in order; an answer may be a script block, which is run
# when its turn comes (to do what the person would do at that moment) and whose result is
# the answer. Everything the module prints is collected in $script:Shown.

function Import-TestModule {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $modulePath = Join-Path -Path (Join-Path -Path (Join-Path -Path $repoRoot -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
    Import-Module -Name $modulePath -Force
}

function Use-ScriptedConsole {
    param([object[]] $Answer = @())

    $script:Answers = New-Object -TypeName 'System.Collections.Generic.Queue[object]'
    foreach ($item in $Answer) { $script:Answers.Enqueue($item) }
    $script:Asked = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $script:Shown = New-Object -TypeName 'System.Collections.Generic.List[string]'

    Mock -ModuleName OneDrivePinnedSync -CommandName Read-ConsoleLine -MockWith {
        $script:Asked.Add([string]$Prompt)
        if ($script:Answers.Count -eq 0) { return $null }
        $next = $script:Answers.Dequeue()
        if ($next -is [scriptblock]) { return [string](& $next) }
        return [string]$next
    }
    Mock -ModuleName OneDrivePinnedSync -CommandName Write-UserLine -MockWith {
        $script:Shown.Add([string]$Text)
    }
}

function Get-ShownText {
    return ($script:Shown -join "`n")
}

function New-TestConfiguration {
    param(
        [string] $Name = 'team',
        [string] $Source = 'C:\Users\you\Contoso\Team Site - Documents',
        [string] $Library = 'C:\Users\you\Contoso\Team Site - Documents',
        [string] $RemoteHost = 'linux-host.example.org',
        [int] $RemotePort = 22,
        [string] $RemoteUser = 'you',
        [string] $RemotePath = 'pinned-sync/team',
        [string] $WslDistribution = '',
        [string[]] $Exclude = @('~$*', '*.tmp', 'desktop.ini', 'Thumbs.db')
    )

    return [pscustomobject][ordered]@{
        Name            = $Name
        Source          = $Source
        Library         = $Library
        RemoteHost      = $RemoteHost
        RemotePort      = $RemotePort
        RemoteUser      = $RemoteUser
        RemotePath      = $RemotePath
        WslDistribution = $WslDistribution
        Exclude         = $Exclude
    }
}

function Save-TestConfiguration {
    # Writes a settings file through the module's own writer.
    param([string] $Path, [object[]] $Configuration = @())

    InModuleScope OneDrivePinnedSync -Parameters @{ Path = $Path; Configuration = $Configuration } {
        Save-PinnedSyncConfigFile -Path $Path -Configuration $Configuration
    }
}

function New-HelperResult {
    # What Invoke-WslHelper returns, for tests that stand in for it.
    param([hashtable] $Value = @{}, [int] $ExitCode = 0, [bool] $TimedOut = $false, [string[]] $Other = @())

    $values = @{}
    foreach ($key in @($Value.Keys)) {
        $list = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($item in @($Value[$key])) { $list.Add([string]$item) }
        $values[[string]$key] = $list
    }
    return [pscustomobject]@{ ExitCode = $ExitCode; TimedOut = $TimedOut; Values = $values; Other = $Other }
}
