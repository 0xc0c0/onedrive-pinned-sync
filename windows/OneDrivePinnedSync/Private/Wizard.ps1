# The questions asked when a configuration is added or changed. Nothing here saves
# anything: the answers come back as a configuration object for the caller to save.

function Get-LibraryLabel {
    # A few words on what kind of synced location this is, for the list of choices.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $Library
    )

    switch (([string]$Library.LibraryType).ToLowerInvariant()) {
        'teamsite' { return 'SharePoint or Teams library' }
        'mysite' { return 'your OneDrive' }
        'personal' { return 'your OneDrive' }
        default { return '' }
    }
}

function ConvertFrom-TypedPath {
    # A folder path the way people type or paste one: "Copy as path" in File Explorer puts
    # it between double quotes, and %USERPROFILE% and the like are common.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyString()] [string] $Text
    )

    $path = ([string]$Text).Trim()
    if ($path.Length -ge 2 -and $path.StartsWith('"') -and $path.EndsWith('"')) {
        $path = $path.Substring(1, $path.Length - 2).Trim()
    }
    return [System.Environment]::ExpandEnvironmentVariables($path)
}

function Select-Subfolder {
    # Lets the person walk down from a synced folder to the folder they want.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Root
    )

    $limit = 40
    $current = $Root
    $unusable = 0

    while ($true) {
        $names = @()
        try {
            $names = @(Get-SubfolderName -Path $current)
        }
        catch {
            Write-UserLine "  That folder cannot be read: $($_.Exception.Message)"
        }

        Write-UserLine ''
        Write-UserLine "Folder: $current"
        $shown = [Math]::Min($names.Count, $limit)
        for ($index = 0; $index -lt $shown; $index++) {
            Write-UserLine ('  {0,2}) {1}' -f ($index + 1), $names[$index])
        }
        if ($names.Count -eq 0) {
            Write-UserLine '  (no folders inside)'
        }
        elseif ($names.Count -gt $shown) {
            Write-UserLine "  ... and $($names.Count - $shown) more. Type a folder's name to open it."
        }

        $answer = Read-ConsoleLine -Prompt 'Number or name opens a folder, Enter chooses the folder shown, u goes up, q cancels'
        if ($null -eq $answer) { throw (New-CancelException -Reason 'There was no more input.') }
        $answer = $answer.Trim()

        if ($answer -eq '') { return $current }
        if ($answer -ceq 'q') { throw (New-CancelException) }
        if ($answer -ceq 'u') {
            if ($current -eq $Root) {
                Write-UserLine '  This is the top of the synced folder.'
            }
            else {
                $current = Split-Path -Parent $current
            }
            continue
        }

        $picked = ''
        $number = 0
        if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le $names.Count) {
            $picked = [string]$names[$number - 1]
        }
        else {
            $picked = Find-Spelling -List $names -Name $answer
        }

        if ($picked -ne '') {
            $current = Join-Path -Path $current -ChildPath $picked
            $unusable = 0
            continue
        }

        Write-UserLine "  There is no folder '$answer' here."
        $unusable++
        if ($unusable -ge 5) { throw (New-CancelException -Reason 'Too many answers could not be used.') }
    }
}

function Select-SourceFolder {
    # Has the person pick what to copy: one of the folders OneDrive syncs, all of it or a
    # folder inside it. Returns Source (the folder to copy) and Library (the synced folder
    # it was chosen from, or '' when the path was typed).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $libraries = @(Get-OneDriveSyncedLibrary | Where-Object { Test-Path -LiteralPath $_.MountPoint -PathType Container })
    $typeIt = 'A folder that is not listed (type its path)'

    Write-UserLine ''
    if ($libraries.Count -eq 0) {
        Write-UserLine 'OneDrive is not syncing any folder for this Windows account.'
        Write-UserLine 'To sync a SharePoint library, open it in a browser and choose "Sync" or "Add shortcut'
        Write-UserLine 'to My files", wait for the folder to appear, then run this again.'
        Write-UserLine ''
        Write-UserLine 'If the folder you want to copy is on this computer all the same, type its path.'
        $choice = 0
    }
    else {
        Write-UserLine 'OneDrive syncs these folders on this computer:'
        $options = @(
            foreach ($entry in $libraries) {
                $label = Get-LibraryLabel -Library $entry
                if ($label -ne '') { "$($entry.MountPoint)   ($label)" } else { [string]$entry.MountPoint }
            }
        ) + @($typeIt)
        $choice = Read-UserChoice -Option $options -Prompt 'Which one holds what you want to copy?'
    }

    if ($choice -ge $libraries.Count) {
        $typed = Read-UserText -Prompt 'Folder path' -Validate {
            param($value)
            $path = ConvertFrom-TypedPath -Text $value
            if ($path -ne '' -and (Test-Path -LiteralPath $path -PathType Container)) { return '' }
            return 'That folder does not exist.'
        }
        $root = ConvertTo-FolderPath -Path (Resolve-Path -LiteralPath (ConvertFrom-TypedPath -Text $typed)).ProviderPath
        $library = ''
    }
    else {
        $root = ConvertTo-FolderPath -Path ([string]$libraries[$choice].MountPoint)
        $library = $root
    }

    Write-UserLine ''
    Write-UserLine 'Copy all of it, or one folder inside it?'
    $scope = Read-UserChoice -Option @("All of $root", 'One folder inside it') -Default 0

    $source = $root
    if ($scope -eq 1) { $source = Select-Subfolder -Root $root }

    return [pscustomobject]@{
        Source  = $source
        Library = $library
    }
}

function Show-PinnedStatus {
    # Says, at setup time, whether the chosen folder would pass the check today. It only
    # informs: the setup carries on either way.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Source,
        [AllowEmptyCollection()] [string[]] $Exclude = @()
    )

    Write-UserLine ''
    Write-UserLine 'Checking that the files in it are kept on this device...'
    $gate = $null
    try {
        $gate = Test-OneDrivePinned -Path $Source -Exclude $Exclude -MaxOffenders 0
    }
    catch {
        Write-UserLine "  The folder could not be inspected: $($_.Exception.Message)"
        return
    }

    if ($gate.Passed) {
        Write-UserLine "  All $($gate.FileCount) file(s) are kept on this device."
    }
    else {
        foreach ($reason in @($gate.Reasons)) { Write-UserLine "  $reason" }
        if ((Get-PinnedCheckAdvice -Gate $gate).NotKept) {
            Write-UserLine '  The push will refuse to run until that is put right: in File Explorer, right-click the'
            Write-UserLine '  folder, choose "Always keep on this device", and wait for OneDrive to finish. You can'
            Write-UserLine '  carry on with the setup in the meantime.'
        }
        else {
            Write-UserLine '  The push will refuse to run until that is put right. You can carry on with the setup'
            Write-UserLine '  in the meantime.'
        }
    }
    foreach ($warning in @($gate.Warnings)) { Write-UserLine "  Note: $warning" }
}

function Get-SuggestedName {
    # A short name made from the folder's own name, not yet used by another configuration.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Source,
        [AllowEmptyCollection()] [string[]] $Taken = @()
    )

    $base = ((Split-Path -Leaf $Source).ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if ($base.Length -gt 40) { $base = $base.Substring(0, 40).Trim('-') }
    if ($base -eq '') { $base = 'copy' }

    $candidate = $base
    for ($number = 2; $Taken -contains $candidate; $number++) {
        $candidate = "$base-$number"
    }
    return $candidate
}

function Get-DestinationClash {
    # Two configurations must never mirror into the same folder, or into folders inside
    # each other: each would delete the other's files. Returns '' when there is no clash.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $RemoteHost,
        [Parameter(Mandatory = $true)] [string] $RemoteUser,
        [Parameter(Mandatory = $true)] [string] $RemotePath,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Other
    )

    $mine = ConvertTo-RemotePath -Value $RemotePath
    foreach ($item in @($Other)) {
        if ($null -eq $item -or [string]$item.RemoteHost -ne $RemoteHost) { continue }

        $theirs = [string]$item.RemotePath
        if ($mine.StartsWith('/') -ne $theirs.StartsWith('/')) { continue }
        # Paths that do not start with / are inside the account's home folder.
        if (-not $mine.StartsWith('/') -and [string]$item.RemoteUser -cne $RemoteUser) { continue }

        if ($mine -ceq $theirs -or
            $mine.StartsWith("$theirs/", [System.StringComparison]::Ordinal) -or
            $theirs.StartsWith("$mine/", [System.StringComparison]::Ordinal)) {
            return "The configuration '$($item.Name)' already copies into $theirs on that host. Two copies into one folder, or into folders inside each other, would delete each other's files."
        }
    }
    return ''
}

function Read-ConfigurationAnswer {
    # Asks everything a configuration needs. With Existing, the current values are offered
    # as the answers and the name stays as it is.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()] $Existing,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Other
    )

    $others = @($Other | Where-Object { $null -ne $_ })
    $exclude = @($script:DefaultExclude)
    if ($null -ne $Existing) { $exclude = @($Existing.Exclude) }

    # --- What to copy --------------------------------------------------------------------
    $source = ''
    $library = ''
    if ($null -ne $Existing) {
        Write-UserLine ''
        Write-UserLine "It copies from: $($Existing.Source)"
        if (Read-UserConfirm -Prompt 'Keep that folder?' -Default $true) {
            $source = [string]$Existing.Source
            $library = [string]$Existing.Library
        }
    }
    if ($source -eq '') {
        $picked = Select-SourceFolder
        $source = [string]$picked.Source
        $library = [string]$picked.Library
    }
    Show-PinnedStatus -Source $source -Exclude $exclude

    # --- Its name ------------------------------------------------------------------------
    # (The checks passed to Read-UserText below run while this function is still on the
    # call stack, so they can read its variables.)
    if ($null -ne $Existing) {
        $name = [string]$Existing.Name
    }
    else {
        $taken = @($others | ForEach-Object { [string]$_.Name })
        Write-UserLine ''
        Write-UserLine 'Give the configuration a short name. You will use it in commands.'
        $name = Read-UserText -Prompt 'Name' -Default (Get-SuggestedName -Source $source -Taken $taken) -Validate {
            param($value)
            $problem = Get-NameProblem -Value $value
            if ($problem -ne '') { return $problem }
            if ($taken -contains $value) { return "There is already a configuration called '$value'." }
            return ''
        }
    }

    # --- Where the copy goes ---------------------------------------------------------------
    $default = @{ Host = ''; Port = '22'; User = ''; Path = "pinned-sync/$name" }
    if ($null -ne $Existing) {
        $default = @{
            Host = [string]$Existing.RemoteHost
            Port = [string]$Existing.RemotePort
            User = [string]$Existing.RemoteUser
            Path = [string]$Existing.RemotePath
        }
    }

    Write-UserLine ''
    Write-UserLine 'Where the copy goes'
    Write-UserLine 'The copy is kept identical to the source: anything in the destination folder that is'
    Write-UserLine 'not in the source is deleted. Choose a folder that is used for nothing else: a new one,'
    Write-UserLine 'or one that is empty.'
    $remoteHost = Read-UserText -Prompt 'Linux host (name or address)' -Default $default.Host -Validate {
        param($value) Get-HostProblem -Value $value
    }
    $remotePort = Read-UserText -Prompt 'SSH port' -Default $default.Port -Validate {
        param($value) Get-PortProblem -Value $value
    }
    $remoteUser = Read-UserText -Prompt 'Your account on the Linux host' -Default $default.User -Validate {
        param($value) Get-UserProblem -Value $value
    }
    $remotePath = Read-UserText -Prompt 'Folder for the copy (inside your home folder there, unless it starts with /)' -Default $default.Path -Validate {
        param($value)
        $problem = Get-RemotePathProblem -Value $value
        if ($problem -ne '') { return $problem }
        return (Get-DestinationClash -RemoteHost $remoteHost -RemoteUser $remoteUser -RemotePath $value -Other $others)
    }

    # --- Names to skip (only offered when changing a configuration) ------------------------
    if ($null -ne $Existing) {
        Write-UserLine ''
        Write-UserLine 'Names to skip, in the check and in the copy. * and ? are wildcards; capital letters matter.'
        $shown = 'none'
        if ($exclude.Count -gt 0) { $shown = $exclude -join ', ' }
        $typed = Read-UserText -Prompt 'Names to skip, separated by commas (none for no names)' -Default $shown -Validate {
            param($value)
            if ($value -eq 'none') { return '' }
            $patterns = @($value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
            $problems = @(Get-ExcludePatternProblem -Pattern $patterns)
            if ($problems.Count -gt 0) { return [string]$problems[0] }
            return ''
        }
        $exclude = @()
        if ($typed -ne 'none') {
            $exclude = @($typed -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
        }
    }

    $distribution = ''
    $vpnAddress = ''
    if ($null -ne $Existing) {
        $distribution = [string]$Existing.WslDistribution
        $vpnAddress = [string](Get-PropertyValue $Existing 'VpnAddress' '')
    }

    return [pscustomobject][ordered]@{
        Name            = $name
        Source          = $source
        Library         = $library
        RemoteHost      = $remoteHost
        RemotePort      = [int]$remotePort
        RemoteUser      = $remoteUser
        RemotePath      = (ConvertTo-RemotePath -Value $remotePath)
        WslDistribution = $distribution
        Exclude         = [string[]]$exclude
        VpnAddress      = $vpnAddress
    }
}

function Show-ConfigurationSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Configuration
    )

    $where = 'inside the home folder there'
    if (([string]$Configuration.RemotePath).StartsWith('/')) { $where = 'a full path' }
    $skipped = 'nothing'
    if (@($Configuration.Exclude).Count -gt 0) { $skipped = @($Configuration.Exclude) -join ', ' }
    $distribution = 'SSH not set up yet'
    if ([string]$Configuration.WslDistribution -ne '') { $distribution = "runs in the Linux distribution '$($Configuration.WslDistribution)'" }

    Write-UserLine "  $($Configuration.Name)"
    Write-UserLine "    copies from   $($Configuration.Source)"
    Write-UserLine "    to            $(Get-DestinationText $Configuration)   (SSH port $($Configuration.RemotePort); $where)"
    Write-UserLine "    skipping      $skipped"
    Write-UserLine "    WSL           $distribution"
    $vpnAddress = [string](Get-PropertyValue $Configuration 'VpnAddress' '')
    if ($vpnAddress -ne '') {
        Write-UserLine "    VPN           a tunnel inside WSL when the host does not answer (the host is at $vpnAddress on it)"
    }
}
