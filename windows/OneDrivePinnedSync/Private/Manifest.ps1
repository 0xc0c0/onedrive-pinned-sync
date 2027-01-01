# The manifest: the list of every file that is supposed to be in the copy, with the SHA-256
# of its content. It is made on Windows, by reading each file once, before anything is
# copied. It then decides what the push does:
#
#   - exactly the files in it are copied, and no others;
#   - a file is deleted from the copy only if an earlier manifest listed it and this one
#     does not: the tool never deletes what it did not put there;
#   - it is sent along, so that the copy can be checked against it on the Linux host
#     without this computer (linux/pinned-sync-verify), file by file and by content.
#
# On the Linux host the manifest is a plain "sha256sum" list. On this computer the last
# one is kept with each file's size and time, to see what has changed since.

function New-Sha256 {
    # The Windows implementation, which is also allowed where FIPS mode is enforced.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory object; changes nothing.')]
    [CmdletBinding()]
    [OutputType([System.Security.Cryptography.HashAlgorithm])]
    param()

    if ($PSVersionTable.PSVersion.Major -ge 6) {
        return [System.Security.Cryptography.SHA256]::Create()
    }
    return (New-Object -TypeName System.Security.Cryptography.SHA256CryptoServiceProvider)
}

function Get-OrdinalOrder {
    # Texts in the order of their characters' numbers: the same on every computer,
    # whatever its language. Capitals come before small letters, as in "ls" on Linux.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Text
    )

    $copy = [string[]]@($Text | Where-Object { $null -ne $_ })
    # The types are spelled out: left to choose, PowerShell may sort a copy.
    [System.Array]::Sort([System.Array]$copy, [System.Collections.IComparer][System.StringComparer]::Ordinal)
    return $copy
}

function ConvertTo-HexText {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [byte[]] $Bytes
    )

    return [System.BitConverter]::ToString($Bytes).Replace('-', '').ToLowerInvariant()
}

function Get-TextSha256 {
    # The SHA-256 of a text as it is written to a file: UTF-8, no byte order mark.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text
    )

    $algorithm = New-Sha256
    try {
        $bytes = (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false).GetBytes($Text)
        return (ConvertTo-HexText -Bytes $algorithm.ComputeHash($bytes))
    }
    finally {
        $algorithm.Dispose()
    }
}

function Get-FileSha256 {
    # Reads one file from start to end. Returns its SHA-256 and how many bytes were read.
    # Other programs may keep the file open meanwhile; whether it changed is checked by
    # the caller, from its size and time before and after.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $LiteralPath,
        # One that is already there, to save making one for every file.
        [AllowNull()] [System.Security.Cryptography.HashAlgorithm] $Algorithm = $null
    )

    $own = ($null -eq $Algorithm)
    if ($own) { $Algorithm = New-Sha256 }
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $stream = $null
    try {
        $stream = [System.IO.FileStream]::new($LiteralPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share, 1048576, [System.IO.FileOptions]::SequentialScan)
        $hash = ConvertTo-HexText -Bytes $Algorithm.ComputeHash($stream)
        return [pscustomobject]@{
            Hash   = $hash
            Length = [long]$stream.Position
        }
    }
    finally {
        if ($null -ne $stream) { $stream.Dispose() }
        if ($own) { $Algorithm.Dispose() }
    }
}

function New-PushManifest {
    # Reads every file the check has cleared and records what it holds.
    #
    # Returns Entries (Path, Size, Ticks, Hash; in path order), FileCount, ByteCount and
    # Problems: one sentence for each file that could not be recorded. A manifest with
    # problems must not be pushed. InFlux is how many of the problems were files that
    # changed or went away while they were read, which another try may not meet again.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds a list in memory; it only reads.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Source,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $File,
        # Called now and then with the number of files read so far and the total.
        [AllowNull()] [scriptblock] $OnProgress = $null
    )

    $entries = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $keys = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $problems = New-Object -TypeName 'System.Collections.Generic.List[string]'
    # Ordinal: two names that differ only in capitals are two files on the Linux host.
    $seen = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    $bytes = [long]0
    $done = 0
    $inFlux = 0
    $all = @($File | Where-Object { $null -ne $_ })
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $own = $script:RemoteStateFolder
    $algorithm = New-Sha256
    # On Windows, in the form that is not limited to 260 characters. That form is taken
    # literally, so what is added to it has to use \ there, as the listing does.
    $root = ConvertTo-ExtendedLengthPath -Path $Source
    $separator = [System.IO.Path]::DirectorySeparatorChar
    $otherSeparator = [System.IO.Path]::AltDirectorySeparatorChar

    try {
        foreach ($item in $all) {
            $relative = [string]$item.RelativePath
            # Paths in a manifest use /, whatever the computer that made it uses.
            $path = $relative.Replace('\', '/').Trim('/')
            $done++
            if ($null -ne $OnProgress -and $clock.Elapsed.TotalSeconds -ge $script:ProgressEverySeconds) {
                $null = & $OnProgress $done $all.Count
                $clock.Restart()
            }

            if ($path -eq '' -or $path -match '[\x00-\x1F\x7F]') {
                $problems.Add("A file has a name with a control character in it, which cannot be recorded: $($path -replace '[\x00-\x1F\x7F]', '?')")
                continue
            }
            if ($path -match '[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]') {
                $problems.Add("A file has a name that is not valid Unicode, which cannot be recorded: $($path -replace '[\uD800-\uDFFF]', '?')")
                continue
            }
            if ($path -ceq $own -or $path.StartsWith($own + '/', [System.StringComparison]::Ordinal)) {
                $problems.Add("The source has a folder called $own at its top, which is the name this tool uses for its own folder in the copy: $path")
                continue
            }
            if (-not $seen.Add($path)) {
                $problems.Add("The same path was listed twice: $path")
                continue
            }

            $full = [System.IO.Path]::Combine($root, $relative.Replace($otherSeparator, $separator))
            $size = [long]$item.Length
            $ticks = [long]$item.LastWriteTicks
            try {
                $read = Get-FileSha256 -LiteralPath $full -Algorithm $algorithm
                $after = [System.IO.FileInfo]::new($full)
                if (-not $after.Exists) {
                    $problems.Add("A file disappeared while it was being read: $path")
                    $inFlux++
                    continue
                }
                if ([long]$read.Length -ne $size -or [long]$after.Length -ne $size -or [long]$after.LastWriteTimeUtc.Ticks -ne $ticks) {
                    $problems.Add("A file changed while it was being read: $path")
                    $inFlux++
                    continue
                }
            }
            catch {
                $cause = $_.Exception
                while ($null -ne $cause.InnerException) { $cause = $cause.InnerException }
                if ($cause -is [System.IO.FileNotFoundException] -or $cause -is [System.IO.DirectoryNotFoundException]) {
                    $problems.Add("A file disappeared before it could be read: $path")
                    $inFlux++
                }
                else {
                    $problems.Add("A file could not be read: $path ($(ConvertFrom-ExtendedLengthPath -Text ([string]$cause.Message)))")
                }
                continue
            }

            $bytes += $size
            $keys.Add($path)
            $entries.Add([pscustomobject]@{
                    Path  = $path
                    Size  = $size
                    Ticks = $ticks
                    Hash  = [string]$read.Hash
                })
        }
    }
    finally {
        $algorithm.Dispose()
    }

    # In the order of the paths, character by character, whatever the computer's language.
    # The types are spelled out: left to choose, PowerShell sorts a copy of the entries.
    $sortedKeys = $keys.ToArray()
    $sorted = $entries.ToArray()
    [System.Array]::Sort([System.Array]$sortedKeys, [System.Array]$sorted, [System.Collections.IComparer][System.StringComparer]::Ordinal)

    return [pscustomobject]@{
        Entries   = $sorted
        FileCount = $sorted.Count
        ByteCount = $bytes
        Problems  = $problems.ToArray()
        InFlux    = $inFlux
    }
}

function ConvertTo-ManifestText {
    # The manifest as the Linux host gets it: one "sha256sum" line for each file, which
    # "sha256sum -c" can check as it is.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Entry
    )

    $text = New-Object -TypeName System.Text.StringBuilder
    foreach ($item in @($Entry)) {
        if ($null -eq $item) { continue }
        [void]$text.Append([string]$item.Hash).Append('  ').Append([string]$item.Path).Append("`n")
    }
    return $text.ToString()
}

function ConvertTo-FileListText {
    # The files to copy, for rsync --files-from with --from0: each path ends with a NUL,
    # so no character in a name needs special treatment. Each starts with "./": rsync
    # takes an entry that starts with # or ; for a comment and silently leaves it out,
    # and with "./" in front no entry starts with either.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Path
    )

    $text = New-Object -TypeName System.Text.StringBuilder
    foreach ($item in @($Path)) {
        if (-not $item) { continue }
        [void]$text.Append('./').Append($item).Append([char]0)
    }
    return $text.ToString()
}

function ConvertTo-SkipRuleText {
    # The names this configuration skips, as rsync exclude rules, each ended by a NUL.
    # The patterns use only * and ? (Get-ExcludePatternProblem sees to that), which mean
    # the same to rsync when a pattern has no / in it: it is matched against each single
    # name in a path.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Pattern
    )

    $text = New-Object -TypeName System.Text.StringBuilder
    foreach ($item in @($Pattern)) {
        if (-not $item) { continue }
        [void]$text.Append('- ').Append($item).Append([char]0)
    }
    return $text.ToString()
}

function ConvertTo-RsyncPattern {
    # One path as an rsync filter pattern that matches that path and nothing else. In a
    # pattern, * ? and [ are wildcards; a backslash takes their meaning away, but only in
    # a pattern that has a wildcard in it, so backslashes are doubled only there.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    if ($Path -notmatch '[*?\[]') { return $Path }
    return ($Path -replace '([\\*?\[])', '\$1')
}

function ConvertTo-DeletionRuleText {
    # Filter rules for the pass that deletes: one rule for each file that is gone from the
    # source, and one for each folder on the way to it, so that rsync looks inside those
    # folders at the destination and removes a folder that is gone too. Everything the
    # rules do not name is left alone (the caller adds the rule that excludes the rest).
    # Each rule ends with a NUL, for --from0.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $GonePath
    )

    # Ordinal, as everywhere: "Old" and "old" are two folders on the Linux host.
    $folders = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    $files = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($path in @($GonePath)) {
        if (-not $path) { continue }
        $files.Add($path)
        $slash = $path.IndexOf('/')
        while ($slash -ge 0) {
            [void]$folders.Add($path.Substring(0, $slash))
            $slash = $path.IndexOf('/', $slash + 1)
        }
    }
    if ($files.Count -eq 0) { return '' }

    $text = New-Object -TypeName System.Text.StringBuilder
    foreach ($folder in @(Get-OrdinalOrder -Text @($folders))) {
        [void]$text.Append('+ /').Append((ConvertTo-RsyncPattern -Path $folder)).Append('/').Append([char]0)
    }
    foreach ($file in @(Get-OrdinalOrder -Text $files.ToArray())) {
        [void]$text.Append('+ /').Append((ConvertTo-RsyncPattern -Path $file)).Append([char]0)
    }
    return $text.ToString()
}

function Compare-PushManifest {
    # What a push would change, going by what this computer knows it put in the copy: the
    # record of its last complete push, and the notes of pushes that did not complete.
    #
    #   Gone             paths it put in the copy that are not in the source any more:
    #                    these are deleted from the copy
    #   GoneForGood      how many of those held content that is nowhere in the source now
    #                    (a file that was only moved or renamed is not counted)
    #   PreviousCount    how many paths it put in the copy
    #   Added, Changed, Unchanged   counts, by content, against the last complete push
    #   SameSizeChanged  paths where the copy may hold other content of the very same size.
    #                    rsync tells a changed file by its size and the time of its last
    #                    change, and takes two times within one second for the same; so
    #                    these are sent regardless of what rsync makes of them
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        # The entries of the last complete push.
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Previous,
        # The entries pushes that did not complete may have sent since. A path can be
        # there more than once, with different content.
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Attempted,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Current
    )

    $comparer = [System.StringComparer]::Ordinal
    $now = New-Object -TypeName 'System.Collections.Generic.Dictionary[string,object]' -ArgumentList $comparer
    $hashesNow = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList $comparer
    foreach ($item in @($Current)) {
        if ($null -eq $item) { continue }
        $now[[string]$item.Path] = $item
        [void]$hashesNow.Add([string]$item.Hash)
    }

    $before = New-Object -TypeName 'System.Collections.Generic.Dictionary[string,object]' -ArgumentList $comparer
    # Everything the copy may hold under a path.
    $mayHold = New-Object -TypeName 'System.Collections.Generic.Dictionary[string,System.Collections.Generic.List[object]]' -ArgumentList $comparer
    foreach ($item in @($Previous)) {
        if ($null -eq $item) { continue }
        $path = [string]$item.Path
        $before[$path] = $item
        $mayHold[$path] = New-Object -TypeName 'System.Collections.Generic.List[object]'
        $mayHold[$path].Add($item)
    }
    foreach ($item in @($Attempted)) {
        if ($null -eq $item -or -not $item.Path) { continue }
        $path = [string]$item.Path
        if (-not $mayHold.ContainsKey($path)) { $mayHold[$path] = New-Object -TypeName 'System.Collections.Generic.List[object]' }
        $mayHold[$path].Add($item)
    }

    $gone = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $goneForGood = 0
    foreach ($path in @($mayHold.Keys)) {
        if ($now.ContainsKey($path)) { continue }
        $gone.Add($path)
        $moved = $false
        foreach ($held in $mayHold[$path]) {
            if ($hashesNow.Contains([string]$held.Hash)) { $moved = $true; break }
        }
        if (-not $moved) { $goneForGood++ }
    }

    $added = 0
    $changed = 0
    $unchanged = 0
    $sameSize = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($path in @($now.Keys)) {
        $new = $now[$path]
        $old = $null
        if (-not $before.TryGetValue($path, [ref]$old)) { $added++ }
        elseif ([string]$old.Hash -ceq [string]$new.Hash) { $unchanged++ }
        else { $changed++ }

        $held = $null
        if (-not $mayHold.TryGetValue($path, [ref]$held)) { continue }
        foreach ($item in $held) {
            if ([long]$item.Size -eq [long]$new.Size -and [string]$item.Hash -cne [string]$new.Hash) {
                $sameSize.Add($path)
                break
            }
        }
    }

    return [pscustomobject]@{
        Gone            = @(Get-OrdinalOrder -Text $gone.ToArray())
        GoneForGood     = $goneForGood
        PreviousCount   = $mayHold.Count
        Added           = $added
        Changed         = $changed
        Unchanged       = $unchanged
        SameSizeChanged = @(Get-OrdinalOrder -Text $sameSize.ToArray())
    }
}

function Test-TooManyDeletion {
    # True when a push would delete so much of the copy that something is more likely to
    # be wrong with the source than to be meant: ten files or more, and more than half
    # of what is in the copy.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] [int] $GoneForGood,
        [Parameter(Mandatory = $true)] [int] $PreviousCount
    )

    return ($GoneForGood -ge 10 -and ($GoneForGood * 2) -gt $PreviousCount)
}

function ConvertFrom-RsyncName {
    # A name as rsync prints it with LC_ALL=C: every byte outside plain ASCII is written
    # as \#ooo (octal), and so is a backslash that could be taken for such a sequence.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text
    )

    if (-not $Text.Contains('\#')) { return $Text }

    $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
    $bytes = New-Object -TypeName 'System.Collections.Generic.List[byte]'
    $index = 0
    while ($index -lt $Text.Length) {
        if ($Text[$index] -eq '\' -and ($index + 4) -lt $Text.Length -and $Text[$index + 1] -eq '#' -and $Text.Substring($index + 2, 3) -match '^[0-3][0-7]{2}$') {
            $bytes.Add([System.Convert]::ToByte($Text.Substring($index + 2, 3), 8))
            $index += 5
            continue
        }
        $length = 1
        if ([char]::IsHighSurrogate($Text[$index]) -and ($index + 1) -lt $Text.Length) { $length = 2 }
        $bytes.AddRange($encoding.GetBytes($Text.Substring($index, $length)))
        $index += $length
    }
    return $encoding.GetString($bytes.ToArray())
}

function ConvertFrom-RsyncItem {
    # Lines of rsync's itemised output ("%i %n"): what rsync did, or in a dry run would
    # do, about one path each. The first eleven characters are rsync's code for it.
    #
    #   Kind    File, Folder, Deleted or Other
    #   Change  Same       rsync found nothing to do: the two sides agree
    #           New        not at the destination
    #           Content    at the destination, but to be sent again
    #           Attribute  the content agrees; the time or another attribute does not
    #
    # A line that is not in that form is left out.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Line
    )

    foreach ($text in @($Line)) {
        if ($null -eq $text -or $text.Length -lt 13 -or $text[11] -ne ' ') { continue }
        $code = $text.Substring(0, 11)
        $name = $text.Substring(12)
        if ($name.Contains('\#')) { $name = ConvertFrom-RsyncName -Text $name }
        $isFolder = $name.EndsWith('/')
        $path = $name.TrimEnd('/')
        if ($path.StartsWith('./', [System.StringComparison]::Ordinal)) { $path = $path.Substring(2) }

        if ($code.StartsWith('*deleting', [System.StringComparison]::Ordinal)) {
            [pscustomobject]@{ Kind = 'Deleted'; Change = ''; Path = $path; IsFolder = $isFolder }
            continue
        }

        $kind = 'Other'
        if ($code[1] -eq 'f') { $kind = 'File' }
        elseif ($code[1] -eq 'd') { $kind = 'Folder' }

        $rest = $code.Substring(2)
        $change = 'Attribute'
        if ($rest -eq '+++++++++') { $change = 'New' }
        elseif ($code[0] -eq '<' -or $code[0] -eq '>' -or $code[0] -eq 'c') { $change = 'Content' }
        elseif ($code[0] -eq '.' -and $rest.Trim() -eq '') { $change = 'Same' }
        [pscustomobject]@{ Kind = $kind; Change = $change; Path = $path; IsFolder = $isFolder }
    }
}
