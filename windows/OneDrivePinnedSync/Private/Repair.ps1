# What this tool can put right itself when a check finds it wrong. A check only describes
# such a repair (New-Repair); nothing is done until the person has agreed, and then
# Invoke-Repair does it and says how it went.
#
#   Packages     install what is missing inside a Linux distribution, with apt-get, as root
#   InstallWsl   install WSL with the Linux distribution Ubuntu
#   Terminate    stop a Linux distribution that does not answer, so that it starts afresh

function Get-WslPackageName {
    # The packages that hold the given tools, each once, in a fixed order.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Tool
    )

    $wanted = @(
        foreach ($item in @($Tool)) {
            if ($item -and $script:WslPackage.ContainsKey($item)) { [string]$script:WslPackage[$item] }
        }
    )
    return @('rsync', 'openssh-client', 'openvpn' | Where-Object { $wanted -contains $_ })
}

function New-Repair {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory object; changes nothing.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [ValidateSet('Packages', 'InstallWsl', 'Terminate')] [string] $Kind,
        [string] $Distribution = '',
        [AllowEmptyCollection()] [string[]] $Package = @()
    )

    $title = ''
    $effect = ''
    switch ($Kind) {
        'Packages' {
            $title = "Install $($Package -join ' and ') in the Linux distribution '$Distribution'"
            $effect = "Runs apt-get as root inside '$Distribution'. It downloads the packages from the distribution's own sources."
        }
        'InstallWsl' {
            $title = 'Install WSL with the Linux distribution Ubuntu'
            $effect = 'Runs:  wsl --install -d Ubuntu   Windows asks for an administrator''s consent. Ubuntu then asks you to make up a user name and a password for Linux; when it shows a prompt that ends in $, type exit to come back here.'
        }
        'Terminate' {
            $title = "Stop the Linux distribution '$Distribution', so that it starts afresh"
            $effect = "Runs:  wsl --terminate $Distribution   Whatever is running inside '$Distribution' stops."
        }
    }

    return [pscustomobject]@{
        Kind         = $Kind
        Distribution = $Distribution
        Package      = @($Package)
        # Two checks can ask for the same repair; it is offered and done once.
        Key          = (@($Kind, $Distribution) + @($Package)) -join '|'
        Title        = $title
        Effect       = $effect
    }
}

function Get-PendingRepair {
    # The repairs that the results of a check ask for, each once, in the order of the checks.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Result
    )

    $seen = @{}
    foreach ($item in @($Result)) {
        foreach ($repair in @(Get-PropertyValue $item 'Repair' @())) {
            if ($null -eq $repair) { continue }
            $key = [string]$repair.Key
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $repair
        }
    }
}

function Get-PrereqExitCode {
    # What a check amounts to: 0 ready, 1 action needed, 2 blocked.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Result
    )

    $statuses = @($Result | ForEach-Object { [string]$_.Status })
    if ($statuses -contains 'Blocked') { return 2 }
    if ($statuses -contains 'ActionNeeded') { return 1 }
    return 0
}

function Install-WslPackage {
    # Installs packages inside a Linux distribution, as root. Ok says whether apt-get
    # reported success; Problem holds what it said when it did not.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Distribution,
        [Parameter(Mandatory = $true)] [string[]] $Package
    )

    # apt-get can be quiet for a while. A line now and then shows that it is still at it.
    $script:RepairClock = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $run = Invoke-WslHelper -Distribution $Distribution -AsRoot -Verb 'install' -Argument $Package -TimeoutSeconds 1800 -OnLine {
            $clock = $script:RepairClock
            if ($null -ne $clock -and $clock.Elapsed.TotalSeconds -ge $script:ProgressEverySeconds) {
                Write-UserLine '  ... still working'
                $clock.Restart()
            }
        }
    }
    finally {
        $script:RepairClock = $null
    }

    $codes = @(Get-HelperValueList $run 'installed')
    $ok = (-not $run.TimedOut) -and ($run.ExitCode -eq 0) -and ($codes.Count -gt 0) -and ([string]$codes[$codes.Count - 1] -eq '0')
    $problem = @()
    if (-not $ok) {
        if ($run.TimedOut -or $run.ExitCode -ne 0 -or $codes.Count -eq 0) {
            $problem = @(Get-HelperFailure $run)
        }
        else {
            $problem = @(Get-HelperValueList $run 'note' | Where-Object { $_ } | Select-Object -Last 5)
        }
    }
    return [pscustomobject]@{
        Ok      = $ok
        Problem = $problem
    }
}

function Invoke-Repair {
    # Does one repair, says how it went, and returns whether it worked. Only called after
    # the person has agreed to it.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] $Repair
    )

    $distribution = [string]$Repair.Distribution
    switch ([string]$Repair.Kind) {
        'Packages' {
            $packages = [string[]]@($Repair.Package)
            Write-UserLine "Installing $($packages -join ' and ') in '$distribution'. This can take a few minutes..."
            $result = Install-WslPackage -Distribution $distribution -Package $packages
            if ($result.Ok) {
                Write-UserLine '  Installed.'
                return $true
            }
            Write-UserLine '  That did not work:'
            foreach ($line in @($result.Problem)) { Write-UserLine "    $line" }
            return $false
        }
        'InstallWsl' {
            Write-UserLine 'Running:  wsl --install -d Ubuntu'
            $code = Invoke-ConsoleProgram -FilePath 'wsl.exe' -ArgumentList @('--install', '-d', 'Ubuntu')
            if ($code -ne 0) {
                Write-UserLine "  wsl.exe ended with code $code. If it asked for an administrator, run it from an administrator PowerShell window."
                return $false
            }
            if (@(Get-UsableDistribution).Count -eq 0) {
                Write-UserLine '  WSL is installed, but Ubuntu is not set up yet. Restart Windows, then run this again.'
                return $false
            }
            Write-UserLine '  Installed.'
            return $true
        }
        'Terminate' {
            Write-UserLine "Stopping '$distribution'..."
            $run = Invoke-Wsl -ArgumentList @('--terminate', $distribution) -TimeoutSeconds 60
            if ($run.TimedOut -or $run.ExitCode -ne 0) {
                Write-UserLine '  That did not work:'
                foreach ($line in @($run.Output | Select-Object -First 3)) { Write-UserLine "    $line" }
                Write-UserLine '  In a terminal run:  wsl --shutdown   which stops every Linux distribution.'
                return $false
            }
            Write-UserLine '  Stopped. It starts again by itself when it is next used.'
            return $true
        }
        default {
            Write-UserLine "There is no repair of the kind '$($Repair.Kind)'."
            return $false
        }
    }
}

function Show-RepairList {
    # The repairs on offer, numbered, each with what doing it means.
    [CmdletBinding()]
    param(
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Repair
    )

    $number = 0
    foreach ($item in @($Repair)) {
        $number++
        Write-UserLine ('  {0}) {1}' -f $number, $item.Title)
        Write-UserLine "     $($item.Effect)"
    }
}
