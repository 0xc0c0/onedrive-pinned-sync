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
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $FilePath,
        [AllowEmptyCollection()] [string[]] $ArgumentList = @(),
        [hashtable] $Environment = @{},
        [AllowEmptyString()] [string] $InputText = '',
        [ValidateRange(1, 3600)] [int] $TimeoutSeconds = 90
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
        $standardOutput = $process.StandardOutput.ReadToEndAsync()
        $standardError = $process.StandardError.ReadToEndAsync()

        # Input goes to the pipe itself, as plain UTF-8 bytes; the text writer that .NET
        # puts on top of the pipe is not used. Closing the pipe means a program that asks
        # a question gets no answer rather than waiting.
        $inputPipe = $process.StandardInput.BaseStream
        $inputClosed = $false
        $pendingWrite = $null
        if ($InputText -eq '') {
            $inputPipe.Close()
            $inputClosed = $true
        }
        else {
            $bytes = (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false).GetBytes($InputText)
            # Written in the background: a program that stops reading must not stop this one.
            $pendingWrite = $inputPipe.WriteAsync($bytes, 0, $bytes.Length)
        }

        $deadline = [System.DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $timedOut = $false
        while (-not $process.WaitForExit(50)) {
            if (-not $inputClosed -and $pendingWrite.IsCompleted) {
                try {
                    $inputPipe.Close()
                }
                catch {
                    Write-Verbose "Closing the input of ${FilePath} failed: $($_.Exception.Message)"
                }
                $inputClosed = $true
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

        $readers = [System.Threading.Tasks.Task[]]@($standardOutput, $standardError)
        try {
            [void][System.Threading.Tasks.Task]::WaitAll($readers, 5000)
        }
        catch {
            Write-Verbose "Reading output from ${FilePath} failed: $($_.Exception.Message)"
        }

        $text = ''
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
        [ValidateRange(1, 3600)] [int] $TimeoutSeconds = 90
    )

    return Invoke-NativeCommand -FilePath 'wsl.exe' -ArgumentList $ArgumentList -Environment @{ WSL_UTF8 = '1' } -InputText $InputText -TimeoutSeconds $TimeoutSeconds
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
