# The VPN add-on: an OpenVPN tunnel inside WSL that is up for the length of a push.
#
# A configuration can name the address its Linux host has on a VPN. A push that cannot
# reach the host then has the helper script start OpenVPN inside the Linux distribution,
# as root, with the profile that "pinned-sync vpn" stored there, and goes through the
# tunnel. The tunnel carries nothing but the push: its one route is to that address.
#
# The helper script keeps the tunnel up for as long as this side holds its standard input
# open, and takes it down when that closes. So the tunnel goes when the push is over, and
# also when the tool is stopped, its window is closed, or a scheduled run is ended.
#
# A push that can reach the host without the tunnel does not start it. That is what
# happens while a VPN client on Windows is connected: and two connections with one
# profile would cut each other off.

function Get-TunnelProblem {
    # Why the tunnel did not come up, in sentences.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        [AllowEmptyString()] [string] $Cause = '',
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Detail,
        # What the helper script said when it could not start OpenVPN at all.
        [AllowEmptyString()] [string] $Message = ''
    )

    $said = @($Detail | Where-Object { $_ } | ForEach-Object { "  $_" })
    $again = "To set the VPN up again, or to test it on its own:  pinned-sync vpn $Name"
    if ($Message -ne '') { return @($Message, $again) }
    switch ($Cause) {
        'login' { return @('The VPN server refused the user name or the password.', $again) }
        'keypass' { return @('The password for the key in the VPN profile is not the right one.', $again) }
        'asks' { return @('The VPN asked a question, for a password or a code, and nobody is there to answer when a push runs.', $again) }
        'device' { return @('The Linux distribution could not make a tunnel device. The VPN add-on needs WSL 2.') + $said }
        'profile' { return @('OpenVPN does not accept the profile:') + $said + @($again) }
        'server' { return @('The VPN server did not answer:') + $said }
        default { return @('OpenVPN did not connect:') + $said + @($again) }
    }
}

function Start-PushTunnel {
    # Brings the tunnel of a configuration up. Up says whether it is; Problem says why not.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Part of a push or a test the person started; it says what it does.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] $Configuration,
        # The longest the tunnel stays up if this side neither lets go of it nor goes away.
        [ValidateRange(30, 604800)] [int] $LimitSeconds = 90000
    )

    $name = [string]$Configuration.Name
    $address = [string](Get-PropertyValue $Configuration 'VpnAddress' '')
    $failed = { param($Problem) [pscustomobject]@{ Up = $false; Held = $null; Address = $address; Problem = @($Problem) } }

    $text = Get-WslHelperInput -Verb 'vpn-hold' -Argument @($name, $address, [string]$LimitSeconds) -Setting @{ PINNED_SYNC_GUARD = '1' }
    $held = Start-HeldWsl -Distribution ([string]$Configuration.WslDistribution) -AsRoot -InputText $text
    if ($null -eq $held) { return (& $failed (Get-TunnelProblem -Name $name -Message 'wsl.exe could not be started for the VPN tunnel.')) }

    # The script says "vpn=up" when the tunnel is there, or "vpn=failed" and why.
    $state = ''
    $values = @{}
    $details = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $deadline = [System.DateTime]::UtcNow.AddSeconds(110)
    while ([System.DateTime]::UtcNow -lt $deadline -and $state -ne 'up') {
        $line = Read-HeldLine -Held $held -TimeoutMilliseconds 1000
        if ($null -eq $line) {
            if ($held.Ended) { break }
            continue
        }
        if ([string]$line -cmatch '^@@([a-z]+)=(.*)$') {
            if ($Matches[1] -eq 'detail') { $details.Add([string]$Matches[2]) }
            else { $values[[string]$Matches[1]] = [string]$Matches[2] }
            if ($Matches[1] -eq 'vpn') { $state = [string]$Matches[2] }
        }
    }

    if ($state -eq 'up') {
        return [pscustomobject]@{ Up = $true; Held = $held; Address = $address; Problem = @() }
    }
    [void](Stop-HeldProcess -Held $held -WaitSeconds 20)
    $message = ''
    if ($values.ContainsKey('error')) { $message = [string]$values['error'] }
    elseif ($state -eq '') { $message = 'The Linux distribution did not say whether the VPN tunnel came up.' }
    $cause = ''
    if ($values.ContainsKey('cause')) { $cause = [string]$values['cause'] }
    return (& $failed (Get-TunnelProblem -Name $name -Cause $cause -Detail $details.ToArray() -Message $message))
}

function Test-PushTunnel {
    # Whether a tunnel that was brought up is still being held.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()] $Tunnel
    )

    if ($null -eq $Tunnel -or $null -eq $Tunnel.Held) { return $false }
    return (Test-HeldProcess -Held $Tunnel.Held)
}

function Stop-PushTunnel {
    # Lets go of the tunnel: the helper script takes it down and ends.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Ends what Start-PushTunnel started.')]
    [CmdletBinding()]
    param(
        [AllowNull()] $Tunnel
    )

    if ($null -eq $Tunnel -or $null -eq $Tunnel.Held) { return }
    [void](Stop-HeldProcess -Held $Tunnel.Held -FinalText "release`n" -WaitSeconds 30)
}

function Get-VpnState {
    # What the Linux distribution has for the VPN of a configuration, asked as root.
    #   Answered   the distribution ran the request
    #   Root       it ran as root
    #   OpenVpn    OpenVPN is installed (Version says which)
    #   Tunnel     there is a tunnel device, which WSL 2 has and WSL 1 has not
    #   Profile    a profile is stored; Login and KeyPass: what it signs in with is too
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Distribution,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    $probe = Invoke-WslHelper -Distribution $Distribution -AsRoot -Verb 'vpn-probe' -Argument @($Name) -TimeoutSeconds 90
    $answered = (-not $probe.TimedOut) -and ($probe.ExitCode -eq 0) -and ((Get-HelperValue $probe 'probe') -eq 'complete')
    return [pscustomobject]@{
        Answered = $answered
        Failure  = $(if ($answered) { '' } else { Get-HelperFailure $probe })
        Root     = ((Get-HelperValue $probe 'root') -eq 'yes')
        OpenVpn  = ((Get-HelperValue $probe 'openvpn') -ne '')
        Version  = (Get-HelperValue $probe 'version')
        Tunnel   = ((Get-HelperValue $probe 'tun') -eq 'yes')
        Profile  = ((Get-HelperValue $probe 'conf') -eq 'yes')
        Login    = ((Get-HelperValue $probe 'auth') -eq 'yes')
        KeyPass  = ((Get-HelperValue $probe 'keypass') -eq 'yes')
    }
}
