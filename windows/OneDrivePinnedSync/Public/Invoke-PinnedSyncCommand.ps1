function Invoke-PinnedSyncCommand {
    <#
    .SYNOPSIS
    Runs one pinned-sync command. This is what the pinned-sync script calls.

    .DESCRIPTION
    The commands are:

      add             add a configuration by answering questions
      list            show the configurations
      edit [name]     change a configuration
      ssh [name]      set up, repair or test SSH inside WSL for a configuration
      vpn [name]      set up or test a VPN tunnel inside WSL that a push starts when it needs it
      check [name]    report whether this computer and the configurations are ready
      fix [name]      offer to put right what the check found and this tool can do itself
      push [name]     copy the source folder to the Linux host, and check the result
      schedule        have Windows push every configuration on a schedule, or stop that
      remove [name]   remove a configuration
      help            show the commands

    Where a name is left out and there are several configurations, it asks which one;
    check, fix and push without a name cover all of them.

    Everything it has to say is written for the person at the console.

    .PARAMETER Command
    One of the commands above.

    .PARAMETER Name
    The configuration the command is about.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .PARAMETER Redact
    With check: replace folder paths, host names, account and configuration names with
    <redacted>, for a report you intend to share.

    .PARAMETER AsJson
    With check: write the results as JSON instead of text.

    .PARAMETER Preview
    With push: say what would be copied and deleted, and change nothing.

    .PARAMETER Thorough
    With push: after copying, compare every file with the source by content.

    .PARAMETER AllowLargeDeletion
    With push: let it delete more than half of the copy.

    .PARAMETER Scheduled
    With push: what the scheduled task runs. Every configuration is pushed, what is said
    goes to the log as well, and a record of the run is kept.

    .PARAMETER Every
    With schedule: how often, such as 15m, 1h, 4h or 1d. With it, nothing is asked.

    .PARAMETER Off
    With schedule: remove the schedule. With vpn: stop using the VPN add-on.

    .PARAMETER ShowWindow
    With schedule and -Every: show a console window while a scheduled push runs.

    .OUTPUTS
    The exit code. For check: 0 ready, 1 action needed, 2 blocked. For the other
    commands: 0 done, 1 not done.

    .EXAMPLE
    Invoke-PinnedSyncCommand -Command add
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Position = 0)] [string] $Command = 'help',
        [Parameter(Position = 1)] [string] $Name = '',
        [string] $ConfigPath = '',
        [switch] $Redact,
        [switch] $AsJson,
        [switch] $Preview,
        [switch] $Thorough,
        [switch] $AllowLargeDeletion,
        [switch] $Scheduled,
        [string] $Every = '',
        [switch] $Off,
        [switch] $ShowWindow
    )

    $usage = @(
        'onedrive-pinned-sync'
        ''
        '  pinned-sync add             Add a configuration: choose a OneDrive-synced folder and where to copy it'
        '  pinned-sync list            Show the configurations'
        '  pinned-sync edit [name]     Change a configuration'
        '  pinned-sync ssh [name]      Set up, repair or test SSH inside WSL for a configuration'
        '  pinned-sync vpn [name]      Set up or test a VPN tunnel inside WSL that a push starts when it needs it'
        '  pinned-sync check [name]    Report whether this computer and the configurations are ready'
        '  pinned-sync fix [name]      Offer to put right what the check found and this tool can do itself'
        '  pinned-sync push [name]     Copy the source folder to the Linux host, and check the result'
        '  pinned-sync schedule        Have Windows push every configuration on a schedule, or stop that'
        '  pinned-sync remove [name]   Remove a configuration'
        '  pinned-sync help            Show this text'
        ''
        'Options'
        '  -ConfigPath <file>    Use another settings file than %APPDATA%\onedrive-pinned-sync\config.json'
        '  -Redact               With check: hide paths, host names and account names, for a report you will share'
        '  -AsJson               With check: write the results as JSON'
        '  -Preview              With push: say what would be copied and deleted, and change nothing'
        '  -Thorough             With push: compare every file with the source by content afterwards'
        '  -AllowLargeDeletion   With push: let it delete more than half of the copy'
        '  -Every <how often>    With schedule: 15m, 1h, 4h, 1d or a number of minutes; nothing is asked'
        '  -Off                  With schedule: remove the schedule. With vpn: stop using the tunnel'
        '  -ShowWindow           With schedule and -Every: show a console window while a scheduled push runs'
        ''
        'Settings are changed with these commands, not by editing the settings file.'
    )

    try {
        switch ($Command.ToLowerInvariant()) {
            'help' {
                foreach ($line in $usage) { Write-UserLine $line }
                return 0
            }

            'list' {
                $file = Get-ValidConfigFile -ConfigPath $ConfigPath
                $all = @($file.Configurations)
                if ($all.Count -eq 0) {
                    Write-UserLine 'There are no configurations yet. Add one with:  pinned-sync add'
                    return 0
                }
                Write-UserLine "$($all.Count) configuration(s), kept in $($file.Path):"
                foreach ($item in $all) {
                    Write-UserLine ''
                    Show-ConfigurationSummary -Configuration $item
                }
                return 0
            }

            'add' {
                Add-PinnedSyncConfiguration -ConfigPath $ConfigPath | Out-Null
                return 0
            }

            'edit' {
                $file = Get-ValidConfigFile -ConfigPath $ConfigPath
                $target = Resolve-ConfigurationName -File $file -Name $Name
                Edit-PinnedSyncConfiguration -Name $target -ConfigPath $file.Path | Out-Null
                return 0
            }

            'ssh' {
                $file = Get-ValidConfigFile -ConfigPath $ConfigPath
                $target = Resolve-ConfigurationName -File $file -Name $Name
                if (Initialize-PinnedSyncSsh -Name $target -ConfigPath $file.Path) { return 0 }
                return 1
            }

            'vpn' {
                $file = Get-ValidConfigFile -ConfigPath $ConfigPath
                $target = Resolve-ConfigurationName -File $file -Name $Name
                if (Initialize-PinnedSyncVpn -Name $target -ConfigPath $file.Path -Off:$Off) { return 0 }
                return 1
            }

            'remove' {
                $file = Get-ValidConfigFile -ConfigPath $ConfigPath
                $target = Resolve-ConfigurationName -File $file -Name $Name
                Remove-PinnedSyncConfiguration -Name $target -ConfigPath $file.Path | Out-Null
                return 0
            }

            'schedule' {
                $arguments = @{ Off = $Off; ShowWindow = $ShowWindow }
                if ($ConfigPath) { $arguments['ConfigPath'] = $ConfigPath }
                if ($Every -ne '') { $arguments['Every'] = $Every }
                if (Set-PinnedSyncSchedule @arguments) { return 0 }
                return 1
            }

            'push' {
                if ($Scheduled) {
                    # What the scheduled task runs: every configuration, with a log and a record.
                    if ($Name -ne '' -or $Preview) { throw 'A scheduled push covers every configuration, and is never a preview.' }
                    return (Invoke-ScheduledPush -ConfigPath $ConfigPath)
                }
                $file = Get-ValidConfigFile -ConfigPath $ConfigPath
                if ($Name -ne '') {
                    $targets = @([string](Find-Configuration -File $file -Name $Name).Name)
                }
                else {
                    $targets = @($file.Configurations | ForEach-Object { [string]$_.Name })
                    if ($targets.Count -eq 0) { throw 'There are no configurations yet. Add one with:  pinned-sync add' }
                    if ($AllowLargeDeletion -and $targets.Count -gt 1) {
                        throw 'Say which configuration may delete that much:  pinned-sync push <name> -AllowLargeDeletion'
                    }
                }

                $notDone = New-Object -TypeName 'System.Collections.Generic.List[string]'
                foreach ($target in $targets) {
                    if ($target -ne $targets[0]) { Write-UserLine '' }
                    $outcome = Invoke-PinnedSyncPush -Name $target -ConfigPath $file.Path -Preview:$Preview -Thorough:$Thorough -AllowLargeDeletion:$AllowLargeDeletion
                    if ([string]$outcome.Problem -ne '') { $notDone.Add($target) }
                }
                if ($targets.Count -gt 1) {
                    Write-UserLine ''
                    if ($notDone.Count -eq 0) { Write-UserLine "All $($targets.Count) configurations are done." }
                    else { Write-UserLine "Not done: $($notDone -join ', ')." }
                }
                if ($notDone.Count -gt 0) { return 1 }
                return 0
            }

            'check' {
                $arguments = @{}
                if ($ConfigPath) { $arguments['ConfigPath'] = $ConfigPath }
                if ($Name) { $arguments['Name'] = $Name }
                $results = @(Get-PinnedSyncPrerequisite @arguments)

                if ($AsJson) {
                    if ($Redact) {
                        Write-Warning 'The JSON output is not redacted. Use the text report with -Redact for sharing.'
                    }
                    $json = $results | Select-Object -Property Id, Name, Configuration, Status, Detail, Fix | ConvertTo-Json -Depth 4
                    foreach ($line in @($json -split "`r?`n")) { Write-UserLine $line }
                }
                else {
                    foreach ($line in @(Format-PinnedSyncReport -Result $results -Redact:$Redact)) { Write-UserLine $line }
                    $repairs = @(Get-PendingRepair -Result $results)
                    if ($repairs.Count -gt 0) {
                        $again = 'pinned-sync fix'
                        if ($Name) { $again = "pinned-sync fix $Name" }
                        Write-UserLine ''
                        Write-UserLine "This tool can put $(Format-Count $repairs.Count 'thing') right itself, if you agree. Run:  $again"
                    }
                }

                return (Get-PrereqExitCode -Result $results)
            }

            'fix' {
                $arguments = @{}
                if ($ConfigPath) { $arguments['ConfigPath'] = $ConfigPath }
                if ($Name) { $arguments['Name'] = $Name }
                return (Repair-PinnedSyncPrerequisite @arguments)
            }

            default {
                Write-UserLine "There is no command '$Command'."
                Write-UserLine ''
                foreach ($line in $usage) { Write-UserLine $line }
                return 1
            }
        }
    }
    catch [System.OperationCanceledException] {
        Write-UserLine ''
        Write-UserLine "Stopped. $($_.Exception.Message)"
        return 1
    }
    catch {
        Write-UserLine ''
        Write-UserLine "Could not finish: $($_.Exception.Message)"
        return 1
    }
}
