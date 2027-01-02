# One step of a push: a request to the helper inside WSL that runs rsync against the
# destination, and the reading of what rsync answered.

function Get-StepFailureKind {
    # Two ways for a step to fail that a push can do something about.
    #
    #   Busy   the Linux host did not let this session into the destination folder,
    #          because another one has it: a push that was cut off and that the host has
    #          not given up on yet, or a push from another computer.
    #   Lost   the connection did not hold, or was not made.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [int] $Code,
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Note
    )

    $text = @($Note | Where-Object { $_ }) -join "`n"
    if ($text -match 'Another instance of rrsync is already accessing') { return 'Busy' }
    if ($Code -eq 255) {
        if ($text -match 'host key verification failed|identification has changed|host key is known|permission denied') { return '' }
        return 'Lost'
    }
    if ($Code -eq 10 -or $Code -eq 30 -or $Code -eq 35) { return 'Lost' }
    # What rsync says when the other end goes away in the middle. A refusal by rrsync
    # ends the same way, and is not that.
    if ($Code -eq 12 -and $text -notmatch 'rrsync error') { return 'Lost' }
    return ''
}

function Get-PushProblem {
    # What went wrong in a step, in sentences for the person.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)] $Configuration,
        [Parameter(Mandatory = $true)] $Run,
        [Parameter(Mandatory = $true)] [int] $Code,
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Note
    )

    $name = [string]$Configuration.Name
    if ($Run.TimedOut) {
        return @('It did not finish in time and was stopped.')
    }
    if ($Run.ExitCode -ne 0 -or $Code -lt 0) {
        return @((Get-HelperFailure $Run), "To see what is wrong:  pinned-sync check $name")
    }

    # rsync says this about every folder it leaves in place because something is still in
    # it. That is what is meant to happen, and it is not a problem to report.
    $said = @($Note | Where-Object { $_ -and $_ -notmatch '^cannot delete non-empty directory' })
    $last = @($said | Select-Object -Last 5 | ForEach-Object { "  $_" })
    $text = $said -join "`n"

    if ((Get-StepFailureKind -Code $Code -Note $said) -eq 'Busy') {
        return @(
            'The Linux host says that another session has the destination folder: a push that was cut off'
            'and that the host has not given up on yet, or a push from another computer. The host lets'
            'go of a cut-off push when it notices that the connection is gone, which can take a quarter'
            'of an hour.'
            "If the commands on the Linux host are an earlier form of them, renew them, and a push takes over from a cut-off one at once:  pinned-sync ssh $name"
        )
    }

    switch ($Code) {
        127 {
            return @("rsync is not installed inside the Linux distribution. To see what is missing:  pinned-sync check $name")
        }
        255 {
            $state = 'unreachable'
            if ($text -match 'host key verification failed|identification has changed|host key is known') { $state = 'hostkey' }
            elseif ($text -match 'permission denied') { $state = 'denied' }
            $lines = @(Get-LoginProblem -State $state -Configuration $Configuration -Detail @($said | Select-Object -Last 3))
            if ($state -ne 'unreachable') { $lines += "To put that right:  pinned-sync ssh $name" }
            return $lines
        }
        { $_ -eq 23 -or $_ -eq 24 } {
            return @('rsync could not copy everything:') + $last
        }
        25 {
            return @('The Linux host stopped deleting, because it was asked to delete more than this push had worked out. Nothing else was deleted.') + $last
        }
        { $_ -eq 30 -or $_ -eq 35 } {
            return @('The connection to the Linux host went quiet for too long and was given up.') + $last
        }
        default {
            return @("rsync stopped with an error (code $Code):") + $last
        }
    }
}

function Invoke-PushStep {
    # Runs one push request of the helper and sorts out the answer.
    #
    #   Ok        rsync ran and reported no error
    #   Code      rsync's exit code; -1 when rsync was not run
    #   Items     what rsync reported about each path (see ConvertFrom-RsyncItem)
    #   Extras    the same, for the request that lists what is at the destination only
    #   Proofs    the same, for the second run of "finish"
    #   Proved    that second run reported no error
    #   Problem   sentences that say what went wrong, when Ok is not true
    #   Busy      it failed because another session has the destination folder
    #   Lost      it failed because the connection did not hold
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        # Configuration, Distribution and Run (the folder of working files); and Via,
        # the address of the Linux host through the VPN tunnel when one is up.
        [Parameter(Mandatory = $true)] $Context,
        [Parameter(Mandatory = $true)] [string] $Verb,
        [AllowEmptyCollection()] [string[]] $Value = @(),
        [ValidateRange(1, 604800)] [int] $TimeoutSeconds = 900,
        # For a step that can take long: what to call the files it has dealt with, in a
        # line that is shown now and then ("... 120 copied so far").
        [string] $ProgressWord = ''
    )

    $configuration = $Context.Configuration
    $arguments = @(
        [string]$configuration.Name
        [string]$configuration.RemoteHost
        [string]$configuration.RemotePort
        [string]$configuration.RemoteUser
        [string]$Context.Run
    ) + @($Value)

    $call = @{
        Distribution   = [string]$Context.Distribution
        Verb           = $Verb
        Argument       = $arguments
        TimeoutSeconds = $TimeoutSeconds
    }
    # With the VPN tunnel up, the Linux host is reached at its address on the VPN.
    $via = [string](Get-PropertyValue $Context 'Via' '')
    if ($via -ne '') { $call['Setting'] = @{ PINNED_SYNC_VIA = $via } }
    if ($ProgressWord -ne '') {
        # The state is kept where the script block finds it whatever it is called through.
        $script:PushProgress = @{ Count = 0; Word = $ProgressWord; Clock = [System.Diagnostics.Stopwatch]::StartNew() }
        $call['OnLine'] = {
            param($Line)
            $state = $script:PushProgress
            if ($null -eq $state) { return }
            if (([string]$Line).StartsWith('@@item=<f', [System.StringComparison]::Ordinal)) { $state.Count++ }
            if ($state.Clock.Elapsed.TotalSeconds -ge $script:ProgressEverySeconds) {
                Write-UserLine "  ... $($state.Count) $($state.Word) so far"
                $state.Clock.Restart()
            }
        }
    }

    try {
        $run = Invoke-WslHelper @call
    }
    finally {
        $script:PushProgress = $null
    }

    # The code rsync ended with is the last line of its kind: the helper writes it after
    # everything that rsync or the Linux host had to say.
    $code = -1
    $codes = @(Get-HelperValueList $run 'rsync')
    if ($codes.Count -gt 0) {
        $parsed = 0
        if ([int]::TryParse([string]$codes[$codes.Count - 1], [ref]$parsed)) { $code = $parsed }
    }
    $proved = $false
    $proofCodes = @(Get-HelperValueList $run 'proved')
    if ($proofCodes.Count -gt 0) { $proved = ([string]$proofCodes[$proofCodes.Count - 1] -eq '0') }

    $notes = @(Get-HelperValueList $run 'note')
    $ok = (-not $run.TimedOut) -and ($run.ExitCode -eq 0) -and ($code -eq 0)
    $problem = @()
    $kind = ''
    if (-not $ok) {
        $problem = @(Get-PushProblem -Configuration $configuration -Run $run -Code $code -Note $notes)
        if (-not $run.TimedOut -and $run.ExitCode -eq 0 -and $code -ge 0) { $kind = Get-StepFailureKind -Code $code -Note $notes }
    }

    return [pscustomobject]@{
        Ok      = $ok
        Code    = $code
        Items   = @(ConvertFrom-RsyncItem -Line (Get-HelperValueList $run 'item'))
        Extras  = @(ConvertFrom-RsyncItem -Line (Get-HelperValueList $run 'extra'))
        Proofs  = @(ConvertFrom-RsyncItem -Line (Get-HelperValueList $run 'proof'))
        Proved  = $proved
        Notes   = $notes
        Problem = $problem
        Busy    = ($kind -eq 'Busy')
        Lost    = ($kind -eq 'Lost')
    }
}
