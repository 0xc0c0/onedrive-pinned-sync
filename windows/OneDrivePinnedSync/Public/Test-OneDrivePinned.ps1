function Test-OneDrivePinned {
    <#
    .SYNOPSIS
    Checks that every file under a OneDrive-synced folder is kept on this device.

    .DESCRIPTION
    Passes only when every file is set to "Always keep on this device" and its content has
    finished downloading. It fails closed: an unreadable folder or an empty folder is a
    failure, because a copy made from either would be missing files.

    The check reads directory listings only. It never opens a file, so it never causes a
    download, and it never changes anything.

    .PARAMETER Path
    The folder to check.

    .PARAMETER Exclude
    Names to skip, such as '~$*'. A pattern is matched case-sensitively against each single
    name in a path; * and ? are the only wildcards. Use the same list for the push so that
    both skip the same items.

    .PARAMETER MaxOffenders
    How many failing items to list in the result.

    .PARAMETER IncludeFiles
    Also return, in the Files property, every file that is kept on this device: its path
    below the folder, its size and the time it was last changed, as the directory listing
    gives them. The push copies exactly these files.

    .OUTPUTS
    An object whose Passed property is the verdict, with counts, reasons and the first
    failing items.

    .EXAMPLE
    Test-OneDrivePinned -Path 'C:\Users\you\Contoso\Team Site - Documents' -Exclude '~$*', '*.tmp'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Path,

        [AllowEmptyCollection()]
        [string[]] $Exclude = @(),

        [ValidateRange(0, 100000)]
        [int] $MaxOffenders = 20,

        [switch] $IncludeFiles
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw "Folder not found: $Path"
    }
    $patternProblems = @(Get-ExcludePatternProblem -Pattern $Exclude)
    if ($patternProblems.Count -gt 0) {
        throw ($patternProblems -join ' ')
    }

    $count = @{ Pinned = 0; PinnedPending = 0; NotPinned = 0; OnlineOnly = 0 }
    $unreadable = 0
    $excluded = 0
    $links = 0
    $directories = 0
    $rootPinned = $false
    $offenders = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $files = New-Object -TypeName 'System.Collections.Generic.List[object]'

    foreach ($entry in Get-CloudFileEntry -Path $Path) {
        $kind = [string]$entry.Kind

        if ($kind -eq 'Root') {
            $rootPinned = ($entry.Attributes -band $script:CloudAttribute.Pinned) -ne 0
            continue
        }
        if (Test-ExcludedPath -RelativePath $entry.RelativePath -Pattern $Exclude) {
            if ($kind -eq 'File') { $excluded++ }
            continue
        }
        if ($kind -eq 'Error') {
            $unreadable++
            if ($offenders.Count -lt $MaxOffenders) {
                $offenders.Add([pscustomobject]@{
                        RelativePath = $entry.RelativePath
                        State        = 'Unreadable'
                        Detail       = [string]$entry.Message
                    })
            }
            continue
        }
        if ($kind -eq 'Link') { $links++; continue }
        if ($kind -eq 'Directory') { $directories++; continue }

        $state = Get-CloudFileState -Attributes $entry.Attributes
        $count[$state]++
        if ($IncludeFiles -and $state -eq 'Pinned') {
            $files.Add([pscustomobject]@{
                    RelativePath   = [string]$entry.RelativePath
                    Length         = [long](Get-PropertyValue $entry 'Length' 0)
                    LastWriteTicks = [long](Get-PropertyValue $entry 'LastWriteTicks' 0)
                })
        }
        if ($state -ne 'Pinned' -and $offenders.Count -lt $MaxOffenders) {
            $offenders.Add([pscustomobject]@{
                    RelativePath = $entry.RelativePath
                    State        = $state
                    Detail       = ''
                })
        }
    }

    $fileCount = $count.Pinned + $count.PinnedPending + $count.NotPinned + $count.OnlineOnly

    $reasons = New-Object -TypeName 'System.Collections.Generic.List[string]'
    if ($unreadable -gt 0) {
        $reasons.Add("$unreadable folder(s) could not be read, so their contents are unknown.")
    }
    if ($count.OnlineOnly -gt 0) {
        $reasons.Add("$($count.OnlineOnly) file(s) are online-only.")
    }
    if ($count.PinnedPending -gt 0) {
        $reasons.Add("$($count.PinnedPending) file(s) are set to stay on this device but have not finished downloading.")
    }
    if ($count.NotPinned -gt 0) {
        $reasons.Add("$($count.NotPinned) file(s) are on this device but not set to always stay on it.")
    }
    if ($fileCount -eq 0 -and $unreadable -eq 0) {
        $reasons.Add('The folder contains no files to push.')
    }

    $warnings = New-Object -TypeName 'System.Collections.Generic.List[string]'
    if (-not $rootPinned) {
        $warnings.Add('The folder itself is not set to "Always keep on this device", so files added later may arrive as online-only.')
    }
    if ($links -gt 0) {
        $warnings.Add("$links link(s) were skipped. Links are not followed and are not pushed.")
    }

    return [pscustomobject][ordered]@{
        Path           = (Resolve-Path -LiteralPath $Path).ProviderPath
        Passed         = ($reasons.Count -eq 0)
        FileCount      = $fileCount
        Pinned         = $count.Pinned
        PinnedPending  = $count.PinnedPending
        NotPinned      = $count.NotPinned
        OnlineOnly     = $count.OnlineOnly
        Unreadable     = $unreadable
        Excluded       = $excluded
        LinksSkipped   = $links
        DirectoryCount = $directories
        RootPinned     = $rootPinned
        Reasons        = $reasons.ToArray()
        Warnings       = $warnings.ToArray()
        Offenders      = $offenders.ToArray()
        Files          = $files.ToArray()
    }
}
