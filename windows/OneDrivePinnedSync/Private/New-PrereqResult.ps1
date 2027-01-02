function New-PrereqResult {
    # Builds one line of the prerequisite report. It creates an object in memory only.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory object; changes nothing.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Id,
        [Parameter(Mandatory = $true)] [ValidateSet('OK', 'Warning', 'ActionNeeded', 'Blocked', 'Skipped')] [string] $Status,
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Detail,
        [string] $Fix = '',
        # Values in Detail or Fix that identify this computer or its owner (paths, host names).
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Sensitive,
        # The configuration the check is about; empty for a check of the computer itself.
        [AllowEmptyString()] [string] $Configuration = '',
        # What this tool could do about it itself, if the person agrees (see New-Repair).
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Repair
    )

    if (-not $script:PrereqCatalog.Contains($Id)) {
        throw "Unknown prerequisite check: $Id"
    }

    return [pscustomobject]@{
        Id            = $Id
        Name          = [string]$script:PrereqCatalog[$Id]
        Configuration = $Configuration
        Status        = $Status
        Detail        = @($Detail | Where-Object { $_ })
        Fix           = $Fix
        Sensitive     = @($Sensitive | Where-Object { $_ })
        Repair        = @($Repair | Where-Object { $null -ne $_ })
    }
}
