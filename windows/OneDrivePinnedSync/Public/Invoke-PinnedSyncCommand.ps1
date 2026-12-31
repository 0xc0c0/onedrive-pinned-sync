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
      check [name]    report whether this computer and the configurations are ready
      remove [name]   remove a configuration
      help            show the commands

    Where a name is left out and there are several configurations, it asks which one;
    check without a name covers all of them.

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
        [switch] $AsJson
    )

    $usage = @(
        'onedrive-pinned-sync'
        ''
        '  pinned-sync add             Add a configuration: choose a OneDrive-synced folder and where to copy it'
        '  pinned-sync list            Show the configurations'
        '  pinned-sync edit [name]     Change a configuration'
        '  pinned-sync ssh [name]      Set up, repair or test SSH inside WSL for a configuration'
        '  pinned-sync check [name]    Report whether this computer and the configurations are ready'
        '  pinned-sync remove [name]   Remove a configuration'
        '  pinned-sync help            Show this text'
        ''
        'Options'
        '  -ConfigPath <file>   Use another settings file than %APPDATA%\onedrive-pinned-sync\config.json'
        '  -Redact              With check: hide paths, host names and account names, for a report you will share'
        '  -AsJson              With check: write the results as JSON'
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

            'remove' {
                $file = Get-ValidConfigFile -ConfigPath $ConfigPath
                $target = Resolve-ConfigurationName -File $file -Name $Name
                Remove-PinnedSyncConfiguration -Name $target -ConfigPath $file.Path | Out-Null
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
                }

                $statuses = @($results | ForEach-Object { [string]$_.Status })
                if ($statuses -contains 'Blocked') { return 2 }
                if ($statuses -contains 'ActionNeeded') { return 1 }
                return 0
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
