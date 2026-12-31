function Get-CloudFileState {
    <#
    .SYNOPSIS
    Translates a Windows file-attribute value into the file's OneDrive availability.

    .DESCRIPTION
    OneDrive Files On-Demand records how a file is stored in its attributes:

      Pinned         "Always keep on this device", and the content is on disk.
      PinnedPending  "Always keep on this device", but the download has not finished.
      NotPinned      The content is on disk, but Windows may remove it to free up space.
      OnlineOnly     Only a placeholder is on disk; the content is in the cloud.

    Only Pinned is safe to copy from without touching the network.

    .PARAMETER Attributes
    The raw attribute value, for example [int](Get-Item $path).Attributes.

    .EXAMPLE
    Get-CloudFileState -Attributes ([int](Get-Item .\report.docx).Attributes)
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [int] $Attributes
    )

    process {
        $flag = $script:CloudAttribute
        $placeholderMask = $flag.RecallOnDataAccess -bor $flag.RecallOnOpen -bor $flag.Offline
        $isPinned = ($Attributes -band $flag.Pinned) -ne 0
        $isPlaceholder = ($Attributes -band $placeholderMask) -ne 0

        if ($isPinned -and -not $isPlaceholder) { return 'Pinned' }
        if ($isPinned) { return 'PinnedPending' }
        if ($isPlaceholder) { return 'OnlineOnly' }
        return 'NotPinned'
    }
}
