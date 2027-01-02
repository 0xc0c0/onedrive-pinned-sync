# A stand-in, on a Linux computer, for the two computers the setup works with. Dot-source
# it from BeforeDiscovery (for Get-LabProblem) and from BeforeAll, after TestHelpers.ps1.
#
#   "WSL"         a scratch home folder. What the module would run inside a Linux
#                 distribution through wsl.exe is run here directly, with that home folder.
#   "Linux host"  an SSH server on localhost, started by the tests, running as the current
#                 account and reading its keys from a second scratch home folder.
#
# Nothing outside the folder given to Initialize-Lab is touched.
#
# The server is left to count refused and unfinished connections as it does out of the
# box (OpenSSH 9.8 and later turn a computer away for a while after too many), and it
# logs every connection, so tests can count the ones that did not end in a sign-in.

function Get-LabProblem {
    # Why the lab cannot be used on this computer; '' when it can. The tests that need it
    # skip themselves when it cannot. Where PINNED_SYNC_REQUIRE_LAB is 1 (in CI), that is
    # an error instead, so that a missing tool cannot quietly switch these tests off.
    param(
        # Without it, only what the helper script needs when no server is involved.
        [switch] $WithServer,
        # Other programs the tests in a file need.
        [string[]] $Tool = @()
    )

    $problem = ''
    if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        # Never required here: the Windows jobs run the same test files.
        return 'it needs a Linux computer'
    }
    $needed = @('sh', 'chmod', 'stat', 'ssh', 'ssh-keygen') + $Tool
    if ($WithServer) { $needed += @('ssh-keyscan', 'rsync', 'rrsync', 'sha256sum', 'python3') }
    foreach ($tool in $needed) {
        if ($problem -eq '' -and -not (Get-Command -Name $tool -CommandType Application -ErrorAction SilentlyContinue)) {
            $problem = "$tool is not installed"
        }
    }
    if ($problem -eq '' -and $WithServer -and -not (Test-Path -LiteralPath '/usr/sbin/sshd') -and
        -not (Get-Command -Name 'sshd' -CommandType Application -ErrorAction SilentlyContinue)) {
        $problem = 'sshd is not installed'
    }

    if ($problem -ne '' -and $env:PINNED_SYNC_REQUIRE_LAB -eq '1') {
        throw "PINNED_SYNC_REQUIRE_LAB is set, but the tests that need a Linux computer with an SSH server cannot run here: $problem."
    }
    return $problem
}

function Invoke-Lab {
    # Runs a program with a time limit and returns its exit code and output.
    param([string] $FilePath, [string[]] $ArgumentList = @(), [string] $InputText = '', [hashtable] $Environment = @{}, [int] $TimeoutSeconds = 60, [scriptblock] $OnOutputLine = $null, [switch] $HoldInput)

    InModuleScope OneDrivePinnedSync -Parameters @{ FilePath = $FilePath; ArgumentList = $ArgumentList; InputText = $InputText; Environment = $Environment; TimeoutSeconds = $TimeoutSeconds; OnOutputLine = $OnOutputLine; HoldInput = [bool]$HoldInput } {
        Invoke-NativeCommand -FilePath $FilePath -ArgumentList $ArgumentList -InputText $InputText -Environment $Environment -TimeoutSeconds $TimeoutSeconds -OnOutputLine $OnOutputLine -HoldInput:$HoldInput
    }
}

function Initialize-Lab {
    # Creates the two scratch home folders below a folder and chooses a free port.
    param([Parameter(Mandatory = $true)] [string] $Root)

    $script:Lab = $Root
    $script:WslHome = Join-Path -Path $Root -ChildPath 'wsl-home'
    $script:HostHome = Join-Path -Path $Root -ChildPath 'host-home'
    $script:Tools = Join-Path -Path $Root -ChildPath 'bin'
    $script:ServerConfig = Join-Path -Path $Root -ChildPath 'sshd_config'
    $script:StateRoot = Join-Path -Path (Join-Path -Path $script:WslHome -ChildPath '.config') -ChildPath 'onedrive-pinned-sync'
    # The pretend distribution gets a temporary folder of its own, so that a test can see
    # whether anything is put there.
    $script:WslTemp = Join-Path -Path $Root -ChildPath 'wsl-tmp'
    foreach ($folder in $script:WslHome, $script:HostHome, $script:Tools, $script:WslTemp) {
        New-Item -Path $folder -ItemType Directory -Force | Out-Null
    }

    # WSL's own path converter does not exist here. A source folder is already a Linux
    # path in these tests, so the stand-in gives it straight back.
    $converter = Join-Path -Path $script:Tools -ChildPath 'wslpath'
    [System.IO.File]::WriteAllText($converter, "#!/bin/sh`nprintf '%s\n' `"`$2`"`n")
    (Invoke-Lab -FilePath 'chmod' -ArgumentList @('+x', $converter)).ExitCode | Should -Be 0

    $script:Account = [System.Environment]::UserName
    $script:WslEnvironment = @{
        HOME            = $script:WslHome
        XDG_CONFIG_HOME = (Join-Path -Path $script:WslHome -ChildPath '.config')
        PATH            = $script:Tools + ':' + $env:PATH
        TMPDIR          = $script:WslTemp
    }
    $script:WslCalls = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $script:Clipboard = ''
    $script:HostRun = $null
    $script:Server = $null

    $script:ServerProgram = '/usr/sbin/sshd'
    if (-not (Test-Path -LiteralPath $script:ServerProgram)) {
        $found = Get-Command -Name 'sshd' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { $script:ServerProgram = $found.Source }
    }
    $listener = New-Object -TypeName System.Net.Sockets.TcpListener -ArgumentList ([System.Net.IPAddress]::Loopback), 0
    $listener.Start()
    $script:Port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
    $listener.Stop()
}

function Get-LabHostKeyPath {
    # Where the server's key of one type is kept. Its public half is beside it, in .pub.
    param([string] $KeyType = 'ed25519')
    return (Join-Path -Path $script:Lab -ChildPath "host_${KeyType}_key")
}

function Get-ServerLogCount {
    # How many lines of the server's log hold the text.
    param([string] $Text)

    $log = Join-Path -Path $script:Lab -ChildPath 'sshd.log'
    if (-not (Test-Path -LiteralPath $log)) { return 0 }
    return @(Select-String -LiteralPath $log -Pattern $Text -SimpleMatch).Count
}

function Get-ConnectionCount {
    # Connections so far that did not end in a sign-in: the kind a server counts against
    # the computer they come from.
    return (Get-ServerLogCount -Text 'Connection from') - (Get-ServerLogCount -Text 'Accepted publickey for')
}

function Start-LabServer {
    param(
        # The types of key the server identifies itself with.
        [string[]] $KeyType = @('ed25519'),
        # New keys mean a new identity, as after reinstalling a host.
        [switch] $NewIdentity,
        # For tests that connect many times in a few seconds on purpose, as if each were a
        # setup of its own: the server does not count connections against this computer.
        [switch] $NoPenalty
    )

    $lines = @(
        "Port $($script:Port)"
        'ListenAddress 127.0.0.1'
        "PidFile $(Join-Path -Path $script:Lab -ChildPath 'sshd.pid')"
        "AuthorizedKeysFile $(Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') -ChildPath 'authorized_keys')"
        'PasswordAuthentication no'
        'KbdInteractiveAuthentication no'
        'UsePAM no'
        'StrictModes no'
        'LogLevel VERBOSE'
    )
    foreach ($type in $KeyType) {
        $path = Get-LabHostKeyPath -KeyType $type
        if ($NewIdentity -or -not (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path, "$path.pub" -Force -ErrorAction SilentlyContinue
            (Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-q', '-t', $type, '-N', '', '-f', $path)).ExitCode | Should -Be 0
        }
        $lines += "HostKey $path"
    }
    Set-Content -LiteralPath $script:ServerConfig -Value $lines
    if ($NoPenalty) {
        # Servers older than OpenSSH 9.8 do not count, and do not know the setting.
        Set-Content -LiteralPath $script:ServerConfig -Value ($lines + 'PerSourcePenalties no')
        if ((Invoke-Lab -FilePath $script:ServerProgram -ArgumentList @('-t', '-f', $script:ServerConfig)).ExitCode -ne 0) {
            Set-Content -LiteralPath $script:ServerConfig -Value $lines
        }
    }

    $log = Join-Path -Path $script:Lab -ChildPath 'sshd.log'
    $startsBefore = Get-ServerLogCount -Text 'Server listening on'
    $script:Server = Start-Process -FilePath $script:ServerProgram -ArgumentList @('-f', $script:ServerConfig, '-D', '-E', $log) -PassThru `
        -RedirectStandardOutput (Join-Path -Path $script:Lab -ChildPath 'sshd.out') -RedirectStandardError (Join-Path -Path $script:Lab -ChildPath 'sshd.err')

    # The server says in its log when it is ready. Trying a connection instead would
    # itself be a connection that does not sign in, which some tests count.
    $listening = $false
    for ($attempt = 0; $attempt -lt 150 -and -not $listening -and -not $script:Server.HasExited; $attempt++) {
        Start-Sleep -Milliseconds 100
        $listening = ((Get-ServerLogCount -Text 'Server listening on') -gt $startsBefore)
    }
    if (-not $listening) {
        throw "The test SSH server did not start: $(Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue)"
    }
}

function Stop-LabServer {
    # Only ever the server these tests started.
    if ($null -ne $script:Server -and -not $script:Server.HasExited) {
        Stop-Process -Id $script:Server.Id -ErrorAction SilentlyContinue
        [void]$script:Server.WaitForExit(5000)
    }
    $script:Server = $null
}

function Use-LabWsl {
    # In place of wsl.exe: whatever follows --exec is run here, with the home folder of
    # the pretend Linux distribution. Call it at the start of each test that needs it.
    #
    # $script:LabRequests collects the requests made of the helper script, in order, and
    # $script:LabBeforeRequest, if set, is run with the name of each before it is made:
    # for a test in which something happens between two steps.
    $script:LabRequests = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $script:LabBeforeRequest = $null

    Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -MockWith {
        $index = [array]::IndexOf([string[]]$ArgumentList, '--exec')
        if ($index -lt 0) { throw "Unexpected wsl.exe arguments: $($ArgumentList -join ' ')" }
        $script:WslCalls.Add(($ArgumentList | Select-Object -First $index) -join ' ')
        if ([string]$InputText -cmatch "(?m)^set -- '([a-z]+)'") {
            $request = $Matches[1]
            $script:LabRequests.Add($request)
            if ($null -ne $script:LabBeforeRequest) { & $script:LabBeforeRequest $request | Out-Null }
        }
        $limit = 120
        if ($TimeoutSeconds) { $limit = $TimeoutSeconds }
        # Standard input is held open or not, as the module asked: the helper script
        # ends rsync when it closes.
        Invoke-Lab -FilePath $ArgumentList[$index + 1] -ArgumentList @($ArgumentList | Select-Object -Skip ($index + 2)) `
            -InputText ([string]$InputText) -Environment $script:WslEnvironment -TimeoutSeconds $limit -OnOutputLine $OnOutputLine -HoldInput:([bool]$HoldInput)
    }
}

function Use-LabSource {
    # In place of the listing of a OneDrive-synced folder: the folder is listed as it is,
    # and every file in it counts as kept on this device, except those whose path below
    # the folder (written with /) is in $script:LabThin, which count as online-only.
    # $script:LabListed counts the listings, and $script:LabBeforeListing, if set, is run
    # with that count before each one: for a test in which something happens to the
    # source while a push is running. Call it at the start of each test that needs it.
    $script:LabThin = @()
    # Folders the listing reports as not readable: relative path -> what the system said.
    $script:LabUnreadable = @{}
    $script:LabListed = 0
    $script:LabBeforeListing = $null

    Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
        $script:LabListed++
        if ($null -ne $script:LabBeforeListing) { & $script:LabBeforeListing $script:LabListed | Out-Null }

        $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('/', '\')
        [pscustomobject]@{ Kind = 'Root'; RelativePath = ''; Attributes = 0x00080010; Length = [long]0; LastWriteTicks = [long]0; Message = '' }
        foreach ($item in @(Get-ChildItem -LiteralPath $root -Recurse -Force)) {
            $relative = $item.FullName.Substring($root.Length).TrimStart('/', '\')
            if ($item.PSIsContainer) {
                [pscustomobject]@{ Kind = 'Directory'; RelativePath = $relative; Attributes = 0x00080010; Length = [long]0; LastWriteTicks = [long]0; Message = '' }
                continue
            }
            $attributes = 525344
            if ($script:LabThin -contains $relative.Replace('\', '/')) { $attributes = 5248544 }
            [pscustomobject]@{ Kind = 'File'; RelativePath = $relative; Attributes = $attributes; Length = [long]$item.Length; LastWriteTicks = [long]$item.LastWriteTimeUtc.Ticks; Message = '' }
        }
        foreach ($folder in @($script:LabUnreadable.Keys)) {
            [pscustomobject]@{ Kind = 'Error'; RelativePath = [string]$folder; Attributes = 0; Length = [long]0; LastWriteTicks = [long]0; Message = [string]$script:LabUnreadable[$folder] }
        }
    }
}

function New-LabConfiguration {
    # A configuration that is ready to push: its key and the identity of the "Linux host"
    # inside the pretend distribution, its destination folder prepared on the host by the
    # commands the setup shows, and the configuration saved in the settings file. Needs
    # the server to be running, and Use-LabWsl.
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        [Parameter(Mandatory = $true)] [string] $Source,
        [Parameter(Mandatory = $true)] [string] $ConfigPath,
        [string] $RemotePath = '',
        [string[]] $Exclude = @('~$*', '*.tmp', 'desktop.ini', 'Thumbs.db')
    )

    if ($RemotePath -eq '') { $RemotePath = "pinned-sync/$Name" }
    $key = Invoke-LabStep -Verb 'key' -Argument @($Name)
    Invoke-LabStep -Verb 'scan' -Argument @($Name, '127.0.0.1', [string]$script:Port) | Out-Null
    Invoke-LabStep -Verb 'trust' -Argument @($Name) | Out-Null

    $configuration = New-TestConfiguration -Name $Name -Source $Source -Library $Source -RemoteHost '127.0.0.1' -RemotePort $script:Port `
        -RemoteUser $script:Account -RemotePath $RemotePath -WslDistribution 'Ubuntu' -Exclude $Exclude
    $commands = InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration; PublicKey = (Get-LabValue -Result $key -Name 'public') } {
        Get-RemoteSetupScript -Configuration $Configuration -PublicKey $PublicKey
    }
    $run = Invoke-Lab -FilePath 'sh' -ArgumentList @('-s') -InputText $commands -Environment @{ HOME = $script:HostHome }
    $run.ExitCode | Should -Be 0 -Because ($run.Output -join "`n")

    $existing = @()
    if (Test-Path -LiteralPath $ConfigPath) {
        $existing = @(Get-PinnedSyncConfiguration -ConfigPath $ConfigPath | Where-Object { $_.Name -ne $Name })
    }
    Save-TestConfiguration -Path $ConfigPath -Configuration (@($existing) + @($configuration))
    return $configuration
}

function Get-LabTree {
    # Every file below a folder as "path<TAB>SHA-256", paths written with /, in order.
    # Folders that hold no file are listed as "path/". Nothing is left out.
    param([Parameter(Mandatory = $true)] [string] $Path, [string[]] $Except = @())

    $root = (Resolve-Path -LiteralPath $Path).ProviderPath.TrimEnd('/', '\')
    $lines = @(
        foreach ($item in @(Get-ChildItem -LiteralPath $root -Recurse -Force)) {
            $relative = $item.FullName.Substring($root.Length).TrimStart('/', '\').Replace('\', '/')
            $skip = $false
            foreach ($prefix in $Except) {
                if ($relative -ceq $prefix -or $relative.StartsWith("$prefix/", [System.StringComparison]::Ordinal)) { $skip = $true }
            }
            if ($skip) { continue }
            if ($item.PSIsContainer) {
                if (@(Get-ChildItem -LiteralPath $item.FullName -Force).Count -eq 0) { "$relative/" }
                continue
            }
            "$relative`t$((Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant())"
        }
    )
    $lines = [string[]]$lines
    [System.Array]::Sort([System.Array]$lines, [System.Collections.IComparer][System.StringComparer]::Ordinal)
    return $lines
}

function Invoke-LabHelper {
    # Sends one request to the helper script, the way the module does.
    param([Parameter(Mandatory = $true)] [string] $Verb, [string[]] $Argument = @())

    InModuleScope OneDrivePinnedSync -Parameters @{ Verb = $Verb; Argument = $Argument } {
        Invoke-WslHelper -Distribution 'Ubuntu' -Verb $Verb -Argument $Argument -TimeoutSeconds 120
    }
}

function Invoke-LabStep {
    # A request to the helper script that is expected to work.
    param([Parameter(Mandatory = $true)] [string] $Verb, [string[]] $Argument = @())

    $run = Invoke-LabHelper -Verb $Verb -Argument $Argument
    $said = @(Get-LabValue -Result $run -Name 'error') + @($run.Values['detail']) + @($run.Other)
    $run.ExitCode | Should -Be 0 -Because "the request '$Verb' said: $(@($said | Where-Object { $_ }) -join ' | ')"
    return $run
}

function Get-LabValue {
    # The first value the helper gave under a name; '' when it gave none.
    param([Parameter(Mandatory = $true)] $Result, [Parameter(Mandatory = $true)] [string] $Name)

    if ($Result.Values.ContainsKey($Name)) { return [string]$Result.Values[$Name][0] }
    return ''
}

function Get-LabSnapshot {
    # Every file and folder below the given folders, with size and time of last change:
    # to see whether something was created, changed or deleted in between.
    param([Parameter(Mandatory = $true)] [string[]] $Path)

    return @(
        foreach ($folder in $Path) {
            Get-ChildItem -LiteralPath $folder -Recurse -Force | Sort-Object -Property FullName | ForEach-Object {
                $size = 0
                if (-not $_.PSIsContainer) { $size = $_.Length }
                '{0} {1} {2}' -f $_.FullName, $size, $_.LastWriteTimeUtc.Ticks
            }
        }
    )
}

function Get-LabFileMode {
    # The permissions of a file or folder, as three digits.
    param([Parameter(Mandatory = $true)] [string] $Path)
    return [string](Invoke-Lab -FilePath 'stat' -ArgumentList @('-c', '%a', $Path)).Output
}
