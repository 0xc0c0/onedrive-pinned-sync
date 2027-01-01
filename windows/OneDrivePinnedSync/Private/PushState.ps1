# What this computer remembers about its pushes, and the files it hands to rsync.
#
# For each configuration there is one folder, below the state folder:
#
#   record.txt    the list that the last complete push put at the destination, with each
#                 file's size and time. A file is deleted from the copy only if it is in
#                 here (or in attempt.txt) and no longer in the source.
#   attempt.txt   what pushes that have not completed may have put in the copy: each
#                 path, with the size and SHA-256 of what was to be sent. It is written
#                 before anything is sent and removed when the record is saved.
#   push.lock     held open while a push runs, so that two do not run at once.
#   run\          the files for the push that is running: what to copy, what to delete,
#                 and what to put in the copy's own folder. rsync reads them from inside
#                 WSL. It is made afresh for every push.
#
# None of it is settings, and none of it is secret. Without it, a push still works: it
# copies everything that differs and deletes nothing.

function Get-PinnedSyncStateRoot {
    # Where the state folder is. With a settings file of your own choosing, it is the
    # folder "state" beside that file, so that two sets of settings never share one.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()] [string] $ConfigPath = '',
        [AllowEmptyString()] [string] $StatePath = ''
    )

    if ($StatePath) {
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($StatePath)
    }
    if ($ConfigPath) {
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
        $usual = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath((Get-PinnedSyncDefaultConfigPath))
        if (-not [string]::Equals($full, $usual, [System.StringComparison]::OrdinalIgnoreCase)) {
            return (Join-Path -Path (Split-Path -Parent $full) -ChildPath 'state')
        }
    }
    # Not the roaming folder the settings are in: this belongs to one computer.
    if ($env:LOCALAPPDATA) {
        return (Join-Path -Path (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'onedrive-pinned-sync') -ChildPath 'state')
    }
    return (Join-Path -Path (Join-Path -Path (Join-Path -Path $HOME -ChildPath '.local') -ChildPath 'state') -ChildPath 'onedrive-pinned-sync')
}

function Get-PushStateFolder {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $StateRoot,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    if ((Get-NameProblem -Value $Name) -ne '') { throw "This configuration name cannot be used: $Name" }
    return (Join-Path -Path $StateRoot -ChildPath $Name)
}

function Get-DestinationIdentity {
    # One line that names where a configuration's copy goes. A record of what was pushed
    # belongs to one destination; after "pinned-sync edit" has changed the destination,
    # the old record says nothing about the new one.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $Configuration
    )

    return ('{0}@{1}:{2}:{3}' -f $Configuration.RemoteUser, ([string]$Configuration.RemoteHost).ToLowerInvariant(), $Configuration.RemotePort, $Configuration.RemotePath)
}

function Write-TextFile {
    # Writes a file as UTF-8 without a byte order mark, in one step: it is complete, or
    # what was there before still is. Line ends are written as they are given.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one of the tool''s own working files.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text
    )

    # Every step here stops the push if it fails: a file that was not written must never
    # be mistaken for one that was, with what an earlier push left in it.
    $folder = Split-Path -Parent $Path
    if ($folder) { [void][System.IO.Directory]::CreateDirectory($folder) }
    $temporary = "$Path.new"
    $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
    try {
        [System.IO.File]::WriteAllText($temporary, $Text, $encoding)
        if ([System.IO.File]::Exists($Path)) {
            # No backup copy is wanted. ($null would be handed over as an empty text.)
            [System.IO.File]::Replace($temporary, $Path, [NullString]::Value)
        }
        else {
            [System.IO.File]::Move($temporary, $Path)
        }
    }
    catch {
        Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        throw
    }
}

function Save-PushRecord {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one of the tool''s own working files.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [Parameter(Mandatory = $true)] [string] $Destination,
        [Parameter(Mandatory = $true)] [string] $Finished,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Entry
    )

    $entries = @($Entry | Where-Object { $null -ne $_ })
    $text = New-Object -TypeName System.Text.StringBuilder
    [void]$text.Append("onedrive-pinned-sync push record`t1`n")
    [void]$text.Append("destination`t$Destination`n")
    [void]$text.Append("finished`t$Finished`n")
    [void]$text.Append("files`t$($entries.Count)`n")
    [void]$text.Append("`n")
    foreach ($item in $entries) {
        [void]$text.Append([string]$item.Hash).Append("`t").Append([string][long]$item.Size).Append("`t").Append([string][long]$item.Ticks).Append("`t").Append([string]$item.Path).Append("`n")
    }
    Write-TextFile -Path $Path -Text $text.ToString()
}

function Read-PushRecord {
    # The record of the last complete push, or $null when there is none. A record that
    # cannot be made sense of is reported as Damaged, and is then as good as none.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }

    $damaged = [pscustomobject]@{ Damaged = $true; Destination = ''; Finished = ''; Entries = @() }
    $lines = $null
    try {
        $lines = [System.IO.File]::ReadAllLines($Path, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))
    }
    catch {
        return $damaged
    }
    if ($lines.Count -lt 5 -or $lines[0] -cne "onedrive-pinned-sync push record`t1") { return $damaged }

    $header = @{}
    $index = 1
    while ($index -lt $lines.Count -and $lines[$index] -ne '') {
        $parts = $lines[$index].Split([char[]]@([char]9), 2)
        if ($parts.Count -ne 2) { return $damaged }
        $header[$parts[0]] = $parts[1]
        $index++
    }
    $index++
    foreach ($name in 'destination', 'finished', 'files') {
        if (-not $header.ContainsKey($name)) { return $damaged }
    }

    $entries = New-Object -TypeName 'System.Collections.Generic.List[object]'
    for (; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -eq '') { continue }
        $parts = $lines[$index].Split([char[]]@([char]9), 4)
        $size = [long]0
        $ticks = [long]0
        if ($parts.Count -ne 4 -or $parts[0] -cnotmatch '^[0-9a-f]{64}$' -or $parts[3] -eq '' -or
            -not [long]::TryParse($parts[1], [ref]$size) -or -not [long]::TryParse($parts[2], [ref]$ticks)) {
            return $damaged
        }
        $entries.Add([pscustomobject]@{ Path = $parts[3]; Size = $size; Ticks = $ticks; Hash = $parts[0] })
    }
    if ([string]$entries.Count -ne [string]$header['files']) { return $damaged }

    return [pscustomobject]@{
        Damaged     = $false
        Destination = [string]$header['destination']
        Finished    = [string]$header['finished']
        Entries     = $entries.ToArray()
    }
}

function Save-PushAttempt {
    # Notes what pushes that have not completed may have put in the copy: each path, with
    # the size and SHA-256 of what was to be sent. A path can be there more than once.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one of the tool''s own working files.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [Parameter(Mandatory = $true)] [string] $Destination,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Entry
    )

    $text = New-Object -TypeName System.Text.StringBuilder
    [void]$text.Append("onedrive-pinned-sync push attempt`t1`n")
    [void]$text.Append("destination`t$Destination`n")
    [void]$text.Append("`n")
    $written = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($item in @($Entry)) {
        if ($null -eq $item -or -not $item.Path) { continue }
        $line = ([string]$item.Hash) + "`t" + ([string][long]$item.Size) + "`t" + ([string]$item.Path)
        if ($written.Add($line)) { [void]$text.Append($line).Append("`n") }
    }
    Write-TextFile -Path $Path -Text $text.ToString()
}

function Read-PushAttempt {
    # What pushes to this destination that did not complete may have put in the copy.
    # $null when there is no such note, or when it is about another destination. A note
    # that cannot be made sense of is reported as Damaged, with no entries.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [Parameter(Mandatory = $true)] [string] $Destination
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }

    $damaged = [pscustomobject]@{ Damaged = $true; Entries = @() }
    $lines = $null
    try {
        $lines = [System.IO.File]::ReadAllLines($Path, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))
    }
    catch {
        return $damaged
    }
    if ($lines.Count -lt 3 -or $lines[0] -cne "onedrive-pinned-sync push attempt`t1" -or
        -not $lines[1].StartsWith("destination`t", [System.StringComparison]::Ordinal) -or $lines[2] -ne '') {
        return $damaged
    }
    if ($lines[1] -cne "destination`t$Destination") { return $null }

    $entries = New-Object -TypeName 'System.Collections.Generic.List[object]'
    for ($index = 3; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -eq '') { continue }
        $parts = $lines[$index].Split([char[]]@([char]9), 3)
        $size = [long]0
        if ($parts.Count -ne 3 -or $parts[0] -cnotmatch '^[0-9a-f]{64}$' -or $parts[2] -eq '' -or -not [long]::TryParse($parts[1], [ref]$size)) {
            return $damaged
        }
        $entries.Add([pscustomobject]@{ Path = $parts[2]; Size = $size; Hash = $parts[0] })
    }
    return [pscustomobject]@{ Damaged = $false; Entries = $entries.ToArray() }
}

function ConvertTo-StatusText {
    # The record of a push that is kept in the copy's own folder: name=value lines.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [System.Collections.IDictionary] $Value
    )

    $text = New-Object -TypeName System.Text.StringBuilder
    foreach ($name in @($Value.Keys)) {
        $content = [string]$Value[$name] -replace '[\x00-\x1F\x7F]', ' '
        [void]$text.Append([string]$name).Append('=').Append($content).Append("`n")
    }
    return $text.ToString()
}

function Get-UtcStamp {
    # A point in time as it is written into records: 2027-01-01T18:03:10Z.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [System.DateTime] $Time = [System.DateTime]::UtcNow
    )

    return $Time.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Initialize-PushRunFolder {
    # Empties the folder of working files and gives it the layout rsync is pointed at.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Recreates the tool''s own folder of working files.')]
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $StateFolder
    )

    $run = Join-Path -Path $StateFolder -ChildPath 'run'
    # What the last push left must be gone before this one writes its own: a list of
    # files to delete, say, is only ever read by the push that wrote it.
    for ($attempt = 0; $attempt -lt 3 -and (Test-Path -LiteralPath $run); $attempt++) {
        # On Windows a folder can take a moment to go.
        if ($attempt -gt 0) { Start-Sleep -Milliseconds 300 }
        Remove-Item -LiteralPath $run -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $run) {
        throw "The working files of the last push could not be removed. Close whatever has this folder open, then push again: $run"
    }
    foreach ($part in 'check', 'begin', 'finish') {
        [void][System.IO.Directory]::CreateDirectory((Join-Path -Path (Join-Path -Path $run -ChildPath $part) -ChildPath $script:RemoteStateFolder))
    }
    # rsync keeps a file here while it arrives; sending this folder empty also empties it.
    [void][System.IO.Directory]::CreateDirectory((Join-Path -Path (Join-Path -Path (Join-Path -Path $run -ChildPath 'begin') -ChildPath $script:RemoteStateFolder) -ChildPath 'tmp'))
    return $run
}

function Get-RunFilePath {
    # The path of one of the working files: Get-RunFilePath $run 'finish' 'status'.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Run,
        [Parameter(Mandatory = $true, Position = 1)] [string] $Part,
        [Parameter(Mandatory = $true, Position = 2)] [string] $Name
    )

    return (Join-Path -Path (Join-Path -Path (Join-Path -Path $Run -ChildPath $Part) -ChildPath $script:RemoteStateFolder) -ChildPath $Name)
}

function Enter-PushLock {
    # Returns something to dispose of when the push is over, or $null when another push of
    # this configuration holds the lock.
    [CmdletBinding()]
    [OutputType([System.IO.FileStream])]
    param(
        [Parameter(Mandatory = $true)] [string] $StateFolder
    )

    [void][System.IO.Directory]::CreateDirectory($StateFolder)
    $path = Join-Path -Path $StateFolder -ChildPath 'push.lock'
    try {
        return (New-Object -TypeName System.IO.FileStream -ArgumentList @(
                $path, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None))
    }
    catch [System.IO.IOException] {
        return $null
    }
    catch [System.UnauthorizedAccessException] {
        return $null
    }
}

function Remove-PushState {
    # Forgets what was pushed for a configuration that is being removed.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only called after the person has agreed to remove the configuration.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $StateRoot,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    $folder = Get-PushStateFolder -StateRoot $StateRoot -Name $Name
    if (Test-Path -LiteralPath $folder -PathType Container) {
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Format-ByteCount {
    # 1536 -> "1.5 KB". Written with a point whatever the computer's language is.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [long] $Bytes
    )

    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -lt 1024) { return "$Bytes bytes" }
    $value = [double]$Bytes
    foreach ($unit in 'KB', 'MB', 'GB', 'TB') {
        $value = $value / 1024
        if ($value -lt 1024 -or $unit -eq 'TB') { return ($value.ToString('0.0', $culture) + " $unit") }
    }
}

function Format-Count {
    # "1 file", "2 files".
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [long] $Count,
        [Parameter(Position = 1)] [string] $Singular = 'file',
        [Parameter(Position = 2)] [string] $Plural = ''
    )

    if ($Plural -eq '') { $Plural = $Singular + 's' }
    if ($Count -eq 1) { return "1 $Singular" }
    return "$Count $Plural"
}
