function Invoke-PinnedSyncPush {
    <#
    .SYNOPSIS
    Copies a configuration's source folder to its Linux host, and checks the result.

    .DESCRIPTION
    A push makes the destination folder on the Linux host hold the files of the source
    folder. It does that in a fixed order, and stops at the first thing that is not right:

      1. It checks that every file in the source is kept on this device. If one is not,
         nothing is copied.
      2. It reads every file and makes a list of them with the SHA-256 of each: the list
         of what the copy must hold.
      3. It compares the list with its record of what it put in the copy before. Files
         that are in the record and no longer in the source are deleted from the copy;
         nothing else there is ever deleted. A push that would delete more than half of
         the copy stops, unless you allow it.
      4. It copies exactly the files in the list, with rsync, from inside WSL.
      5. It asks the Linux host about every file in the list, and each has to come back as
         the same as in the source; and it asks what else the destination holds.
      6. It puts the list at the destination, with a record that the push completed.

    The list stays at the destination, in the folder .pinned-sync. On the Linux host,
    linux/pinned-sync-verify checks the copy against it at any time, without this
    computer: every file, by content, and anything that should not be there.

    If files change while a push runs, it starts again, once.

    Where the configuration uses the VPN add-on (pinned-sync vpn) and the Linux host
    does not answer, the push starts an OpenVPN tunnel inside WSL, goes through it, and
    closes it when it is over.

    .PARAMETER Name
    The configuration to push.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .PARAMETER StatePath
    The folder in which this computer keeps its record of what it pushed. Defaults to
    %LOCALAPPDATA%\onedrive-pinned-sync\state or, with a settings file of your own, the
    folder "state" beside that file.

    .PARAMETER Preview
    Say what a push would copy and delete, and change nothing.

    .PARAMETER Thorough
    After copying, compare every file with the source by content instead of by size and
    time. Both computers read every file, so it takes as long as copying everything.

    .PARAMETER AllowLargeDeletion
    Let this push delete more than half of the copy.

    .OUTPUTS
    An object: Pushed says whether the copy is complete and was checked; Problem says why
    not; FileCount, ByteCount, Copied and Deleted count what was done; Extra lists what
    the destination holds that is not in the source; ManifestSha256 is the SHA-256 of the
    list that was left at the destination.

    .EXAMPLE
    Invoke-PinnedSyncPush -Name team

    .EXAMPLE
    Invoke-PinnedSyncPush -Name team -Preview
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Name,
        [string] $ConfigPath,
        [string] $StatePath,
        [switch] $Preview,
        [switch] $Thorough,
        [switch] $AllowLargeDeletion
    )

    $file = Get-ValidConfigFile -ConfigPath $ConfigPath
    $configuration = Find-Configuration -File $file -Name $Name
    $configurationName = [string]$configuration.Name

    Write-UserLine "Push '$configurationName':  $($configuration.Source)  ->  $(Get-DestinationText $configuration)"

    if (-not (Test-IsWindowsHost)) {
        Write-UserLine 'The push runs rsync inside WSL, which needs Windows.'
        return (New-PushOutcome -Name $configurationName -Problem 'The push needs Windows.')
    }
    if ([string]$configuration.WslDistribution -eq '') {
        Write-UserLine "SSH is not set up for this configuration yet. Run:  pinned-sync ssh $configurationName"
        return (New-PushOutcome -Name $configurationName -Problem 'SSH is not set up for this configuration.')
    }

    $stateRoot = Get-PinnedSyncStateRoot -ConfigPath $file.Path -StatePath $StatePath
    $stateFolder = Get-PushStateFolder -StateRoot $stateRoot -Name $configurationName
    $lock = Enter-PushLock -StateFolder $stateFolder
    if ($null -eq $lock) {
        Write-UserLine 'Another push of this configuration is running on this computer. This one does nothing.'
        return (New-PushOutcome -Name $configurationName -Problem 'Another push of this configuration is running.')
    }

    # The way to the Linux host: a VPN tunnel, if the push has to start one.
    $route = [pscustomobject]@{ Tunnel = $null; Via = '' }
    try {
        $round = @{
            Configuration      = $configuration
            StateFolder        = $stateFolder
            Preview            = $Preview
            Thorough           = $Thorough
            AllowLargeDeletion = $AllowLargeDeletion
            Route              = $route
        }
        $outcome = Invoke-PushRound @round
        if ($outcome.Retry) {
            Write-UserLine ''
            Write-UserLine 'Files in the source were changing. Starting again, once.'
            $outcome = Invoke-PushRound @round
            if ($outcome.Retry) {
                Write-UserLine ''
                Write-UserLine 'The source is still changing. Push again when OneDrive has finished syncing and nobody is saving into the folder.'
            }
        }
        if ($null -ne $route.Tunnel) {
            Stop-PushTunnel -Tunnel $route.Tunnel
            $route.Tunnel = $null
            Write-UserLine ''
            Write-UserLine 'The VPN tunnel is closed.'
        }
        if ([string]$outcome.Problem -ne '') {
            # The last line says how it ended, whatever was said on the way.
            Write-UserLine ''
            if ($Preview) { Write-UserLine "No preview: $($outcome.Problem)" }
            else { Write-UserLine "Not pushed: $($outcome.Problem)" }
        }
        return $outcome
    }
    finally {
        # Also when the push was stopped half-way: the tunnel never outlives it.
        if ($null -ne $route.Tunnel) { Stop-PushTunnel -Tunnel $route.Tunnel }
        $lock.Dispose()
    }
}
