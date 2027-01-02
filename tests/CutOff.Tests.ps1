# What happens when a push is cut off: on a Linux computer, with a real rsync and a
# throwaway SSH server on localhost whose key is restricted the way the setup restricts
# it (see LabHelpers.ps1 and PushEndToEnd.Tests.ps1).
#
# Two things are done here that the other test files do not do.
#
# A transfer is slowed down, so that it can be cut off part-way. The pretend Linux
# distribution finds an "ssh" that lets what rsync sends through a little at a time
# (python3) and hands it to the real one.
#
# And processes are frozen and ended, to stand in for a connection that is gone and for a
# tool that was stopped. Only ever processes these tests started: each such process gets a
# session of its own (setsid), and is addressed by the number of that session.
#
# Nothing outside the test folder is touched. Needs what PushEndToEnd.Tests.ps1 needs,
# and setsid; skipped elsewhere.

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:LabProblem = Get-LabProblem -WithServer -Tool @('setsid')
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    $script:Verifier = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'linux') -ChildPath 'pinned-sync-verify'
    $script:BigLength = 3MB

    function Use-PushComputer {
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-IsWindowsHost -MockWith { $true }
        Use-LabWsl
        Use-LabSource
        Use-ScriptedConsole
    }

    function Set-LabFile {
        param([string] $Root, [string] $RelativePath, [string] $Content = '')
        $full = Join-Path -Path $Root -ChildPath $RelativePath
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
        [System.IO.File]::WriteAllText($full, $Content)
    }

    function Set-LabBytes {
        # A file of the given length that no part of repeats another, so that nothing of
        # it can be had for free by a transfer that compares blocks.
        param([string] $Root, [string] $RelativePath, [int] $Length)
        $full = Join-Path -Path $Root -ChildPath $RelativePath
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
        $bytes = New-Object -TypeName byte[] -ArgumentList $Length
        (New-Object -TypeName System.Random -ArgumentList 7).NextBytes($bytes)
        [System.IO.File]::WriteAllBytes($full, $bytes)
    }

    function New-PushSetup {
        # A source folder with one small file and one large one, and a configuration
        # ready to push it. Returns the source folder.
        param([string] $Name)
        $source = Join-Path -Path (Join-Path -Path $script:Lab -ChildPath 'Contoso') -ChildPath "$Name - Documents"
        Set-LabFile -Root $source -RelativePath 'General/notes.txt' -Content 'notes'
        Set-LabBytes -Root $source -RelativePath 'General/film.bin' -Length $script:BigLength
        $null = New-LabConfiguration -Name $Name -Source $source -ConfigPath $script:ConfigPath
        return $source
    }

    function Get-Destination {
        param([string] $Name)
        return (Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath 'pinned-sync') -ChildPath $Name)
    }

    function Invoke-LabPush {
        param([string] $Name)
        $script:Shown.Clear()
        $script:LabRequests.Clear()
        Invoke-PinnedSyncPush -Name $Name -ConfigPath $script:ConfigPath
    }

    function Get-Sha256 {
        param([string] $Path)
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    }

    function Assert-CopyIsVerified {
        # The copy holds what the source holds, and the checker for the Linux host agrees.
        param([string] $Name, [string] $Source)
        foreach ($path in 'General/notes.txt', 'General/film.bin') {
            Get-Sha256 (Join-Path -Path (Get-Destination $Name) -ChildPath $path) | Should -Be (Get-Sha256 (Join-Path -Path $Source -ChildPath $path)) -Because "$path has to be as in the source"
        }
        $verify = Invoke-Lab -FilePath 'python3' -ArgumentList @($script:Verifier, (Get-Destination $Name))
        $verify.ExitCode | Should -Be 0 -Because ($verify.Output -join "`n")
        ($verify.Output -join "`n") | Should -BeLike '*VERIFIED by content*'
    }

    function Start-Session {
        # Starts a program in a session of its own, with its input held open, and returns
        # what is needed to wait for it, freeze it and end it.
        param([string[]] $Argument, [string] $InputText = '', [hashtable] $Environment = @{})

        $script:SessionCount++
        $note = Join-Path -Path $script:Lab -ChildPath "session-$($script:SessionCount).pid"
        $startInfo = New-Object -TypeName System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = 'setsid'
        # The launcher notes the number of the session, then becomes the program.
        $startInfo.Arguments = (@('sh', $script:Launcher, $note) + $Argument | ForEach-Object { '"' + $_ + '"' }) -join ' '
        $startInfo.UseShellExecute = $false
        $startInfo.RedirectStandardInput = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        foreach ($name in @($Environment.Keys)) { $startInfo.EnvironmentVariables[[string]$name] = [string]$Environment[$name] }
        $process = New-Object -TypeName System.Diagnostics.Process
        $process.StartInfo = $startInfo
        [void]$process.Start()
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        if ($InputText -ne '') {
            $bytes = (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false).GetBytes($InputText)
            $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $process.StandardInput.BaseStream.Flush()
        }
        for ($attempt = 0; $attempt -lt 100 -and -not (Test-Path -LiteralPath $note); $attempt++) { Start-Sleep -Milliseconds 50 }
        $group = [string](Get-Content -LiteralPath $note -ErrorAction Stop | Select-Object -First 1)
        $group | Should -Match '^[0-9]+$'
        $session = [pscustomobject]@{ Process = $process; Group = $group; Output = $output; Errors = $errors }
        $script:Sessions.Add($session)
        return $session
    }

    function Send-SessionSignal {
        # To every process of one session these tests started, and to nothing else.
        param($Session, [ValidateSet('STOP', 'KILL')] [string] $Signal)
        $null = Invoke-Lab -FilePath 'sh' -ArgumentList @('-c', "kill -$Signal -$($Session.Group) 2>/dev/null")
    }

    function Start-SlowSend {
        # What the tool has running inside WSL while it copies: the helper script, asked
        # to send the large file as one that is new to the copy. The connection is slow.
        param([string] $Name, [string] $Source)

        $destination = Get-Destination $Name
        # What "mark" does at the start of a push: the folder files arrive in.
        New-Item -Path (Join-Path -Path (Join-Path -Path $destination -ChildPath '.pinned-sync') -ChildPath 'tmp') -ItemType Directory -Force | Out-Null
        $work = InModuleScope OneDrivePinnedSync -Parameters @{ State = (Join-Path -Path $script:Lab -ChildPath "by hand $Name") } { Initialize-PushRunFolder -StateFolder $State }
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = (Join-Path -Path $work -ChildPath 'fresh.list') } {
            Write-TextFile -Path $Path -Text (ConvertTo-FileListText -Path @('General/film.bin'))
        }
        $text = InModuleScope OneDrivePinnedSync -Parameters @{ Argument = @($Name, '127.0.0.1', [string]$script:Port, $script:Account, $work, $Source, 'fresh', 'real') } {
            Get-WslHelperInput -Verb 'send' -Argument $Argument -Setting @{ PINNED_SYNC_GUARD = '1' }
        }
        $environment = @{}
        foreach ($key in @($script:WslEnvironment.Keys)) { $environment[$key] = $script:WslEnvironment[$key] }
        $environment['PATH'] = $script:SlowTools + ':' + $environment['PATH']
        return (Start-Session -Argument @('sh', '-s') -InputText $text -Environment $environment)
    }

    function Wait-ForArrival {
        # Until the Linux host holds a good part of the large file, not yet all of it.
        param([string] $Name)
        $folder = Join-Path -Path (Join-Path -Path (Get-Destination $Name) -ChildPath '.pinned-sync') -ChildPath 'tmp'
        for ($attempt = 0; $attempt -lt 300; $attempt++) {
            $arriving = @(Get-ChildItem -LiteralPath $folder -Force -ErrorAction SilentlyContinue | Where-Object { $_.Length -ge 200KB })
            if ($arriving.Count -gt 0) { return [long]$arriving[0].Length }
            Start-Sleep -Milliseconds 100
        }
        throw 'Nothing of the large file arrived at the destination in 30 seconds.'
    }

    function Add-OtherKey {
        # A second key that may write into the same destination folder: another computer
        # with the same configuration. Returns the path of its private half.
        param([string] $Name)
        $private = Join-Path -Path $script:Lab -ChildPath "other-$Name"
        (Invoke-Lab -FilePath 'ssh-keygen' -ArgumentList @('-q', '-t', 'ed25519', '-N', '', '-C', "onedrive-pinned-sync:$Name", '-f', $private)).ExitCode | Should -Be 0
        $list = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') -ChildPath 'authorized_keys'
        $mine = @(Get-Content -LiteralPath $list | Where-Object { $_ -like "* onedrive-pinned-sync:$Name" })[0]
        $mine | Should -Match 'pinned-sync-key-[A-Za-z0-9]{20}",restrict '
        $public = [string](Get-Content -LiteralPath "$private.pub")
        $line = ($mine -replace 'pinned-sync-key-[A-Za-z0-9]{20}', 'pinned-sync-key-anothercomputer00000' -replace 'restrict ssh-ed25519 .*$', "restrict $public")
        Add-Content -LiteralPath $list -Value $line
        return $private
    }

    function Start-WaitingSession {
        # A session on the Linux host that has the destination folder and does nothing
        # with it: rsync there waits for a computer that says no more.
        param([string] $Private)
        $known = Join-Path -Path $script:Lab -ChildPath 'other-known-hosts'
        $arguments = @(
            'ssh', '-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes', '-o', "IdentityFile=$Private",
            '-o', "UserKnownHostsFile=$known", '-o', 'GlobalKnownHostsFile=/dev/null', '-o', 'StrictHostKeyChecking=accept-new',
            '-p', [string]$script:Port, '-l', $script:Account, '127.0.0.1', 'rsync --server -e.LsfxCIvu . .'
        )
        return (Start-Session -Argument $arguments)
    }

    function Wait-ForHostSession {
        # Until rrsync runs on the Linux host for this destination.
        param([string] $Name)
        $pattern = "rrsync -wo $(Get-Destination $Name)"
        for ($attempt = 0; $attempt -lt 100; $attempt++) {
            $found = Invoke-Lab -FilePath 'pgrep' -ArgumentList @('-u', $script:Account, '-f', '--', $pattern)
            if ($found.ExitCode -eq 0) { return }
            Start-Sleep -Milliseconds 100
        }
        throw 'The session on the Linux host did not start.'
    }

    function Set-ModuleValue {
        # Changes one of the module's settings for the length of a test.
        param([string] $Name, $Value)
        InModuleScope OneDrivePinnedSync -Parameters @{ Name = $Name; Value = $Value } { Set-Variable -Scope Script -Name $Name -Value $Value }
    }
}

Describe 'A push that is cut off' -Skip:($script:LabProblem -ne '') {
    BeforeAll {
        Initialize-Lab -Root (Join-Path -Path $TestDrive -ChildPath 'lab')
        $script:ConfigPath = Join-Path -Path $script:Lab -ChildPath 'config.json'
        Start-LabServer -NoPenalty
        $script:SessionCount = 0
        $script:Sessions = New-Object -TypeName 'System.Collections.Generic.List[object]'

        $script:Launcher = Join-Path -Path $script:Lab -ChildPath 'launch.sh'
        [System.IO.File]::WriteAllText($script:Launcher, "echo `$`$ > `"`$1`"`nshift`nexec `"`$@`"`n")

        # An "ssh" that is slow in one direction: it starts the real ssh and hands it
        # what rsync sends in small pieces, about 400 KB a second. It ends when the real
        # one does, whether or not rsync has closed its end by then.
        $script:SlowTools = Join-Path -Path $script:Lab -ChildPath 'slow-bin'
        New-Item -Path $script:SlowTools -ItemType Directory -Force | Out-Null
        $throttle = Join-Path -Path $script:SlowTools -ChildPath 'throttle.py'
        [System.IO.File]::WriteAllText($throttle, @'
import os, select, subprocess, sys, time
child = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE)
out = child.stdin.fileno()
while child.poll() is None:
    ready, _, _ = select.select([0], [], [], 0.2)
    if not ready:
        continue
    data = os.read(0, 4096)
    if not data:
        break
    try:
        view = memoryview(data)
        while view:
            view = view[os.write(out, view):]
    except BrokenPipeError:
        break
    time.sleep(0.01)
try:
    child.stdin.close()
except BrokenPipeError:
    pass
sys.exit(child.wait())
'@)
        $real = (Get-Command -Name 'ssh' -CommandType Application | Select-Object -First 1).Source
        $slow = Join-Path -Path $script:SlowTools -ChildPath 'ssh'
        [System.IO.File]::WriteAllText($slow, "#!/bin/sh`nexec python3 `"$throttle`" `"$real`" `"`$@`"`n")
        (Invoke-Lab -FilePath 'chmod' -ArgumentList @('+x', $slow)).ExitCode | Should -Be 0

        $script:Defaults = InModuleScope OneDrivePinnedSync {
            @{ BusyRetryCount = $script:BusyRetryCount; BusyRetrySeconds = $script:BusyRetrySeconds; SendAttempts = $script:SendAttempts; SendRetrySeconds = $script:SendRetrySeconds }
        }
    }

    AfterEach {
        # Whatever a test started is ended, whether or not the test got that far.
        foreach ($session in $script:Sessions.ToArray()) {
            Send-SessionSignal -Session $session -Signal 'KILL'
            [void]$session.Process.WaitForExit(5000)
            $session.Process.Dispose()
        }
        $script:Sessions.Clear()
        foreach ($name in @($script:Defaults.Keys)) { Set-ModuleValue -Name $name -Value $script:Defaults[$name] }
    }

    AfterAll {
        Stop-LabServer
    }

    It 'ends rsync when the Windows side goes away, and the Linux host keeps the part of a new file that had arrived' {
        Use-PushComputer
        $source = New-PushSetup -Name 'stopped'
        $session = Start-SlowSend -Name 'stopped' -Source $source
        $arrived = Wait-ForArrival -Name 'stopped'

        # What the helper script sees when the tool is stopped, or goes away: the other
        # end of its input closes.
        $session.Process.StandardInput.Close()
        $session.Process.WaitForExit(20000) | Should -BeTrue -Because 'rsync is to be ended when nobody is waiting for it any more'
        [void]$session.Output.Wait(5000)
        # 20 is what rsync ends with when it is asked to stop.
        $session.Output.Result | Should -Match '(?m)^@@rsync=20$'

        # It closed its connection properly, so the Linux host knew, and kept what it
        # had: under the file's own name, because the file is new to the copy.
        $part = Join-Path -Path (Get-Destination 'stopped') -ChildPath 'General/film.bin'
        for ($attempt = 0; $attempt -lt 50 -and -not (Test-Path -LiteralPath $part); $attempt++) { Start-Sleep -Milliseconds 100 }
        $part | Should -Exist
        (Get-Item -LiteralPath $part).Length | Should -BeGreaterOrEqual $arrived
        (Get-Item -LiteralPath $part).Length | Should -BeLessThan $script:BigLength
        @(Get-ChildItem -LiteralPath (Join-Path -Path (Get-Destination 'stopped') -ChildPath '.pinned-sync/tmp') -Force).Count | Should -Be 0

        # The next push finds that part there, and completes the file.
        $work = Join-Path -Path (Join-Path -Path $script:Lab -ChildPath 'by hand stopped') -ChildPath 'run'
        $again = Invoke-LabHelper -Verb 'send' -Argument @('stopped', '127.0.0.1', [string]$script:Port, $script:Account, $work, $source, 'fresh', 'real')
        Get-LabValue $again 'rsync' | Should -Be '0' -Because (@($again.Values['note']) -join ' | ')
        $items = @(InModuleScope OneDrivePinnedSync -Parameters @{ Line = $again.Values['item'].ToArray() } { ConvertFrom-RsyncItem -Line $Line })
        # "Content", not "New": rsync had something at the destination to build on.
        @($items | Where-Object { $_.Path -ceq 'General/film.bin' })[0].Change | Should -Be 'Content'
        Get-Sha256 $part | Should -Be (Get-Sha256 (Join-Path -Path $source -ChildPath 'General/film.bin'))

        $outcome = Invoke-LabPush -Name 'stopped'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        Assert-CopyIsVerified -Name 'stopped' -Source $source
    }

    It 'takes over from a push whose connection is gone, and carries on from what had arrived' {
        Use-PushComputer
        $source = New-PushSetup -Name 'frozen'
        $session = Start-SlowSend -Name 'frozen' -Source $source
        $null = Wait-ForArrival -Name 'frozen'

        # A connection that is gone: nothing more arrives on the Linux host, and nothing
        # tells it so. rsync there goes on waiting, with the destination folder to itself.
        Send-SessionSignal -Session $session -Signal 'STOP'
        Wait-ForHostSession -Name 'frozen'

        $started = Get-Date
        $outcome = Invoke-LabPush -Name 'frozen'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        $text = Get-ShownText
        # It was let in at once: the script on the Linux host ended the session that was left.
        $text | Should -Not -BeLike '*another session has the destination folder*'
        ((Get-Date) - $started).TotalSeconds | Should -BeLessThan 60
        Assert-CopyIsVerified -Name 'frozen' -Source $source

        # Nothing of the old session is left on the Linux host.
        $left = Invoke-Lab -FilePath 'pgrep' -ArgumentList @('-u', $script:Account, '-f', '--', "rrsync -wo $(Get-Destination 'frozen')")
        $left.ExitCode | Should -Be 1 -Because ($left.Output -join ' ')
    }

    It 'leaves the session of another key alone, waits for it, and goes on when the folder is free' {
        Use-PushComputer
        $source = New-PushSetup -Name 'shared'
        $session = Start-WaitingSession -Private (Add-OtherKey -Name 'shared')
        Wait-ForHostSession -Name 'shared'
        Set-ModuleValue -Name 'BusyRetryCount' -Value 5
        Set-ModuleValue -Name 'BusyRetrySeconds' -Value 1
        $script:Waits = 0
        $script:Other = $session
        Mock -ModuleName OneDrivePinnedSync -CommandName Wait-Seconds -MockWith {
            $script:Waits++
            # After the second wait the other computer is done.
            if ($script:Waits -eq 2) {
                Send-SessionSignal -Session $script:Other -Signal 'KILL'
                Start-Sleep -Seconds 1
            }
        }

        $outcome = Invoke-LabPush -Name 'shared'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        $script:Waits | Should -Be 2
        Get-ShownText | Should -BeLike '*The Linux host says that another session has the destination folder*Waiting for it to let go: trying again every 1 seconds, for up to 1 minute...*The folder is free again.*Done.*'
        Assert-CopyIsVerified -Name 'shared' -Source $source
    }

    It 'gives up, having changed nothing, when the folder stays taken' {
        Use-PushComputer
        $null = New-PushSetup -Name 'taken'
        $session = Start-WaitingSession -Private (Add-OtherKey -Name 'taken')
        Wait-ForHostSession -Name 'taken'
        Set-ModuleValue -Name 'BusyRetryCount' -Value 2
        Set-ModuleValue -Name 'BusyRetrySeconds' -Value 1
        $script:Waits = 0
        Mock -ModuleName OneDrivePinnedSync -CommandName Wait-Seconds -MockWith { $script:Waits++ }
        $before = @(Get-LabTree -Path (Get-Destination 'taken'))

        $outcome = Invoke-LabPush -Name 'taken'
        $outcome.Pushed | Should -BeFalse
        $outcome.Problem | Should -Be 'Another session has the destination folder on the Linux host.'
        $script:Waits | Should -Be 2
        $text = Get-ShownText
        $text | Should -BeLike '*Waiting for it to let go*It has not let go.*a quarter of an hour*pinned-sync ssh taken*Nothing was changed at the destination.*Not pushed: Another session has the destination folder on the Linux host.'
        # What rsync itself said about it is not passed on: it says nothing to act on.
        $text | Should -Not -BeLike '*protocol data stream*'
        @(Get-LabTree -Path (Get-Destination 'taken')) | Should -Be $before
        # The other session is still there: it was not this key's to end.
        $session.Process.HasExited | Should -BeFalse
    }

    It 'tries the copying again when the connection does not hold, and completes' {
        Use-PushComputer
        $source = New-PushSetup -Name 'dropped'
        Set-ModuleValue -Name 'SendRetrySeconds' -Value 1
        $script:Sends = 0
        $script:Waits = 0
        # The server goes away just before the first copying, and is back after the wait.
        $script:LabBeforeRequest = {
            param($Request)
            if ($Request -eq 'send') {
                $script:Sends++
                if ($script:Sends -eq 1) { Stop-LabServer }
            }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Wait-Seconds -MockWith {
            $script:Waits++
            Start-LabServer -NoPenalty
        }

        $outcome = Invoke-LabPush -Name 'dropped'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        $script:Waits | Should -Be 1
        Get-ShownText | Should -BeLike '*The connection to the Linux host did not hold. What has arrived is kept. Trying again in 1 seconds (2 of 3)...*Done.*'
        Assert-CopyIsVerified -Name 'dropped' -Source $source
    }

    It 'stops after three tries, says that what arrived is kept, and the next push completes' {
        Use-PushComputer
        $source = New-PushSetup -Name 'down'
        Set-ModuleValue -Name 'SendRetrySeconds' -Value 1
        $script:Waits = 0
        $script:LabBeforeRequest = {
            param($Request)
            if ($Request -eq 'send') { Stop-LabServer }
        }
        Mock -ModuleName OneDrivePinnedSync -CommandName Wait-Seconds -MockWith { $script:Waits++ }

        $outcome = Invoke-LabPush -Name 'down'
        $outcome.Pushed | Should -BeFalse
        $outcome.Problem | Should -Be 'Not every file could be copied.'
        $script:Waits | Should -Be 2
        @($script:LabRequests | Where-Object { $_ -eq 'send' }).Count | Should -Be 3
        Get-ShownText | Should -BeLike '*(2 of 3)...*(3 of 3)...*What has arrived is kept: the next push sends only what is still missing.*The push is not complete.*'

        $script:LabBeforeRequest = $null
        Start-LabServer -NoPenalty
        $outcome = Invoke-LabPush -Name 'down'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        Assert-CopyIsVerified -Name 'down' -Source $source
    }

    It 'completes a push over the slow connection these tests use, so that they test what they mean to' {
        Use-PushComputer
        $source = New-PushSetup -Name 'slowly'
        $quick = $script:WslEnvironment['PATH']
        $script:WslEnvironment['PATH'] = $script:SlowTools + ':' + $quick
        try {
            $started = Get-Date
            $outcome = Invoke-LabPush -Name 'slowly'
            $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
            # 3 MB at about 400 KB a second.
            ((Get-Date) - $started).TotalSeconds | Should -BeGreaterThan 5
        }
        finally {
            $script:WslEnvironment['PATH'] = $quick
        }
        Assert-CopyIsVerified -Name 'slowly' -Source $source
    }

    It 'sends the files that are new to the copy on their own, first, and only those may be left as a part' {
        Use-PushComputer
        $source = New-PushSetup -Name 'lists'
        $outcome = Invoke-LabPush -Name 'lists'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        # Everything was new: once as the new files, once as the whole list.
        @($script:LabRequests | Where-Object { $_ -eq 'send' }).Count | Should -Be 2
        $fresh = Join-Path -Path (Join-Path -Path (Join-Path -Path (Join-Path -Path $script:Lab -ChildPath 'state') -ChildPath 'lists') -ChildPath 'run') -ChildPath 'fresh.list'
        @([System.IO.File]::ReadAllText($fresh).Split([char]0) | Where-Object { $_ }) | Should -Be @('./General/film.bin', './General/notes.txt')

        # A second push has nothing new, so it has no such list, and sends once.
        Set-LabFile -Root $source -RelativePath 'General/notes.txt' -Content 'notes, with more in them'
        $outcome = Invoke-LabPush -Name 'lists'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        @($script:LabRequests | Where-Object { $_ -eq 'send' }).Count | Should -Be 1
        $fresh | Should -Not -Exist
        Assert-CopyIsVerified -Name 'lists' -Source $source
    }

    It 'says so when the commands that were run on the Linux host are an earlier form, in the push and in the check' {
        Use-PushComputer
        $source = New-PushSetup -Name 'earlier'
        # As the earlier commands left it: the key runs rrsync itself, and nothing says
        # which commands were run.
        $list = Join-Path -Path (Join-Path -Path $script:HostHome -ChildPath '.ssh') -ChildPath 'authorized_keys'
        $lines = @(Get-Content -LiteralPath $list)
        $mine = @($lines | Where-Object { $_ -like '* onedrive-pinned-sync:earlier' })[0]
        $mine -match '^command="/bin/sh \S+ earlier (?<dest>\S+) (?<tool>\S+) \S+",(?<rest>restrict .*)$' | Should -BeTrue
        $old = 'command="{0} -wo {1}",{2}' -f $Matches['tool'], $Matches['dest'], $Matches['rest']
        Set-Content -LiteralPath $list -Value @($lines | ForEach-Object { if ($_ -ceq $mine) { $old } else { $_ } })
        Remove-Item -LiteralPath (Join-Path -Path (Get-Destination 'earlier') -ChildPath '.pinned-sync/host') -Force

        $outcome = Invoke-LabPush -Name 'earlier'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        Get-ShownText | Should -BeLike '*Note: the commands that were run on the Linux host are an earlier form of them.*pinned-sync ssh earlier*Done.*'
        Assert-CopyIsVerified -Name 'earlier' -Source $source

        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $false }
        $check = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath -Name 'earlier' | Where-Object { $_.Id -eq 'ssh-login' })[0]
        $check.Status | Should -Be 'Warning'
        ($check.Detail -join ' ') | Should -BeLike '*an earlier form of them. Pushes work; but one that is cut off can keep the next one out*'
        $check.Fix | Should -BeLike 'Run:  pinned-sync ssh earlier*'
    }

    It 'says nothing of the kind about commands that are the current ones' {
        Use-PushComputer
        $null = New-PushSetup -Name 'current'
        $outcome = Invoke-LabPush -Name 'current'
        $outcome.Pushed | Should -BeTrue -Because (Get-ShownText)
        Get-ShownText | Should -Not -BeLike '*earlier form*'

        Mock -ModuleName OneDrivePinnedSync -CommandName Get-WslDistribution -MockWith { [pscustomobject]@{ Name = 'Ubuntu'; IsDefault = $true } }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslCommandAvailable -MockWith { $true }
        Mock -ModuleName OneDrivePinnedSync -CommandName Test-WslBlockedByPolicy -MockWith { $false }
        $check = @(Get-PinnedSyncPrerequisite -ConfigPath $script:ConfigPath -Name 'current' | Where-Object { $_.Id -eq 'ssh-login' })[0]
        $check.Status | Should -Be 'OK'
    }
}
