function Edit-PinnedSyncConfiguration {
    <#
    .SYNOPSIS
    Changes a configuration by asking the same questions again, with the current answers
    offered.

    .DESCRIPTION
    Interactive. Press Enter at a question to keep what is there. The name cannot be
    changed. Nothing is saved until you confirm the summary.

    If the Linux host, the account or the folder for the copy changes, the key on the
    Linux host no longer fits, so it offers to set up SSH again.

    .PARAMETER Name
    The configuration to change.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .OUTPUTS
    The configuration as it was saved.

    .EXAMPLE
    Edit-PinnedSyncConfiguration -Name team
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Name,
        [string] $ConfigPath
    )

    $file = Get-ValidConfigFile -ConfigPath $ConfigPath
    $current = Find-Configuration -File $file -Name $Name
    $others = @($file.Configurations | Where-Object { [string]$_.Name -ne [string]$current.Name })

    Write-UserLine "Change the configuration '$($current.Name)'"
    Write-UserLine 'Press Enter at a question to keep what is there. Nothing is saved until you confirm.'

    $changed = Read-ConfigurationAnswer -Existing $current -Other $others

    Write-UserLine ''
    Write-UserLine 'This is the configuration now:'
    Show-ConfigurationSummary -Configuration $changed
    Write-UserLine ''
    if (-not (Read-UserConfirm -Prompt 'Save it?' -Default $true)) {
        throw (New-CancelException -Reason 'Nothing was saved.')
    }

    $all = @(
        foreach ($item in @($file.Configurations)) {
            if ([string]$item.Name -eq [string]$current.Name) { $changed } else { $item }
        }
    )
    Save-PinnedSyncConfigFile -Path $file.Path -Configuration $all
    Write-UserLine "Saved '$($changed.Name)'."

    $destinationChanged = ([string]$changed.RemoteHost -ne [string]$current.RemoteHost) -or
        ([int]$changed.RemotePort -ne [int]$current.RemotePort) -or
        ([string]$changed.RemoteUser -cne [string]$current.RemoteUser) -or
        ([string]$changed.RemotePath -cne [string]$current.RemotePath)
    if ($destinationChanged -and [string]$current.WslDistribution -ne '') {
        Write-UserLine ''
        Write-UserLine 'The destination changed, so the key on the Linux host no longer fits it.'
        if (Read-UserConfirm -Prompt 'Set up SSH for the new destination now?' -Default $true) {
            Initialize-PinnedSyncSsh -Name $changed.Name -ConfigPath $file.Path | Out-Null
        }
        else {
            Write-UserLine "When you are ready, run:  pinned-sync ssh $($changed.Name)"
        }
    }

    return (Find-Configuration -File (Get-ValidConfigFile -ConfigPath $file.Path) -Name $changed.Name)
}
