function Get-OneDriveSyncedLibrary {
    <#
    .SYNOPSIS
    Lists the folders the OneDrive client syncs for the current Windows user.

    .DESCRIPTION
    Reads what the OneDrive client records about its synced locations: your own OneDrive,
    and any SharePoint or Teams libraries you chose to sync. Nothing is changed and no
    network request is made. On a computer without OneDrive the result is empty.

    .OUTPUTS
    Objects with MountPoint (the local folder), LibraryType and Url.

    .EXAMPLE
    Get-OneDriveSyncedLibrary | Select-Object MountPoint, LibraryType
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $seen = @{}
    foreach ($entry in @(Get-OneDriveSyncEngineEntry)) {
        $mountPoint = ([string]$entry.MountPoint).TrimEnd('\', '/')
        if ($mountPoint -eq '') { continue }

        $key = $mountPoint.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true

        [pscustomobject]@{
            MountPoint  = $mountPoint
            LibraryType = [string]$entry.LibraryType
            Url         = [string]$entry.UrlNamespace
        }
    }
}
