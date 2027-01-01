# Windows limits a path to about 260 characters, unless the path is written in another
# form, "\\?\C:\...", which Windows takes as it is. Paths that long are common in a folder
# that OneDrive syncs: the folder is already deep, and the folders and documents of a
# library have long names.
#
# PowerShell 7 writes a long path in that form by itself. Windows PowerShell 5.1 hands it
# to Windows as it is, and Windows refuses it unless the long-path setting of the computer
# (LongPathsEnabled) is on, which on most computers it is not. So this module writes the
# paths it reads the source through in that form itself, whichever PowerShell runs it.

function ConvertTo-ExtendedLengthPath {
    # A full Windows path, in the form that is not limited in length. Anything else, and
    # every path on another system, comes back as it was given.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Path
    )

    # Where folders are not separated by \, there is no such limit and no such form.
    if ([System.IO.Path]::DirectorySeparatorChar -ne [char]'\') { return $Path }
    # Already in that form, or the name of a device.
    if ($Path -match '^\\\\[?.]\\') { return $Path }
    # Only a full path can be written that way: "C:\..." or "\\server\share\...".
    if ($Path -notmatch '^(?:[A-Za-z]:[\\/]|[\\/]{2}[^\\/?.])') { return $Path }

    # Windows takes that form literally, so "..", "/" and the like are resolved first.
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.StartsWith('\\', [System.StringComparison]::Ordinal)) {
        return '\\?\UNC\' + $full.Substring(2)
    }
    return '\\?\' + $full
}

function ConvertFrom-ExtendedLengthPath {
    # A path in that form, or a text with such paths in it (the message of an error), with
    # the paths as people write them.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text
    )

    return $Text.Replace('\\?\UNC\', '\\').Replace('\\?\', '')
}
