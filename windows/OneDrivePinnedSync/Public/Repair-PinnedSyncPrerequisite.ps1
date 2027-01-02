function Repair-PinnedSyncPrerequisite {
    <#
    .SYNOPSIS
    Runs the check, offers to put right what this tool can put right itself, and does it
    if you agree.

    .DESCRIPTION
    Interactive. It runs the same check as Get-PinnedSyncPrerequisite and lists what it
    could do about the results:

      - install what is missing inside a Linux distribution (rsync, the OpenSSH client,
        OpenVPN). That runs apt-get as root inside the distribution, so it works in
        Debian, Ubuntu and their relatives;
      - install WSL with Ubuntu, where there is no Linux distribution yet;
      - stop a Linux distribution that does not answer, so that it starts afresh.

    Nothing is done before you have said yes. Afterwards it runs the check again and
    shows the report.

    What it cannot do itself (the commands for the Linux host, the files OneDrive has
    not downloaded) stays in the report, each with its own fix.

    .PARAMETER ConfigPath
    The settings file. Defaults to %APPDATA%\onedrive-pinned-sync\config.json.

    .PARAMETER Name
    Check only this configuration (the checks of the computer itself are always made).

    .OUTPUTS
    The exit code of the check that was made last: 0 ready, 1 action needed, 2 blocked.

    .EXAMPLE
    Repair-PinnedSyncPrerequisite
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string] $ConfigPath,
        [string] $Name
    )

    $arguments = @{}
    if ($ConfigPath) { $arguments['ConfigPath'] = $ConfigPath }
    if ($Name) { $arguments['Name'] = $Name }

    Write-UserLine 'Checking this computer and the configurations...'
    $results = @(Get-PinnedSyncPrerequisite @arguments)
    $repairs = @(Get-PendingRepair -Result $results)

    if ($repairs.Count -eq 0) {
        $open = @($results | Where-Object { [string]$_.Status -eq 'ActionNeeded' -or [string]$_.Status -eq 'Blocked' })
        if ($open.Count -eq 0) {
            Write-UserLine 'Everything is ready. There is nothing to put right.'
            return 0
        }
        Write-UserLine ''
        Write-UserLine 'Nothing of what is wrong can be put right by this tool itself. What is left is for you:'
        foreach ($item in $open) {
            $about = [string]$item.Name
            if ([string]$item.Configuration -ne '') { $about = "$($item.Configuration): $about" }
            Write-UserLine "  $about"
            foreach ($detail in @($item.Detail | Select-Object -First 1)) { Write-UserLine "    $detail" }
            if ($item.Fix) { Write-UserLine "    Fix: $($item.Fix)" }
        }
        return (Get-PrereqExitCode -Result $results)
    }

    Write-UserLine ''
    Write-UserLine "This tool can put $(Format-Count $repairs.Count 'thing') right itself:"
    Show-RepairList -Repair $repairs
    Write-UserLine ''
    if (-not (Read-UserConfirm -Prompt 'Do that now?' -Default $true)) {
        throw (New-CancelException -Reason 'Nothing was changed.')
    }

    foreach ($repair in $repairs) {
        Write-UserLine ''
        [void](Invoke-Repair -Repair $repair)
    }

    Write-UserLine ''
    Write-UserLine 'Checking again...'
    Write-UserLine ''
    $results = @(Get-PinnedSyncPrerequisite @arguments)
    foreach ($line in @(Format-PinnedSyncReport -Result $results)) { Write-UserLine $line }
    return (Get-PrereqExitCode -Result $results)
}
