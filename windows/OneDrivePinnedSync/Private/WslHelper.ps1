# Everything this tool does inside the Linux distribution goes through one shell script,
# Resources/pinned-sync-wsl.sh. The request, its values and the script all reach "sh -s"
# on standard input. Nothing that varies is put on wsl.exe's command line, which does not
# pass on a value with a space in it reliably: and the folders OneDrive syncs usually have
# spaces in their names. The script answers with lines of the form @@name=value.

function Get-WslHelperText {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($script:WslHelperText -eq '') {
        $path = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Resources') -ChildPath 'pinned-sync-wsl.sh'
        # The shell needs Unix line endings, whatever the checkout produced.
        $script:WslHelperText = [System.IO.File]::ReadAllText($path).Replace("`r`n", "`n")
    }
    return $script:WslHelperText
}

function ConvertTo-ShellWord {
    # Quotes one value for a POSIX shell. Between single quotes nothing has a special
    # meaning, so the value arrives exactly as it is.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Value
    )

    if ($Value -match '[\x00-\x1F\x7F]') {
        throw 'A value that holds a line break or another control character cannot be passed to the Linux distribution.'
    }
    return "'" + $Value.Replace("'", "'\''") + "'"
}

function Get-WslHelperInput {
    # What the shell inside WSL reads: a line that does nothing, one line that sets the
    # request and its values, then the helper script, which acts on them.
    #
    # The line that does nothing is there for Windows PowerShell. Where the console uses
    # UTF-8, the .NET Framework puts a byte order mark in front of whatever is sent to a
    # program (see Invoke-NativeCommand). A shell takes the mark for the start of a word.
    # Stuck to ":", it makes the name of a command that does not exist, and the complaint
    # about that goes nowhere; the lines after it are read as they were written. Without
    # the mark, ":" does nothing.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Verb,
        [AllowEmptyCollection()] [string[]] $Argument = @(),
        # Values the script reads under names that start with PINNED_SYNC_.
        [hashtable] $Setting = @{}
    )

    $words = @(@($Verb) + @($Argument) | ForEach-Object { ConvertTo-ShellWord -Value ([string]$_) })
    $text = ": 2>/dev/null`n" + 'set -- ' + ($words -join ' ') + "`n"
    foreach ($name in @($Setting.Keys | Sort-Object)) {
        if ([string]$name -cnotmatch '^PINNED_SYNC_[A-Z_]+$') { throw "This is not a setting of the helper script: $name" }
        $text += [string]$name + '=' + (ConvertTo-ShellWord -Value ([string]$Setting[$name])) + "`n"
    }
    return ($text + (Get-WslHelperText))
}

function Get-ReceiveScriptText {
    # The script that the setup commands put on the Linux host (see
    # Resources/pinned-sync-receive.sh). The commands carry it between single quotes, and
    # are pasted into shells that act on an exclamation mark, so it may hold neither.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($script:ReceiveScriptText -eq '') {
        $path = Join-Path -Path (Join-Path -Path $script:ModuleRoot -ChildPath 'Resources') -ChildPath 'pinned-sync-receive.sh'
        $text = [System.IO.File]::ReadAllText($path).Replace("`r`n", "`n").TrimEnd("`n")
        if ($text.Contains("'") -or $text.Contains('!')) {
            throw 'The script for the Linux host holds a single quote or an exclamation mark, which the setup commands cannot carry.'
        }
        $script:ReceiveScriptText = $text
    }
    return $script:ReceiveScriptText
}

function Invoke-WslHelper {
    # Runs one request of the helper script and sorts its answer into named values.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()] [string] $Distribution = '',
        [Parameter(Mandatory = $true)] [string] $Verb,
        [AllowEmptyCollection()] [string[]] $Argument = @(),
        [ValidateRange(1, 604800)] [int] $TimeoutSeconds = 90,
        # Called with each line of the answer as it arrives, for a request that takes long.
        [AllowNull()] [scriptblock] $OnLine = $null,
        # Run the request as root inside the distribution. From Windows that needs no
        # password: whoever may use the Windows account may be root in its distributions.
        [switch] $AsRoot,
        # More values for the script, under names that start with PINNED_SYNC_.
        [hashtable] $Setting = @{}
    )

    $arguments = @()
    if ($Distribution -ne '') { $arguments += @('--distribution', $Distribution) }
    if ($AsRoot) { $arguments += @('--user', 'root') }
    $arguments += @('--exec', 'sh', '-s')

    # Standard input is kept open while the request runs, and the script is told so: it
    # then ends rsync as soon as this side goes away (see GUARD in the script). It is also
    # told which form of the setup on the Linux host this version of the tool makes.
    $settings = @{ PINNED_SYNC_GUARD = '1'; PINNED_SYNC_HOST_SETUP = [string]$script:HostSetupVersion }
    foreach ($name in @($Setting.Keys)) { $settings[[string]$name] = [string]$Setting[$name] }
    $call = @{
        ArgumentList   = $arguments
        InputText      = (Get-WslHelperInput -Verb $Verb -Argument $Argument -Setting $settings)
        TimeoutSeconds = $TimeoutSeconds
        HoldInput      = $true
    }
    if ($null -ne $OnLine) { $call['OnOutputLine'] = $OnLine }
    $run = Invoke-Wsl @call

    $values = @{}
    $other = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($line in @($run.Output)) {
        if ([string]$line -cmatch '^@@([a-z]+)=(.*)$') {
            $key = [string]$Matches[1]
            if (-not $values.ContainsKey($key)) {
                $values[$key] = New-Object -TypeName 'System.Collections.Generic.List[string]'
            }
            $values[$key].Add([string]$Matches[2])
        }
        else {
            $other.Add([string]$line)
        }
    }

    return [pscustomobject]@{
        ExitCode = [int]$run.ExitCode
        TimedOut = [bool]$run.TimedOut
        Values   = $values
        Other    = $other.ToArray()
    }
}

function Get-HelperValue {
    # The first value the helper gave under a name, or the default.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] $Result,
        [Parameter(Mandatory = $true, Position = 1)] [string] $Name,
        [Parameter(Position = 2)] [AllowEmptyString()] [string] $Default = ''
    )

    if ($Result.Values.ContainsKey($Name)) { return [string]$Result.Values[$Name][0] }
    return $Default
}

function Get-HelperValueList {
    # Every value the helper gave under a name.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] $Result,
        [Parameter(Mandatory = $true, Position = 1)] [string] $Name
    )

    if ($Result.Values.ContainsKey($Name)) { return $Result.Values[$Name].ToArray() }
    return @()
}

function Get-HelperFailure {
    # One sentence for a request that did not work.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] $Result
    )

    if ($Result.TimedOut) { return 'The Linux distribution did not answer in time.' }
    $message = Get-HelperValue $Result 'error'
    if ($message -ne '') { return $message }
    $lines = @($Result.Other | Select-Object -First 3)
    if ($lines.Count -gt 0) { return ($lines -join ' ') }
    return "The Linux distribution could not run the request (exit code $($Result.ExitCode))."
}

function Get-WslToolStatus {
    # Asks a Linux distribution which of the needed tools it has.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Distribution
    )

    $probe = Invoke-WslHelper -Distribution $Distribution -Verb 'probe'
    $answered = (-not $probe.TimedOut) -and ($probe.ExitCode -eq 0) -and ((Get-HelperValue $probe 'probe') -eq 'complete')
    $found = @(Get-HelperValueList $probe 'tool')
    $missing = @()
    if ($answered) {
        $missing = @($script:WslTool | Where-Object { $found -notcontains $_ })
    }

    return [pscustomobject]@{
        Distribution = $Distribution
        Answered     = $answered
        TimedOut     = [bool]$probe.TimedOut
        Missing      = $missing
        # The package manager this tool can install what is missing with; '' when the
        # distribution has another one.
        Manager      = (Get-HelperValue $probe 'manager')
        Output       = @($probe.Other)
    }
}

function Get-UsableDistribution {
    # The registered Linux distributions a person could work in, default first.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    # Not the ones other programs keep for themselves, and not one whose name could not be
    # written into the settings file.
    $usable = @(Get-WslDistribution | Where-Object {
            [string]$_.Name -notmatch $script:InternalDistributionPattern -and (Get-DistributionProblem -Value ([string]$_.Name)) -eq ''
        })
    return @(@($usable | Where-Object { $_.IsDefault }) + @($usable | Where-Object { -not $_.IsDefault }))
}
