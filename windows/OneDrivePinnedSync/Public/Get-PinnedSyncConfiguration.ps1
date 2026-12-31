function Get-PinnedSyncConfiguration {
    <#
    .SYNOPSIS
    Lists the configurations: which folders are copied, and where to.

    .DESCRIPTION
    Reads the settings file and changes nothing. Configurations are added, changed and
    removed with Add-PinnedSyncConfiguration, Edit-PinnedSyncConfiguration and
    Remove-PinnedSyncConfiguration (or the pinned-sync command), never by editing the file.

    .PARAMETER Name
    Only the configuration with this name.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .OUTPUTS
    One object per configuration: Name, Source, Library, RemoteHost, RemotePort,
    RemoteUser, RemotePath, WslDistribution and Exclude.

    .EXAMPLE
    Get-PinnedSyncConfiguration | Format-Table Name, Source, RemoteHost, RemotePath
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Position = 0)] [string] $Name,
        [string] $ConfigPath
    )

    $file = Get-ValidConfigFile -ConfigPath $ConfigPath
    if ($Name) { return (Find-Configuration -File $file -Name $Name) }
    return @($file.Configurations)
}
