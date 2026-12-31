function Read-PinnedSyncConfig {
    <#
    .SYNOPSIS
    Reads and validates the onedrive-pinned-sync config file.

    .DESCRIPTION
    The config file is JSON and lives outside the repository (see windows/config.example.json
    for the format). This function never throws for a missing or malformed file; it reports
    what is wrong in the Problems property so every problem can be shown at once.

    .PARAMETER Path
    The config file to read.

    .OUTPUTS
    An object with Exists, IsValid, Problems and the settings: Source, RemoteHost,
    RemotePort, RemoteUser, WslDistribution and Exclude.

    .EXAMPLE
    Read-PinnedSyncConfig -Path "$env:APPDATA\onedrive-pinned-sync\config.json"
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string] $Path
    )

    $problems = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $config = [ordered]@{
        Path            = $Path
        Exists          = $false
        IsValid         = $false
        Problems        = @()
        Source          = ''
        RemoteHost      = ''
        RemotePort      = 22
        RemoteUser      = ''
        WslDistribution = ''
        Exclude         = @($script:DefaultExclude)
    }

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $config.Problems = @('The config file does not exist.')
        return [pscustomobject]$config
    }
    $config.Exists = $true

    $data = $null
    try {
        $data = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        $config.Problems = @("The config file is not valid JSON: $($_.Exception.Message)")
        return [pscustomobject]$config
    }
    if ($null -eq $data -or $data -isnot [System.Management.Automation.PSCustomObject]) {
        $config.Problems = @('The config file must contain a JSON object.')
        return [pscustomobject]$config
    }

    # source
    $source = Get-PropertyValue $data 'source'
    if ($source -is [string] -and $source.Trim() -ne '') {
        $config.Source = $source.Trim().TrimEnd('\', '/')
    }
    else {
        $problems.Add('"source" must be the full path of the OneDrive-synced folder to push.')
    }

    # remote
    $remote = Get-PropertyValue $data 'remote'
    $remoteHost = Get-PropertyValue $remote 'host'
    if ($remoteHost -is [string] -and $remoteHost -match '^[A-Za-z0-9][A-Za-z0-9.:_-]*$') {
        $config.RemoteHost = $remoteHost
    }
    else {
        $problems.Add('"remote.host" must be a host name or IP address.')
    }

    $remoteUser = Get-PropertyValue $remote 'user'
    if ($remoteUser -is [string] -and $remoteUser -match '^[A-Za-z_][A-Za-z0-9._-]*$') {
        $config.RemoteUser = $remoteUser
    }
    else {
        $problems.Add('"remote.user" must be the account name on the Linux host.')
    }

    $remotePort = Get-PropertyValue $remote 'port' 22
    $portNumber = 0
    if ([int]::TryParse([string]$remotePort, [ref]$portNumber) -and $portNumber -ge 1 -and $portNumber -le 65535) {
        $config.RemotePort = $portNumber
    }
    else {
        $problems.Add('"remote.port" must be a number from 1 to 65535.')
    }

    # wsl
    $distribution = Get-PropertyValue (Get-PropertyValue $data 'wsl') 'distribution' ''
    if ($null -eq $distribution) { $distribution = '' }
    if ($distribution -is [string] -and $distribution -match '^[A-Za-z0-9._-]*$') {
        $config.WslDistribution = $distribution
    }
    else {
        $problems.Add('"wsl.distribution" must be the name of an installed WSL distribution, or empty for the default.')
    }

    # exclude
    $excludeProperty = $data.PSObject.Properties['exclude']
    if ($null -ne $excludeProperty) {
        $patterns = @($excludeProperty.Value)
        $notText = @($patterns | Where-Object { $_ -isnot [string] })
        if ($notText.Count -gt 0) {
            $problems.Add('"exclude" must be a list of text patterns.')
        }
        else {
            $patternProblems = @(Get-ExcludePatternProblem -Pattern ([string[]]$patterns))
            foreach ($item in $patternProblems) { $problems.Add($item) }
            if ($patternProblems.Count -eq 0) { $config.Exclude = [string[]]$patterns }
        }
    }

    $config.Problems = $problems.ToArray()
    $config.IsValid = ($problems.Count -eq 0)
    return [pscustomobject]$config
}
