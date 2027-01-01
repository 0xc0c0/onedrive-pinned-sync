function Test-IsLinkEntry {
    # True for symbolic links and junctions. OneDrive placeholders are reparse points too,
    # but they are not links and must be inspected like ordinary files and folders.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] [System.IO.FileSystemInfo] $Item,
        [Parameter(Mandatory = $true)] [int] $Attributes
    )

    if (($Attributes -band $script:CloudAttribute.ReparsePoint) -eq 0) { return $false }
    try {
        $linkType = [string]$Item.LinkType
    }
    catch {
        return $false
    }
    return ($linkType -in @('SymbolicLink', 'Junction', 'AppExeCLink'))
}

function Get-CloudFileEntry {
    <#
    .SYNOPSIS
    Lists every file and folder under a folder, with its raw attribute value.

    .DESCRIPTION
    Reads directory listings only. It never opens a file's contents, so it does not make
    OneDrive download anything.

    Emits one object per item with these properties:
      Kind            Root, File, Directory, Link or Error
      RelativePath    path below the starting folder ('' for the folder itself)
      Attributes      the raw Windows attribute value
      Length          size in bytes, as the directory listing gives it (files only)
      LastWriteTicks  time of the last change, in UTC ticks, from the listing (files only)
      Message         why an item could not be read (Error entries only)

    Links are reported but not followed. A folder that cannot be listed produces an Error
    entry rather than an exception, so the caller sees every problem in one pass.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    $separators = @([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $resolved = (Resolve-Path -LiteralPath $Path).ProviderPath
    # On Windows, in the form that is not limited to 260 characters: every folder below is
    # then listed through that form too, however long its path.
    $rootInfo = New-Object -TypeName System.IO.DirectoryInfo -ArgumentList (ConvertTo-ExtendedLengthPath -Path $resolved)
    $rootFull = $rootInfo.FullName.TrimEnd($separators)

    [pscustomobject]@{
        Kind           = 'Root'
        RelativePath   = ''
        Attributes     = [int]$rootInfo.Attributes
        Length         = [long]0
        LastWriteTicks = [long]0
        Message        = ''
    }

    $pending = New-Object -TypeName 'System.Collections.Generic.Stack[System.IO.DirectoryInfo]'
    $pending.Push($rootInfo)

    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        $relativeDirectory = $directory.FullName.TrimEnd($separators).Substring($rootFull.Length).TrimStart($separators)

        try {
            $children = @($directory.GetFileSystemInfos())
        }
        catch {
            # What the system said, not what PowerShell says about the call that failed.
            $cause = $_.Exception
            while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
            [pscustomobject]@{
                Kind           = 'Error'
                RelativePath   = $relativeDirectory
                Attributes     = 0
                Length         = [long]0
                LastWriteTicks = [long]0
                Message        = ConvertFrom-ExtendedLengthPath -Text ([string]$cause.Message)
            }
            continue
        }

        foreach ($child in $children) {
            $attributes = [int]$child.Attributes
            $relative = $child.FullName.Substring($rootFull.Length).TrimStart($separators)
            $isDirectory = ($attributes -band $script:CloudAttribute.Directory) -ne 0
            $length = [long]0
            $ticks = [long]0

            if (Test-IsLinkEntry -Item $child -Attributes $attributes) {
                $kind = 'Link'
            }
            elseif ($isDirectory) {
                $kind = 'Directory'
                $pending.Push([System.IO.DirectoryInfo]$child)
            }
            else {
                $kind = 'File'
                # Both come with the directory listing; the file is not opened for them.
                $length = [long]([System.IO.FileInfo]$child).Length
                $ticks = [long]$child.LastWriteTimeUtc.Ticks
            }

            [pscustomobject]@{
                Kind           = $kind
                RelativePath   = $relative
                Attributes     = $attributes
                Length         = $length
                LastWriteTicks = $ticks
                Message        = ''
            }
        }
    }
}
