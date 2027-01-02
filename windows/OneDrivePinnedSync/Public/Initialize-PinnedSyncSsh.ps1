function Initialize-PinnedSyncSsh {
    <#
    .SYNOPSIS
    Sets up, repairs or tests SSH for one configuration, inside WSL.

    .DESCRIPTION
    Interactive. For the named configuration it:

      1. chooses the Linux distribution in WSL that will run the push;
      2. makes an SSH key for this configuration inside that distribution, if there is
         none yet. The key has no passphrase, because the push runs unattended;
      3. fetches the Linux host's identity and has you confirm it, unless there is already
         good reason to trust it;
      4. shows the commands to run once on the Linux host. They add the key with a
         restriction: it can write into the destination folder and do nothing else. Then
         it tests the sign-in. If the commands were run there in an earlier form, it
         shows the current ones, to be run again.

    Everything is kept in one folder inside the Linux distribution,
    ~/.config/onedrive-pinned-sync/<name>. Your own ~/.ssh/config and keys are not used
    and not changed. It is safe to run again at any time.

    .PARAMETER Name
    The configuration.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .OUTPUTS
    $true when the sign-in works and is limited to the destination folder.

    .EXAMPLE
    Initialize-PinnedSyncSsh -Name team
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Name,
        [string] $ConfigPath
    )

    $file = Get-ValidConfigFile -ConfigPath $ConfigPath
    $configuration = Find-Configuration -File $file -Name $Name
    $configurationName = [string]$configuration.Name
    $later = "To carry on later, run:  pinned-sync ssh $configurationName"

    Write-UserLine ''
    Write-UserLine "SSH setup for '$configurationName'  ($(Get-DestinationText $configuration))"

    # --- 1. The Linux distribution ------------------------------------------------------
    Write-UserLine ''
    Write-UserLine 'Step 1 of 4: the Linux distribution in WSL'
    $distribution = Select-WslDistribution -Configuration $configuration
    if ($distribution -eq '') { return $false }

    $tools = Get-WslToolStatus -Distribution $distribution
    if (-not $tools.Answered) {
        if ($tools.TimedOut) {
            Write-UserLine "'$distribution' did not answer in time."
        }
        else {
            Write-UserLine "'$distribution' could not run a command:"
            foreach ($line in @($tools.Output | Select-Object -First 3)) { Write-UserLine "  $line" }
        }
        Write-UserLine 'In a terminal run:  wsl --shutdown'
        Write-UserLine $later
        return $false
    }
    if (@($tools.Missing).Count -gt 0) {
        Write-UserLine "Missing inside '$distribution': $(@($tools.Missing) -join ', ')."
        $installed = $false
        if ([string](Get-PropertyValue $tools 'Manager' '') -eq 'apt-get') {
            # This tool can install them itself: from Windows it can be root in there.
            $repair = New-Repair -Kind 'Packages' -Distribution $distribution -Package (Get-WslPackageName -Tool $tools.Missing)
            Write-UserLine "This tool can install them: it runs apt-get as root inside '$distribution'."
            if (Read-UserConfirm -Prompt 'Install them now?' -Default $true) {
                if (Invoke-Repair -Repair $repair) {
                    $tools = Get-WslToolStatus -Distribution $distribution
                    $installed = ($tools.Answered -and @($tools.Missing).Count -eq 0)
                }
            }
        }
        if (-not $installed) {
            Write-UserLine "Start '$distribution' and run:  sudo apt-get update && sudo apt-get install -y rsync openssh-client"
            Write-UserLine '(That is for Debian and Ubuntu; other distributions have their own package manager.)'
            Write-UserLine $later
            return $false
        }
    }

    # The key lives in this distribution, so the choice is recorded before the key is made.
    if ([string]$configuration.WslDistribution -cne $distribution) {
        $configuration.WslDistribution = $distribution
        Save-PinnedSyncConfigFile -Path $file.Path -Configuration $file.Configurations
    }

    # --- 2. The key ---------------------------------------------------------------------
    Write-UserLine ''
    Write-UserLine 'Step 2 of 4: a key for this configuration'
    $key = Invoke-WslHelper -Distribution $distribution -Verb 'key' -Argument @($configurationName) -TimeoutSeconds 60
    $publicKey = Get-HelperValue $key 'public'
    if ($key.TimedOut -or $key.ExitCode -ne 0 -or $publicKey -eq '') {
        Write-UserLine (Get-HelperFailure $key)
        Write-UserLine $later
        return $false
    }
    $fingerprint = Get-HelperValue $key 'fingerprint'
    $isNewKey = ((Get-HelperValue $key 'created') -eq 'yes')
    if ($isNewKey) {
        Write-UserLine "Made a new key inside '$distribution' ($fingerprint)."
        Write-UserLine 'It has no passphrase, because the push has to run unattended. In exchange, the Linux'
        Write-UserLine 'host will be told to let it write into one folder and do nothing else.'
    }
    else {
        Write-UserLine "Using the key made earlier ($fingerprint)."
    }

    # --- 3. The Linux host's identity -----------------------------------------------------
    Write-UserLine ''
    Write-UserLine "Step 3 of 4: the Linux host's identity"
    if (-not (Confirm-RemoteIdentity -Distribution $distribution -Configuration $configuration)) {
        return $false
    }

    # --- 4. Let the key in, and test ------------------------------------------------------
    Write-UserLine ''
    Write-UserLine 'Step 4 of 4: the key on the Linux host'
    # A key made a moment ago cannot be on the Linux host yet, so it is not tried: an SSH
    # server keeps count of refused sign-ins, and turns a computer away for a while after
    # several of them.
    $login = $null
    if (-not $isNewKey) {
        $login = Test-RemoteLogin -Distribution $distribution -Configuration $configuration
    }
    $shown = $false
    $refused = 0
    for ($round = 0; $round -lt 20; $round++) {
        if ($null -ne $login) {
            $renew = ($login.State -eq 'ok' -and [string](Get-PropertyValue $login 'HostSetup' '') -eq 'old')
            if ($login.State -eq 'ok' -and -not $renew) { break }
            if ($renew) {
                Write-UserLine 'The sign-in works. The commands for the Linux host have changed since they were run there.'
                Write-UserLine 'With the current ones, a push takes over at once from a push that was cut off; with the'
                Write-UserLine 'earlier ones, the host turns it away until it has given up on the other. Run them again:'
            }
            else {
                foreach ($line in @(Get-LoginProblem -State $login.State -Configuration $configuration -Detail $login.Detail)) {
                    Write-UserLine $line
                }
            }
            if ($login.State -eq 'hostkey') {
                Write-UserLine $later
                return $false
            }
            if ($login.State -eq 'denied') {
                $refused++
                if ($refused -ge 3) {
                    Write-UserLine 'That is three refusals. Stopping here, because an SSH server turns a computer away for a'
                    Write-UserLine 'while after a few more.'
                    Write-UserLine "When the commands have run on the Linux host, signed in as '$($configuration.RemoteUser)', run:  pinned-sync ssh $configurationName"
                    return $false
                }
            }
        }

        if (-not $shown) {
            Show-RemoteSetupScript -Configuration $configuration -PublicKey $publicKey
            $shown = $true
        }

        Write-UserLine ''
        $answer = Read-ConsoleLine -Prompt 'Press Enter when they have run on the Linux host (s shows them again, q stops)'
        if ($null -eq $answer -or $answer.Trim() -eq 'q') {
            Write-UserLine $later
            return $false
        }
        if ($answer.Trim() -eq 's') {
            $shown = $false
            $login = $null
            continue
        }
        Write-UserLine 'Testing the sign-in...'
        $login = Test-RemoteLogin -Distribution $distribution -Configuration $configuration
    }

    if ($null -eq $login -or $login.State -ne 'ok' -or [string](Get-PropertyValue $login 'HostSetup' '') -eq 'old') {
        Write-UserLine $later
        return $false
    }

    Write-UserLine ''
    Write-UserLine "SSH is ready. From '$distribution', this computer can write into $(Get-DestinationText $configuration)"
    Write-UserLine 'and the Linux host lets that key do nothing else.'
    return $true
}
