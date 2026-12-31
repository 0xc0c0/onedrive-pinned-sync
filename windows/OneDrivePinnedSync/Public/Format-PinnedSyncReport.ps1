function Format-PinnedSyncReport {
    <#
    .SYNOPSIS
    Turns prerequisite results into a plain-text status report.

    .PARAMETER Result
    The objects from Get-PinnedSyncPrerequisite.

    .PARAMETER Redact
    Replaces values that identify this computer or its owner (folder paths, host names,
    the Windows user and computer names) with <redacted>, for a report you intend to
    share. Read the result before posting it anyway.

    .OUTPUTS
    The report, one string per line.

    .EXAMPLE
    Get-PinnedSyncPrerequisite | Format-PinnedSyncReport -Redact
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]] $Result,

        [switch] $Redact
    )

    begin {
        $all = New-Object -TypeName 'System.Collections.Generic.List[object]'
    }
    process {
        foreach ($item in @($Result)) {
            if ($null -ne $item) { $all.Add($item) }
        }
    }
    end {
        $label = @{
            'OK'           = '[  OK   ]'
            'Warning'      = '[WARNING]'
            'ActionNeeded' = '[ACTION ]'
            'Blocked'      = '[BLOCKED]'
            'Skipped'      = '[SKIPPED]'
        }
        $indent = ' ' * 10

        $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $lines.Add('onedrive-pinned-sync prerequisite check (read-only: nothing on this computer is changed)')
        $lines.Add('')

        $tally = @{ 'OK' = 0; 'Warning' = 0; 'ActionNeeded' = 0; 'Blocked' = 0; 'Skipped' = 0 }
        foreach ($item in $all) {
            $status = [string]$item.Status
            $tally[$status]++
            $lines.Add("$($label[$status]) $($item.Name)")
            foreach ($detail in @($item.Detail)) { $lines.Add("$indent$detail") }
            if ($item.Fix) { $lines.Add("${indent}Fix: $($item.Fix)") }
        }

        $lines.Add('')
        $lines.Add("Summary: $($tally['OK']) OK, $($tally['Warning']) warning, $($tally['ActionNeeded']) need action, $($tally['Blocked']) blocked, $($tally['Skipped']) skipped.")
        if ($tally['Blocked'] -gt 0) {
            $lines.Add('Result: blocked. This computer cannot run onedrive-pinned-sync as it is set up.')
        }
        elseif ($tally['ActionNeeded'] -gt 0) {
            $lines.Add('Result: not ready. Work through the items marked ACTION, then run the check again.')
        }
        else {
            $lines.Add('Result: ready.')
        }

        if (-not $Redact) { return $lines.ToArray() }

        # Longest values first, so a path is replaced before a user name inside it.
        $secrets = New-Object -TypeName 'System.Collections.Generic.List[string]'
        foreach ($item in $all) {
            foreach ($value in @($item.Sensitive)) { if ($value) { $secrets.Add([string]$value) } }
        }
        foreach ($value in @($env:USERPROFILE, $env:USERNAME, $env:COMPUTERNAME, $env:USERDOMAIN)) {
            if ($value) { $secrets.Add([string]$value) }
        }
        $ordered = @($secrets | Where-Object { $_.Length -ge 3 } | Sort-Object -Unique | Sort-Object -Property Length -Descending)

        return @(
            foreach ($line in $lines) {
                $text = $line
                foreach ($secret in $ordered) {
                    $text = [regex]::Replace($text, [regex]::Escape($secret), '<redacted>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
                }
                $text
            }
        )
    }
}
