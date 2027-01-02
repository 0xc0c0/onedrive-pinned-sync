function Remove-PinnedSyncConfiguration {
    <#
    .SYNOPSIS
    Removes a configuration, after asking.

    .DESCRIPTION
    Interactive. Removes the configuration from the settings file, with this computer's
    record of what it pushed, and, if you agree, its SSH key inside WSL. Nothing on the
    Linux host is touched: the copy that is already there stays, and the last lines say
    how to remove the key from the host yourself.

    .PARAMETER Name
    The configuration to remove.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .OUTPUTS
    $true when the configuration was removed.

    .EXAMPLE
    Remove-PinnedSyncConfiguration -Name team
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Asks the person itself, in words that say what is kept and what is not.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Name,
        [string] $ConfigPath
    )

    $file = Get-ValidConfigFile -ConfigPath $ConfigPath
    $configuration = Find-Configuration -File $file -Name $Name

    Write-UserLine 'Remove this configuration?'
    Show-ConfigurationSummary -Configuration $configuration
    Write-UserLine ''
    Write-UserLine 'Files already copied to the Linux host are left as they are.'
    if (-not (Read-UserConfirm -Prompt 'Remove it?' -Default $false)) {
        throw (New-CancelException -Reason 'Nothing was removed.')
    }

    $remaining = @($file.Configurations | Where-Object { [string]$_.Name -ne [string]$configuration.Name })
    Save-PinnedSyncConfigFile -Path $file.Path -Configuration $remaining
    # With it goes what this computer remembered about its pushes.
    Remove-PushState -StateRoot (Get-PinnedSyncStateRoot -ConfigPath $file.Path) -Name ([string]$configuration.Name)
    Write-UserLine "Removed '$($configuration.Name)'."
    if ($remaining.Count -eq 0 -and (Get-PinnedSyncSchedule -ConfigPath $file.Path).Scheduled) {
        Write-UserLine 'Pushes are still scheduled, and there is no configuration left to push. To remove the schedule:  pinned-sync schedule -Off'
    }

    # The key inside WSL is of no use without the configuration, but deleting it is asked about.
    $distribution = [string]$configuration.WslDistribution
    $registered = @()
    if ($distribution -ne '' -and (Test-IsWindowsHost) -and (Test-WslCommandAvailable)) {
        $registered = @(Get-WslDistribution | Where-Object { [string]$_.Name -eq $distribution })
    }
    if ($registered.Count -gt 0) {
        Write-UserLine ''
        if (Read-UserConfirm -Prompt "Also delete its SSH key inside the Linux distribution '$distribution'?" -Default $true) {
            $removal = Invoke-WslHelper -Distribution $distribution -Verb 'remove' -Argument @([string]$configuration.Name) -TimeoutSeconds 60
            if ($removal.TimedOut -or $removal.ExitCode -ne 0) {
                Write-UserLine (Get-HelperFailure $removal)
            }
            elseif ((Get-HelperValue $removal 'removed') -eq 'yes') {
                Write-UserLine 'The key was deleted.'
            }
            else {
                Write-UserLine 'There was no key to delete.'
            }
            # With it goes the VPN profile, which is kept there for root.
            if ([string](Get-PropertyValue $configuration 'VpnAddress' '') -ne '') {
                $profileRemoval = Invoke-WslHelper -Distribution $distribution -AsRoot -Verb 'vpn-remove' -Argument @([string]$configuration.Name) -TimeoutSeconds 60
                if ($profileRemoval.TimedOut -or $profileRemoval.ExitCode -ne 0) { Write-UserLine (Get-HelperFailure $profileRemoval) }
                else { Write-UserLine 'Its VPN profile was deleted.' }
            }
        }
    }

    if ($distribution -ne '') {
        Write-UserLine ''
        Write-UserLine "On the Linux host, as '$($configuration.RemoteUser)', you can now delete the line in ~/.ssh/authorized_keys"
        Write-UserLine "that ends with  onedrive-pinned-sync:$($configuration.Name)  and, if you no longer want the copy,"
        Write-UserLine "the folder $($configuration.RemotePath)."
    }
    return $true
}
