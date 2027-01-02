# One attempt at a push, from the check of the source to the record that it is complete.
#
# The order is what makes it safe:
#
#   1. The check: every file must be kept on this device. Only files that pass are read.
#   2. The list: every file is read once, here on Windows, and its SHA-256 recorded.
#   3. What changes: the list is compared with the record of what this computer put in
#      the copy. Files that are in the record and not in the list are to be deleted; a
#      push that would delete most of the copy stops and asks.
#   4. The destination is asked whether it is the folder prepared for this configuration.
#      If another session has the folder there, the push waits for it for a while.
#   5. From here on the copy changes. The destination is marked "a push is under way",
#      the files to delete are deleted, and the files in the list are copied. If the
#      connection does not hold while copying, that is tried again, twice.
#   6. The source is listed again. If it is not what the list says any more, the attempt
#      is void and is made again.
#   7. The destination is asked about every file in the list, and for what it holds
#      besides. Each file has to come back as "the same".
#   8. The list and the record that the push is complete are put at the destination, and
#      the list is remembered here.

function New-PushOutcome {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory object; changes nothing.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        # Why the push did not complete; '' when it did.
        [string] $Problem = '',
        # The attempt is worth making again at once: files were changing.
        [switch] $Retry,
        # The copy may have been changed before the attempt stopped.
        [switch] $Touched,
        [switch] $Preview,
        [long] $FileCount = 0,
        [long] $ByteCount = 0,
        [int] $Copied = 0,
        [int] $Deleted = 0,
        [AllowEmptyCollection()] [string[]] $Extra = @(),
        [string] $Checked = '',
        # The SHA-256 of the list that was left at the destination.
        [string] $ManifestSha256 = ''
    )

    return [pscustomobject][ordered]@{
        Name           = $Name
        Pushed         = ($Problem -eq '' -and -not $Preview)
        Preview        = [bool]$Preview
        Problem        = $Problem
        Retry          = [bool]$Retry
        Touched        = [bool]$Touched
        FileCount      = $FileCount
        ByteCount      = $ByteCount
        Copied         = $Copied
        Deleted        = $Deleted
        Extra          = @($Extra)
        Checked        = $Checked
        ManifestSha256 = $ManifestSha256
    }
}

function Show-PathList {
    # A few paths, indented, and how many more there are.
    [CmdletBinding()]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Path,
        [int] $Limit = 10
    )

    $all = @($Path | Where-Object { $_ })
    foreach ($item in @($all | Select-Object -First $Limit)) { Write-UserLine "    $item" }
    if ($all.Count -gt $Limit) { Write-UserLine "    ... and $($all.Count - $Limit) more" }
}

function Show-StepProblem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Step
    )

    foreach ($line in @($Step.Problem)) { Write-UserLine "  $line" }
}

function Test-SourceUnchanged {
    # Lists the source again, which opens no file, and says whether it still holds exactly
    # the files of the list, each with the size and time the list was made from.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] [string] $Source,
        [AllowEmptyCollection()] [string[]] $Exclude = @(),
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Entry
    )

    try {
        $gate = Test-OneDrivePinned -Path $Source -Exclude $Exclude -IncludeFiles -MaxOffenders 0
    }
    catch {
        return $false
    }
    if (-not $gate.Passed) { return $false }

    $expected = New-Object -TypeName 'System.Collections.Generic.Dictionary[string,object]' -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($item in @($Entry)) {
        if ($null -ne $item) { $expected[[string]$item.Path] = $item }
    }
    $files = @($gate.Files)
    if ($files.Count -ne $expected.Count) { return $false }
    foreach ($file in $files) {
        $path = ([string]$file.RelativePath).Replace('\', '/').Trim('/')
        $known = $null
        if (-not $expected.TryGetValue($path, [ref]$known)) { return $false }
        if ([long]$known.Size -ne [long]$file.Length -or [long]$known.Ticks -ne [long]$file.LastWriteTicks) { return $false }
    }
    return $true
}

function Invoke-PushRound {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] $Configuration,
        [Parameter(Mandatory = $true)] [string] $StateFolder,
        [switch] $Preview,
        [switch] $Thorough,
        [switch] $AllowLargeDeletion,
        # The way to the Linux host: Tunnel, once a VPN tunnel has been brought up, and
        # Via, the address of the host through it. It outlives this attempt, so that a
        # second attempt uses the tunnel the first one started; the caller closes it.
        [AllowNull()] $Route = $null
    )

    if ($null -eq $Route) { $Route = [pscustomobject]@{ Tunnel = $null; Via = '' } }
    $configurationName = [string]$Configuration.Name
    $exclude = @($Configuration.Exclude | Where-Object { $_ })
    $stateName = $script:RemoteStateFolder
    $untouched = 'Nothing was changed at the destination.'

    # --- 1. The check -------------------------------------------------------------------
    Write-UserLine ''
    Write-UserLine 'Checking that every file is kept on this device...'
    $gate = $null
    try {
        $gate = Test-OneDrivePinned -Path ([string]$Configuration.Source) -Exclude $exclude -IncludeFiles -MaxOffenders 10
    }
    catch {
        Write-UserLine "  The source folder could not be inspected: $($_.Exception.Message)"
        Write-UserLine "  $untouched"
        return (New-PushOutcome -Name $configurationName -Problem 'The source folder could not be inspected.')
    }
    if (-not $gate.Passed) {
        foreach ($reason in @($gate.Reasons)) { Write-UserLine "  $reason" }
        Show-PathList -Path @(Format-PinnedCheckOffender -Offender $gate.Offenders)
        $advice = Get-PinnedCheckAdvice -Gate $gate
        if ($advice.NotKept) {
            Write-UserLine '  So nothing is copied: a copy made now would be missing files. In File Explorer, right-click'
            Write-UserLine '  the folder, choose "Always keep on this device", wait for OneDrive to finish, and push again.'
        }
        elseif ([int]$gate.Unreadable -gt 0) {
            Write-UserLine '  So nothing is copied: a copy made now would be missing files.'
        }
        Write-UserLine "  $untouched"
        return (New-PushOutcome -Name $configurationName -Problem $advice.Problem)
    }
    Write-UserLine "  $(Format-Count $gate.FileCount), all kept on this device."
    foreach ($warning in @($gate.Warnings)) { Write-UserLine "  Note: $warning" }
    $source = [string]$gate.Path

    # --- 2. The list --------------------------------------------------------------------
    Write-UserLine 'Reading every file, to make the list of what the copy must hold...'
    $manifest = New-PushManifest -Source $source -File $gate.Files -OnProgress {
        param($Done, $Total)
        Write-UserLine "  ... $Done of $Total read"
    }
    if (@($manifest.Problems).Count -gt 0) {
        Show-PathList -Path $manifest.Problems
        Write-UserLine "  $untouched"
        $inFlux = ([int]$manifest.InFlux -eq @($manifest.Problems).Count)
        return (New-PushOutcome -Name $configurationName -Problem 'Not every file in the source could be read.' -Retry:$inFlux)
    }
    $entries = @($manifest.Entries)
    $paths = [string[]]@(foreach ($item in $entries) { [string]$item.Path })
    $fileCount = [long]$manifest.FileCount
    $byteCount = [long]$manifest.ByteCount
    Write-UserLine "  $(Format-Count $fileCount), $(Format-ByteCount $byteCount)."

    # --- 3. What changes ----------------------------------------------------------------
    $destination = Get-DestinationIdentity -Configuration $Configuration
    $recordPath = Join-Path -Path $StateFolder -ChildPath 'record.txt'
    $attemptPath = Join-Path -Path $StateFolder -ChildPath 'attempt.txt'
    $record = Read-PushRecord -Path $recordPath
    $previous = @()
    $known = $false
    if ($null -ne $record -and -not $record.Damaged -and [string]$record.Destination -ceq $destination) {
        $previous = @($record.Entries)
        $known = $true
    }
    # What pushes that did not complete may have left in the copy since then.
    $attempted = @()
    $attemptDamaged = $false
    $attempt = Read-PushAttempt -Path $attemptPath -Destination $destination
    if ($null -ne $attempt) {
        $attemptDamaged = [bool]$attempt.Damaged
        $attempted = @($attempt.Entries)
    }
    $plan = Compare-PushManifest -Previous $previous -Attempted $attempted -Current $entries
    $gone = @($plan.Gone)

    if ($known) {
        Write-UserLine "  Since the last push ($($record.Finished)): $($plan.Added) new, $($plan.Changed) changed, $($gone.Count) no longer in the source."
    }
    else {
        if ($null -ne $record -and $record.Damaged) {
            Write-UserLine '  Note: the record this computer kept of its last push cannot be read, and is not used.'
        }
        Write-UserLine '  This computer has no record of a push to this destination. Everything is compared and'
        Write-UserLine '  copied as needed; nothing is deleted there except what an unfinished push of its own left.'
    }

    if (-not $AllowLargeDeletion -and (Test-TooManyDeletion -GoneForGood $plan.GoneForGood -PreviousCount $plan.PreviousCount)) {
        Write-UserLine ''
        Write-UserLine "Stopped before changing anything. This push would delete $(Format-Count $gone.Count) from the copy, and the"
        Write-UserLine "content of $($plan.GoneForGood) of them is nowhere in the source any more. That is more than half of the"
        Write-UserLine "$(Format-Count $plan.PreviousCount) this computer put there. The first of them:"
        Show-PathList -Path $gone
        Write-UserLine 'If that is what you mean to happen (files were removed, or another folder was chosen), say so:'
        Write-UserLine "  pinned-sync push $configurationName -AllowLargeDeletion"
        return (New-PushOutcome -Name $configurationName -Problem 'The push would delete more than half of the copy.')
    }

    # --- The working files --------------------------------------------------------------
    $run = Initialize-PushRunFolder -StateFolder $StateFolder
    $context = [pscustomobject]@{
        Configuration = $Configuration
        Distribution  = [string]$Configuration.WslDistribution
        Run           = $run
        Via           = [string]$Route.Via
    }
    $manifestText = ConvertTo-ManifestText -Entry $entries
    Write-TextFile -Path (Join-Path -Path $run -ChildPath 'files.list') -Text (ConvertTo-FileListText -Path $paths)
    Write-TextFile -Path (Join-Path -Path $run -ChildPath 'skip.rules') -Text (ConvertTo-SkipRuleText -Pattern $exclude)
    # Files rsync might take for unchanged: they are sent whatever it makes of them.
    $sameSize = @($plan.SameSizeChanged)
    if ($sameSize.Count -gt 0) {
        Write-TextFile -Path (Join-Path -Path $run -ChildPath 'again.list') -Text (ConvertTo-FileListText -Path $sameSize)
    }
    # Files the copy did not hold after the last push that completed. If sending one of
    # them is cut off, the Linux host keeps the part that arrived, and the next push sends
    # the rest. A file that replaces an older version is not treated so: the older version
    # stays whole until the new one has arrived.
    $had = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($item in $previous) { [void]$had.Add([string]$item.Path) }
    $fresh = [string[]]@($paths | Where-Object { -not $had.Contains($_) })
    if ($fresh.Count -gt 0) {
        Write-TextFile -Path (Join-Path -Path $run -ChildPath 'fresh.list') -Text (ConvertTo-FileListText -Path $fresh)
    }
    $deletionLimit = 0
    if ($gone.Count -gt 0) {
        $rules = ConvertTo-DeletionRuleText -GonePath $gone
        # One rule for each file and for each folder on the way to one: that many things,
        # at the very most, can be deleted.
        $deletionLimit = @($rules.Split([char]0) | Where-Object { $_ -ne '' }).Count
        Write-TextFile -Path (Join-Path -Path $run -ChildPath 'gone.rules') -Text $rules
    }
    # What the destination should hold if nothing but this computer has touched it: the
    # marker file, and the list of the last push (an empty file when there was none).
    Write-TextFile -Path (Get-RunFilePath $run 'check' 'target') -Text ($configurationName + "`n")
    $lastList = ''
    if ($known) { $lastList = ConvertTo-ManifestText -Entry $previous }
    Write-TextFile -Path (Get-RunFilePath $run 'check' 'manifest') -Text $lastList
    # And the number that the setup commands of this version leave there.
    Write-TextFile -Path (Get-RunFilePath $run 'check' 'host') -Text ([string]$script:HostSetupVersion + "`n")

    # --- 4. Is this the destination? ----------------------------------------------------
    Write-UserLine 'Connecting to the Linux host...'
    $step = Invoke-PushStep -Context $context -Verb 'compare' -TimeoutSeconds 300
    $vpnAddress = [string](Get-PropertyValue $Configuration 'VpnAddress' '')
    if (-not $step.Ok -and $step.Lost -and $vpnAddress -ne '' -and $null -eq $Route.Tunnel) {
        # The host does not answer from here. That is what the VPN add-on is for: a
        # tunnel inside WSL, for this push only. (When the host does answer, as it does
        # while a VPN client on Windows is connected, the tunnel is not started.)
        Write-UserLine '  It does not answer from here. Starting the VPN tunnel inside WSL...'
        $tunnel = Start-PushTunnel -Configuration $Configuration
        if (-not $tunnel.Up) {
            foreach ($line in @($tunnel.Problem)) { Write-UserLine "  $line" }
            Write-UserLine "  $untouched"
            return (New-PushOutcome -Name $configurationName -Problem 'The Linux host does not answer, and the VPN tunnel did not come up.')
        }
        $Route.Tunnel = $tunnel
        $Route.Via = $vpnAddress
        $context.Via = $vpnAddress
        Write-UserLine "  The tunnel is up. The Linux host is reached through it, at $vpnAddress."
        $step = Invoke-PushStep -Context $context -Verb 'compare' -TimeoutSeconds 300
    }
    if (-not $step.Ok -and $step.Busy) {
        $minutes = [int][Math]::Ceiling(($script:BusyRetryCount * $script:BusyRetrySeconds) / 60.0)
        Write-UserLine '  The Linux host says that another session has the destination folder: a push that was cut off'
        Write-UserLine '  and that the host has not given up on yet, or a push from another computer.'
        Write-UserLine "  Waiting for it to let go: trying again every $($script:BusyRetrySeconds) seconds, for up to $(Format-Count $minutes 'minute')..."
        for ($try = 0; $try -lt $script:BusyRetryCount -and -not $step.Ok -and $step.Busy; $try++) {
            Wait-Seconds -Seconds $script:BusyRetrySeconds
            $step = Invoke-PushStep -Context $context -Verb 'compare' -TimeoutSeconds 300
        }
        if ($step.Ok) { Write-UserLine '  The folder is free again.' }
        elseif ($step.Busy) {
            Write-UserLine '  It has not let go. The Linux host gives up on a push that was cut off when it notices that'
            Write-UserLine '  the connection is gone, which can take a quarter of an hour; then a push works again.'
            Write-UserLine '  If the commands that were run on the Linux host are an earlier form of them, renew them, and a'
            Write-UserLine "  push takes over from a cut-off one at once:  pinned-sync ssh $configurationName"
            Write-UserLine "  $untouched"
            return (New-PushOutcome -Name $configurationName -Problem 'Another session has the destination folder on the Linux host.')
        }
    }
    if (-not $step.Ok) {
        Show-StepProblem -Step $step
        Write-UserLine "  $untouched"
        return (New-PushOutcome -Name $configurationName -Problem 'The Linux host could not be asked about the destination folder.')
    }
    $marker = @($step.Items | Where-Object { $_.Kind -eq 'File' -and $_.Path -ceq "$stateName/target" })
    if ($marker.Count -ne 1 -or $marker[0].Change -ne 'Same') {
        foreach ($line in @(Get-LoginProblem -State 'marker' -Configuration $Configuration -Detail @())) { Write-UserLine "  $line" }
        Write-UserLine "  To put that right:  pinned-sync ssh $configurationName"
        Write-UserLine "  $untouched"
        return (New-PushOutcome -Name $configurationName -Problem 'The destination folder was not prepared for this configuration.')
    }
    $hostSetup = @($step.Items | Where-Object { $_.Kind -eq 'File' -and $_.Path -ceq "$stateName/host" })
    if ($hostSetup.Count -eq 1 -and $hostSetup[0].Change -ne 'Same') {
        Write-UserLine '  Note: the commands that were run on the Linux host are an earlier form of them. With the'
        Write-UserLine '  current ones, a push takes over at once from a push that was cut off. To renew them:'
        Write-UserLine "    pinned-sync ssh $configurationName"
    }
    $theirList = @($step.Items | Where-Object { $_.Kind -eq 'File' -and $_.Path -ceq "$stateName/manifest" })
    $theirs = 'unknown'
    if ($theirList.Count -eq 1) {
        if ($theirList[0].Change -eq 'Same') { $theirs = 'same' }
        elseif ($theirList[0].Change -eq 'New') { $theirs = 'absent' }
        else { $theirs = 'different' }
    }
    # Comparing by size and time rests on the copy being what this computer left there.
    # Where that is not certain, every file is compared by content instead, this once.
    $byContent = [bool]$Thorough
    if ($attemptDamaged) {
        Write-UserLine '  Note: the note this computer kept of a push that did not complete cannot be read.'
        $byContent = $true
    }
    if ($known -and $theirs -eq 'absent') {
        Write-UserLine '  Note: the list that the last push left at the destination is not there any more.'
        $byContent = $true
    }
    elseif ($known -and $theirs -eq 'different') {
        Write-UserLine '  Note: the list at the destination is not the one this computer left there. Another computer'
        Write-UserLine '  has pushed to it since, or it was changed there.'
        $byContent = $true
    }
    elseif (-not $known -and $theirs -eq 'different') {
        Write-UserLine '  Note: the destination already holds a copy that this computer has no record of. What is in'
        Write-UserLine '  it and not in the source is left alone, and listed at the end.'
        $byContent = $true
    }
    if ($byContent -and -not $Thorough) {
        Write-UserLine '  So this time every file is compared by content, as with -Thorough.'
    }
    # By content, rsync itself decides what to send from what the files hold, so a file
    # that was changed at the destination is put right even if its size and time were
    # left as they were. Otherwise it goes by size and time, and the files whose content
    # changed without their size changing are sent in a second run, regardless.
    $lists = @('content')
    if (-not $byContent) {
        $lists = @('files')
        if ($sameSize.Count -gt 0) { $lists += 'again' }
    }
    # For the copying itself, the files that are new to the copy go first, on their own:
    # only they may be left as a part of a file. (What is sent next names them again,
    # and finds them there.)
    $sendLists = $lists
    if (-not $byContent -and $fresh.Count -gt 0) { $sendLists = @('fresh') + $lists }

    # --- Preview: say what would happen, and stop ---------------------------------------
    if ($Preview) {
        $wouldDelete = @()
        if ($gone.Count -gt 0) {
            $step = Invoke-PushStep -Context $context -Verb 'delete' -Value @([string]$deletionLimit, 'dry') -TimeoutSeconds 1800
            if (-not $step.Ok) {
                Show-StepProblem -Step $step
                return (New-PushOutcome -Name $configurationName -Problem 'The Linux host could not say what would be deleted.')
            }
            $wouldDelete = @(Get-OrdinalOrder -Text @($step.Items | Where-Object { $_.Kind -eq 'Deleted' -and -not $_.IsFolder } | ForEach-Object { [string]$_.Path }))
        }
        $wouldCopy = New-Object -TypeName 'System.Collections.Generic.SortedSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
        foreach ($list in $lists) {
            $step = Invoke-PushStep -Context $context -Verb 'send' -Value @($source, $list, 'dry') -TimeoutSeconds 86400
            if (-not $step.Ok) {
                Show-StepProblem -Step $step
                return (New-PushOutcome -Name $configurationName -Problem 'The Linux host could not say what would be copied.')
            }
            foreach ($item in @($step.Items)) {
                if ($item.Kind -eq 'File' -and ($item.Change -eq 'New' -or $item.Change -eq 'Content')) { [void]$wouldCopy.Add([string]$item.Path) }
            }
        }

        Write-UserLine ''
        Write-UserLine "A push now would copy $(Format-Count $wouldCopy.Count) and delete $(Format-Count $wouldDelete.Count)."
        if ($wouldCopy.Count -gt 0) {
            Write-UserLine '  To copy:'
            Show-PathList -Path @($wouldCopy) -Limit 20
        }
        if ($wouldDelete.Count -gt 0) {
            Write-UserLine '  To delete at the destination:'
            Show-PathList -Path $wouldDelete -Limit 20
        }
        Write-UserLine 'This was a preview. Nothing was changed.'
        return (New-PushOutcome -Name $configurationName -Preview -FileCount $fileCount -ByteCount $byteCount -Copied $wouldCopy.Count -Deleted $wouldDelete.Count)
    }

    # --- 5. From here on the copy changes -----------------------------------------------
    $incomplete = 'The push is not complete. The copy is marked as being changed until a push completes; run the push again.'
    $started = Get-UtcStamp
    $tool = "onedrive-pinned-sync $($script:ToolVersion)"

    # Remembered first: whatever is sent from here on is this computer's to delete again,
    # and until a push completes the copy may hold any of it.
    Save-PushAttempt -Path $attemptPath -Destination $destination -Entry (@($attempted) + @($entries))

    Write-TextFile -Path (Get-RunFilePath $run 'begin' 'status') -Text (ConvertTo-StatusText -Value ([ordered]@{
                state         = 'pushing'
                configuration = $configurationName
                started       = $started
                tool          = $tool
            }))
    $step = Invoke-PushStep -Context $context -Verb 'mark' -TimeoutSeconds 300
    if (-not $step.Ok) {
        Show-StepProblem -Step $step
        return (New-PushOutcome -Name $configurationName -Problem 'The destination could not be written to.' -Touched)
    }

    $deleted = 0
    if ($gone.Count -gt 0) {
        Write-UserLine "Deleting what is no longer in the source ($(Format-Count $gone.Count))..."
        $step = Invoke-PushStep -Context $context -Verb 'delete' -Value @([string]$deletionLimit, 'real') -TimeoutSeconds 3600
        if (-not $step.Ok) {
            Show-StepProblem -Step $step
            Write-UserLine "  $incomplete"
            return (New-PushOutcome -Name $configurationName -Problem 'Deleting at the destination did not work.' -Touched)
        }
        $goneSet = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
        foreach ($item in $gone) { [void]$goneSet.Add([string]$item) }
        $deletedFiles = @($step.Items | Where-Object { $_.Kind -eq 'Deleted' -and -not $_.IsFolder } | ForEach-Object { [string]$_.Path })
        $unasked = @($deletedFiles | Where-Object { -not $goneSet.Contains($_) })
        if ($unasked.Count -gt 0) {
            Write-UserLine '  The Linux host reports deleting something this push did not name:'
            Show-PathList -Path $unasked
            Write-UserLine "  $incomplete"
            return (New-PushOutcome -Name $configurationName -Problem 'Something was deleted at the destination that was not meant to be.' -Touched)
        }
        $deleted = $deletedFiles.Count
        $absent = $gone.Count - $deleted
        if ($absent -gt 0) {
            Write-UserLine "  $(Format-Count $deleted) deleted; $absent had gone from the destination already."
        }
        else {
            Write-UserLine "  $(Format-Count $deleted) deleted."
        }
    }

    $sent = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    if ($byContent) {
        Write-UserLine 'Copying, comparing by content. Both computers read every file, which takes a while...'
    }
    else {
        Write-UserLine 'Copying...'
    }
    foreach ($list in $sendLists) {
        for ($attempt = 1; ; $attempt++) {
            $step = Invoke-PushStep -Context $context -Verb 'send' -Value @($source, $list, 'real') -TimeoutSeconds 86400 -ProgressWord 'copied'
            foreach ($item in @($step.Items)) {
                if ($item.Kind -eq 'File' -and ($item.Change -eq 'New' -or $item.Change -eq 'Content')) { [void]$sent.Add([string]$item.Path) }
            }
            if ($step.Ok -or -not $step.Lost -or $attempt -ge $script:SendAttempts) { break }
            # Every file that arrived whole is there to stay, and is not sent again.
            Write-UserLine "  The connection to the Linux host did not hold. What has arrived is kept. Trying again in $($script:SendRetrySeconds) seconds ($($attempt + 1) of $($script:SendAttempts))..."
            Wait-Seconds -Seconds $script:SendRetrySeconds
            if ($null -ne $Route.Tunnel -and -not (Test-PushTunnel -Tunnel $Route.Tunnel)) {
                # It was the tunnel that went. A new one, for what is left to do.
                Write-UserLine '  The VPN tunnel has gone down. Starting it again...'
                Stop-PushTunnel -Tunnel $Route.Tunnel
                $Route.Tunnel = $null
                $tunnel = Start-PushTunnel -Configuration $Configuration
                if ($tunnel.Up) { $Route.Tunnel = $tunnel }
                else { foreach ($line in @($tunnel.Problem)) { Write-UserLine "  $line" } }
            }
        }
        if (-not $step.Ok) {
            Show-StepProblem -Step $step
            if ($step.Lost) { Write-UserLine '  What has arrived is kept: the next push sends only what is still missing.' }
            Write-UserLine "  $incomplete"
            # rsync's way of saying that a file was not as the list had it: gone, or in use.
            $changing = ($step.Code -eq 23 -or $step.Code -eq 24)
            return (New-PushOutcome -Name $configurationName -Problem 'Not every file could be copied.' -Touched -Retry:$changing -Copied $sent.Count -Deleted $deleted)
        }
    }
    $copied = $sent.Count
    $how = 'the same size and time'
    if ($byContent) { $how = 'the same content' }
    if ($copied -ge $fileCount) {
        Write-UserLine "  $(Format-Count $copied) copied."
    }
    elseif ($copied -eq 0) {
        Write-UserLine "  Nothing to copy: every file was there already, with $how."
    }
    else {
        Write-UserLine "  $(Format-Count $copied) copied; the other $($fileCount - $copied) were there already, with $how."
    }

    # --- 6. Is the source still what the list says? --------------------------------------
    if (-not (Test-SourceUnchanged -Source $source -Exclude $exclude -Entry $entries)) {
        Write-UserLine '  The source changed while the push was running, so what was copied may not be what the list says.'
        return (New-PushOutcome -Name $configurationName -Problem 'The source changed while the push was running.' -Touched -Retry -Copied $copied -Deleted $deleted)
    }

    # --- 7. Ask the destination about every file -----------------------------------------
    $depth = 'quick'
    if ($byContent) {
        $depth = 'content'
        Write-UserLine 'Checking the copy against the source by content, which reads every file again...'
    }
    else {
        Write-UserLine 'Checking the copy against the list...'
    }
    $step = Invoke-PushStep -Context $context -Verb 'audit' -Value @($source, $depth) -TimeoutSeconds 86400
    if (-not $step.Ok) {
        Show-StepProblem -Step $step
        Write-UserLine "  $incomplete"
        $changing = ($step.Code -eq 23 -or $step.Code -eq 24)
        return (New-PushOutcome -Name $configurationName -Problem 'The copy could not be checked.' -Touched -Retry:$changing -Copied $copied -Deleted $deleted)
    }
    $answers = New-Object -TypeName 'System.Collections.Generic.Dictionary[string,string]' -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($item in @($step.Items)) {
        if ($item.Kind -eq 'File') { $answers[[string]$item.Path] = [string]$item.Change }
    }
    $wrong = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($path in $paths) {
        $answer = ''
        if (-not $answers.TryGetValue($path, [ref]$answer)) { $wrong.Add("$path  (the Linux host gave no answer about it)"); continue }
        switch ($answer) {
            'Same' { }
            'New' { $wrong.Add("$path  (not there)") }
            'Content' { $wrong.Add("$path  (not the same as in the source)") }
            default { $wrong.Add("$path  (the time of its last change differs)") }
        }
    }
    if ($wrong.Count -gt 0) {
        Write-UserLine "  $(Format-Count $wrong.Count) of the list $(if ($wrong.Count -eq 1) { 'is' } else { 'are' }) not in the copy as they should be:"
        Show-PathList -Path $wrong.ToArray()
        Write-UserLine "  $incomplete"
        return (New-PushOutcome -Name $configurationName -Problem 'The copy does not hold what the list says.' -Touched -Copied $copied -Deleted $deleted)
    }
    Write-UserLine "  $(Format-Count $fileCount) checked: each is at the destination, with $how as in the source."

    $step = Invoke-PushStep -Context $context -Verb 'extras' -Value @($source) -TimeoutSeconds 3600
    if (-not $step.Ok) {
        Show-StepProblem -Step $step
        Write-UserLine "  $incomplete"
        $changing = ($step.Code -eq 23 -or $step.Code -eq 24)
        return (New-PushOutcome -Name $configurationName -Problem 'The destination could not be searched for files that do not belong there.' -Touched -Retry:$changing -Copied $copied -Deleted $deleted)
    }
    # "Extra" is what the destination holds and the list does not name. (rsync compares
    # with the source as it is by now; a file that left the source in the last moments
    # is in the list still, and the next push deals with it.) A folder is named only when
    # nothing in it is: what is in it says as much.
    $listed = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
    foreach ($path in $paths) { [void]$listed.Add($path) }
    $found = @(
        foreach ($item in @($step.Extras)) {
            if ($item.Kind -ne 'Deleted') { continue }
            $path = [string]$item.Path
            if ($path -ceq $stateName -or $path.StartsWith("$stateName/", [System.StringComparison]::Ordinal)) { continue }
            if ($item.IsFolder) { "$path/" } elseif (-not $listed.Contains($path)) { $path }
        }
    )
    $extra = @(Get-OrdinalOrder -Text @(
            foreach ($path in $found) {
                if ($path.EndsWith('/') -and @($found | Where-Object { $_.Length -gt $path.Length -and $_.StartsWith($path, [System.StringComparison]::Ordinal) }).Count -gt 0) { continue }
                $path
            }
        ))

    # --- 8. Put the list and the record at the destination -------------------------------
    $finished = Get-UtcStamp
    $manifestHash = Get-TextSha256 -Text $manifestText
    Write-TextFile -Path (Get-RunFilePath $run 'finish' 'manifest') -Text $manifestText
    Write-TextFile -Path (Get-RunFilePath $run 'finish' 'status') -Text (ConvertTo-StatusText -Value ([ordered]@{
                state           = 'complete'
                configuration   = $configurationName
                started         = $started
                finished        = $finished
                files           = $fileCount
                bytes           = $byteCount
                manifest_sha256 = $manifestHash
                copied          = $copied
                deleted         = $deleted
                extra           = $extra.Count
                checked         = $depth
                tool            = $tool
            }))
    $step = Invoke-PushStep -Context $context -Verb 'finish' -TimeoutSeconds 1800
    $confirmed = @($step.Proofs | Where-Object { $_.Kind -eq 'File' -and $_.Change -eq 'Same' } | ForEach-Object { [string]$_.Path })
    if (-not $step.Ok -or -not $step.Proved -or $confirmed -cnotcontains "$stateName/manifest" -or $confirmed -cnotcontains "$stateName/status") {
        Show-StepProblem -Step $step
        Write-UserLine '  The list could not be put at the destination, or the Linux host does not confirm that it has it.'
        Write-UserLine "  $incomplete"
        return (New-PushOutcome -Name $configurationName -Problem 'The list could not be put at the destination.' -Touched -Copied $copied -Deleted $deleted)
    }

    Save-PushRecord -Path $recordPath -Destination $destination -Finished $finished -Entry $entries
    Remove-Item -LiteralPath $attemptPath -Force -ErrorAction SilentlyContinue

    $remotePath = [string]$Configuration.RemotePath
    if (-not $remotePath.StartsWith('/')) { $remotePath = "~/$remotePath" }
    Write-UserLine ''
    Write-UserLine "Done. The copy holds what the source holds, $(Format-Count $fileCount) ($(Format-ByteCount $byteCount)), and the list to check it against."
    Write-UserLine "  SHA-256 of the list:  $manifestHash"
    Write-UserLine "  To check the copy on the Linux host at any time:  pinned-sync-verify $remotePath"
    if ($extra.Count -gt 0) {
        Write-UserLine ''
        Write-UserLine "Note: the destination also holds $(Format-Count $extra.Count 'thing') that $(if ($extra.Count -eq 1) { 'is' } else { 'are' }) not in the source. This tool did not put"
        Write-UserLine "$(if ($extra.Count -eq 1) { 'it' } else { 'them' }) there, so it leaves $(if ($extra.Count -eq 1) { 'it' } else { 'them' }) alone:"
        Show-PathList -Path $extra
    }
    return (New-PushOutcome -Name $configurationName -FileCount $fileCount -ByteCount $byteCount -Copied $copied -Deleted $deleted -Extra $extra -Checked $depth -ManifestSha256 $manifestHash)
}
