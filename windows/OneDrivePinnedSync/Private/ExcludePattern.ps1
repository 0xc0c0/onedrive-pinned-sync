# Exclude patterns are deliberately simple so that the check on Windows and rsync on the
# Linux side always agree on what is skipped: a pattern is matched, case-sensitively,
# against each single name in a path, and only * and ? are wildcards.

function Get-ExcludePatternProblem {
    # Returns one sentence per pattern that cannot be used. Empty output means all are fine.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Pattern
    )

    foreach ($item in @($Pattern)) {
        if ($null -eq $item -or $item.Trim() -eq '') {
            'An exclude pattern is empty.'
            continue
        }
        if ($item -ne $item.Trim()) {
            "Exclude pattern '$item' starts or ends with a space."
            continue
        }
        if ($item -match '[\\/\[\]`]') {
            "Exclude pattern '$item' may only use * and ? as wildcards and cannot contain / \ [ ] or a backtick."
            continue
        }
        if ($item.Contains('**') -or $item -eq '!' -or $item -match '^[-+] ') {
            "Exclude pattern '$item' uses rsync filter syntax, which is not supported."
        }
    }
}

function Test-ExcludedPath {
    # True when any single name in the relative path matches any pattern.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $RelativePath,
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Pattern
    )

    $patterns = @($Pattern | Where-Object { $_ })
    if ($patterns.Count -eq 0) { return $false }

    foreach ($name in ($RelativePath -split '[\\/]')) {
        if ($name -eq '') { continue }
        foreach ($item in $patterns) {
            if ($name -clike $item) { return $true }
        }
    }
    return $false
}
