# The settings file. It is written only by this tool; nobody is expected to edit it.
#
# Each Get-*Problem function returns '' when a value is fine, or a sentence saying what is
# wrong with it. The same rules are used when the person types a value and when the file
# is read back, so the file can never hold something the tool would not have accepted.

function Get-NameProblem {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    if ($Value -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$') {
        return 'Use letters, digits, dots, dashes and underscores, starting with a letter or digit (63 characters at most).'
    }
    return ''
}

function Get-HostProblem {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    if ($Value -notmatch '^[A-Za-z0-9][A-Za-z0-9.:_-]{0,252}$') {
        return 'Type a host name or an IP address, without a user name or a port.'
    }
    return ''
}

function Get-PortProblem {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    $number = 0
    if (-not ([int]::TryParse([string]$Value, [ref]$number)) -or $number -lt 1 -or $number -gt 65535) {
        return 'Type a port number from 1 to 65535.'
    }
    return ''
}

function Get-UserProblem {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    if ($Value -notmatch '^[A-Za-z_][A-Za-z0-9._-]{0,63}$') {
        return 'Type the account name you sign in with on the Linux host.'
    }
    return ''
}

function ConvertTo-RemotePath {
    # '~/copies/team/' and 'copies/team' mean the same folder; keep one spelling.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    $path = ([string]$Value).Trim()
    if ($path.StartsWith('~/')) { $path = $path.Substring(2) }
    while ($path.Length -gt 1 -and $path.EndsWith('/')) { $path = $path.Substring(0, $path.Length - 1) }
    return $path
}

function Get-RemotePathProblem {
    # The copy deletes whatever is in the destination but not in the source, and the SSH
    # key is allowed to write anywhere inside it. So the destination must be a folder of
    # its own, never a home folder or a settings folder.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    $path = ConvertTo-RemotePath -Value $Value
    if ($path -notmatch '^/?[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$') {
        return 'Use a folder path made of letters, digits, dots, dashes and underscores, with / between folders and no spaces.'
    }

    $parts = @($path.TrimStart('/') -split '/')
    if (@($parts | Where-Object { $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) {
        return 'The path cannot contain . or .. as a folder name.'
    }
    if ($path.StartsWith('/')) {
        if ($parts.Count -lt 2) { return 'An absolute path needs at least two levels, for example /srv/copies.' }
    }
    elseif ($parts[0].StartsWith('.')) {
        return 'Choose a folder that does not start with a dot; those hold settings.'
    }
    return ''
}

function Get-DistributionProblem {
    # Empty means "not chosen yet", which is allowed until SSH is set up.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    if ($Value -notmatch '^[A-Za-z0-9._-]{0,64}$') {
        return 'The name of a WSL distribution can only contain letters, digits, dots, dashes and underscores.'
    }
    return ''
}

function ConvertFrom-ConfigurationData {
    # Turns one entry of the settings file into a configuration object, or reports why not.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()] $Data
    )

    $problems = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $configuration = [ordered]@{
        Name            = ''
        Source          = ''
        Library         = ''
        RemoteHost      = ''
        RemotePort      = 22
        RemoteUser      = ''
        RemotePath      = ''
        WslDistribution = ''
        Exclude         = @($script:DefaultExclude)
        # The address the Linux host has on a VPN; '' when the VPN add-on is not used.
        VpnAddress      = ''
    }

    if ($null -eq $Data -or $Data -isnot [System.Management.Automation.PSCustomObject]) {
        return [pscustomobject]@{ Configuration = $null; Problems = @('An entry is not a configuration.') }
    }

    $name = Get-PropertyValue $Data 'name'
    if ($name -is [string] -and (Get-NameProblem -Value $name) -eq '') { $configuration.Name = $name }
    else { $problems.Add('A configuration has no usable name.') }
    $label = "Configuration '$($configuration.Name)'"

    $source = Get-PropertyValue $Data 'source'
    if ($source -is [string] -and $source.Trim() -ne '') { $configuration.Source = $source.Trim().TrimEnd('\', '/') }
    else { $problems.Add("$label has no source folder.") }

    $library = Get-PropertyValue $Data 'library' ''
    if ($library -is [string]) { $configuration.Library = $library.TrimEnd('\', '/') }

    $remote = Get-PropertyValue $Data 'remote'
    $remoteHost = Get-PropertyValue $remote 'host'
    if ($remoteHost -is [string] -and (Get-HostProblem -Value $remoteHost) -eq '') { $configuration.RemoteHost = $remoteHost }
    else { $problems.Add("$label has no usable Linux host.") }

    $remotePort = Get-PropertyValue $remote 'port' 22
    if ((Get-PortProblem -Value ([string]$remotePort)) -eq '') { $configuration.RemotePort = [int][string]$remotePort }
    else { $problems.Add("$label has no usable SSH port.") }

    $remoteUser = Get-PropertyValue $remote 'user'
    if ($remoteUser -is [string] -and (Get-UserProblem -Value $remoteUser) -eq '') { $configuration.RemoteUser = $remoteUser }
    else { $problems.Add("$label has no usable Linux account.") }

    $remotePath = Get-PropertyValue $remote 'path'
    if ($remotePath -is [string] -and (Get-RemotePathProblem -Value $remotePath) -eq '') {
        $configuration.RemotePath = ConvertTo-RemotePath -Value $remotePath
    }
    else { $problems.Add("$label has no usable destination folder.") }

    $distribution = Get-PropertyValue (Get-PropertyValue $Data 'wsl') 'distribution' ''
    if ($null -eq $distribution) { $distribution = '' }
    if ($distribution -is [string] -and (Get-DistributionProblem -Value $distribution) -eq '') {
        $configuration.WslDistribution = $distribution
    }
    else { $problems.Add("$label has no usable WSL distribution name.") }

    $address = Get-PropertyValue (Get-PropertyValue $Data 'vpn') 'address' ''
    if ($null -eq $address) { $address = '' }
    if ($address -is [string] -and ($address -eq '' -or (Get-AddressProblem -Value $address) -eq '')) {
        $configuration.VpnAddress = $address
    }
    else { $problems.Add("$label has no usable address for its Linux host on the VPN.") }

    $excludeProperty = $Data.PSObject.Properties['exclude']
    if ($null -ne $excludeProperty) {
        $patterns = @($excludeProperty.Value)
        if (@($patterns | Where-Object { $_ -isnot [string] }).Count -gt 0 -or
            @(Get-ExcludePatternProblem -Pattern ([string[]]$patterns)).Count -gt 0) {
            $problems.Add("$label has a list of skipped names that cannot be used.")
        }
        else {
            $configuration.Exclude = [string[]]$patterns
        }
    }

    return [pscustomobject]@{
        Configuration = [pscustomobject]$configuration
        Problems      = $problems.ToArray()
    }
}

function ConvertTo-ConfigurationData {
    # The shape one configuration has in the settings file.
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param(
        [Parameter(Mandatory = $true)] $Configuration
    )

    $data = [ordered]@{
        name    = [string]$Configuration.Name
        source  = [string]$Configuration.Source
        library = [string]$Configuration.Library
        remote  = [ordered]@{
            host = [string]$Configuration.RemoteHost
            port = [int]$Configuration.RemotePort
            user = [string]$Configuration.RemoteUser
            path = [string]$Configuration.RemotePath
        }
        wsl     = [ordered]@{
            distribution = [string]$Configuration.WslDistribution
        }
        exclude = [string[]]@($Configuration.Exclude)
    }
    # Only where the VPN add-on is used. The profile and what it signs in with are not
    # settings: they are kept inside the Linux distribution, for root only.
    $address = [string](Get-PropertyValue $Configuration 'VpnAddress' '')
    if ($address -ne '') { $data['vpn'] = [ordered]@{ address = $address } }
    return $data
}

function Read-PinnedSyncConfigFile {
    # Never throws for a missing or damaged file; Problems says what is wrong.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    $result = [ordered]@{
        Path           = $Path
        Exists         = $false
        IsValid        = $true
        Problems       = @()
        Configurations = @()
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [pscustomobject]$result
    }
    $result.Exists = $true

    $data = $null
    try {
        $data = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        $result.IsValid = $false
        $result.Problems = @("The settings file cannot be read: $($_.Exception.Message)")
        return [pscustomobject]$result
    }
    if ($null -eq $data -or $data -isnot [System.Management.Automation.PSCustomObject]) {
        $result.IsValid = $false
        $result.Problems = @('The settings file does not have the expected layout.')
        return [pscustomobject]$result
    }

    $version = [string](Get-PropertyValue $data 'version' '')
    if ($version -ne [string]$script:ConfigVersion) {
        $result.IsValid = $false
        $result.Problems = @("The settings file was written by a different version of this tool (layout '$version').")
        return [pscustomobject]$result
    }

    $problems = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $configurations = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $seen = @{}
    foreach ($entry in @(Get-PropertyValue $data 'configurations' @())) {
        $converted = ConvertFrom-ConfigurationData -Data $entry
        foreach ($problem in @($converted.Problems)) { $problems.Add($problem) }
        if ($null -eq $converted.Configuration -or @($converted.Problems).Count -gt 0) { continue }

        $key = $converted.Configuration.Name.ToLowerInvariant()
        if ($seen.ContainsKey($key)) {
            $problems.Add("There are two configurations called '$($converted.Configuration.Name)'.")
            continue
        }
        $seen[$key] = $true
        $configurations.Add($converted.Configuration)
    }

    $result.Configurations = $configurations.ToArray()
    $result.Problems = $problems.ToArray()
    $result.IsValid = ($problems.Count -eq 0)
    return [pscustomobject]$result
}

function Save-PinnedSyncConfigFile {
    # Writes the whole settings file in one step, so it is never left half-written.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Configuration
    )

    $entries = @(
        foreach ($item in @($Configuration)) {
            if ($null -ne $item) { ConvertTo-ConfigurationData -Configuration $item }
        }
    )
    $document = [ordered]@{
        version        = $script:ConfigVersion
        configurations = $entries
    }
    $json = ($document | ConvertTo-Json -Depth 6) + "`n"

    $folder = Split-Path -Parent $Path
    if ($folder -and -not (Test-Path -LiteralPath $folder -PathType Container)) {
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
    }

    $temporary = "$Path.new"
    $encoding = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($temporary, $json, $encoding)
    Move-Item -LiteralPath $temporary -Destination $Path -Force
}

function Get-ValidConfigFile {
    # The settings file, or an error that says what is wrong with it.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()] [string] $ConfigPath
    )

    if (-not $ConfigPath) { $ConfigPath = Get-PinnedSyncDefaultConfigPath }
    $file = Read-PinnedSyncConfigFile -Path $ConfigPath
    if (-not $file.IsValid) {
        throw ("The settings file at $ConfigPath cannot be used. " + (@($file.Problems) -join ' ') +
            ' Move that file somewhere else, then add your configurations again with: pinned-sync add')
    }
    return $file
}

function Find-Configuration {
    # The configuration with this name, or an error that says which names exist.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] $File,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    $all = @($File.Configurations)
    $found = @($all | Where-Object { [string]$_.Name -eq $Name })
    if ($found.Count -gt 0) { return $found[0] }

    if ($all.Count -eq 0) {
        throw "There is no configuration called '$Name'. There are none yet; add one with:  pinned-sync add"
    }
    throw "There is no configuration called '$Name'. The configurations are: $(@($all | ForEach-Object { $_.Name }) -join ', ')."
}

function Resolve-ConfigurationName {
    # Works out which configuration a command is about when no name was given: the only
    # one there is, or the one the person picks from a list.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $File,
        [AllowEmptyString()] [string] $Name = ''
    )

    if ($Name -ne '') { return [string](Find-Configuration -File $File -Name $Name).Name }

    $names = @($File.Configurations | ForEach-Object { [string]$_.Name })
    if ($names.Count -eq 0) { throw 'There are no configurations yet. Add one with:  pinned-sync add' }
    if ($names.Count -eq 1) { return $names[0] }

    Write-UserLine 'Which configuration?'
    return $names[(Read-UserChoice -Option $names)]
}

function ConvertTo-FolderPath {
    # A folder path without a trailing separator, except where that is the whole path
    # (C:\ or /).
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    $trimmed = $Path.TrimEnd('\', '/')
    if ($trimmed -eq '' -or $trimmed -match '^[A-Za-z]:$') { return $Path }
    return $trimmed
}

function Find-Spelling {
    # The entry of a list that equals a name, capitals aside, in the list's own spelling;
    # or '' when there is none. (Casting an empty pipeline to [string] gives $null, not '',
    # so this is done with a loop.)
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $List,
        [AllowEmptyString()] [string] $Name = ''
    )

    foreach ($item in @($List)) {
        if ($null -ne $item -and $item -eq $Name) { return [string]$item }
    }
    return ''
}
