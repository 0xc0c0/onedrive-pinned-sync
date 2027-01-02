function Get-ConfigurationPrerequisite {
    # The checks that are made once per configuration, in the order of
    # $script:ConfigurationCheck. Like every check, it changes nothing.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] $Configuration,
        # The folders OneDrive syncs, from Get-OneDriveSyncedLibrary.
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Library,
        # Whether WSL is installed, allowed and has a distribution to work in.
        [bool] $WslUsable,
        # The names of the registered Linux distributions.
        [AllowNull()] [AllowEmptyCollection()] [string[]] $DistributionName,
        # What Get-WslToolStatus said about each distribution that was asked.
        [hashtable] $ToolState = @{}
    )

    $name = [string]$Configuration.Name
    $source = [string]$Configuration.Source
    $editFix = "Run:  pinned-sync edit $name"
    $sshFix = "Run:  pinned-sync ssh $name"
    $results = New-Object -TypeName 'System.Collections.Generic.List[object]'

    # --- Source folder ------------------------------------------------------------------
    $haveSource = $false
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        $results.Add((New-PrereqResult -Id 'source-folder' -Configuration $name -Status 'ActionNeeded' `
                    -Detail "The source folder does not exist: $source" `
                    -Fix "If the folder moved, choose it again.  $editFix" `
                    -Sensitive $source))
    }
    else {
        $haveSource = $true
        $normalizedSource = $source.Replace('/', '\').TrimEnd('\')
        $inside = $false
        foreach ($item in @($Library)) {
            if ($null -eq $item) { continue }
            $mountPoint = ([string]$item.MountPoint).Replace('/', '\').TrimEnd('\')
            if ($normalizedSource.Equals($mountPoint, [System.StringComparison]::OrdinalIgnoreCase) -or
                $normalizedSource.StartsWith($mountPoint + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                $inside = $true
            }
        }
        if ($inside) {
            $results.Add((New-PrereqResult -Id 'source-folder' -Configuration $name -Status 'OK' `
                        -Detail "$source is inside a location OneDrive syncs." -Sensitive $source))
        }
        else {
            $results.Add((New-PrereqResult -Id 'source-folder' -Configuration $name -Status 'Warning' `
                        -Detail "$source exists, but it is not inside any location OneDrive reports as synced." `
                        -Fix "If that is not what you meant, choose the folder again.  $editFix" `
                        -Sensitive $source))
        }
    }

    # --- Files kept on this device ------------------------------------------------------
    if (-not $haveSource) {
        $results.Add((New-PrereqResult -Id 'pinned-files' -Configuration $name -Status 'Skipped' -Detail 'Needs the source folder.'))
    }
    else {
        $gate = $null
        $gateError = ''
        try {
            $gate = Test-OneDrivePinned -Path $source -Exclude $Configuration.Exclude -MaxOffenders 5
        }
        catch {
            $gateError = [string]$_.Exception.Message
        }

        if ($null -eq $gate) {
            $results.Add((New-PrereqResult -Id 'pinned-files' -Configuration $name -Status 'ActionNeeded' `
                        -Detail "The folder could not be inspected: $gateError" -Sensitive $source))
        }
        elseif ($gate.Passed) {
            $detail = @("All $($gate.FileCount) file(s) are kept on this device.") + @($gate.Warnings)
            $status = 'OK'
            if (@($gate.Warnings).Count -gt 0) { $status = 'Warning' }
            $results.Add((New-PrereqResult -Id 'pinned-files' -Configuration $name -Status $status -Detail $detail))
        }
        else {
            $offenders = @($gate.Offenders)
            $detail = @($gate.Reasons) + @($gate.Warnings)
            if ($offenders.Count -gt 0) {
                $detail += 'For example:'
                $detail += @(Format-PinnedCheckOffender -Offender $offenders | ForEach-Object { "  $_" })
            }
            $advice = Get-PinnedCheckAdvice -Gate $gate
            $results.Add((New-PrereqResult -Id 'pinned-files' -Configuration $name -Status 'ActionNeeded' -Detail $detail `
                        -Fix $advice.Fix `
                        -Sensitive (@($source) + @($offenders | ForEach-Object { $_.RelativePath }))))
        }
    }

    # --- Everything else happens inside the Linux distribution that holds the key ---------
    $distribution = ''
    $setupProblem = ''
    $whyNot = ''
    $wanted = [string]$Configuration.WslDistribution
    if (-not $WslUsable) {
        $whyNot = 'Needs WSL with a Linux distribution.'
    }
    elseif ($wanted -eq '') {
        $whyNot = 'Needs SSH to be set up for this configuration.'
        $setupProblem = 'SSH has not been set up for this configuration yet.'
    }
    else {
        $registered = Find-Spelling -List $DistributionName -Name $wanted
        if ($registered -eq '') {
            $whyNot = 'Needs SSH to be set up again for this configuration.'
            $setupProblem = "It used the Linux distribution '$wanted', which is no longer installed. Its key went with it."
        }
        elseif (-not $ToolState.ContainsKey($registered) -or -not $ToolState[$registered].Answered -or @($ToolState[$registered].Missing).Count -gt 0) {
            $whyNot = "Needs rsync and the SSH tools in the Linux distribution '$registered'."
        }
        else {
            $distribution = $registered
        }
    }

    $inspect = $null
    if ($distribution -ne '') {
        $arguments = @($name, [string]$Configuration.RemoteHost, [string]$Configuration.RemotePort, [string]$Configuration.RemoteUser, $source)
        $inspect = Invoke-WslHelper -Distribution $distribution -Verb 'inspect' -Argument $arguments -TimeoutSeconds 150
        if ($inspect.TimedOut -or $inspect.ExitCode -ne 0) {
            $whyNot = "The Linux distribution '$distribution' did not complete the check: $(Get-HelperFailure $inspect)"
            $inspect = $null
        }
    }

    # --- The VPN add-on, where the configuration uses it ---------------------------------
    # The tunnel is only tried when the host does not answer without it: while a VPN on
    # Windows is connected, a second connection with the same profile would cut it off.
    $vpnAddress = [string](Get-PropertyValue $Configuration 'VpnAddress' '')
    $vpnResult = $null
    $via = ''
    $vpnFix = "Run:  pinned-sync vpn $name"
    if ($vpnAddress -ne '' -and $null -eq $inspect) {
        $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'Skipped' -Detail $whyNot
    }
    elseif ($vpnAddress -ne '') {
        $vpn = Get-VpnState -Distribution $distribution -Name $name
        if (-not $vpn.Answered -or -not $vpn.Root) {
            $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'ActionNeeded' `
                -Detail "'$distribution' could not be asked as root about the VPN: $($vpn.Failure)" `
                -Fix 'In a terminal run:  wsl --shutdown   Then run this check again.'
        }
        elseif (-not $vpn.Tunnel) {
            $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'ActionNeeded' `
                -Detail "'$distribution' has no tunnel device, which means it runs as WSL 1. The VPN add-on needs WSL 2." `
                -Fix "In a terminal run:  wsl --set-version $distribution 2"
        }
        elseif (-not $vpn.OpenVpn) {
            $repair = @()
            if ([string](Get-PropertyValue $ToolState[$distribution] 'Manager' '') -eq 'apt-get') {
                $repair = @(New-Repair -Kind 'Packages' -Distribution $distribution -Package @('openvpn'))
            }
            $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'ActionNeeded' `
                -Detail "OpenVPN is not installed inside '$distribution'." `
                -Fix "Start '$distribution' and install the package openvpn (on Debian and Ubuntu:  sudo apt-get install -y openvpn)." -Repair $repair
        }
        elseif (-not $vpn.Profile) {
            $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'ActionNeeded' `
                -Detail "No VPN profile is stored for this configuration inside '$distribution'." -Fix $vpnFix
        }
        elseif ((Get-HelperValue $inspect 'reach') -eq 'yes') {
            $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'OK' `
                -Detail "Not needed right now: the Linux host answers without it. OpenVPN and the profile are in place inside '$distribution', so a push starts the tunnel when the host does not answer."
        }
        else {
            $tunnel = Start-PushTunnel -Configuration $Configuration -LimitSeconds 300
            if (-not $tunnel.Up) {
                $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'ActionNeeded' `
                    -Detail (@('The Linux host does not answer from here, and the tunnel did not come up.') + @($tunnel.Problem)) `
                    -Fix $vpnFix -Sensitive (@($vpnAddress) + @($tunnel.Problem))
            }
            else {
                $through = $null
                try {
                    $arguments = @($name, [string]$Configuration.RemoteHost, [string]$Configuration.RemotePort, [string]$Configuration.RemoteUser, $source)
                    $through = Invoke-WslHelper -Distribution $distribution -Verb 'inspect' -Argument $arguments -TimeoutSeconds 150 -Setting @{ PINNED_SYNC_VIA = $vpnAddress }
                }
                finally {
                    Stop-PushTunnel -Tunnel $tunnel
                }
                if ($null -ne $through -and -not $through.TimedOut -and $through.ExitCode -eq 0) {
                    # What follows is about the host as it is reached through the tunnel.
                    $inspect = $through
                    $via = $vpnAddress
                }
                $vpnResult = New-PrereqResult -Id 'vpn-tunnel' -Configuration $name -Status 'OK' `
                    -Detail "The Linux host does not answer from here, so the tunnel was tried: it came up, and was closed again after the checks below. They were made through it, at $vpnAddress." `
                    -Sensitive $vpnAddress
            }
        }
    }

    if ($null -eq $inspect) {
        $results.Add((New-PrereqResult -Id 'wsl-source' -Configuration $name -Status 'Skipped' -Detail $whyNot))
        if ($null -ne $vpnResult) { $results.Add($vpnResult) }
        $results.Add((New-PrereqResult -Id 'remote-host' -Configuration $name -Status 'Skipped' -Detail $whyNot))
        if ($setupProblem -ne '') {
            $results.Add((New-PrereqResult -Id 'ssh-setup' -Configuration $name -Status 'ActionNeeded' -Detail $setupProblem -Fix $sshFix))
        }
        elseif ($distribution -ne '') {
            # The distribution was asked and did not answer properly; say so once, here.
            $results.Add((New-PrereqResult -Id 'ssh-setup' -Configuration $name -Status 'ActionNeeded' -Detail $whyNot `
                        -Fix 'In a terminal run:  wsl --shutdown   Then run this check again.'))
        }
        else {
            $results.Add((New-PrereqResult -Id 'ssh-setup' -Configuration $name -Status 'Skipped' -Detail $whyNot))
        }
        $results.Add((New-PrereqResult -Id 'ssh-login' -Configuration $name -Status 'Skipped' -Detail 'Needs the items above.'))
        return $results.ToArray()
    }

    # --- Source folder as WSL sees it ---------------------------------------------------
    $linuxPath = Get-HelperValue $inspect 'path'
    if ((Get-HelperValue $inspect 'visible') -eq 'yes') {
        $results.Add((New-PrereqResult -Id 'wsl-source' -Configuration $name -Status 'OK' `
                    -Detail "'$distribution' sees the source folder at $linuxPath." -Sensitive $linuxPath))
    }
    elseif (-not $haveSource) {
        $results.Add((New-PrereqResult -Id 'wsl-source' -Configuration $name -Status 'Skipped' -Detail 'Needs the source folder.'))
    }
    else {
        $results.Add((New-PrereqResult -Id 'wsl-source' -Configuration $name -Status 'ActionNeeded' `
                    -Detail "'$distribution' cannot see the source folder." `
                    -Fix 'Check that Windows drives are mounted in WSL (the [automount] section of /etc/wsl.conf).'))
    }

    # --- Linux host ---------------------------------------------------------------------
    if ($null -ne $vpnResult) { $results.Add($vpnResult) }
    $target = "$($Configuration.RemoteHost) port $($Configuration.RemotePort)"
    $reachable = ((Get-HelperValue $inspect 'reach') -eq 'yes')
    if ($reachable -and $via -ne '') {
        $results.Add((New-PrereqResult -Id 'remote-host' -Configuration $name -Status 'OK' `
                    -Detail "An SSH server answers at $target, through the VPN tunnel." -Sensitive $Configuration.RemoteHost))
    }
    elseif ($reachable) {
        $results.Add((New-PrereqResult -Id 'remote-host' -Configuration $name -Status 'OK' `
                    -Detail "An SSH server answers at $target." -Sensitive $Configuration.RemoteHost))
    }
    else {
        # What ssh said about it, when it said anything. Those lines can hold an address
        # or a name, so a redacted report leaves them out whole.
        $said = @(Get-HelperValueList $inspect 'detail')
        $results.Add((New-PrereqResult -Id 'remote-host' -Configuration $name -Status 'ActionNeeded' `
                    -Detail (@("No SSH server answered at $target from inside WSL.") + @($said | ForEach-Object { "  $_" })) `
                    -Fix (Get-UnreachableAdvice -Configuration $Configuration -Detail $said) `
                    -Sensitive (@([string]$Configuration.RemoteHost) + $said)))
    }

    # --- Key and host identity ----------------------------------------------------------
    $haveKey = ((Get-HelperValue $inspect 'key') -eq 'yes')
    $haveIdentity = ((Get-HelperValue $inspect 'identity') -eq 'yes')
    if ($haveKey -and $haveIdentity) {
        $results.Add((New-PrereqResult -Id 'ssh-setup' -Configuration $name -Status 'OK' `
                    -Detail "'$distribution' holds a key for this configuration and the identity of the Linux host."))
    }
    else {
        $missing = @()
        if (-not $haveKey) { $missing += "'$distribution' has no key for this configuration." }
        if (-not $haveIdentity) { $missing += "The Linux host's identity has not been accepted yet." }
        $results.Add((New-PrereqResult -Id 'ssh-setup' -Configuration $name -Status 'ActionNeeded' -Detail $missing -Fix $sshFix))
    }

    # --- Sign-in ------------------------------------------------------------------------
    # When the host does not answer, the helper reports the sign-in as skipped, so that
    # one cause is not reported twice.
    $login = Get-HelperValue $inspect 'login' 'skipped'
    $sensitive = @([string]$Configuration.RemoteHost, [string]$Configuration.RemoteUser, [string]$Configuration.RemotePath)
    if ($login -eq 'ok') {
        $detail = @("The key signs in as $($Configuration.RemoteUser), and the Linux host lets it do one thing: write into the folder prepared for this configuration ($($Configuration.RemotePath)).")
        if ((Get-HelperValue $inspect 'hostsetup' 'unknown') -eq 'old') {
            $detail += 'The commands that were run on the Linux host are an earlier form of them. Pushes work; but one that is cut off can keep the next one out for a quarter of an hour.'
            $results.Add((New-PrereqResult -Id 'ssh-login' -Configuration $name -Status 'Warning' -Detail $detail `
                        -Fix "$sshFix   It shows the current commands for the Linux host." -Sensitive $sensitive))
        }
        else {
            $results.Add((New-PrereqResult -Id 'ssh-login' -Configuration $name -Status 'OK' -Detail $detail -Sensitive $sensitive))
        }
    }
    elseif ($login -eq 'skipped') {
        $results.Add((New-PrereqResult -Id 'ssh-login' -Configuration $name -Status 'Skipped' -Detail 'Needs the items above.'))
    }
    else {
        $said = @(Get-HelperValueList $inspect 'detail')
        $detail = @(Get-LoginProblem -State $login -Configuration $Configuration -Detail $said)
        $fix = "$sshFix   It shows the commands to run on the Linux host, then tests again."
        if ($login -eq 'hostkey') { $fix = "If the host was reinstalled:  pinned-sync ssh $name" }
        $results.Add((New-PrereqResult -Id 'ssh-login' -Configuration $name -Status 'ActionNeeded' -Detail $detail -Fix $fix -Sensitive ($sensitive + $said)))
    }

    return $results.ToArray()
}
