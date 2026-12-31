function Get-PinnedSyncPrerequisite {
    <#
    .SYNOPSIS
    Checks everything the push needs on this Windows computer and reports what it finds.

    .DESCRIPTION
    Read-only. It looks at the Windows and PowerShell versions, script policy, the OneDrive
    client and what it syncs, the config file, whether every file in the source folder is
    kept on this device, WSL and the tools inside it, and whether the Linux host answers.

    Nothing is installed, created or changed. Two checks do more than read settings: when
    a Linux distribution is already set up in WSL, a command is run inside it, which starts
    it if it was not running; and checking the Linux host makes one connection to its SSH
    port without signing in. On a computer without WSL, wsl.exe is never started.

    Each result has a Status:
      OK            ready
      Warning       works, but worth knowing
      ActionNeeded  something you can fix; Fix says how
      Blocked       this computer's policy or version prevents it
      Skipped       could not be checked until an earlier item is fixed

    .PARAMETER ConfigPath
    The config file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .OUTPUTS
    One object per check, always the same checks in the same order.

    .EXAMPLE
    Get-PinnedSyncPrerequisite | Format-PinnedSyncReport
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string] $ConfigPath
    )

    $results = New-Object -TypeName 'System.Collections.Generic.List[object]'

    # --- Windows -----------------------------------------------------------------------
    if (-not (Test-IsWindowsHost)) {
        $results.Add((New-PrereqResult -Id 'os' -Status 'Blocked' `
                    -Detail 'This computer is not running Windows.' `
                    -Fix 'Run this on the Windows computer where OneDrive syncs the folder.'))
        foreach ($id in @($script:PrereqCatalog.Keys)) {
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
                    -Fix 'Start the scripts as shown in the README: powershell -NoProfile -ExecutionPolicy Bypass -File ...'))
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

    # --- Config file --------------------------------------------------------------------
    if (-not $ConfigPath) { $ConfigPath = Get-PinnedSyncDefaultConfigPath }
    $config = Read-PinnedSyncConfig -Path $ConfigPath
    $haveConfig = [bool]$config.IsValid
    if (-not $config.Exists) {
        $results.Add((New-PrereqResult -Id 'config' -Status 'ActionNeeded' `
                    -Detail "There is no config file at $ConfigPath." `
                    -Fix 'Copy windows\config.example.json to that path and fill it in.' `
                    -Sensitive $ConfigPath))
    }
    elseif (-not $haveConfig) {
        $detail = @("The config file at $ConfigPath has problems:") + @($config.Problems | ForEach-Object { "  $_" })
        $results.Add((New-PrereqResult -Id 'config' -Status 'ActionNeeded' -Detail $detail `
                    -Fix 'Correct the file; windows\config.example.json shows the format.' `
                    -Sensitive $ConfigPath))
    }
    else {
        $results.Add((New-PrereqResult -Id 'config' -Status 'OK' -Detail "Loaded $ConfigPath." -Sensitive $ConfigPath))
    }

    # --- Source folder ------------------------------------------------------------------
    $haveSource = $false
    if (-not $haveConfig) {
        $results.Add((New-PrereqResult -Id 'source-folder' -Status 'Skipped' -Detail 'Needs a valid config file.'))
    }
    elseif (-not (Test-Path -LiteralPath $config.Source -PathType Container)) {
        $results.Add((New-PrereqResult -Id 'source-folder' -Status 'ActionNeeded' `
                    -Detail "The source folder does not exist: $($config.Source)" `
                    -Fix 'Set "source" in the config file to the synced folder. The synced locations above show where OneDrive keeps them.' `
                    -Sensitive $config.Source))
    }
    else {
        $haveSource = $true
        $normalizedSource = $config.Source.Replace('/', '\').TrimEnd('\')
        $inside = $false
        foreach ($library in $libraries) {
            $mountPoint = ([string]$library.MountPoint).Replace('/', '\').TrimEnd('\')
            if ($normalizedSource.Equals($mountPoint, [System.StringComparison]::OrdinalIgnoreCase) -or
                $normalizedSource.StartsWith($mountPoint + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
                $inside = $true
            }
        }
        if ($inside) {
            $results.Add((New-PrereqResult -Id 'source-folder' -Status 'OK' `
                        -Detail "$($config.Source) is inside a location OneDrive syncs." -Sensitive $config.Source))
        }
        else {
            $results.Add((New-PrereqResult -Id 'source-folder' -Status 'Warning' `
                        -Detail "$($config.Source) exists, but it is not inside any location OneDrive reports as synced." `
                        -Fix 'Check that "source" in the config file points at the synced folder.' `
                        -Sensitive $config.Source))
        }
    }

    # --- Files kept on this device ------------------------------------------------------
    if (-not $haveSource) {
        $results.Add((New-PrereqResult -Id 'pinned-files' -Status 'Skipped' -Detail 'Needs the source folder.'))
    }
    else {
        $gate = $null
        $gateError = ''
        try {
            $gate = Test-OneDrivePinned -Path $config.Source -Exclude $config.Exclude -MaxOffenders 5
        }
        catch {
            $gateError = [string]$_.Exception.Message
        }

        if ($null -eq $gate) {
            $results.Add((New-PrereqResult -Id 'pinned-files' -Status 'ActionNeeded' `
                        -Detail "The folder could not be inspected: $gateError" -Sensitive $config.Source))
        }
        elseif ($gate.Passed) {
            $detail = @("All $($gate.FileCount) file(s) are kept on this device.") + @($gate.Warnings)
            $status = 'OK'
            if (@($gate.Warnings).Count -gt 0) { $status = 'Warning' }
            $results.Add((New-PrereqResult -Id 'pinned-files' -Status $status -Detail $detail))
        }
        else {
            $offenders = @($gate.Offenders)
            $detail = @($gate.Reasons) + @($gate.Warnings)
            if ($offenders.Count -gt 0) {
                $detail += 'For example:'
                $detail += @($offenders | ForEach-Object { "  [$($_.State)] $($_.RelativePath)" })
            }
            $results.Add((New-PrereqResult -Id 'pinned-files' -Status 'ActionNeeded' -Detail $detail `
                        -Fix 'In File Explorer, right-click the folder, choose "Always keep on this device", and wait for OneDrive to finish downloading.' `
                        -Sensitive @($offenders | ForEach-Object { $_.RelativePath })))
        }
    }

    # --- WSL ----------------------------------------------------------------------------
    $wslReady = $false
    $wslPrefix = @()
    $installFix = 'From an administrator PowerShell window run: wsl --install -d Ubuntu   Then restart Windows and run this check again.'
    $restartFix = 'In a terminal run: wsl --shutdown   Then run this check again.'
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
        $distributions = @(Get-WslDistribution)
        $names = @($distributions | ForEach-Object { [string]$_.Name })

        if ($names.Count -eq 0) {
            $results.Add((New-PrereqResult -Id 'wsl' -Status 'ActionNeeded' `
                        -Detail 'WSL has no Linux distribution set up for this Windows account.' -Fix $installFix))
        }
        elseif ($config.WslDistribution -ne '' -and $names -notcontains $config.WslDistribution) {
            $results.Add((New-PrereqResult -Id 'wsl' -Status 'ActionNeeded' `
                        -Detail "The config file asks for the distribution '$($config.WslDistribution)', which is not installed. Installed: $($names -join ', ')." `
                        -Fix 'Change "wsl.distribution" in the config file, or leave it empty to use the default.'))
        }
        else {
            $wslReady = $true
            if ($config.WslDistribution -ne '') {
                $wslPrefix = @('--distribution', $config.WslDistribution)
                $results.Add((New-PrereqResult -Id 'wsl' -Status 'OK' -Detail "Using the Linux distribution '$($config.WslDistribution)'."))
            }
            else {
                $defaultName = [string]@($distributions | Where-Object { $_.IsDefault } | ForEach-Object { $_.Name })[0]
                if (-not $defaultName) { $defaultName = $names[0] }
                $results.Add((New-PrereqResult -Id 'wsl' -Status 'OK' -Detail "Using the default Linux distribution, '$defaultName'."))
            }
        }
    }

    # --- Tools inside WSL ---------------------------------------------------------------
    $wslTools = $false
    if (-not $wslReady) {
        $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'Skipped' -Detail 'Needs WSL with a Linux distribution.'))
    }
    else {
        $needed = @('rsync', 'ssh', 'ssh-keygen', 'ssh-keyscan')
        $probeCommand = (($needed | ForEach-Object { "command -v $_" }) -join '; ') + '; true'
        $probe = Invoke-Wsl -ArgumentList ($wslPrefix + @('--exec', 'sh', '-c', $probeCommand))
        $missing = @(
            foreach ($tool in $needed) {
                $pattern = '(^|/)' + [regex]::Escape($tool) + '$'
                if (@($probe.Output | Where-Object { $_.Trim() -match $pattern }).Count -eq 0) { $tool }
            }
        )
        if ($probe.TimedOut) {
            # Nothing else can be learned from a Linux distribution that does not answer.
            $wslReady = $false
            $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'ActionNeeded' `
                        -Detail 'The Linux distribution did not answer in time.' -Fix $restartFix))
        }
        elseif ($probe.ExitCode -ne 0) {
            $wslReady = $false
            $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'ActionNeeded' `
                        -Detail (@('The Linux distribution could not run a command:') + @($probe.Output | Select-Object -First 3 | ForEach-Object { "  $_" })) `
                        -Fix $restartFix))
        }
        elseif ($missing.Count -gt 0) {
            $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'ActionNeeded' `
                        -Detail "Missing inside the Linux distribution: $($missing -join ', ')." `
                        -Fix 'In the Linux distribution run: sudo apt-get update && sudo apt-get install -y rsync openssh-client   (Debian and Ubuntu; use the package manager of other distributions).'))
        }
        else {
            $wslTools = $true
            $results.Add((New-PrereqResult -Id 'wsl-tools' -Status 'OK' -Detail 'rsync and the SSH tools are installed in the Linux distribution.'))
        }
    }

    # --- Source folder as WSL sees it ---------------------------------------------------
    if (-not ($wslReady -and $haveSource)) {
        $results.Add((New-PrereqResult -Id 'wsl-source' -Status 'Skipped' -Detail 'Needs WSL and the source folder.'))
    }
    else {
        # wslpath accepts forward slashes, which survive every layer of argument passing.
        $converted = Invoke-Wsl -ArgumentList ($wslPrefix + @('--exec', 'wslpath', '-u', $config.Source.Replace('\', '/')))
        $linuxPath = ''
        if ($converted.ExitCode -eq 0 -and @($converted.Output).Count -gt 0) { $linuxPath = [string]@($converted.Output)[0] }

        $visible = $false
        if ($linuxPath.StartsWith('/')) {
            $visible = ((Invoke-Wsl -ArgumentList ($wslPrefix + @('--exec', 'test', '-d', $linuxPath))).ExitCode -eq 0)
        }
        if ($visible) {
            $results.Add((New-PrereqResult -Id 'wsl-source' -Status 'OK' `
                        -Detail "WSL sees the source folder at $linuxPath." -Sensitive $linuxPath))
        }
        else {
            $results.Add((New-PrereqResult -Id 'wsl-source' -Status 'ActionNeeded' `
                        -Detail 'WSL cannot see the source folder.' `
                        -Fix 'Check that Windows drives are mounted in WSL (the [automount] section of /etc/wsl.conf).'))
        }
    }

    # --- Linux host ---------------------------------------------------------------------
    if (-not ($wslTools -and $haveConfig)) {
        $results.Add((New-PrereqResult -Id 'remote-host' -Status 'Skipped' -Detail 'Needs a valid config file and the SSH tools in WSL.'))
    }
    else {
        $target = "$($config.RemoteHost) port $($config.RemotePort)"
        $scan = Invoke-Wsl -TimeoutSeconds 45 -ArgumentList ($wslPrefix + @('--exec', 'ssh-keyscan', '-T', '10', '-p', [string]$config.RemotePort, $config.RemoteHost))
        $keys = @($scan.Output | Where-Object { $_ -notmatch '^\s*#' -and $_ -match '\s(ssh-|ecdsa-|sk-)' })
        if ($keys.Count -gt 0) {
            $results.Add((New-PrereqResult -Id 'remote-host' -Status 'OK' `
                        -Detail "An SSH server answers at $target." -Sensitive $config.RemoteHost))
        }
        else {
            $results.Add((New-PrereqResult -Id 'remote-host' -Status 'ActionNeeded' `
                        -Detail "No SSH server answered at $target from inside WSL." `
                        -Fix 'Check "remote.host" and "remote.port" in the config file and that this computer can reach the host. A VPN on Windows is not always visible to WSL.' `
                        -Sensitive $config.RemoteHost))
        }
    }

    return $results.ToArray()
}
