# The calls into WSL, and a push, for real: Windows, wsl.exe and a Linux distribution.
#
# Runs only when PINNED_SYNC_WSL_TESTS is 1, because it works inside the distribution.
#
# The first part is about the calls. Everything else about the work inside the
# distribution is tested on Linux (EndToEnd.Tests.ps1 and WslHelperScript.Tests.ps1); what
# only Windows can show is whether the request, its values and the script get into the
# distribution, and the answer and exit code get back. It creates one folder,
# ~/.config/onedrive-pinned-sync/zz-bridge-test-<random>, and removes it again. It also
# creates and removes one folder under your Windows temporary folder. It connects to
# nothing but port 1 on localhost, where nothing listens.
#
# The second part pushes a folder on the Windows drive: the module, wsl.exe, and rsync and
# ssh inside the distribution, reading the files where Windows keeps them. The Linux host
# is stood in for by an SSH server that the test starts inside the same distribution, as
# the account the distribution gives it, on a port of localhost that it asks the system
# for. Everything that server needs is in one folder, /tmp/pinned-sync-zz-push-test-<random>,
# and the key is restricted the way the setup restricts it. Afterwards the server is
# stopped, and that folder, ~/.config/onedrive-pinned-sync/zz-push-test-<random> and a
# folder under your Windows temporary folder are removed. (Where the distribution's
# account is root, the empty folder /run/sshd is also created if it is missing: an SSH
# server started by root insists on it.) This part needs sshd, rsync with rrsync, python3
# and sha256sum inside the distribution, and skips itself without them; where
# PINNED_SYNC_REQUIRE_LAB is 1, as in CI, that is an error instead.
#
# The copy is checked in ways that do not go through the tool: the files at the
# destination are read with sha256sum and compared with what Get-FileHash says of the
# source, the list the push left there is put to sha256sum --check, and
# linux/pinned-sync-verify is run on the folder.
#
# The last test of the second part stops a push half-way: it starts the tool as a
# process of its own, ends that process while rsync is copying, and looks whether rsync
# inside the distribution ends with it. For that one test the stand-in Linux host is made
# slow, by a stand-in for rrsync in the same folder under /tmp.
#
# Another test has Windows run a push on a schedule: it makes a task in the Windows Task
# Scheduler, under a name no other task has, asks Windows to run it, and removes it again.
#
# The third part is about the VPN add-on. It runs only where PINNED_SYNC_VPN_TESTS is 1 as
# well, as in CI, because it is root inside the distribution and changes its network for
# a while: tests/vpn-lab.sh sets up an OpenVPN server there, in a network of its own, and
# the tool brings a tunnel to it up and down through wsl.exe. It installs OpenVPN in the
# distribution if it is missing. What it makes is removed again: a folder under /tmp, and
# root's folder ~/.config/onedrive-pinned-sync/zz-vpn-test-<random>.
#
# One test changes what the distribution has installed: it has this tool install OpenVPN
# there, with apt-get, as root. It runs only where PINNED_SYNC_WSL_INSTALL_TESTS is 1 as
# well, as in CI.

BeforeDiscovery {
    $script:Enabled = ($env:PINNED_SYNC_WSL_TESTS -eq '1')
    $script:MayInstall = ($script:Enabled -and $env:PINNED_SYNC_WSL_INSTALL_TESTS -eq '1')
    $script:VpnTests = ($script:Enabled -and $env:PINNED_SYNC_VPN_TESTS -eq '1')
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    function Invoke-Helper {
        param([Parameter(Mandatory = $true)] [string] $Verb, [string[]] $Argument = @())
        InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution; Verb = $Verb; Argument = $Argument } {
            Invoke-WslHelper -Distribution $Distribution -Verb $Verb -Argument $Argument -TimeoutSeconds 120
        }
    }

    function Get-Value {
        param([Parameter(Mandatory = $true)] $Result, [Parameter(Mandatory = $true)] [string] $Name)
        if ($Result.Values.ContainsKey($Name)) { return [string]$Result.Values[$Name][0] }
        return ''
    }

    function Get-Said {
        # Everything a request printed, for the message of a failed test.
        param([Parameter(Mandatory = $true)] $Result)
        $parts = @("exit code $($Result.ExitCode)")
        foreach ($key in @($Result.Values.Keys)) { $parts += "$key=$($Result.Values[$key] -join ';')" }
        return (($parts + @($Result.Other)) -join ' | ')
    }
}

Describe 'Calls into a Linux distribution in WSL' -Skip:(-not $script:Enabled) {
    BeforeAll {
        $usable = @(InModuleScope OneDrivePinnedSync { Get-UsableDistribution })
        if ($usable.Count -eq 0) {
            throw 'PINNED_SYNC_WSL_TESTS is set, but WSL has no Linux distribution for this Windows account.'
        }
        $script:Distribution = [string]$usable[0].Name
        $script:Name = 'zz-bridge-test-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8)

        # Spelled with the long names of its folders: a temporary folder is often given in
        # the short 8.3 form, which is one more thing that could go wrong on the way.
        $script:Root = Join-Path -Path (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Temp') -ChildPath "pinned-sync-$($script:Name)"
        # A folder name with what the names of synced folders have (spaces, dashes,
        # brackets), letters beyond ASCII, and everything a shell might act on.
        $script:Leaf = 'Team Site - Documents (it''s new; 100% & more $HOME `id`) ' + [char]0x00FC + [char]0x2013 + [char]0x00E9
        $script:Folder = Join-Path -Path $script:Root -ChildPath $script:Leaf
        New-Item -Path $script:Folder -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path -Path $script:Folder -ChildPath 'minutes.txt') -Value 'minutes of the meeting'
    }

    AfterAll {
        if ($script:Distribution) { Invoke-Helper -Verb 'remove' -Argument @($script:Name) | Out-Null }
        if ($script:Root -and (Test-Path -LiteralPath $script:Root)) {
            Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'finds in the registry the distribution that wsl.exe knows' {
        $list = InModuleScope OneDrivePinnedSync { Invoke-Wsl -ArgumentList @('--list', '--quiet') -TimeoutSeconds 60 }
        $list.ExitCode | Should -Be 0 -Because ($list.Output -join ' | ')
        $list.Output | Should -Contain $script:Distribution
    }

    It 'gets the helper script into the distribution, and its answer back' {
        $status = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution } { Get-WslToolStatus -Distribution $Distribution }
        $status.Answered | Should -BeTrue -Because ($status.Output -join ' | ')
        $status.Missing | Should -BeNullOrEmpty
    }

    It 'gets the exit code of a refused request back' {
        $run = Invoke-Helper -Verb 'key' -Argument @('../x')
        $run.ExitCode | Should -Be 64 -Because (Get-Said $run)
        Get-Value $run 'error' | Should -BeLike '*cannot be used*'
    }

    It 'hands over a Windows folder whose name has spaces, quotes and letters beyond ASCII, and WSL finds it' {
        $run = Invoke-Helper -Verb 'inspect' -Argument @($script:Name, '127.0.0.1', '1', 'you', $script:Folder)
        $run.ExitCode | Should -Be 0 -Because (Get-Said $run)
        Get-Value $run 'visible' | Should -Be 'yes' -Because (Get-Said $run)
        $path = Get-Value $run 'path'
        $path | Should -BeLike '/*'
        $path.Substring($path.LastIndexOf('/') + 1) | Should -BeExactly $script:Leaf
        Get-Value $run 'key' | Should -Be 'no'
        Get-Value $run 'reach' | Should -Be 'no'
        Get-Value $run 'login' | Should -Be 'skipped'
    }

    It 'says that a Linux host does not answer' {
        $run = Invoke-Helper -Verb 'scan' -Argument @($script:Name, '127.0.0.1', '1')
        $run.ExitCode | Should -Be 3 -Because (Get-Said $run)
        Get-Value $run 'error' | Should -Be 'No SSH server answered at 127.0.0.1 port 1.'
    }

    It 'makes a key inside the distribution once, and removes it again' {
        $first = Invoke-Helper -Verb 'key' -Argument @($script:Name)
        $first.ExitCode | Should -Be 0 -Because (Get-Said $first)
        Get-Value $first 'created' | Should -Be 'yes'
        Get-Value $first 'public' | Should -Match ('^ssh-ed25519 [A-Za-z0-9+/]+={0,2} onedrive-pinned-sync:' + [regex]::Escape($script:Name) + '$')

        $second = Invoke-Helper -Verb 'key' -Argument @($script:Name)
        Get-Value $second 'created' | Should -Be 'no'
        Get-Value $second 'public' | Should -Be (Get-Value $first 'public')

        $removed = Invoke-Helper -Verb 'remove' -Argument @($script:Name)
        Get-Value $removed 'removed' | Should -Be 'yes' -Because (Get-Said $removed)
        Get-Value (Invoke-Helper -Verb 'remove' -Argument @($script:Name)) 'removed' | Should -Be 'absent'
    }

    It 'reports the WSL side of a configuration through the check' {
        $config = Join-Path -Path $script:Root -ChildPath 'config.json'
        Save-TestConfiguration -Path $config -Configuration @(
            New-TestConfiguration -Name $script:Name -Source $script:Folder -Library $script:Folder -RemoteHost '127.0.0.1' -RemotePort 1 `
                -RemotePath "pinned-sync/$($script:Name)" -WslDistribution $script:Distribution
        )
        $result = @(Get-PinnedSyncPrerequisite -ConfigPath $config)
        $status = @{}
        foreach ($item in $result) { $status[[string]$item.Id] = [string]$item.Status }
        $report = (@($result | Format-PinnedSyncReport) -join "`n")

        $status['wsl'] | Should -Be 'OK' -Because $report
        $status['wsl-tools'] | Should -Be 'OK' -Because $report
        $status['wsl-source'] | Should -Be 'OK' -Because $report
        $status['remote-host'] | Should -Be 'ActionNeeded' -Because $report
        $status['ssh-setup'] | Should -Be 'ActionNeeded' -Because $report
        $status['ssh-login'] | Should -Be 'Skipped' -Because $report
    }

    It 'is root inside the distribution when it asks to be, without a password' {
        $run = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution } {
            # A package that is not one of the tool's own is refused before anything else,
            # so nothing is installed: what matters is who the request ran as.
            Invoke-WslHelper -Distribution $Distribution -AsRoot -Verb 'install' -Argument @('rsync', 'not-one-of-ours') -TimeoutSeconds 120
        }
        $run.ExitCode | Should -Be 64 -Because (Get-Said $run)
        $who = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution } {
            Invoke-Wsl -ArgumentList @('--distribution', $Distribution, '--user', 'root', '--exec', 'id', '-u') -TimeoutSeconds 60
        }
        $who.ExitCode | Should -Be 0 -Because ($who.Output -join ' | ')
        @($who.Output)[0] | Should -Be '0'
    }

    It 'installs a package that is missing, with apt-get, as root inside the distribution' -Skip:(-not $script:MayInstall) {
        $result = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution } {
            Mock -CommandName Write-UserLine -MockWith { }
            Install-WslPackage -Distribution $Distribution -Package @('openvpn')
        }
        $result.Ok | Should -BeTrue -Because (@($result.Problem) -join ' | ')

        $found = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution } {
            Invoke-Wsl -ArgumentList @('--distribution', $Distribution, '--user', 'root', '--exec', 'sh', '-c', 'command -v openvpn') -TimeoutSeconds 60
        }
        $found.ExitCode | Should -Be 0 -Because ($found.Output -join ' | ')
        @($found.Output)[0] | Should -BeLike '*/openvpn'
    }

    It 'runs the check from the starter script, in a console of its own' {
        $config = Join-Path -Path $script:Root -ChildPath 'config.json'
        $starter = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'windows') -ChildPath 'pinned-sync.cmd'
        $output = @(& $starter check $script:Name -ConfigPath $config 2>&1)
        $text = $output -join "`n"
        # Not ready (there is no Linux host), but it got to the end and said so.
        $LASTEXITCODE | Should -BeIn @(1, 2) -Because $text
        $text | Should -BeLike "*Configuration: $($script:Name)*``[  OK   ``] Source folder visible from WSL*Result: *"
    }
}

Describe 'A push from Windows, through WSL, to an SSH server inside the distribution' -Skip:(-not $script:Enabled) {
    BeforeAll {
        $usable = @(InModuleScope OneDrivePinnedSync { Get-UsableDistribution })
        if ($usable.Count -eq 0) {
            throw 'PINNED_SYNC_WSL_TESTS is set, but WSL has no Linux distribution for this Windows account.'
        }
        $script:Distribution = [string]$usable[0].Name
        $script:PushName = 'zz-push-test-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 8)
        $script:PushRoot = Join-Path -Path (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Temp') -ChildPath "pinned-sync-$($script:PushName)"
        # Named as the folders OneDrive syncs are, with letters beyond ASCII and with
        # everything a shell might act on.
        $script:PushSource = Join-Path -Path $script:PushRoot -ChildPath ('Team Site - Documents (it''s new; 100% & more) ' + [char]0x00FC + [char]0x2013 + [char]0x00E9)
        $script:PushConfig = Join-Path -Path $script:PushRoot -ChildPath 'config.json'
        $script:Starter = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'windows') -ChildPath 'pinned-sync.cmd'
        # Inside the distribution: everything the stand-in for the Linux host has.
        $script:HostRoot = "/tmp/pinned-sync-$($script:PushName)"
        $script:Copy = "$($script:HostRoot)/host-home/pinned-sync/$($script:PushName)"
        $script:Server = $null
        $script:Unusable = ''
        $script:PinKept = $false
        $script:PinSaid = $false
        # The listing of a folder as the module does it, before any test stands in for it.
        $script:RealListing = InModuleScope OneDrivePinnedSync { ${function:Get-CloudFileEntry} }

        function Get-Sorted {
            # In the order of the characters' numbers, as sort does in the C locale.
            param([string[]] $Text = @())
            $copy = [string[]]@($Text | Where-Object { $null -ne $_ })
            [System.Array]::Sort([System.Array]$copy, [System.Collections.IComparer][System.StringComparer]::Ordinal)
            return $copy
        }

        function ConvertTo-Quoted {
            # One value, quoted for a POSIX shell.
            param([Parameter(Mandatory = $true)] [string] $Value)
            return "'" + $Value.Replace("'", "'\''") + "'"
        }

        function Invoke-InWsl {
            # Runs a shell script inside the distribution. It is handed over the way the
            # module hands over its own: on standard input, after a line that does nothing
            # (see Get-WslHelperInput for why).
            param(
                [Parameter(Mandatory = $true)] [string[]] $Line,
                # What reads the script.
                [string[]] $Program = @('sh', '-s'),
                [int] $TimeoutSeconds = 120
            )
            $text = ": 2>/dev/null`n" + ($Line -join "`n") + "`n"
            InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution; Program = $Program; Text = $text; Limit = $TimeoutSeconds } {
                Invoke-Wsl -ArgumentList (@('--distribution', $Distribution, '--exec') + $Program) -InputText $Text -TimeoutSeconds $Limit
            }
        }

        function Get-Answer {
            # The value a script printed as name=value; '' when it printed none.
            param([Parameter(Mandatory = $true)] $Run, [Parameter(Mandatory = $true)] [string] $Name)
            foreach ($line in @($Run.Output)) {
                if (([string]$line).StartsWith("$Name=", [System.StringComparison]::Ordinal)) { return ([string]$line).Substring($Name.Length + 1) }
            }
            return ''
        }

        function Get-ServerLog {
            # The last of what the SSH server wrote down, for the message of a failed test.
            return ((Invoke-InWsl -Line @("tail -n 60 $(ConvertTo-Quoted "$($script:HostRoot)/sshd.log") 2>&1")).Output -join "`n")
        }

        function Set-SourceFile {
            # Writes a file below the source folder, with exactly the given bytes in it.
            param([Parameter(Mandatory = $true)] [string] $RelativePath, [byte[]] $Bytes = @())
            $full = Join-Path -Path $script:PushSource -ChildPath $RelativePath
            [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
            [System.IO.File]::WriteAllBytes($full, $Bytes)
        }

        function Get-TextBytes {
            param([Parameter(Mandatory = $true)] [string] $Text)
            return , [System.Text.Encoding]::UTF8.GetBytes($Text)
        }

        function Get-NoiseBytes {
            # Bytes that no compression or pattern matching can make anything of.
            param([Parameter(Mandatory = $true)] [int] $Count, [Parameter(Mandatory = $true)] [int] $Seed)
            $bytes = New-Object -TypeName 'byte[]' -ArgumentList $Count
            (New-Object -TypeName System.Random -ArgumentList $Seed).NextBytes($bytes)
            return , $bytes
        }

        function Get-LongForm {
            # On Windows, a full path in the form that is not limited to 260 characters,
            # so that the test reaches every file it made, whichever PowerShell runs it
            # and whatever the long-path setting of Windows is.
            param([string] $Path)
            if ([System.IO.Path]::DirectorySeparatorChar -eq [char]'\') { return '\\?\' + $Path }
            return $Path
        }

        function Set-SourcePinned {
            # Marks the source folder and everything in it "Always keep on this device", as
            # OneDrive does: with a Windows attribute.
            $root = Get-LongForm -Path $script:PushSource
            $items = @($root) + @([System.IO.Directory]::GetFileSystemEntries($root, '*', [System.IO.SearchOption]::AllDirectories))
            foreach ($item in $items) {
                try {
                    $now = [int][System.IO.File]::GetAttributes($item)
                    [System.IO.File]::SetAttributes($item, [System.Enum]::ToObject([System.IO.FileAttributes], ($now -bor 0x00080000)))
                }
                catch {
                    # Whether it took is seen in the listing, by the caller.
                    Write-Verbose "The attribute could not be set on ${item}: $($_.Exception.Message)"
                }
            }
        }

        function Use-PinnedSource {
            # Has every file in the source count as kept on this device. Call it in each
            # test that pushes, after the last change to the source.
            #
            # A file system may not keep that attribute on a file outside a folder that
            # OneDrive syncs. Then the listing is still the module's own, of the real
            # folder, and only the attribute is added to what it reports.
            Set-SourcePinned
            $script:PinKept = [bool](Test-OneDrivePinned -Path $script:PushSource).Passed
            if (-not $script:PinSaid) {
                Write-Host "      The 'always keep on this device' attribute, set on ordinary files here, is kept: $($script:PinKept)"
                $script:PinSaid = $true
            }
            if (-not $script:PinKept) {
                Mock -ModuleName OneDrivePinnedSync -CommandName Get-CloudFileEntry -MockWith {
                    foreach ($entry in @(& $script:RealListing -Path $Path)) {
                        if ($entry.Kind -ne 'Error' -and $entry.Kind -ne 'Link') { $entry.Attributes = ([int]$entry.Attributes) -bor 0x00080000 }
                        $entry
                    }
                }
            }
        }

        function Get-ExpectedCopy {
            # What the copy must hold, as "checksum  path" lines: every file in the source
            # but the names the configuration skips, with the checksum that PowerShell's
            # own Get-FileHash gives it.
            $root = $script:PushSource
            $lines = @(
                foreach ($item in @(Get-ChildItem -LiteralPath $root -Recurse -Force -File)) {
                    if ($item.Name -like '~$*' -or $item.Name -like '*.tmp' -or $item.Name -eq 'desktop.ini' -or $item.Name -eq 'Thumbs.db') { continue }
                    $relative = $item.FullName.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
                    '{0}  {1}' -f (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash.ToLowerInvariant(), $relative
                }
            )
            return (Get-Sorted -Text $lines)
        }

        function Get-ExpectedFolder {
            # The folders those files are in.
            param([string[]] $Line = @())
            $folders = New-Object -TypeName 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::Ordinal)
            foreach ($item in $Line) {
                $path = $item.Substring(66)
                $slash = $path.IndexOf('/')
                while ($slash -ge 0) {
                    [void]$folders.Add($path.Substring(0, $slash))
                    $slash = $path.IndexOf('/', $slash + 1)
                }
            }
            return (Get-Sorted -Text @($folders))
        }

        function Get-CopyState {
            # What the destination folder holds, as programs that are not this tool's see
            # it from inside the distribution.
            $run = Invoke-InWsl -TimeoutSeconds 300 -Line @(
                "cd $(ConvertTo-Quoted $script:Copy) || exit 9"
                'find . -type f ! -path "./.pinned-sync/*" -exec sha256sum {} + | sed "s|  \./|  |"'
                'find . -mindepth 1 -type d ! -path "./.pinned-sync" ! -path "./.pinned-sync/*" | sed "s|^\./|folder=|"'
                'find .pinned-sync -mindepth 1 | sed "s|^|own=|"'
                'sha256sum --check --strict --quiet .pinned-sync/manifest >/dev/null 2>&1; echo "checked=$?"'
                'echo "seconds=$(stat -c %Y minutes.txt 2>/dev/null)"'
                "said=`$(python3 $(ConvertTo-Quoted $script:Verifier) . 2>&1); echo `"verified=`$?`""
                'printf "%s\n" "$said" | sed "s|^|report=|"'
                'echo "end=yes"'
            )
            $lines = @($run.Output | ForEach-Object { [string]$_ })
            return [pscustomobject]@{
                Complete = ($lines -contains 'end=yes')
                Files    = @(Get-Sorted -Text @($lines | Where-Object { $_ -cmatch '^[0-9a-f]{64}  ' }))
                Folders  = @(Get-Sorted -Text @($lines | Where-Object { $_.StartsWith('folder=') } | ForEach-Object { $_.Substring(7) }))
                Own      = @(Get-Sorted -Text @($lines | Where-Object { $_.StartsWith('own=') } | ForEach-Object { $_.Substring(4) }))
                Checked  = (Get-Answer -Run $run -Name 'checked')
                Verified = (Get-Answer -Run $run -Name 'verified')
                Seconds  = (Get-Answer -Run $run -Name 'seconds')
                Report   = (@($lines | Where-Object { $_.StartsWith('report=') } | ForEach-Object { $_.Substring(7) }) -join "`n")
                Said     = ($lines -join "`n")
            }
        }

        function Invoke-TestPush {
            # Pushes, and leaves in Get-ShownText only what this push had to say.
            param([switch] $Preview)
            $script:Shown.Clear()
            Invoke-PinnedSyncPush -Name $script:PushName -ConfigPath $script:PushConfig -Preview:$Preview
        }

        # ---- What the stand-in for the Linux host needs inside the distribution ---------
        $look = Invoke-InWsl -Line @(
            'for tool in rsync rrsync ssh ssh-keygen ssh-keyscan python3 sha256sum find sed stat; do'
            '    command -v "$tool" >/dev/null 2>&1 || echo "missing=$tool"'
            'done'
            '[ -x /usr/sbin/sshd ] || command -v sshd >/dev/null 2>&1 || echo "missing=sshd"'
            'echo "looked=yes"'
        )
        if (@($look.Output) -notcontains 'looked=yes') {
            throw "The Linux distribution did not run a script: exit code $($look.ExitCode), $($look.Output -join ' | ')"
        }
        $missing = @($look.Output | Where-Object { $_ -like 'missing=*' } | ForEach-Object { ([string]$_).Substring(8) })
        if ($missing.Count -gt 0) {
            $script:Unusable = "the Linux distribution has no $($missing -join ', '), which the stand-in for the Linux host needs"
            if ($env:PINNED_SYNC_REQUIRE_LAB -eq '1') {
                throw "PINNED_SYNC_REQUIRE_LAB is set, but the push cannot be tested here: $($script:Unusable)."
            }
            return
        }

        # ---- The SSH server ---------------------------------------------------------------
        $start = Invoke-InWsl -Line @(
            'set -eu'
            "root=$(ConvertTo-Quoted $script:HostRoot)"
            'mkdir "$root" "$root/host-home"'
            'chmod 700 "$root"'
            'port=$(python3 -c ''import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'')'
            'ssh-keygen -q -t ed25519 -N "" -f "$root/host_key"'
            'server=/usr/sbin/sshd'
            '[ -x "$server" ] || server=$(command -v sshd)'
            '# Without PAM, the server turns away an account whose password is locked.'
            'pam=no'
            'if [ "$(id -u)" = 0 ] && grep -q "^root:!" /etc/shadow 2>/dev/null; then pam=yes; fi'
            '{'
            '    echo "Port $port"'
            '    echo "ListenAddress 127.0.0.1"'
            '    echo "PidFile $root/sshd.pid"'
            '    echo "AuthorizedKeysFile $root/host-home/.ssh/authorized_keys"'
            '    echo "PasswordAuthentication no"'
            '    echo "KbdInteractiveAuthentication no"'
            '    echo "UsePAM $pam"'
            '    echo "StrictModes no"'
            '    echo "LogLevel VERBOSE"'
            '    echo "HostKey $root/host_key"'
            '} > "$root/sshd_config"'
            'if [ "$(id -u)" = 0 ]; then'
            '    echo "PermitRootLogin prohibit-password" >> "$root/sshd_config"'
            '    # Started by root, the server insists on this folder.'
            '    mkdir -p /run/sshd'
            'fi'
            '# Servers older than OpenSSH 9.8 do not count refused connections, and do not know'
            '# the setting that turns the counting off.'
            'cp "$root/sshd_config" "$root/sshd_config.try"'
            'echo "PerSourcePenalties no" >> "$root/sshd_config.try"'
            'if "$server" -t -f "$root/sshd_config.try" 2>/dev/null; then'
            '    mv "$root/sshd_config.try" "$root/sshd_config"'
            'else'
            '    rm -f "$root/sshd_config.try"'
            'fi'
            '"$server" -t -f "$root/sshd_config"'
            'echo "port=$port"'
            'echo "account=$(id -un)"'
            'echo "server=$server"'
        )
        $script:Port = 0
        [void][int]::TryParse((Get-Answer -Run $start -Name 'port'), [ref]$script:Port)
        $script:Account = Get-Answer -Run $start -Name 'account'
        $program = Get-Answer -Run $start -Name 'server'
        if ($start.ExitCode -ne 0 -or $script:Port -le 0 -or $script:Account -eq '' -or $program -notlike '/*') {
            throw "The SSH server inside the distribution could not be prepared: exit code $($start.ExitCode), $($start.Output -join ' | ')"
        }

        # It runs in the foreground of a wsl.exe of its own, so that the distribution has
        # something to stay up for, and with a window of its own (one that is not shown),
        # so that it holds on to nothing of this process.
        $script:Server = Start-Process -FilePath 'wsl.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
            '--distribution', $script:Distribution, '--exec', $program, '-D', '-f', "$($script:HostRoot)/sshd_config", '-E', "$($script:HostRoot)/sshd.log"
        )
        # The server says in its log when it is ready. Trying a connection instead would be
        # a connection that does not sign in, which a server may count against this computer.
        $listening = $false
        for ($attempt = 0; $attempt -lt 80 -and -not $listening -and -not $script:Server.HasExited; $attempt++) {
            Start-Sleep -Milliseconds 250
            $seen = Invoke-InWsl -Line @("grep -c 'Server listening on' $(ConvertTo-Quoted "$($script:HostRoot)/sshd.log") 2>/dev/null || true")
            $listening = (($seen.Output -join '') -match '^[1-9]')
        }
        if (-not $listening) {
            throw "The SSH server inside the distribution did not start: $(Get-ServerLog)"
        }

        # ---- The source folder, on the Windows drive ------------------------------------
        New-Item -Path $script:PushSource -ItemType Directory -Force | Out-Null
        Set-SourceFile -RelativePath 'minutes.txt' -Bytes (Get-TextBytes -Text "minutes of the meeting`r`n")
        Set-SourceFile -RelativePath '#starts with a hash.txt' -Bytes (Get-TextBytes -Text 'rsync takes a line that starts like this for a comment')
        Set-SourceFile -RelativePath ' starts with a space.txt' -Bytes (Get-TextBytes -Text 'a space in front')
        Set-SourceFile -RelativePath ("General\Plan d'" + [char]0x00E9 + 'quipe (final) & 100%.docx') -Bytes (Get-NoiseBytes -Count 200000 -Seed 1)
        Set-SourceFile -RelativePath 'General\Minutes 2026\notes [1].txt' -Bytes (Get-TextBytes -Text 'notes')
        Set-SourceFile -RelativePath 'General\empty.txt'
        Set-SourceFile -RelativePath 'General\big.bin' -Bytes (Get-NoiseBytes -Count 3000000 -Seed 2)
        Set-SourceFile -RelativePath 'Old\gone soon.txt' -Bytes (Get-TextBytes -Text 'to be deleted')
        Set-SourceFile -RelativePath 'Old\also [gone].txt' -Bytes (Get-TextBytes -Text 'to be deleted as well')
        # Two names the configuration skips, and a folder with nothing in it.
        Set-SourceFile -RelativePath '~$lock.docx' -Bytes (Get-TextBytes -Text 'what Office leaves while a document is open')
        Set-SourceFile -RelativePath 'General\Thumbs.db' -Bytes (Get-TextBytes -Text 'thumbnails')
        New-Item -Path (Join-Path -Path $script:PushSource -ChildPath 'Empty folder') -ItemType Directory -Force | Out-Null
        # A time of last change that is certainly not the time of this test.
        $changed = [System.DateTime]::new(2026, 3, 4, 5, 6, 7, [System.DateTimeKind]::Utc)
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path -Path $script:PushSource -ChildPath 'minutes.txt'), $changed)
        $script:MinutesSeconds = [string]([System.DateTimeOffset]$changed).ToUnixTimeSeconds()

        # ---- The configuration, set up as the setup does it -------------------------------
        $key = Invoke-Helper -Verb 'key' -Argument @($script:PushName)
        $scan = Invoke-Helper -Verb 'scan' -Argument @($script:PushName, '127.0.0.1', [string]$script:Port)
        $trust = Invoke-Helper -Verb 'trust' -Argument @($script:PushName)
        foreach ($step in $key, $scan, $trust) {
            if ($step.ExitCode -ne 0) { throw "SSH could not be set up inside the distribution: $(Get-Said $step) $(Get-ServerLog)" }
        }
        $configuration = New-TestConfiguration -Name $script:PushName -Source $script:PushSource -Library $script:PushSource -RemoteHost '127.0.0.1' `
            -RemotePort $script:Port -RemoteUser $script:Account -RemotePath "pinned-sync/$($script:PushName)" -WslDistribution $script:Distribution
        Save-TestConfiguration -Path $script:PushConfig -Configuration @($configuration)

        # The commands the setup shows for the Linux host, run where a person would paste
        # them: on the "Linux host", whose home folder here is the one under /tmp.
        $commands = InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $configuration; PublicKey = (Get-Value $key 'public') } {
            Get-RemoteSetupScript -Configuration $Configuration -PublicKey $PublicKey
        }
        $prepared = Invoke-InWsl -Line @($commands.TrimEnd("`n")) -Program @('env', "HOME=$($script:HostRoot)/host-home", 'sh', '-s')
        if ($prepared.ExitCode -ne 0 -or ($prepared.Output -join "`n") -notlike '*Ready. This key can now only write into*') {
            throw "The commands for the Linux host did not work: exit code $($prepared.ExitCode), $($prepared.Output -join ' | ')"
        }

        # linux/pinned-sync-verify, where the distribution sees it.
        $verifier = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'linux') -ChildPath 'pinned-sync-verify'
        $script:Verifier = [string](@((Invoke-InWsl -Line @("wslpath -u $(ConvertTo-Quoted $verifier)")).Output) | Select-Object -First 1)
        if ($script:Verifier -notlike '/*') { throw "The distribution cannot find $verifier" }
    }

    AfterAll {
        if ($script:Distribution -and $script:HostRoot -like '/tmp/pinned-sync-zz-push-test-*') {
            # Only the server this test started, and only the folder it made.
            $pidFile = ConvertTo-Quoted "$($script:HostRoot)/sshd.pid"
            Invoke-InWsl -Line @("if [ -s $pidFile ]; then kill `"`$(cat $pidFile)`" 2>/dev/null || true; fi") | Out-Null
            if ($null -ne $script:Server) {
                if (-not $script:Server.WaitForExit(10000)) {
                    Stop-Process -Id $script:Server.Id -Force -ErrorAction SilentlyContinue
                }
            }
            Invoke-InWsl -Line @("rm -rf $(ConvertTo-Quoted $script:HostRoot)") | Out-Null
            Invoke-Helper -Verb 'remove' -Argument @($script:PushName) | Out-Null
        }
        if ($script:PushRoot -and (Test-Path -LiteralPath $script:PushRoot)) {
            Remove-Item -LiteralPath $script:PushRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'signs in to the SSH server with the key made inside the distribution, which may only write into the one folder' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }

        $run = Invoke-Helper -Verb 'login' -Argument @($script:PushName, '127.0.0.1', [string]$script:Port, $script:Account)
        Get-Value $run 'login' | Should -Be 'ok' -Because ((Get-Said $run) + "`n" + (Get-ServerLog))
    }

    It 'refuses, from the starter script, to push files that are not set to stay on this device, and leaves the destination alone' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }

        # Files made the ordinary way are on this device, but nothing says that they will
        # stay: a folder that OneDrive syncs would be free to make them online-only.
        $output = @(& $script:Starter push $script:PushName -ConfigPath $script:PushConfig 2>&1)
        $text = $output -join "`n"
        $LASTEXITCODE | Should -Be 1 -Because $text
        $text | Should -BeLike '*9 file(s) are on this device but not set to always stay on it.*Nothing was changed at the destination.*Not pushed: Not every file in the source is kept on this device.*'

        $state = Get-CopyState
        $state.Complete | Should -BeTrue -Because $state.Said
        $state.Files | Should -BeNullOrEmpty
        $state.Own | Should -BeExactly @('.pinned-sync/host', '.pinned-sync/target')
    }

    It 'copies every file, and the copy holds what the source holds' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole
        Use-PinnedSource
        $expected = @(Get-ExpectedCopy)
        $expected.Count | Should -Be 9

        $outcome = Invoke-TestPush
        $text = Get-ShownText
        $outcome.Pushed | Should -BeTrue -Because ($text + "`n" + (Get-ServerLog))
        $outcome.FileCount | Should -Be 9
        $outcome.Copied | Should -Be 9 -Because $text
        $outcome.Deleted | Should -Be 0
        @($outcome.Extra).Count | Should -Be 0 -Because $text

        $state = Get-CopyState
        $state.Complete | Should -BeTrue -Because $state.Said
        # Every file, each with the content it has on Windows, and nothing else: not the
        # names the configuration skips, and not the folder with nothing in it.
        $state.Files | Should -BeExactly $expected
        $state.Folders | Should -BeExactly @(Get-ExpectedFolder -Line $expected)
        $state.Own | Should -BeExactly @('.pinned-sync/host', '.pinned-sync/manifest', '.pinned-sync/status', '.pinned-sync/target', '.pinned-sync/tmp')
        # The list the push left there agrees with the files, for sha256sum and for the checker.
        $state.Checked | Should -Be '0' -Because $state.Said
        $state.Verified | Should -Be '0' -Because $state.Report
        $state.Report | Should -BeLike "*its SHA-256    $($outcome.ManifestSha256)*VERIFIED by content: the folder holds what the list says*"
        # And a file keeps the time of its last change.
        $state.Seconds | Should -Be $script:MinutesSeconds
    }

    It 'copies nothing when nothing has changed' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole
        Use-PinnedSource

        $outcome = Invoke-TestPush
        $text = Get-ShownText
        $outcome.Pushed | Should -BeTrue -Because $text
        # Which it can only say if the time of each file, as Windows has it, is the time
        # the copy got.
        $outcome.Copied | Should -Be 0 -Because $text
        $outcome.Deleted | Should -Be 0 -Because $text
        $text | Should -BeLike '*0 new, 0 changed, 0 no longer in the source.*Nothing to copy: every file was there already, with the same size and time.*Done.*'
    }

    It 'copies what changed, also where neither size nor time shows it, and deletes what is gone' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole

        # A file whose content changes while its size and the time of its last change stay.
        $big = Join-Path -Path $script:PushSource -ChildPath 'General\big.bin'
        $before = [System.IO.File]::GetLastWriteTimeUtc($big)
        [System.IO.File]::WriteAllBytes($big, (Get-NoiseBytes -Count 3000000 -Seed 3))
        [System.IO.File]::SetLastWriteTimeUtc($big, $before)
        # One that grows, one that is new, and a folder that goes with all that is in it.
        [System.IO.File]::AppendAllText((Join-Path -Path $script:PushSource -ChildPath 'minutes.txt'), 'and one line more')
        Set-SourceFile -RelativePath ('General\New ' + [char]0x00E9 + '.txt') -Bytes (Get-TextBytes -Text 'new')
        Remove-Item -LiteralPath (Join-Path -Path $script:PushSource -ChildPath 'Old') -Recurse -Force
        Use-PinnedSource
        $expected = @(Get-ExpectedCopy)
        $expected.Count | Should -Be 8

        $outcome = Invoke-TestPush
        $text = Get-ShownText
        $outcome.Pushed | Should -BeTrue -Because ($text + "`n" + (Get-ServerLog))
        $outcome.Copied | Should -Be 3 -Because $text
        $outcome.Deleted | Should -Be 2 -Because $text
        $text | Should -BeLike '*1 new, 2 changed, 2 no longer in the source.*2 files deleted.*3 files copied; the other 5 were there already*'

        $state = Get-CopyState
        $state.Complete | Should -BeTrue -Because $state.Said
        $state.Files | Should -BeExactly $expected
        $state.Folders | Should -BeExactly @(Get-ExpectedFolder -Line $expected)
        $state.Folders | Should -Not -Contain 'Old'
        $state.Checked | Should -Be '0' -Because $state.Said
        $state.Verified | Should -Be '0' -Because $state.Report
    }

    It 'says in a preview that nothing would change, and changes nothing' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole
        Use-PinnedSource
        $before = Get-CopyState

        $outcome = Invoke-TestPush -Preview
        $text = Get-ShownText
        $outcome.Problem | Should -Be '' -Because $text
        $outcome.Preview | Should -BeTrue
        $outcome.Copied | Should -Be 0 -Because $text
        $outcome.Deleted | Should -Be 0 -Because $text
        $text | Should -BeLike '*A push now would copy 0 files and delete 0 files.*This was a preview. Nothing was changed.*'
        (Get-CopyState).Said | Should -BeExactly $before.Said
    }

    It 'pushes from the starter script, in a console of its own' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole
        Use-PinnedSource
        if (-not $script:PinKept) {
            # In a console of its own nothing can stand in for the listing.
            Set-ItResult -Skipped -Because 'the file system here does not keep the "always keep on this device" attribute on a file outside a folder that OneDrive syncs'
            return
        }
        Set-SourceFile -RelativePath 'from the starter.txt' -Bytes (Get-TextBytes -Text 'one more')
        Set-SourcePinned

        $output = @(& $script:Starter push $script:PushName -ConfigPath $script:PushConfig 2>&1)
        $text = $output -join "`n"
        $LASTEXITCODE | Should -Be 0 -Because $text
        $text | Should -BeLike '*9 files, all kept on this device.*1 new, 0 changed, 0 no longer in the source.*1 file copied; the other 8 were there already*Done. The copy holds what the source holds, 9 files*'

        $state = Get-CopyState
        $state.Files | Should -BeExactly @(Get-ExpectedCopy)
        $state.Verified | Should -Be '0' -Because $state.Report
    }

    It 'copies a file whose path on Windows is longer than 260 characters' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole
        # What the source holds so far, worked out while every path in it is still short.
        $expected = @(Get-ExpectedCopy)

        # Libraries have such paths: the folder OneDrive syncs to is already deep, and
        # people give folders and documents long names. The file is made from inside the
        # distribution, which knows no such limit, so that making it does not depend on
        # the very thing that is being tested.
        $folders = @(
            ('A folder with a long name ' + ('a' * 60))
            ('and another inside it ' + ('b' * 60))
            ('and a third one ' + ('c' * 60))
        )
        $relative = ($folders -join '/') + '/a file at the very end of it.txt'
        $length = $script:PushSource.Length + 1 + $relative.Length
        $length | Should -BeGreaterThan 300
        # Windows has a setting that lets programs use such paths. Whether it is on says
        # how much a pass here proves, so it is put on record.
        $setting = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name 'LongPathsEnabled' -ErrorAction SilentlyContinue).LongPathsEnabled
        Write-Host "      The path is $length characters long. The long-path setting of Windows (LongPathsEnabled) is: $setting"
        try {
            $made = Invoke-InWsl -Line @(
                'set -eu'
                "source=`$(wslpath -u $(ConvertTo-Quoted $script:PushSource))"
                "mkdir -p `"`$source/$($folders -join '/')`""
                "printf 'deep down' > `"`$source/$relative`""
                'echo "made=yes"'
            )
            Get-Answer -Run $made -Name 'made' | Should -Be 'yes' -Because ($made.Output -join ' | ')
            Use-PinnedSource
            # The SHA-256 of the nine characters "deep down".
            $expected = @(Get-Sorted -Text (@($expected) + @('12ce100854fa31ea8a940e768b03aafbbda1374d2eb42d980aee0a494ba0ce06  ' + $relative)))

            $outcome = Invoke-TestPush
            $text = Get-ShownText
            $outcome.Pushed | Should -BeTrue -Because $text
            $outcome.Copied | Should -Be 1 -Because $text

            $state = Get-CopyState
            $state.Files | Should -BeExactly $expected
            $state.Verified | Should -Be '0' -Because $state.Report
        }
        finally {
            # Removed the way it was made: not every PowerShell can remove it.
            Invoke-InWsl -Line @(
                "source=`$(wslpath -u $(ConvertTo-Quoted $script:PushSource)) || exit 1"
                "rm -rf `"`$source/$($folders[0])`""
            ) | Out-Null
        }
    }

    It 'does not leave rsync running inside the distribution when the tool is stopped, and the next push carries on' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole
        Use-PinnedSource
        if (-not $script:PinKept) {
            Set-ItResult -Skipped -Because 'the tool is started as a process of its own here, which reads the attributes as they are'
            return
        }

        # The "Linux host" is made slow for this test, so that the copying of one file
        # takes long enough to be stopped: a stand-in for rrsync starts the real one and
        # hands it what arrives a little at a time (about 400 KB a second). It ends when
        # the real one does.
        $slow = "$($script:HostRoot)/slow"
        $list = "$($script:HostRoot)/host-home/.ssh/authorized_keys"
        $child = $null
        try {
            $made = Invoke-InWsl -Line @(
                'set -eu'
                "slow=$(ConvertTo-Quoted $slow)"
                "list=$(ConvertTo-Quoted $list)"
                'mkdir -p "$slow"'
                'real=$(command -v rrsync)'
                'cat > "$slow/throttle.py" <<"END_OF_PROGRAM"'
                'import os, select, subprocess, sys, time'
                'child = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE)'
                'out = child.stdin.fileno()'
                'while child.poll() is None:'
                '    ready, _, _ = select.select([0], [], [], 0.2)'
                '    if not ready:'
                '        continue'
                '    data = os.read(0, 4096)'
                '    if not data:'
                '        break'
                '    try:'
                '        view = memoryview(data)'
                '        while view:'
                '            view = view[os.write(out, view):]'
                '    except BrokenPipeError:'
                '        break'
                '    time.sleep(0.01)'
                'try:'
                '    child.stdin.close()'
                'except BrokenPipeError:'
                '    pass'
                'sys.exit(child.wait())'
                'END_OF_PROGRAM'
                'printf "#!/bin/sh\nexec python3 %s/throttle.py %s \"\$@\"\n" "$slow" "$real" > "$slow/rrsync"'
                'chmod +x "$slow/rrsync"'
                'cp "$list" "$slow/authorized_keys.quick"'
                'sed "s| $real pinned-sync-key-| $slow/rrsync pinned-sync-key-|" "$slow/authorized_keys.quick" > "$list"'
                'echo "slowed=$(grep -c "$slow/rrsync" "$list")"'
            )
            Get-Answer -Run $made -Name 'slowed' | Should -Be '1' -Because ($made.Output -join ' | ')

            # A file that is new to the copy.
            Set-SourceFile -RelativePath 'General\film.bin' -Bytes (Get-NoiseBytes -Count 6000000 -Seed 9)
            Use-PinnedSource

            # The tool, as a process of its own: what a scheduled run is, or a window.
            $entry = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'windows') -ChildPath 'pinned-sync.ps1'
            $startInfo = New-Object -TypeName System.Diagnostics.ProcessStartInfo
            $startInfo.FileName = (Get-Process -Id $PID).Path
            $startInfo.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" push {1} -ConfigPath "{2}"' -f $entry, $script:PushName, $script:PushConfig
            $startInfo.UseShellExecute = $false
            $startInfo.CreateNoWindow = $true
            $startInfo.RedirectStandardOutput = $true
            $startInfo.RedirectStandardError = $true
            $child = New-Object -TypeName System.Diagnostics.Process
            $child.StartInfo = $startInfo
            [void]$child.Start()
            $null = $child.StandardError.ReadToEndAsync()
            # What it says is kept line by line, for the message of a test that fails.
            $said = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $line = $child.StandardOutput.ReadLineAsync()

            # Until rsync is at work on the new file inside the distribution, and a good
            # part of the file has arrived.
            $copying = $false
            for ($attempt = 0; $attempt -lt 240 -and -not $copying -and -not $child.HasExited; $attempt++) {
                Start-Sleep -Milliseconds 250
                while ($line.IsCompleted -and $null -ne $line.Result) {
                    $said.Add([string]$line.Result)
                    $line = $child.StandardOutput.ReadLineAsync()
                }
                $look = Invoke-InWsl -Line @(
                    "echo `"rsync=`$(pgrep -fc -- '--files-from=.*$($script:PushName).*fresh[.]list')`""
                    "echo `"arriving=`$(find $(ConvertTo-Quoted "$($script:Copy)/.pinned-sync/tmp") -type f -size +400k 2>/dev/null | head -n 1)`""
                )
                $copying = ((Get-Answer -Run $look -Name 'rsync') -match '^[1-9]') -and ((Get-Answer -Run $look -Name 'arriving') -ne '')
            }
            $copying | Should -BeTrue -Because "the push should be copying the large file by now. It has exited: $($child.HasExited). It said: $($said -join ' | ') ... and the server: $(Get-ServerLog)"

            # The tool goes away, as when its window is closed or a scheduled run is ended.
            $child.Kill()
            [void]$child.WaitForExit(10000)

            $gone = $false
            for ($attempt = 0; $attempt -lt 80 -and -not $gone; $attempt++) {
                Start-Sleep -Milliseconds 250
                $look = Invoke-InWsl -Line @("echo `"rsync=`$(pgrep -fc -- '--files-from=.*$($script:PushName)')`"")
                $gone = ((Get-Answer -Run $look -Name 'rsync') -eq '0')
            }
            $gone | Should -BeTrue -Because 'rsync is to end inside the distribution when the tool has gone'

            # It closed its connection properly, so the Linux host kept the part of the
            # new file that had arrived, under the file's own name.
            $size = ''
            for ($attempt = 0; $attempt -lt 40 -and $size -notmatch '^[0-9]+$'; $attempt++) {
                Start-Sleep -Milliseconds 250
                $part = Invoke-InWsl -Line @("echo `"part=`$(stat -c %s $(ConvertTo-Quoted "$($script:Copy)/General/film.bin") 2>/dev/null)`"")
                $size = Get-Answer -Run $part -Name 'part'
            }
            $size | Should -Match '^[0-9]+$' -Because 'the Linux host keeps the part of a new file that had arrived'
            [int]$size | Should -BeGreaterThan 0
            [int]$size | Should -BeLessThan 6000000
            Write-Host "      Stopped with $size of 6000000 bytes at the destination."
        }
        finally {
            if ($null -ne $child) {
                if (-not $child.HasExited) { $child.Kill() }
                $child.Dispose()
            }
            # The Linux host as it was: quick again.
            Invoke-InWsl -Line @(
                "slow=$(ConvertTo-Quoted $slow)"
                "list=$(ConvertTo-Quoted $list)"
                'if [ -s "$slow/authorized_keys.quick" ]; then cat "$slow/authorized_keys.quick" > "$list"; fi'
                'rm -rf "$slow"'
            ) | Out-Null
        }

        # The next push finds the part and completes the file.
        $outcome = Invoke-TestPush
        $text = Get-ShownText
        $outcome.Pushed | Should -BeTrue -Because ($text + "`n" + (Get-ServerLog))
        $state = Get-CopyState
        $state.Complete | Should -BeTrue -Because $state.Said
        $state.Files | Should -BeExactly @(Get-ExpectedCopy)
        $state.Verified | Should -Be '0' -Because $state.Report
    }

    It 'pushes on a schedule: Windows runs the task, with no window, and it leaves its record and its log' {
        if ($script:Unusable) { Set-ItResult -Skipped -Because $script:Unusable; return }
        Use-ScriptedConsole
        Use-PinnedSource
        if (-not $script:PinKept) {
            Set-ItResult -Skipped -Because 'the scheduled task starts the tool as a process of its own, which reads the attributes as they are'
            return
        }

        $taskName = InModuleScope OneDrivePinnedSync -Parameters @{ ConfigPath = $script:PushConfig } { Get-ScheduledTaskName -ConfigPath $ConfigPath }
        # A name of its own: not the task a person may really have on this computer.
        $taskName | Should -Match '^onedrive-pinned-sync [0-9a-f]{8}$'
        $stateRoot = Join-Path -Path $script:PushRoot -ChildPath 'state'
        $recordPath = Join-Path -Path $stateRoot -ChildPath 'scheduled-last.txt'
        $logPath = Join-Path -Path $stateRoot -ChildPath 'scheduled.log'

        function Read-RunRecord {
            $values = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $recordPath } { Read-ScheduledRunRecord -Path $Path }
            if ($null -eq $values) { return @{} }
            return $values
        }

        function Wait-ForRun {
            # Until a run that started after the given moment says that it is done.
            param([string] $Since, [int] $Seconds)
            for ($waited = 0; $waited -lt $Seconds; $waited++) {
                $record = Read-RunRecord
                $begun = ([string]$record['started'] -ne '' -and [string]::CompareOrdinal([string]$record['started'], $Since) -ge 0)
                if ($begun -and [string]$record['state'] -eq 'done') { return 'done' }
                if ($begun -and $waited -ge $Seconds - 1) { return 'running' }
                Start-Sleep -Seconds 1
            }
            return 'nothing'
        }

        try {
            Invoke-PinnedSyncCommand -Command 'schedule' -Every '1h' -ConfigPath $script:PushConfig | Should -Be 0 -Because (Get-ShownText)
            $schedule = Get-PinnedSyncSchedule -ConfigPath $script:PushConfig
            $schedule.Scheduled | Should -BeTrue
            $schedule.EveryMinutes | Should -Be 60
            $schedule.ShowWindow | Should -BeFalse
            $schedule.RunsThisCopy | Should -BeTrue

            # Something for the run to push.
            Set-SourceFile -RelativePath 'General\scheduled.txt' -Bytes (Get-TextBytes -Text 'pushed by the scheduled run')
            Use-PinnedSource

            $since = InModuleScope OneDrivePinnedSync { Get-UtcStamp }
            InModuleScope OneDrivePinnedSync -Parameters @{ Name = $taskName } { Start-TaskSchedulerTask -Name $Name }
            $how = 'by the Task Scheduler of Windows'
            $result = Wait-ForRun -Since $since -Seconds 120
            if ($result -eq 'nothing') {
                # Windows runs such a task only for somebody who is signed in at the
                # screen, which a build machine may not count as. Then what the task
                # holds is run as it holds it, so that the command itself is still tried.
                $task = InModuleScope OneDrivePinnedSync -Parameters @{ Name = $taskName } { Get-TaskSchedulerTask -Name $Name }
                $held = InModuleScope OneDrivePinnedSync -Parameters @{ Xml = [string]$task.Xml } { ConvertFrom-ScheduledTaskXml -Xml $Xml }
                $how = "directly, as the task holds it (the Task Scheduler did not run it here: state $($task.State), last result $($task.LastTaskResult))"
                $since = InModuleScope OneDrivePinnedSync { Get-UtcStamp }
                $direct = Start-Process -FilePath $held.Command -ArgumentList $held.Arguments -PassThru -WindowStyle Hidden
                $result = Wait-ForRun -Since $since -Seconds 180
                if (-not $direct.HasExited) { [void]$direct.WaitForExit(30000) }
            }
            Write-Host "      The scheduled push was run $how."

            $said = ''
            if (Test-Path -LiteralPath $logPath) { $said = (Get-Content -LiteralPath $logPath) -join "`n" }
            $result | Should -Be 'done' -Because "the scheduled run has to report. Its log: $said"
            $record = Read-RunRecord
            $record["config.$($script:PushName)"] | Should -Be 'pushed' -Because $said
            $record['pushed'] | Should -Be '1'
            $record['failed'] | Should -Be '0'
            $said | Should -BeLike "*=== Scheduled push, started *Push '$($script:PushName)':*Done. The copy holds what the source holds*=== Finished *: 1 pushed, 0 not pushed ===*"

            # And the copy holds the new file.
            $state = Get-CopyState
            $state.Files | Should -BeExactly @(Get-ExpectedCopy)
            $state.Verified | Should -Be '0' -Because $state.Report

            # The check says how it went.
            $check = @(Get-PinnedSyncPrerequisite -ConfigPath $script:PushConfig | Where-Object { $_.Id -eq 'schedule' })[0]
            $check.Status | Should -Be 'OK' -Because ($check.Detail -join ' | ')
            ($check.Detail -join ' ') | Should -BeLike '*every hour, without a window*pushed 1 configuration.*'
        }
        finally {
            Invoke-PinnedSyncCommand -Command 'schedule' -Off -ConfigPath $script:PushConfig | Out-Null
        }
        (Get-PinnedSyncSchedule -ConfigPath $script:PushConfig).Scheduled | Should -BeFalse
    }
}

Describe 'A VPN tunnel inside the distribution, to an OpenVPN server set up there' -Skip:(-not $script:VpnTests) {
    BeforeAll {
        $usable = @(InModuleScope OneDrivePinnedSync { Get-UsableDistribution })
        if ($usable.Count -eq 0) {
            throw 'PINNED_SYNC_WSL_TESTS is set, but WSL has no Linux distribution for this Windows account.'
        }
        $script:Distribution = [string]$usable[0].Name
        $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
        $script:VpnName = "zz-vpn-test-$id"
        $script:VpnLab = "/tmp/pinned-sync-vpn-lab-$id"
        $script:VpnUnusable = ''
        $script:VpnAddress = ''
        $script:VpnPort = 0
        $script:VpnProfileText = ''

        function Invoke-AsRoot {
            # A shell script run as root inside the distribution, handed over on standard input.
            param([Parameter(Mandatory = $true)] [string[]] $Line, [int] $TimeoutSeconds = 180)
            $text = ": 2>/dev/null`n" + ($Line -join "`n") + "`n"
            InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution; Text = $text; Limit = $TimeoutSeconds } {
                Invoke-Wsl -ArgumentList @('--distribution', $Distribution, '--user', 'root', '--exec', 'sh', '-s') -InputText $Text -TimeoutSeconds $Limit
            }
        }

        function Get-RootAnswer {
            param($Run, [string] $Name)
            foreach ($line in @($Run.Output)) {
                if (([string]$line).StartsWith("$Name=", [System.StringComparison]::Ordinal)) { return ([string]$line).Substring($Name.Length + 1) }
            }
            return ''
        }

        function Test-Reached {
            # Whether what stands in for the Linux host answers, from inside the distribution.
            $run = Invoke-AsRoot -TimeoutSeconds 60 -Line @(
                "python3 - <<'END_OF_PROGRAM'"
                'import socket, sys'
                's = socket.socket()'
                's.settimeout(3)'
                "sys.exit(0 if s.connect_ex(('$($script:VpnAddress)', $($script:VpnPort))) == 0 else 1)"
                'END_OF_PROGRAM'
                'echo "reached=$?"'
            )
            return ((Get-RootAnswer -Run $run -Name 'reached') -eq '0')
        }

        function Get-ClientCount {
            $run = Invoke-AsRoot -TimeoutSeconds 60 -Line @("echo `"clients=`$(pgrep -fc -- 'openvpn --config .*/$($script:VpnName)/vpn.conf')`"")
            return [int](Get-RootAnswer -Run $run -Name 'clients')
        }

        # Something for the distribution to stay up for while these tests run: WSL stops
        # a distribution in which nothing is running that a wsl.exe is waiting for, and
        # with it the VPN server that is set up below.
        $script:VpnKeeper = Start-Process -FilePath 'wsl.exe' -WindowStyle Hidden -PassThru -ArgumentList @('--distribution', $script:Distribution, '--exec', 'sleep', '3600')

        # OpenVPN, installed the way the tool installs it, if it is not there yet.
        $have = Invoke-AsRoot -Line @('command -v openvpn >/dev/null 2>&1 && echo "have=yes" || echo "have=no"')
        if ((Get-RootAnswer -Run $have -Name 'have') -ne 'yes') {
            $installed = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution } {
                Mock -CommandName Write-UserLine -MockWith { }
                Install-WslPackage -Distribution $Distribution -Package @('openvpn')
            }
            if (-not $installed.Ok) { throw "OpenVPN could not be installed inside the distribution: $($installed.Problem -join ' | ')" }
        }

        # The VPN to connect to: tests/vpn-lab.sh, run as root inside the distribution.
        $labScript = Join-Path -Path $PSScriptRoot -ChildPath 'vpn-lab.sh'
        $up = Invoke-AsRoot -TimeoutSeconds 240 -Line @(
            "script=`$(wslpath -u '$labScript') || exit 1"
            "sh `"`$script`" up '$($script:VpnLab)' root"
        )
        if ((Get-RootAnswer -Run $up -Name 'ready') -ne 'yes') {
            # A distribution whose kernel cannot make a network of its own cannot hold this
            # VPN. That is not the tool's doing; the same tests run on Linux.
            $script:VpnUnusable = "the VPN for the tests could not be set up inside the distribution: $($up.Output -join ' | ')"
            Write-Host "      Not tested here: $($script:VpnUnusable)"
            return
        }
        $script:VpnAddress = Get-RootAnswer -Run $up -Name 'address'
        $script:VpnPort = [int](Get-RootAnswer -Run $up -Name 'port')
        $read = Invoke-AsRoot -Line @("cat '$($script:VpnLab)/client.ovpn'")
        $script:VpnProfileText = ($read.Output -join "`n") + "`n"
        $script:VpnConfiguration = [pscustomobject]@{ Name = $script:VpnName; WslDistribution = $script:Distribution; VpnAddress = $script:VpnAddress }
    }

    AfterAll {
        if ($script:Distribution -and $script:VpnLab -like '/tmp/pinned-sync-vpn-lab-*') {
            $labScript = Join-Path -Path $PSScriptRoot -ChildPath 'vpn-lab.sh'
            Invoke-AsRoot -Line @("script=`$(wslpath -u '$labScript') || exit 1", "sh `"`$script`" down '$($script:VpnLab)'") | Out-Null
            InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution; Name = $script:VpnName } {
                Invoke-WslHelper -Distribution $Distribution -AsRoot -Verb 'vpn-remove' -Argument @($Name) -TimeoutSeconds 60
            } | Out-Null
        }
        if ($null -ne $script:VpnKeeper -and -not $script:VpnKeeper.HasExited) {
            Stop-Process -Id $script:VpnKeeper.Id -Force -ErrorAction SilentlyContinue
        }
    }

    It 'stores the profile it made, as root, through wsl.exe' {
        if ($script:VpnUnusable) { Set-ItResult -Skipped -Because $script:VpnUnusable; return }
        $made = InModuleScope OneDrivePinnedSync -Parameters @{ Text = $script:VpnProfileText } { ConvertTo-TunnelProfile -Text $Text }
        $made.Problems | Should -BeNullOrEmpty
        @($made.LeftOut | ForEach-Object { $_.Name }) | Should -Be @('redirect-gateway', 'dhcp-option', 'script-security', 'up', 'block-outside-dns', 'verb')
        $encoded = [System.Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($made.Text))
        $stored = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution; Name = $script:VpnName; Profile = $encoded } {
            Invoke-WslHelper -Distribution $Distribution -AsRoot -Verb 'vpn-store' -Argument @($Name, $Profile, '-', '-') -TimeoutSeconds 60
        }
        $stored.ExitCode | Should -Be 0 -Because (Get-Said $stored)
        Get-Value $stored 'stored' | Should -Be 'yes'

        $state = InModuleScope OneDrivePinnedSync -Parameters @{ Distribution = $script:Distribution; Name = $script:VpnName } { Get-VpnState -Distribution $Distribution -Name $Name }
        $state.Answered | Should -BeTrue -Because $state.Failure
        $state.Root | Should -BeTrue
        $state.OpenVpn | Should -BeTrue
        $state.Tunnel | Should -BeTrue
        $state.Profile | Should -BeTrue
        Write-Host "      Inside the distribution: $($state.Version)"
    }

    It 'brings the tunnel up through wsl.exe, reaches what is behind it, and takes it down again' {
        if ($script:VpnUnusable) { Set-ItResult -Skipped -Because $script:VpnUnusable; return }
        Test-Reached | Should -BeFalse
        $tunnel = InModuleScope OneDrivePinnedSync -Parameters @{ Configuration = $script:VpnConfiguration } { Start-PushTunnel -Configuration $Configuration -LimitSeconds 300 }
        try {
            $tunnel.Up | Should -BeTrue -Because ($tunnel.Problem -join ' | ')
            Test-Reached | Should -BeTrue
            Get-ClientCount | Should -Be 1
        }
        finally {
            InModuleScope OneDrivePinnedSync -Parameters @{ Tunnel = $tunnel } { Stop-PushTunnel -Tunnel $Tunnel }
        }
        Get-ClientCount | Should -Be 0
        Test-Reached | Should -BeFalse
    }

    It 'takes the tunnel down when the tool that started it goes away' {
        if ($script:VpnUnusable) { Set-ItResult -Skipped -Because $script:VpnUnusable; return }
        # The tool, as a process of its own, which starts the tunnel and then does nothing.
        $holder = Join-Path -Path $TestDrive -ChildPath 'hold-tunnel.ps1'
        Set-Content -LiteralPath $holder -Value @'
param([string] $Module, [string] $Distribution, [string] $Name, [string] $Address)
Import-Module -Name $Module -Force
$configuration = [pscustomobject]@{ Name = $Name; WslDistribution = $Distribution; VpnAddress = $Address }
$tunnel = & (Get-Module -Name OneDrivePinnedSync) { param($Configuration) Start-PushTunnel -Configuration $Configuration -LimitSeconds 600 } $configuration
[Console]::Out.WriteLine("up=$($tunnel.Up) $($tunnel.Problem -join ' | ')")
Start-Sleep -Seconds 600
'@
        $module = Join-Path -Path (Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'windows') -ChildPath 'OneDrivePinnedSync') -ChildPath 'OneDrivePinnedSync.psd1'
        $startInfo = New-Object -TypeName System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = (Get-Process -Id $PID).Path
        $startInfo.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" "{1}" {2} {3} {4}' -f $holder, $module, $script:Distribution, $script:VpnName, $script:VpnAddress
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $child = New-Object -TypeName System.Diagnostics.Process
        $child.StartInfo = $startInfo
        [void]$child.Start()
        try {
            $null = $child.StandardError.ReadToEndAsync()
            $line = $child.StandardOutput.ReadLineAsync()
            [void]$line.Wait(150000)
            $said = ''
            if ($line.IsCompleted) { $said = [string]$line.Result }
            $said | Should -BeLike 'up=True*' -Because 'the tunnel has to be up before the tool is ended'
            Test-Reached | Should -BeTrue

            # The tool goes away, as when its window is closed or a scheduled run is ended.
            $child.Kill()
            [void]$child.WaitForExit(10000)
            $gone = $false
            for ($waited = 0; $waited -lt 60 -and -not $gone; $waited++) {
                Start-Sleep -Milliseconds 500
                $gone = ((Get-ClientCount) -eq 0)
            }
            $gone | Should -BeTrue -Because 'OpenVPN is to end inside the distribution when the tool has gone'
            Test-Reached | Should -BeFalse
        }
        finally {
            if (-not $child.HasExited) { $child.Kill() }
            $child.Dispose()
        }
    }
}
