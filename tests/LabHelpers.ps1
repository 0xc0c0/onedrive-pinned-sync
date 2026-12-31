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
        [switch] $WithServer
    )

    $problem = ''
    if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
        # Never required here: the Windows jobs run the same test files.
        return 'it needs a Linux computer'
    }
    $needed = @('sh', 'chmod', 'stat', 'ssh', 'ssh-keygen')
    if ($WithServer) { $needed += @('ssh-keyscan', 'rsync', 'rrsync') }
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
    param([string] $FilePath, [string[]] $ArgumentList = @(), [string] $InputText = '', [hashtable] $Environment = @{}, [int] $TimeoutSeconds = 60)

    InModuleScope OneDrivePinnedSync -Parameters @{ FilePath = $FilePath; ArgumentList = $ArgumentList; InputText = $InputText; Environment = $Environment; TimeoutSeconds = $TimeoutSeconds } {
        Invoke-NativeCommand -FilePath $FilePath -ArgumentList $ArgumentList -InputText $InputText -Environment $Environment -TimeoutSeconds $TimeoutSeconds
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
    Mock -ModuleName OneDrivePinnedSync -CommandName Invoke-Wsl -MockWith {
        $index = [array]::IndexOf([string[]]$ArgumentList, '--exec')
        if ($index -lt 0) { throw "Unexpected wsl.exe arguments: $($ArgumentList -join ' ')" }
        $script:WslCalls.Add(($ArgumentList | Select-Object -First $index) -join ' ')
        $limit = 120
        if ($TimeoutSeconds) { $limit = $TimeoutSeconds }
        Invoke-Lab -FilePath $ArgumentList[$index + 1] -ArgumentList @($ArgumentList | Select-Object -Skip ($index + 2)) `
            -InputText ([string]$InputText) -Environment $script:WslEnvironment -TimeoutSeconds $limit
    }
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
