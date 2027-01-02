# Thin wrappers around the host computer. Everything that reads the registry, looks at
# processes, runs wsl.exe or touches the clipboard goes through one of these, so the logic
# built on top of them can be tested on any machine. Only Set-ClipboardText changes
# anything on the computer, and whatever is run through Invoke-Wsl.

function Get-PropertyValue {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)] $InputObject,
        [Parameter(Mandatory = $true, Position = 1)] [string] $Name,
        [Parameter(Position = 2)] $Default = $null
    )

    if ($null -eq $InputObject) { return $Default }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    return $property.Value
}

function Test-IsWindowsHost {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT)
}

function Get-OsBuild {
    [CmdletBinding()]
    [OutputType([int])]
    param()

    return [System.Environment]::OSVersion.Version.Build
}

function Get-PowerShellInfo {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    return [pscustomobject]@{
        Major        = [int]$PSVersionTable.PSVersion.Major
        Minor        = [int]$PSVersionTable.PSVersion.Minor
        LanguageMode = [string]$ExecutionContext.SessionState.LanguageMode
    }
}

function Get-ExecutionPolicyList {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $map = @{}
    foreach ($entry in @(Get-ExecutionPolicy -List)) {
        $map[[string]$entry.Scope] = [string]$entry.ExecutionPolicy
    }
    return $map
}

function Get-PinnedSyncDefaultConfigPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ($env:APPDATA) {
        return (Join-Path -Path (Join-Path -Path $env:APPDATA -ChildPath 'onedrive-pinned-sync') -ChildPath 'config.json')
    }
    return (Join-Path -Path (Join-Path -Path (Join-Path -Path $HOME -ChildPath '.config') -ChildPath 'onedrive-pinned-sync') -ChildPath 'config.json')
}

function Test-OneDriveInstalled {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return (Test-Path -LiteralPath 'HKCU:\Software\Microsoft\OneDrive')
}

function Test-OneDriveRunning {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $process = Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue | Select-Object -First 1
    return ($null -ne $process)
}

function Get-OneDriveSyncEngineEntry {
    # One object per location the OneDrive client syncs, as the client records it for this user.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $base = 'HKCU:\Software\SyncEngines\Providers\OneDrive'
    if (-not (Test-Path -LiteralPath $base)) { return }

    foreach ($key in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
        $values = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
        [pscustomobject]@{
            MountPoint   = [string](Get-PropertyValue $values 'MountPoint' '')
            LibraryType  = [string](Get-PropertyValue $values 'LibraryType' '')
            UrlNamespace = [string](Get-PropertyValue $values 'UrlNamespace' '')
        }
    }
}

function Test-WslBlockedByPolicy {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $key = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WSL'
    if (-not (Test-Path -LiteralPath $key)) { return $false }
    $value = Get-PropertyValue (Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue) 'AllowWSL'
    return (($null -ne $value) -and ([int]$value -eq 0))
}

function Test-WslCommandAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $command = Get-Command -Name 'wsl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    return ($null -ne $command)
}

function Get-WslDistribution {
    # The Linux distributions registered with WSL for this Windows account. Read from the
    # registry, so wsl.exe is never started on a computer where WSL is not set up (there
    # it can offer to install WSL, which a read-only check must not trigger).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $base = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    if (-not (Test-Path -LiteralPath $base)) { return }

    $default = [string](Get-PropertyValue (Get-ItemProperty -LiteralPath $base -ErrorAction SilentlyContinue) 'DefaultDistribution' '')
    foreach ($key in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
        $values = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
        $name = [string](Get-PropertyValue $values 'DistributionName' '')
        if ($name -eq '') { continue }
        [pscustomobject]@{
            Name      = $name
            IsDefault = ([string]$key.PSChildName -eq $default)
        }
    }
}

function ConvertTo-NativeArgument {
    # Quotes one argument the way Windows programs expect to receive it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Argument
    )

    if ($Argument -ne '' -and $Argument -notmatch '[\s"]') { return $Argument }

    # Backslashes are literal unless they come before a double quote, where each must be doubled.
    $escaped = $Argument -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Read-ArrivedLine {
    # Takes one line that a program has printed, keeps it, and hands it to the caller's
    # script block. Returns the read that waits for the next line, or $null when the
    # program's output has ended.
    [CmdletBinding()]
    [OutputType([System.Threading.Tasks.Task])]
    param(
        [Parameter(Mandatory = $true)] [System.IO.StreamReader] $Reader,
        [Parameter(Mandatory = $true)] [System.Threading.Tasks.Task] $Pending,
        [Parameter(Mandatory = $true)] [System.Text.StringBuilder] $Collected,
        [AllowNull()] [scriptblock] $OnOutputLine
    )

    $line = $null
    if ($Pending.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { $line = $Pending.Result }
    if ($null -eq $line) { return $null }

    [void]$Collected.Append([string]$line).Append("`n")
    if ($null -ne $OnOutputLine) {
        try {
            $null = & $OnOutputLine ([string]$line)
        }
        catch {
            # What is done with a line must not stop the program being read.
            Write-Verbose "Handling a line of output failed: $($_.Exception.Message)"
        }
    }
    return $Reader.ReadLineAsync()
}

function Invoke-NativeCommand {
    # Runs a program with no console input, collects what it prints, and gives up after a
    # time limit instead of waiting for ever. InputText, if given, is all the program
    # receives on its standard input, as UTF-8.
    #
    # One exception, which cannot be avoided from here: on Windows PowerShell, when the
    # console's input code page is UTF-8, the .NET Framework itself writes a byte order
    # mark to the program's input as it starts the program, before anything of ours.
    # (PowerShell 7 does not. The only way to stop it is to change the console's
    # encoding, which would reach beyond this process.) So what is sent has to begin with
    # something that a byte order mark in front of it does not break.
    #
    # OnOutputLine, if given, is called with each line the program prints on its standard
    # output, as the line arrives: for a program that runs long enough for a person to
    # wonder what it is doing. What it prints is still all returned at the end.
    #
    # With HoldInput, the program's standard input stays open after InputText for as long
    # as this function is at work, and closes when it leaves: when the program has ended,
    # when the time limit is reached, and also when this PowerShell is stopped or goes
    # away. A program can take the closing as the sign that nobody is waiting for it any
    # more (the helper script inside WSL does: see GUARD there).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $FilePath,
        [AllowEmptyCollection()] [string[]] $ArgumentList = @(),
        [hashtable] $Environment = @{},
        [AllowEmptyString()] [string] $InputText = '',
        [ValidateRange(1, 604800)] [int] $TimeoutSeconds = 90,
        [AllowNull()] [scriptblock] $OnOutputLine = $null,
        [switch] $HoldInput
    )

    $startInfo = New-Object -TypeName System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = @($ArgumentList | ForEach-Object { ConvertTo-NativeArgument -Argument $_ }) -join ' '
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    foreach ($name in @($Environment.Keys)) {
        $startInfo.EnvironmentVariables[[string]$name] = [string]$Environment[$name]
    }

    $process = New-Object -TypeName System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        [void]$process.Start()
    }
    catch {
        return [pscustomobject]@{
            ExitCode = -1
            TimedOut = $false
            Output   = @("Could not start ${FilePath}: $($_.Exception.Message)")
        }
    }

    $inputPipe = $null
    $inputClosed = $true
    try {
        # Without OnOutputLine the output is read in one piece, in the background. With
        # it, one line at a time: each read is started here and looked at again in the
        # loop below, so the lines are handed over on this thread.
        $standardOutput = $null
        $pendingLine = $null
        $arrived = New-Object -TypeName System.Text.StringBuilder
        if ($null -eq $OnOutputLine) {
            $standardOutput = $process.StandardOutput.ReadToEndAsync()
        }
        else {
            $pendingLine = $process.StandardOutput.ReadLineAsync()
        }
        $standardError = $process.StandardError.ReadToEndAsync()

        # Input goes to the pipe itself, as plain UTF-8 bytes; the text writer that .NET
        # puts on top of the pipe is not used. Closing the pipe means a program that asks
        # a question gets no answer rather than waiting.
        $inputPipe = $process.StandardInput.BaseStream
        $inputClosed = $false
        $inputFlushed = $false
        $pendingWrite = $null
        if ($InputText -eq '' -and -not $HoldInput) {
            $inputPipe.Close()
            $inputClosed = $true
        }
        elseif ($InputText -eq '') {
            $inputFlushed = $true
        }
        else {
            $bytes = (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false).GetBytes($InputText)
            # Written in the background: a program that stops reading must not stop this one.
            $pendingWrite = $inputPipe.WriteAsync($bytes, 0, $bytes.Length)
        }

        $deadline = [System.DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $timedOut = $false
        while (-not $process.WaitForExit(50)) {
            while ($null -ne $pendingLine -and $pendingLine.IsCompleted) {
                $pendingLine = Read-ArrivedLine -Reader $process.StandardOutput -Pending $pendingLine -Collected $arrived -OnOutputLine $OnOutputLine
            }
            if (-not $HoldInput -and -not $inputClosed -and $pendingWrite.IsCompleted) {
                try {
                    $inputPipe.Close()
                }
                catch {
                    Write-Verbose "Closing the input of ${FilePath} failed: $($_.Exception.Message)"
                }
                $inputClosed = $true
            }
            elseif ($HoldInput -and -not $inputFlushed -and $pendingWrite.IsCompleted) {
                # The pipe stays open, so what was written has to be sent on its way.
                try {
                    $inputPipe.Flush()
                }
                catch {
                    Write-Verbose "Sending the input of ${FilePath} failed: $($_.Exception.Message)"
                }
                $inputFlushed = $true
            }
            if ([System.DateTime]::UtcNow -ge $deadline) {
                $timedOut = $true
                break
            }
        }
        if ($timedOut) {
            try {
                $process.Kill()
            }
            catch {
                Write-Verbose "Could not stop ${FilePath}: $($_.Exception.Message)"
            }
            [void]$process.WaitForExit(5000)
        }

        # The program has ended; what it printed last may still be on its way.
        $patience = [System.DateTime]::UtcNow.AddSeconds(5)
        while ($null -ne $pendingLine -and [System.DateTime]::UtcNow -lt $patience) {
            if ($pendingLine.IsCompleted) {
                $pendingLine = Read-ArrivedLine -Reader $process.StandardOutput -Pending $pendingLine -Collected $arrived -OnOutputLine $OnOutputLine
            }
            else {
                Start-Sleep -Milliseconds 10
            }
        }

        $readers = [System.Threading.Tasks.Task[]]@($standardError)
        if ($null -ne $standardOutput) { $readers = [System.Threading.Tasks.Task[]]@($standardOutput, $standardError) }
        try {
            [void][System.Threading.Tasks.Task]::WaitAll($readers, 5000)
        }
        catch {
            Write-Verbose "Reading output from ${FilePath} failed: $($_.Exception.Message)"
        }

        $text = $arrived.ToString()
        foreach ($reader in $readers) {
            if ($reader.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) {
                $text += [string]$reader.Result + "`n"
            }
        }

        $exitCode = -2
        if (-not $timedOut) { $exitCode = $process.ExitCode }

        # Some programs print UTF-16; stray NUL characters are dropped.
        $lines = @(
            foreach ($line in (($text -replace "`0", '') -split "`r?`n")) {
                if ($line.Trim() -ne '') { $line.TrimEnd() }
            }
        )
        return [pscustomobject]@{
            ExitCode = $exitCode
            TimedOut = $timedOut
            Output   = $lines
        }
    }
    finally {
        if ($null -ne $inputPipe -and -not $inputClosed) {
            try {
                $inputPipe.Close()
            }
            catch {
                Write-Verbose "Closing the input of ${FilePath} failed: $($_.Exception.Message)"
            }
        }
        $process.Dispose()
    }
}

function Invoke-Wsl {
    # Runs wsl.exe. Only call this once Get-WslDistribution shows WSL is set up.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string[]] $ArgumentList,
        [AllowEmptyString()] [string] $InputText = '',
        [ValidateRange(1, 604800)] [int] $TimeoutSeconds = 90,
        [AllowNull()] [scriptblock] $OnOutputLine = $null,
        [switch] $HoldInput
    )

    return Invoke-NativeCommand -FilePath 'wsl.exe' -ArgumentList $ArgumentList -Environment @{ WSL_UTF8 = '1' } -InputText $InputText -TimeoutSeconds $TimeoutSeconds -OnOutputLine $OnOutputLine -HoldInput:$HoldInput
}

function Start-HeldProcess {
    # Starts a program that is to go on running, with its standard input kept open, and
    # returns what is needed to read what it prints (Read-HeldLine) and to end it
    # (Stop-HeldProcess). InputText, if given, is sent to it first. Returns $null when
    # the program could not be started.
    #
    # The open input is the point: the program can take its closing as the sign that
    # this PowerShell has gone away, however that came about.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Starts what the caller was asked to start.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $FilePath,
        [AllowEmptyCollection()] [string[]] $ArgumentList = @(),
        [hashtable] $Environment = @{},
        [AllowEmptyString()] [string] $InputText = ''
    )

    $startInfo = New-Object -TypeName System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    $startInfo.Arguments = @($ArgumentList | ForEach-Object { ConvertTo-NativeArgument -Argument $_ }) -join ' '
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $startInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    foreach ($name in @($Environment.Keys)) {
        $startInfo.EnvironmentVariables[[string]$name] = [string]$Environment[$name]
    }

    $process = New-Object -TypeName System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        [void]$process.Start()
    }
    catch {
        Write-Verbose "Could not start ${FilePath}: $($_.Exception.Message)"
        return $null
    }

    $inputPipe = $process.StandardInput.BaseStream
    try {
        if ($InputText -ne '') {
            $bytes = (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false).GetBytes($InputText)
            $inputPipe.Write($bytes, 0, $bytes.Length)
            $inputPipe.Flush()
        }
    }
    catch {
        Write-Verbose "Could not send the input of ${FilePath}: $($_.Exception.Message)"
    }

    return [pscustomobject]@{
        Process = $process
        Input   = $inputPipe
        # What it prints as errors is read and dropped, so that it never has to wait.
        Errors  = $process.StandardError.ReadToEndAsync()
        Pending = $process.StandardOutput.ReadLineAsync()
        # Set once the program has stopped printing.
        Ended   = $false
    }
}

function Read-HeldLine {
    # The next line a held program prints, or $null when none came within the time. When
    # it has stopped printing for good, Ended is set on what Start-HeldProcess returned.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $Held,
        [ValidateRange(0, 600000)] [int] $TimeoutMilliseconds = 1000
    )

    if ($Held.Ended -or $null -eq $Held.Pending) {
        $Held.Ended = $true
        return $null
    }
    $arrived = $false
    try {
        $arrived = $Held.Pending.Wait($TimeoutMilliseconds)
    }
    catch {
        $arrived = $true
    }
    if (-not $arrived) { return $null }

    $line = $null
    if ($Held.Pending.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) { $line = $Held.Pending.Result }
    if ($null -eq $line) {
        $Held.Pending = $null
        $Held.Ended = $true
        return $null
    }
    $Held.Pending = $Held.Process.StandardOutput.ReadLineAsync()
    return ([string]$line -replace "`0", '')
}

function Test-HeldProcess {
    # Whether a held program is still running.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] $Held
    )

    try {
        return (-not $Held.Process.HasExited)
    }
    catch {
        return $false
    }
}

function Stop-HeldProcess {
    # Ends a held program: FinalText, if given, is sent to it, its input is closed, and
    # it is given WaitSeconds to end by itself before it is stopped. Returns the lines it
    # printed in that time.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Ends what Start-HeldProcess started.')]
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)] $Held,
        [AllowEmptyString()] [string] $FinalText = '',
        [ValidateRange(0, 600)] [int] $WaitSeconds = 20
    )

    $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
    try {
        if ($FinalText -ne '') {
            $bytes = (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false).GetBytes($FinalText)
            $Held.Input.Write($bytes, 0, $bytes.Length)
            $Held.Input.Flush()
        }
    }
    catch {
        Write-Verbose "The held program took no last word: $($_.Exception.Message)"
    }
    try {
        $Held.Input.Close()
    }
    catch {
        Write-Verbose "Closing the input of the held program failed: $($_.Exception.Message)"
    }

    $deadline = [System.DateTime]::UtcNow.AddSeconds($WaitSeconds)
    while ([System.DateTime]::UtcNow -lt $deadline -and -not $Held.Ended) {
        $line = Read-HeldLine -Held $Held -TimeoutMilliseconds 500
        if ($null -ne $line) { $lines.Add($line) }
    }
    try {
        if (-not $Held.Process.WaitForExit(2000)) {
            $Held.Process.Kill()
            [void]$Held.Process.WaitForExit(5000)
        }
    }
    catch {
        Write-Verbose "The held program could not be stopped: $($_.Exception.Message)"
    }
    $Held.Process.Dispose()
    return $lines.ToArray()
}

function Start-HeldWsl {
    # wsl.exe as a held program: the helper script, running inside a Linux distribution
    # for as long as this side keeps its input open.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Starts what the caller was asked to start.')]
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()] [string] $Distribution = '',
        [switch] $AsRoot,
        [Parameter(Mandatory = $true)] [string] $InputText
    )

    $arguments = @()
    if ($Distribution -ne '') { $arguments += @('--distribution', $Distribution) }
    if ($AsRoot) { $arguments += @('--user', 'root') }
    $arguments += @('--exec', 'sh', '-s')
    return (Start-HeldProcess -FilePath 'wsl.exe' -ArgumentList $arguments -Environment @{ WSL_UTF8 = '1' } -InputText $InputText)
}

function Get-VpnProfileCandidate {
    # OpenVPN profiles in the places the OpenVPN client for Windows keeps them.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $folders = @()
    if ($env:USERPROFILE) { $folders += (Join-Path -Path (Join-Path -Path $env:USERPROFILE -ChildPath 'OpenVPN') -ChildPath 'config') }
    if ($env:ProgramFiles) {
        $folders += (Join-Path -Path (Join-Path -Path $env:ProgramFiles -ChildPath 'OpenVPN') -ChildPath 'config')
        $folders += (Join-Path -Path (Join-Path -Path $env:ProgramFiles -ChildPath 'OpenVPN') -ChildPath 'config-auto')
    }
    $found = @(
        foreach ($folder in $folders) {
            if (Test-Path -LiteralPath $folder -PathType Container) {
                Get-ChildItem -LiteralPath $folder -Filter '*.ovpn' -File -Recurse -Depth 2 -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }
            }
        }
    )
    return @($found | Sort-Object -Unique)
}

function Wait-Seconds {
    # A pause between two tries. (A function of its own, so that tests need not wait.)
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'It waits for a number of seconds.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [ValidateRange(0, 3600)] [int] $Seconds
    )

    if ($Seconds -gt 0) { Start-Sleep -Seconds $Seconds }
}

function Invoke-ConsoleProgram {
    # Runs a program in this console window and waits for it: the person sees what it
    # prints and answers what it asks. Returns its exit code, or -1 if it could not be
    # started.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)] [string] $FilePath,
        [AllowEmptyCollection()] [string[]] $ArgumentList = @()
    )

    try {
        $arguments = @($ArgumentList | ForEach-Object { ConvertTo-NativeArgument -Argument $_ }) -join ' '
        $process = Start-Process -FilePath $FilePath -ArgumentList $arguments -NoNewWindow -Wait -PassThru -ErrorAction Stop
        return [int]$process.ExitCode
    }
    catch {
        Write-Verbose "Could not run ${FilePath}: $($_.Exception.Message)"
        return -1
    }
}

function Get-CurrentUserSid {
    # The security identifier of the Windows account this runs as.
    [CmdletBinding()]
    [OutputType([string])]
    param()

    return [string][System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function Get-TaskSchedulerFolder {
    # The top folder of the Windows Task Scheduler, where this tool keeps its one task.
    [CmdletBinding()]
    param()

    $service = New-Object -ComObject 'Schedule.Service'
    $service.Connect()
    return $service.GetFolder('\')
}

function Get-TaskSchedulerTask {
    # A task of the Windows Task Scheduler as it is registered, or $null when there is
    # none of that name (or no Task Scheduler to ask).
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Name
    )

    try {
        $task = (Get-TaskSchedulerFolder).GetTask($Name)
        return [pscustomobject]@{
            Xml            = [string]$task.Xml
            Enabled        = [bool]$task.Enabled
            # 1 turned off, 2 waiting its turn, 3 ready, 4 running
            State          = [int]$task.State
            LastRunTime    = [System.DateTime]$task.LastRunTime
            LastTaskResult = [long]$task.LastTaskResult
            NextRunTime    = [System.DateTime]$task.NextRunTime
        }
    }
    catch {
        Write-Verbose "There is no task '$Name' to read: $($_.Exception.Message)"
        return $null
    }
}

function Register-TaskSchedulerTask {
    # Makes the task, or replaces the one of that name. 6 is "create or update"; 3 is
    # "runs as the person who is signed in", which needs no password.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only called after the person has asked for a schedule.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        [Parameter(Mandatory = $true)] [string] $Xml
    )

    [void](Get-TaskSchedulerFolder).RegisterTask($Name, $Xml, 6, $null, $null, 3, $null)
}

function Unregister-TaskSchedulerTask {
    # Removes the task. Returns $false where there was none to remove.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only called after the person has asked for the schedule to be removed.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] [string] $Name
    )

    try {
        (Get-TaskSchedulerFolder).DeleteTask($Name, 0)
        return $true
    }
    catch {
        Write-Verbose "The task '$Name' could not be removed: $($_.Exception.Message)"
        return $false
    }
}

function Start-TaskSchedulerTask {
    # Has the Task Scheduler run the task now.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only called after the person has agreed to a run.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Name
    )

    [void](Get-TaskSchedulerFolder).GetTask($Name).Run($null)
}

function Set-ClipboardText {
    # Puts text on the Windows clipboard. Returns $false where there is no clipboard.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Only called after the person has agreed to it.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] [string] $Text
    )

    try {
        Set-Clipboard -Value $Text -ErrorAction Stop
        return $true
    }
    catch {
        return $false
    }
}

function Get-SubfolderName {
    # The names of the folders directly inside a folder, in name order. Links are left
    # out, because the push does not follow them. Only the directory listing is read.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path
    )

    $directory = New-Object -TypeName System.IO.DirectoryInfo -ArgumentList $Path
    $names = @(
        foreach ($child in @($directory.GetDirectories())) {
            if (-not (Test-IsLinkEntry -Item $child -Attributes ([int]$child.Attributes))) { $child.Name }
        }
    )
    return @($names | Sort-Object)
}
