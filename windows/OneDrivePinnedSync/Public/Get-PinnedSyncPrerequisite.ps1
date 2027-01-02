function Get-PinnedSyncPrerequisite {
    <#
    .SYNOPSIS
    Checks everything the push needs, on this Windows computer and for each configuration,
    and reports what it finds.

    .DESCRIPTION
    Read-only: nothing is installed, created or changed, here or on the Linux host.
    Where this tool could put something right itself, the result says so in Repair, and
    Repair-PinnedSyncPrerequisite (pinned-sync fix) offers to do it.

    Once for the computer, it looks at the Windows and PowerShell versions, script policy,
    the OneDrive client and what it syncs, WSL and the tools inside it, the settings
    file, and whether pushes run on a schedule. Then, for each configuration, at the source folder, whether every file in it is
    kept on this device, whether WSL can see it, whether the Linux host answers, the SSH
    key and host identity inside WSL, and whether the sign-in works and is limited to the
    destination folder.

    Where a configuration uses the VPN add-on and its Linux host does not answer, the
    tunnel is brought up for the checks of that configuration and closed again.

    Three more things go further than reading settings. When a Linux distribution is set up in
    WSL, a command is run inside it, which starts it if it was not running. Checking the
    Linux host makes a connection to its SSH port. And checking the sign-in signs in with
    the configuration's key and asks rsync for a dry run, which writes nothing. On a
    computer without WSL, wsl.exe is never started.

    Each result has a Status:
      OK            ready
      Warning       works, but worth knowing
      ActionNeeded  something you can fix; Fix says how
      Blocked       this computer's policy or version prevents it
      Skipped       could not be checked until an earlier item is fixed

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .PARAMETER Name
    Check only this configuration (the checks of the computer itself are always made).

    .OUTPUTS
    One object per check. Configuration is empty for the checks of the computer, which
    come first and are always the same ones in the same order; after them come the checks
    of each configuration, with its name in Configuration.

    .EXAMPLE
    Get-PinnedSyncPrerequisite | Format-PinnedSyncReport
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string] $ConfigPath,
        [string] $Name
    )

    $results = New-Object -TypeName 'System.Collections.Generic.List[object]'

    # --- Windows -----------------------------------------------------------------------
    if (-not (Test-IsWindowsHost)) {
        $results.Add((New-PrereqResult -Id 'os' -Status 'Blocked' `
                    -Detail 'This computer is not running Windows.' `
                    -Fix 'Run this on the Windows computer where OneDrive syncs the folder.'))
        foreach ($id in $script:SystemCheck) {
            if ($id -ne 'os') {
                $results.Add((New-PrereqResult -Id $id -Status 'Skipped' -Detail 'Needs Windows.'))
            }
        }
        return $results.ToArray()
    }

    $build = Get-OsBuild
    if ($build -lt 19041) {
        $results.Add((New-PrereqResult -Id 'os' -Status 'Blocked' `
                    -Detail "Windows build $build. WSL needs Windows 10 version 2004 (build 19041) or later." `
                    -Fix 'Update Windows, or use a newer Windows computer.'))
    }
    else {
        $results.Add((New-PrereqResult -Id 'os' -Status 'OK' -Detail "Windows build $build."))
    }

    # --- PowerShell --------------------------------------------------------------------
    $shell = Get-PowerShellInfo
    $shellText = "PowerShell $($shell.Major).$($shell.Minor)"
    $versionOk = ($shell.Major -gt 5) -or ($shell.Major -eq 5 -and $shell.Minor -ge 1)
    if (-not $versionOk) {
        $results.Add((New-PrereqResult -Id 'powershell' -Status 'Blocked' `
                    -Detail "$shellText is too old. Version 5.1 or later is needed." `
                    -Fix 'Windows 10 and 11 include PowerShell 5.1; run this from "Windows PowerShell".'))
    }
    elseif ($shell.LanguageMode -ne 'FullLanguage') {
        $results.Add((New-PrereqResult -Id 'powershell' -Status 'Blocked' `
                    -Detail "$shellText is running in $($shell.LanguageMode) mode, which usually means this computer restricts which scripts may run." `
                    -Fix 'Ask whoever manages this computer, or use a computer you manage yourself.'))
    }
    else {
        $results.Add((New-PrereqResult -Id 'powershell' -Status 'OK' -Detail "$shellText."))
    }

    # --- Script execution policy --------------------------------------------------------
    $policy = Get-ExecutionPolicyList
    $enforced = ''
    foreach ($scope in 'MachinePolicy', 'UserPolicy') {
        if ($enforced -eq '' -and $policy.ContainsKey($scope) -and $policy[$scope] -ne 'Undefined') {
            $enforced = [string]$policy[$scope]
        }
    }
    $effective = 'Restricted'
    foreach ($scope in 'MachinePolicy', 'UserPolicy', 'Process', 'CurrentUser', 'LocalMachine') {
        if ($policy.ContainsKey($scope) -and $policy[$scope] -ne 'Undefined') {
            $effective = [string]$policy[$scope]
            break
        }
    }
    if ($enforced -in @('Restricted', 'AllSigned')) {
        $results.Add((New-PrereqResult -Id 'script-policy' -Status 'Blocked' `
                    -Detail "Group Policy sets the script execution policy to $enforced. Unsigned scripts cannot run, and a scheduled run cannot override that." `
                    -Fix 'Ask whoever manages this computer, or use a computer you manage yourself.'))
    }
    elseif ($effective -in @('Restricted', 'AllSigned')) {
        $results.Add((New-PrereqResult -Id 'script-policy' -Status 'Warning' `
                    -Detail "The script execution policy is $effective, so these scripts only run when started with -ExecutionPolicy Bypass." `
                    -Fix 'Start the tool with pinned-sync.cmd, which does that for you.'))
    }
    else {
        $results.Add((New-PrereqResult -Id 'script-policy' -Status 'OK' -Detail "The script execution policy is $effective."))
    }

    # --- OneDrive client ----------------------------------------------------------------
    if (-not (Test-OneDriveInstalled)) {
        $results.Add((New-PrereqResult -Id 'onedrive-client' -Status 'ActionNeeded' `
                    -Detail 'OneDrive is not set up for this Windows account.' `
                    -Fix 'Install OneDrive, or sign in to it with the account that can open the library.'))
    }
    elseif (-not (Test-OneDriveRunning)) {
        $results.Add((New-PrereqResult -Id 'onedrive-client' -Status 'ActionNeeded' `
                    -Detail 'OneDrive is installed but not running, so the folder may be out of date.' `
                    -Fix 'Start OneDrive from the Start menu and wait for it to finish syncing.'))
    }
    else {
        $results.Add((New-PrereqResult -Id 'onedrive-client' -Status 'OK' -Detail 'OneDrive is running.'))
    }

    # --- Synced locations ---------------------------------------------------------------
    $libraries = @(Get-OneDriveSyncedLibrary)
    if ($libraries.Count -eq 0) {
        $results.Add((New-PrereqResult -Id 'synced-locations' -Status 'ActionNeeded' `
                    -Detail 'OneDrive is not syncing any folder for this Windows account.' `
                    -Fix 'Open the SharePoint library in a browser and choose "Sync" or "Add shortcut to My files".'))
    }
    else {
        $mountPoints = @($libraries | ForEach-Object { $_.MountPoint })
        $detail = @("OneDrive syncs $($libraries.Count) location(s):") + @($mountPoints | ForEach-Object { "  $_" })
        $results.Add((New-PrereqResult -Id 'synced-locations' -Status 'OK' -Detail $detail -Sensitive $mountPoints))
    }

    # --- Settings file (read now, reported after WSL) -------------------------------------
    if (-not $ConfigPath) { $ConfigPath = Get-PinnedSyncDefaultConfigPath }
    $file = Read-PinnedSyncConfigFile -Path $ConfigPath
    $configurations = @($file.Configurations)
    if ($Name) {
        $configurations = @($configurations | Where-Object { [string]$_.Name -eq $Name })
        if ($configurations.Count -eq 0) { throw "There is no configuration called '$Name'." }
    }

    # --- WSL ----------------------------------------------------------------------------
    $wslUsable = $false
    $distributionNames = @()
    $defaultName = ''
    $installFix = 'From an administrator PowerShell window run:  wsl --install -d Ubuntu   Then restart Windows, start Ubuntu once to create your Linux account, and run this check again.'
    $restartFix = 'In a terminal run:  wsl --shutdown   Then run this check again.'
    if (Test-WslBlockedByPolicy) {
        $results.Add((New-PrereqResult -Id 'wsl' -Status 'Blocked' `
                    -Detail 'WSL is turned off by policy on this computer.' `
                    -Fix 'Ask whoever manages this computer, or use a computer you manage yourself.'))
    }
    elseif (-not (Test-WslCommandAvailable)) {
        $results.Add((New-PrereqResult -Id 'wsl' -Status 'ActionNeeded' -Detail 'WSL is not installed.' -Fix $installFix))
    }
    else {
        # The list comes from the registry. wsl.exe itself is only run once a distribution exists.
        $distributionNames = @(Get-WslDistribution | ForEach-Object { [string]$_.Name })
        $usable = @(Get-UsableDistribution | ForEach-Object { [string]$_.Name })

        if ($distributionNames.Count -eq 0) {
            $results.Add((New-PrereqResult -Id 'wsl' -Status 'ActionNeeded' `
                        -Detail 'WSL has no Linux distribution set up for this Windows account.' -Fix $installFix `
                        -Repair (New-Repair -Kind 'InstallWsl')))
        }
        elseif ($usable.Count -eq 0) {
            $results.Add((New-PrereqResult -Id 'wsl' -Status 'ActionNeeded' `
                        -Detail "WSL only has distributions that other programs keep for their own use ($($distributionNames -join ', '))." -Fix $installFix `
                        -Repair (New-Repair -Kind 'InstallWsl')))
        }
        else {
            $wslUsable = $true
            $defaultName = $usable[0]
            $results.Add((New-PrereqResult -Id 'wsl' -Status 'OK' `
                        -Detail "WSL is installed, with the Linux distribution(s): $($usable -join ', ')."))
        }
    }

    # --- Tools inside WSL ---------------------------------------------------------------
    # Asked of each distribution a configuration uses, or, while none does, of the one a
    # new configuration would get.
    $toolState = @{}
    if (-not $wslUsable) {
        $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'Skipped' -Detail 'Needs WSL with a Linux distribution.'))
    }
    else {
        $inUse = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($configuration in $configurations) {
            $registered = ''
            if ([string]$configuration.WslDistribution -ne '') {
                $registered = Find-Spelling -List $distributionNames -Name ([string]$configuration.WslDistribution)
            }
            if ($registered -ne '' -and -not $inUse.Contains($registered)) { $inUse.Add($registered) }
        }
        if ($inUse.Count -eq 0) { $inUse.Add($defaultName) }

        $detail = @()
        $fixes = @()
        $repairs = @()
        foreach ($distribution in $inUse) {
            $state = Get-WslToolStatus -Distribution $distribution
            $toolState[$distribution] = $state
            if ($state.TimedOut) {
                $detail += "'$distribution' did not answer in time."
                $fixes += $restartFix
                $repairs += New-Repair -Kind 'Terminate' -Distribution $distribution
            }
            elseif (-not $state.Answered) {
                $detail += "'$distribution' could not run a command:"
                $detail += @($state.Output | Select-Object -First 3 | ForEach-Object { "  $_" })
                $fixes += $restartFix
                $repairs += New-Repair -Kind 'Terminate' -Distribution $distribution
            }
            elseif (@($state.Missing).Count -gt 0) {
                $detail += "Missing inside '$distribution': $(@($state.Missing) -join ', ')."
                $fixes += "Start '$distribution' and run:  sudo apt-get update && sudo apt-get install -y rsync openssh-client   (Debian and Ubuntu; other distributions have their own package manager.)"
                if ([string](Get-PropertyValue $state 'Manager' '') -eq 'apt-get') {
                    $repairs += New-Repair -Kind 'Packages' -Distribution $distribution -Package (Get-WslPackageName -Tool $state.Missing)
                }
            }
            else {
                $detail += "rsync and the SSH tools are installed in '$distribution'."
            }
        }
        if ($fixes.Count -gt 0) {
            $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'ActionNeeded' -Detail $detail -Fix (@($fixes | Select-Object -Unique) -join '   ') -Repair $repairs))
        }
        else {
            $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'OK' -Detail $detail))
        }
    }

    # --- Configurations -----------------------------------------------------------------
    if (-not $file.IsValid) {
        $detail = @("The settings file at $ConfigPath cannot be used as it is:") + @($file.Problems | ForEach-Object { "  $_" })
        $results.Add((New-PrereqResult -Id 'config' -Status 'ActionNeeded' -Detail $detail `
                    -Fix 'The file is written by this tool and is not meant to be edited. Move it somewhere else, then add your configurations again with:  pinned-sync add' `
                    -Sensitive $ConfigPath))
    }
    elseif ($configurations.Count -eq 0) {
        $results.Add((New-PrereqResult -Id 'config' -Status 'ActionNeeded' `
                    -Detail 'There is no configuration yet: nothing says what to copy, or where to.' `
                    -Fix 'Run:  pinned-sync add'))
    }
    else {
        $names = @($configurations | ForEach-Object { [string]$_.Name })
        $results.Add((New-PrereqResult -Id 'config' -Status 'OK' `
                    -Detail "$($names.Count) configuration(s) to check: $($names -join ', ')." -Sensitive $names))
    }

    # --- Pushing on a schedule ----------------------------------------------------------
    $schedule = Get-PinnedSyncSchedule -ConfigPath $ConfigPath
    if (-not $schedule.Scheduled) {
        $results.Add((New-PrereqResult -Id 'schedule' -Status 'OK' `
                    -Detail 'Not scheduled: pushes happen when you run them. To have Windows run them:  pinned-sync schedule'))
    }
    else {
        $how = 'without a window'
        if ($schedule.ShowWindow) { $how = 'in a console window' }
        $detail = @("Windows pushes every configuration $($schedule.Description), $how, while you are signed in.") +
            @(Format-ScheduledRunRecord -Record $schedule.LastRun)
        $status = 'OK'
        $fix = ''
        $last = $schedule.LastRun
        if ($null -ne $last -and [string]$last['state'] -eq 'done' -and ([string]$last['failed'] -notin @('', '0') -or [string]$last['error'] -ne '')) {
            $status = 'Warning'
            $detail += "What that run said is in: $($schedule.Log)"
        }
        if (-not $schedule.Enabled) {
            $status = 'ActionNeeded'
            $detail += 'The task is turned off in the Task Scheduler of Windows, so nothing is pushed.'
            $fix = 'Run:  pinned-sync schedule'
        }
        elseif (-not (Test-Path -LiteralPath $schedule.Script -PathType Leaf)) {
            $status = 'ActionNeeded'
            $detail += "The task runs a copy of this tool that is no longer there: $($schedule.Script)"
            $fix = 'Run, from the copy you use now:  pinned-sync schedule'
        }
        elseif (-not $schedule.RunsThisCopy) {
            if ($status -eq 'OK') { $status = 'Warning' }
            $detail += "The task runs another copy of this tool: $($schedule.Script)"
            $fix = 'If it should run this one:  pinned-sync schedule'
        }
        $results.Add((New-PrereqResult -Id 'schedule' -Status $status -Detail $detail -Fix $fix -Sensitive @($schedule.Script, $schedule.Log)))
    }

    # --- Each configuration -------------------------------------------------------------
    foreach ($configuration in $configurations) {
        $checks = @(Get-ConfigurationPrerequisite -Configuration $configuration -Library $libraries `
                -WslUsable $wslUsable -DistributionName $distributionNames -ToolState $toolState)
        foreach ($check in $checks) { $results.Add($check) }
    }

    return $results.ToArray()
}
