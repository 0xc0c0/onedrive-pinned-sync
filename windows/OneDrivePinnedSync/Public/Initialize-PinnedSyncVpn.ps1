function Initialize-PinnedSyncVpn {
    <#
    .SYNOPSIS
    Sets up, tests or removes the VPN add-on for one configuration: an OpenVPN tunnel
    inside WSL that a push starts when it cannot reach the Linux host, and closes again.

    .DESCRIPTION
    Interactive. For a Linux host that is only reachable through a VPN, a push can bring
    the tunnel up itself, inside the Linux distribution, use it, and take it down when it
    is over. The VPN settings of Windows are not touched, and nothing but the push goes
    through the tunnel: its one route is to the Linux host.

    A push that reaches the host without the tunnel does not start it. That is what
    happens while a VPN client on Windows is connected.

    The steps:

      1. It looks for OpenVPN inside the Linux distribution, and offers to install it.
      2. It reads your OpenVPN profile (.ovpn) and makes of it the one it uses: files the
         profile names are put inside it, and lines that run programs, change routes or
         name servers, or only mean something on Windows are left out. If the VPN wants
         a user name and password, or the key in the profile has a password, it asks.
      3. It asks for the address the Linux host has on the VPN.
      4. It brings the tunnel up and tests the sign-in through it.

    The profile and what it signs in with are stored inside the Linux distribution, in
    root's folder ~/.config/onedrive-pinned-sync/<name>, readable by root only. They are
    not put in the settings file. Anyone who can use your Windows account can be root in
    its Linux distributions, and so can read them: as with the profile on Windows.

    The tunnel needs WSL 2, and a profile that can sign in without a person: a
    certificate, or a user name and password. A VPN that asks for a one-time code at
    every sign-in cannot be used this way.

    .PARAMETER Name
    The configuration.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .PARAMETER Off
    Stop using the VPN add-on for this configuration, and delete the profile that was
    stored for it inside the Linux distribution.

    .OUTPUTS
    $true when the add-on is set up (or, with -Off, removed).

    .EXAMPLE
    Initialize-PinnedSyncVpn -Name team
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Asks the person itself at each step.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Name,
        [string] $ConfigPath,
        [switch] $Off
    )

    $file = Get-ValidConfigFile -ConfigPath $ConfigPath
    $configuration = Find-Configuration -File $file -Name $Name
    $configurationName = [string]$configuration.Name
    $later = "To carry on later, run:  pinned-sync vpn $configurationName"

    if (-not (Test-IsWindowsHost)) {
        Write-UserLine 'The VPN add-on runs OpenVPN inside WSL, which needs Windows.'
        return $false
    }
    $distribution = [string]$configuration.WslDistribution
    if ($distribution -eq '') {
        Write-UserLine "SSH is not set up for this configuration yet. Do that first:  pinned-sync ssh $configurationName"
        return $false
    }

    # --- Removing it ---------------------------------------------------------------------
    if ($Off) {
        $removal = Invoke-WslHelper -Distribution $distribution -AsRoot -Verb 'vpn-remove' -Argument @($configurationName) -TimeoutSeconds 60
        if ($removal.TimedOut -or $removal.ExitCode -ne 0) {
            Write-UserLine "The stored profile could not be deleted: $(Get-HelperFailure $removal)"
        }
        $configuration.VpnAddress = ''
        Save-PinnedSyncConfigFile -Path $file.Path -Configuration $file.Configurations
        Write-UserLine "The VPN add-on is off for '$configurationName'. Pushes connect to the Linux host as it is."
        return $true
    }

    Write-UserLine ''
    Write-UserLine "VPN add-on for '$configurationName'  ($(Get-DestinationText $configuration))"
    Write-UserLine ''
    Write-UserLine 'With this, a push that cannot reach the Linux host starts an OpenVPN tunnel inside WSL,'
    Write-UserLine 'copies through it, and closes it again. The VPN settings of Windows are not touched, and'
    Write-UserLine 'a push that reaches the host without the tunnel does not start it.'

    # --- 1. OpenVPN inside the distribution -----------------------------------------------
    Write-UserLine ''
    Write-UserLine "Step 1 of 4: OpenVPN inside '$distribution'"
    $state = Get-VpnState -Distribution $distribution -Name $configurationName
    if (-not $state.Answered -or -not $state.Root) {
        Write-UserLine "'$distribution' could not be asked as root: $($state.Failure)"
        Write-UserLine $later
        return $false
    }
    if (-not $state.Tunnel) {
        Write-UserLine "'$distribution' has no tunnel device, which means it runs as WSL 1. The VPN add-on needs WSL 2."
        Write-UserLine "To change it over, in a terminal run:  wsl --set-version $distribution 2"
        Write-UserLine $later
        return $false
    }
    if (-not $state.OpenVpn) {
        Write-UserLine "OpenVPN is not installed inside '$distribution'."
        $installed = $false
        if ([string](Get-PropertyValue (Get-WslToolStatus -Distribution $distribution) 'Manager' '') -eq 'apt-get') {
            Write-UserLine "This tool can install it: it runs apt-get as root inside '$distribution'."
            if (Read-UserConfirm -Prompt 'Install it now?' -Default $true) {
                if (Invoke-Repair -Repair (New-Repair -Kind 'Packages' -Distribution $distribution -Package @('openvpn'))) {
                    $state = Get-VpnState -Distribution $distribution -Name $configurationName
                    $installed = [bool]$state.OpenVpn
                }
            }
        }
        if (-not $installed) {
            Write-UserLine "Start '$distribution' and install the package openvpn (on Debian and Ubuntu:  sudo apt-get install -y openvpn)."
            Write-UserLine $later
            return $false
        }
    }
    Write-UserLine "OpenVPN is there: $($state.Version)"

    # --- 2. The profile --------------------------------------------------------------------
    Write-UserLine ''
    Write-UserLine 'Step 2 of 4: the VPN profile'
    $keep = $false
    if ($state.Profile) {
        Write-UserLine 'A profile is stored for this configuration already.'
        $keep = Read-UserConfirm -Prompt 'Keep it?' -Default $true
    }
    if (-not $keep) {
        $candidates = @(Get-VpnProfileCandidate)
        $path = ''
        if ($candidates.Count -gt 0) {
            Write-UserLine 'OpenVPN profiles on this computer:'
            $choice = Read-UserChoice -Option (@($candidates) + @('Another file (type its path)')) -Prompt 'Which one connects to the network the Linux host is on?'
            if ($choice -lt $candidates.Count) { $path = [string]$candidates[$choice] }
        }
        if ($path -eq '') {
            $typed = Read-UserText -Prompt 'Path of the OpenVPN profile (a file that ends in .ovpn)' -Validate {
                param($value)
                $candidate = ConvertFrom-TypedPath -Text $value
                if ($candidate -ne '' -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return '' }
                return 'That file does not exist.'
            }
            $path = ConvertFrom-TypedPath -Text $typed
        }

        $text = ''
        try {
            $text = [System.IO.File]::ReadAllText($path)
        }
        catch {
            Write-UserLine "The profile could not be read: $($_.Exception.Message)"
            Write-UserLine $later
            return $false
        }
        $made = ConvertTo-TunnelProfile -Text $text -Folder (Split-Path -Parent $path)
        if (@($made.Problems).Count -gt 0) {
            Write-UserLine 'This profile cannot be used:'
            foreach ($line in @($made.Problems)) { Write-UserLine "  $line" }
            Write-UserLine $later
            return $false
        }
        $said = @(Format-ProfileLeftOut -LeftOut $made.LeftOut)
        if ($said.Count -gt 0) {
            Write-UserLine 'Left out of the copy this tool uses (your profile is not changed):'
            foreach ($line in $said) { Write-UserLine "  - $line" }
        }

        # What it signs in with. Typed here, stored for root only, never shown.
        $login = [string]$made.Login
        if ($made.NeedsLogin) {
            Write-UserLine 'The VPN asks for a user name and a password. They are stored inside the Linux distribution,'
            Write-UserLine 'for root only, so that a push can sign in by itself.'
            $user = Read-UserText -Prompt 'VPN user name'
            $secret = Read-ConsoleSecret -Prompt 'VPN password'
            if ($null -eq $secret -or $secret -eq '') { throw (New-CancelException -Reason 'No password was given.') }
            $login = "$user`n$secret"
        }
        $keyPass = [string]$made.KeyPass
        if ($made.NeedsKeyPass -eq 'yes') {
            Write-UserLine 'The key in the profile has a password. It is stored the same way.'
            $keyPass = Read-ConsoleSecret -Prompt 'Password of the key'
            if ($null -eq $keyPass -or $keyPass -eq '') { throw (New-CancelException -Reason 'No password was given.') }
        }
        elseif ($made.NeedsKeyPass -eq 'maybe') {
            $keyPass = Read-ConsoleSecret -Prompt 'Password of the key in the profile (Enter if it has none)'
            if ($null -eq $keyPass) { $keyPass = '' }
        }

        $encode = {
            param($Value)
            if ([string]$Value -eq '') { return '-' }
            return [System.Convert]::ToBase64String((New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false).GetBytes([string]$Value))
        }
        $loginText = ''
        if ($login -ne '') { $loginText = $login + "`n" }
        $keyText = ''
        if ($keyPass -ne '') { $keyText = $keyPass + "`n" }
        $stored = Invoke-WslHelper -Distribution $distribution -AsRoot -Verb 'vpn-store' -TimeoutSeconds 60 -Argument @(
            $configurationName, (& $encode $made.Text), (& $encode $loginText), (& $encode $keyText))
        if ($stored.TimedOut -or $stored.ExitCode -ne 0 -or (Get-HelperValue $stored 'stored') -ne 'yes') {
            Write-UserLine "The profile could not be stored inside '$distribution': $(Get-HelperFailure $stored)"
            Write-UserLine $later
            return $false
        }
        Write-UserLine "Stored inside '$distribution', readable by root only."
    }

    # --- 3. The address of the Linux host on the VPN ---------------------------------------
    Write-UserLine ''
    Write-UserLine 'Step 3 of 4: the address of the Linux host on the VPN'
    Write-UserLine 'Through the tunnel the host is reached by its address: a name that only the VPN knows'
    Write-UserLine 'cannot be looked up from inside WSL. Its identity is checked as before.'
    $default = [string](Get-PropertyValue $configuration 'VpnAddress' '')
    if ($default -eq '' -and (Get-AddressProblem -Value ([string]$configuration.RemoteHost)) -eq '') { $default = [string]$configuration.RemoteHost }
    $address = Read-UserText -Prompt "Address of $($configuration.RemoteHost) on the VPN" -Default $default -Validate {
        param($value) Get-AddressProblem -Value $value
    }
    $configuration | Add-Member -NotePropertyName 'VpnAddress' -NotePropertyValue $address -Force
    Save-PinnedSyncConfigFile -Path $file.Path -Configuration $file.Configurations

    # --- 4. The test ---------------------------------------------------------------------------
    Write-UserLine ''
    Write-UserLine 'Step 4 of 4: the test'
    $direct = Test-RemoteLogin -Distribution $distribution -Configuration $configuration
    if ($direct.State -ne 'unreachable') {
        Write-UserLine 'The Linux host answers without the tunnel right now: a VPN on Windows is connected, or this'
        Write-UserLine 'computer is on its network. So the tunnel is not tried now: two connections with one profile'
        Write-UserLine 'would cut each other off. The settings are saved. To test the tunnel, disconnect the VPN on'
        Write-UserLine "Windows and run:  pinned-sync vpn $configurationName"
        return $true
    }

    Write-UserLine 'The Linux host does not answer from here, as expected. Starting the tunnel...'
    $tunnel = Start-PushTunnel -Configuration $configuration -LimitSeconds 300
    if (-not $tunnel.Up) {
        foreach ($line in @($tunnel.Problem)) { Write-UserLine $line }
        Write-UserLine "The settings are kept. To stop using the VPN add-on:  pinned-sync vpn $configurationName -Off"
        return $false
    }
    try {
        Write-UserLine "The tunnel is up. Testing the sign-in through it, at $address..."
        $login = Test-RemoteLogin -Distribution $distribution -Configuration $configuration -Via $address
    }
    finally {
        Stop-PushTunnel -Tunnel $tunnel
    }
    Write-UserLine 'The tunnel is closed again.'
    if ($login.State -ne 'ok') {
        foreach ($line in @(Get-LoginProblem -State $login.State -Configuration $configuration -Detail $login.Detail)) { Write-UserLine $line }
        if ($login.State -eq 'unreachable') {
            Write-UserLine "The tunnel came up, but nothing answered at $address. If that is not the host's address on the VPN, run this again."
        }
        return $false
    }

    Write-UserLine ''
    Write-UserLine "The VPN add-on is ready. A push of '$configurationName' that cannot reach the Linux host starts the tunnel,"
    Write-UserLine 'goes through it, and closes it again.'
    return $true
}
