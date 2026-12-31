function Add-PinnedSyncConfiguration {
    <#
    .SYNOPSIS
    Adds a configuration by asking questions: what to copy, and where the copy goes.

    .DESCRIPTION
    Interactive. You choose one of the folders OneDrive syncs on this computer, and either
    all of it or one folder inside it; then the Linux host, your account there and the
    folder for the copy. Nothing is saved until you confirm the summary. Afterwards it
    offers to set up SSH inside WSL (see Initialize-PinnedSyncSsh).

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .PARAMETER SkipSsh
    Do not offer to set up SSH afterwards.

    .OUTPUTS
    The configuration that was saved.

    .EXAMPLE
    Add-PinnedSyncConfiguration
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string] $ConfigPath,
        [switch] $SkipSsh
    )

    $file = Get-ValidConfigFile -ConfigPath $ConfigPath
    $existing = @($file.Configurations)

    Write-UserLine 'Add a configuration'
    Write-UserLine 'A configuration says which OneDrive-synced folder to copy, and where on a Linux host the'
    Write-UserLine 'copy goes. Nothing is saved until you confirm at the end.'

    $configuration = Read-ConfigurationAnswer -Existing $null -Other $existing

    Write-UserLine ''
    Write-UserLine 'This is the configuration:'
    Show-ConfigurationSummary -Configuration $configuration
    Write-UserLine ''
    if (-not (Read-UserConfirm -Prompt 'Save it?' -Default $true)) {
        throw (New-CancelException -Reason 'Nothing was saved.')
    }

    Save-PinnedSyncConfigFile -Path $file.Path -Configuration ($existing + @($configuration))
    Write-UserLine "Saved '$($configuration.Name)'."

    if (-not $SkipSsh) {
        Write-UserLine ''
        if (Read-UserConfirm -Prompt 'Set up SSH for it now?' -Default $true) {
            Initialize-PinnedSyncSsh -Name $configuration.Name -ConfigPath $file.Path | Out-Null
        }
        else {
            Write-UserLine "When you are ready, run:  pinned-sync ssh $($configuration.Name)"
        }
    }

    return (Find-Configuration -File (Get-ValidConfigFile -ConfigPath $file.Path) -Name $configuration.Name)
}
