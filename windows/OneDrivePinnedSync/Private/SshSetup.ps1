# The parts of SSH setup. Initialize-PinnedSyncSsh puts them in order.

function Get-DestinationText {
    # How a configuration's destination is shown to the person.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] $Configuration
    )

    return ('{0}@{1}:{2}' -f $Configuration.RemoteUser, $Configuration.RemoteHost, $Configuration.RemotePath)
}

function Get-RemoteSetupScript {
    # The commands to run once on the Linux host. They create the destination folder, mark
    # it as belonging to this configuration, and add the key to ~/.ssh/authorized_keys so
    # that it can do one thing only: let rsync write into that folder.
    #
    # What the key runs is a small script that the commands put in
    # ~/.local/share/onedrive-pinned-sync (Resources/pinned-sync-receive.sh). It ends a
    # session that a cut-off push of this same key left behind, and runs rrsync. That
    # folder is one the key cannot write into: the destination may not be a settings
    # folder, nor hold the home folder. The last word of the command stands for the key:
    # a stretch of the key itself, which is not secret.
    #
    # Everything is checked before anything is changed. The destination folder must be new,
    # empty, or already marked for this configuration: whatever else is in it would be
    # deleted by the first push. It may not be a settings folder such as ~/.ssh, where a
    # key that can write could give itself more rights.
    #
    # authorized_keys decides who can sign in to the account, so it is handled with care:
    # the new list is built beside it from a copy, it must hold every line the old one
    # held (except an earlier line for this same key) plus one, and if writing it fails
    # the old content is put back.
    #
    # The block holds no single quote and no exclamation mark, so it can be pasted as it
    # is into bash, zsh or fish.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $Configuration,
        [Parameter(Mandatory = $true)] [string] $PublicKey
    )

    # Each value below ends up between double quotes in a shell script, so each is checked
    # to hold nothing a shell would act on.
    if ((Get-NameProblem -Value $Configuration.Name) -ne '' -or (Get-RemotePathProblem -Value $Configuration.RemotePath) -ne '') {
        throw 'This configuration has a name or a destination folder that cannot be used.'
    }
    if ($PublicKey -cnotmatch '^ssh-ed25519 [A-Za-z0-9+/]+={0,2} onedrive-pinned-sync:[A-Za-z0-9._-]+$') {
        throw 'The key inside WSL is not in the form this tool creates.'
    }

    $destination = ConvertTo-RemotePath -Value $Configuration.RemotePath
    if (-not $destination.StartsWith('/')) { $destination = '$HOME/' + $destination }

    $lines = @(
        "sh -c '"
        'set -e'
        'umask 077'
        ('dest="{0}"' -f $destination)
        ('name="{0}"' -f $Configuration.Name)
        ('key="{0}"' -f $PublicKey)
        'tool=$(command -v rrsync) || { echo "rrsync was not found. Install the rsync package (some systems package rrsync separately), then run these commands again."; exit 1; }'
        'code=0'
        '"$tool" -h >/dev/null 2>&1 || code=$?'
        'if [ "$code" -ge 126 ]; then echo "rrsync is installed but does not start. It needs python3."; exit 1; fi'
        'lib="$HOME/.local/share/onedrive-pinned-sync"'
        'for value in "$dest" "$tool" "$lib"; do'
        '  if [ -n "$(printf %s "$value" | tr -d "A-Za-z0-9._/-")" ]; then echo "The path $value has characters this setup cannot handle."; exit 1; fi'
        'done'
        'case "$HOME/" in "$dest"/*) echo "$dest is your home folder, or contains it. Choose a folder of its own for the copy."; exit 1 ;; esac'
        'case "$dest/" in "$HOME"/.*) echo "$dest is inside a settings folder of your home folder. Choose a folder of its own for the copy."; exit 1 ;; esac'
        'mark="$dest/.pinned-sync/target"'
        'if [ -f "$mark" ]; then'
        '  if [ "$(cat "$mark")" = "$name" ]; then :; else echo "$dest is already the destination of another configuration ($(tr -cd "A-Za-z0-9._-" < "$mark" | cut -c1-64)). Choose another folder for this one."; exit 1; fi'
        'elif [ -d "$dest" ]; then'
        '  for entry in "$dest"/* "$dest"/.*; do'
        '    case "$entry" in "$dest/." | "$dest/.." | "$dest/.pinned-sync") continue ;; esac'
        '    if [ -e "$entry" ] || [ -L "$entry" ]; then echo "$dest already has files in it. Everything in the destination folder that is not in the source gets deleted, so the copy needs a folder of its own: choose a new one (pinned-sync edit $name, on the Windows computer) or empty this one."; exit 1; fi'
        '  done'
        'fi'
        'list="$HOME/.ssh/authorized_keys"'
        'new="$list.pinned-sync-new"'
        'old="$list.pinned-sync-old"'
        'mkdir -p "$dest/.pinned-sync" "$HOME/.ssh" "$lib"'
        'cat > "$lib/receive.new" <<"PINNED_SYNC_RECEIVE"'
        (Get-ReceiveScriptText)
        'PINNED_SYNC_RECEIVE'
        'cat "$lib/receive.new" > "$lib/receive"'
        'rm -f "$lib/receive.new"'
        'printf "%s\n" "$name" > "$mark"'
        ('printf "%s\n" "{0}" > "$dest/.pinned-sync/host"' -f $script:HostSetupVersion)
        'touch "$list"'
        'cp -p "$list" "$old"'
        'blob=$(printf %s "$key" | cut -d" " -f2)'
        'code=0'
        'grep -vF -- "$blob" "$old" > "$new" || code=$?'
        'if [ "$code" -gt 1 ]; then rm -f "$new" "$old"; echo "Could not read $list. Nothing was changed."; exit 1; fi'
        'word=pinned-sync-key-$(printf %s "$blob" | tr -cd "A-Za-z0-9" | cut -c26-45)'
        'printf "command=\"/bin/sh %s %s %s %s %s\",restrict %s\n" "$lib/receive" "$name" "$dest" "$tool" "$word" "$key" >> "$new"'
        'before=$(grep -c "" "$old" || true)'
        'same=$(grep -cF -- "$blob" "$old" || true)'
        'after=$(grep -c "" "$new" || true)'
        'if [ "$after" -eq "$((before - same + 1))" ]; then :; else rm -f "$new" "$old"; echo "The new list of keys did not come out right. Nothing was changed."; exit 1; fi'
        'if cat "$new" > "$list"; then rm -f "$new" "$old"; else cat "$old" > "$list" || true; rm -f "$new"; echo "Could not write $list. A copy of it as it was is in $old"; exit 1; fi'
        'if command -v restorecon >/dev/null 2>&1; then restorecon -F "$HOME/.ssh" "$list" >/dev/null 2>&1 || true; fi'
        'echo "Ready. This key can now only write into $dest"'
        "'"
    )
    return (($lines -join "`n") + "`n")
}

function Test-RemoteLogin {
    # Tries the sign-in from inside WSL and says what the Linux host lets the key do.
    # State is one of: ok, denied, unrestricted, marker, hostkey, unreachable, failed.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [string] $Distribution,
        [Parameter(Mandatory = $true)] $Configuration,
        # The address of the Linux host through the VPN tunnel, when one is up.
        [AllowEmptyString()] [string] $Via = ''
    )

    $arguments = @($Configuration.Name, $Configuration.RemoteHost, [string]$Configuration.RemotePort, $Configuration.RemoteUser)
    $setting = @{}
    if ($Via -ne '') { $setting['PINNED_SYNC_VIA'] = $Via }
    $run = Invoke-WslHelper -Distribution $Distribution -Verb 'login' -Argument $arguments -TimeoutSeconds 120 -Setting $setting

    $state = Get-HelperValue $run 'login'
    $detail = @(Get-HelperValueList $run 'detail')
    if ($run.TimedOut -or $run.ExitCode -ne 0 -or $state -eq '') {
        $state = 'failed'
        $detail = @(Get-HelperFailure $run)
    }
    return [pscustomobject]@{
        State     = $state
        Detail    = $detail
        # Whether the commands that were run on the Linux host are the ones this version
        # of the tool shows: current, old, or unknown.
        HostSetup = (Get-HelperValue $run 'hostsetup' 'unknown')
    }
}

function Get-UnreachableAdvice {
    # What to try when the Linux host does not answer, going by what ssh said about it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $Configuration,
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Detail
    )

    $said = (@($Detail | Where-Object { $_ }) -join "`n")
    if ($said -match 'Connection (closed|reset)') {
        return 'The host is there, but it closed the connection. An SSH server does that for a short while to a computer whose sign-ins were refused several times in a row: wait a minute, then try again.'
    }
    if ($said -match 'Could not resolve hostname') {
        return "The name '$($Configuration.RemoteHost)' is not known inside WSL. If it is misspelled:  pinned-sync edit $($Configuration.Name)   A name that only a VPN on Windows provides is not always known inside WSL."
    }
    return "Check that this computer can reach the host; a VPN on Windows is not always visible to WSL. If the host or port is wrong:  pinned-sync edit $($Configuration.Name)"
}

function Get-LoginProblem {
    # What a sign-in result other than "ok" means, in sentences.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)] [string] $State,
        [Parameter(Mandatory = $true)] $Configuration,
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Detail
    )

    $extra = @($Detail | Where-Object { $_ } | ForEach-Object { "  $_" })
    switch ($State) {
        'denied' {
            return @(
                'The Linux host refused the key. The commands for the Linux host end with a line that starts'
                "with `"Ready.`" when they have worked. Either they have not been run there yet, they stopped"
                "with a message of their own, or they were run under another account than '$($Configuration.RemoteUser)'."
            )
        }
        'unrestricted' {
            return @('The Linux host let this key run an ordinary command, so the key is not limited to the destination folder. Nothing should be pushed until it is.')
        }
        'marker' {
            return @("The key signs in, but the folder it may write into on the Linux host was not prepared for the configuration '$($Configuration.Name)'.")
        }
        'hostkey' {
            return @('The Linux host does not show the identity that was accepted during setup. That is expected if the host was reinstalled. If it was not, find out why before going further.')
        }
        'unreachable' {
            return @("No connection to $($Configuration.RemoteHost) port $($Configuration.RemotePort) from inside WSL.") + $extra +
            @(Get-UnreachableAdvice -Configuration $Configuration -Detail $Detail)
        }
        default {
            return @('The sign-in test did not work:') + $extra
        }
    }
}

function Select-WslDistribution {
    # Decides which Linux distribution holds the key. Returns '' when there is none to use,
    # after telling the person what to do about it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] $Configuration
    )

    $install = 'From an administrator PowerShell window run:  wsl --install -d Ubuntu'
    $afterwards = "Then restart Windows, start Ubuntu once to create your Linux account, and run:  pinned-sync ssh $($Configuration.Name)"

    if (-not (Test-IsWindowsHost)) {
        Write-UserLine 'SSH is set up inside WSL, which needs Windows.'
        return ''
    }
    if (Test-WslBlockedByPolicy) {
        Write-UserLine 'WSL is turned off by policy on this computer, so SSH cannot be set up here.'
        return ''
    }
    if (-not (Test-WslCommandAvailable)) {
        Write-UserLine 'WSL is not installed.'
        Write-UserLine $install
        Write-UserLine $afterwards
        return ''
    }

    $usable = @(Get-UsableDistribution)
    if ($usable.Count -eq 0) {
        Write-UserLine 'WSL has no Linux distribution to work in.'
        Write-UserLine $install
        Write-UserLine $afterwards
        return ''
    }
    $names = @($usable | ForEach-Object { [string]$_.Name })

    $current = [string]$Configuration.WslDistribution
    if ($current -ne '') {
        $registered = Find-Spelling -List $names -Name $current
        if ($registered -ne '') {
            Write-UserLine "Using the Linux distribution '$registered', as before."
            return $registered
        }
        Write-UserLine "This configuration used the Linux distribution '$current', which is no longer installed. Its key went with it, so a new one will be made."
    }

    if ($names.Count -eq 1) {
        Write-UserLine "Using the Linux distribution '$($names[0])'."
        return [string]$names[0]
    }

    Write-UserLine 'Which Linux distribution should hold the key and run the push?'
    $labels = @(
        foreach ($item in $usable) {
            if ($item.IsDefault) { "$($item.Name)  (the default)" } else { [string]$item.Name }
        }
    )
    $choice = Read-UserChoice -Option $labels -Default 0
    return [string]$names[$choice]
}

function Confirm-RemoteIdentity {
    # Fetches the Linux host's key and has it accepted: silently when there is already good
    # reason to trust it, otherwise by asking the person to compare fingerprints.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)] [string] $Distribution,
        [Parameter(Mandatory = $true)] $Configuration
    )

    $name = [string]$Configuration.Name
    $scan = Invoke-WslHelper -Distribution $Distribution -Verb 'scan' -TimeoutSeconds 60 `
        -Argument @($name, $Configuration.RemoteHost, [string]$Configuration.RemotePort)
    if ($scan.TimedOut -or $scan.ExitCode -ne 0) {
        Write-UserLine (Get-HelperFailure $scan)
        $said = @(Get-HelperValueList $scan 'detail')
        foreach ($line in $said) { Write-UserLine "  $line" }
        if (-not $scan.TimedOut -and $scan.ExitCode -eq 3) {
            Write-UserLine (Get-UnreachableAdvice -Configuration $Configuration -Detail $said)
        }
        return $false
    }

    $parts = @((Get-HelperValue $scan 'hostkey') -split ' ', 2)
    if ($parts.Count -ne 2) {
        Write-UserLine 'The Linux host answered, but its key could not be read.'
        return $false
    }
    $kind = [string]$parts[0]
    $fingerprint = [string]$parts[1]
    $known = Get-HelperValue $scan 'known' 'none'
    $accepted = Get-HelperValue $scan 'accepted' 'none'

    $ask = $true
    if ($accepted -eq 'same') {
        Write-UserLine 'The Linux host shows the identity that was accepted before.'
        $ask = $false
    }
    elseif ($known -eq 'match') {
        Write-UserLine "The Linux host shows the identity that '$Distribution' already trusts from your earlier connections."
        $ask = $false
    }

    if ($ask) {
        if ($accepted -eq 'changed') {
            Write-UserLine 'WARNING: this is not the identity that was accepted when this configuration was set up.'
            Write-UserLine 'That is expected if the Linux host was reinstalled. If it was not, answer n and find out why.'
        }
        elseif ($known -eq 'differ') {
            Write-UserLine "WARNING: '$Distribution' has a different identity on record for this host (in ~/.ssh/known_hosts)."
            Write-UserLine 'That is expected if the Linux host was reinstalled. If it was not, answer n and find out why.'
        }
        Write-UserLine 'The Linux host identifies itself with this key:'
        Write-UserLine ''
        Write-UserLine "    $kind  $fingerprint"
        Write-UserLine ''
        Write-UserLine 'To be sure this is your host and not something in between, run this on the Linux host'
        Write-UserLine 'and compare the result with the line above:'
        Write-UserLine ''
        Write-UserLine "    ssh-keygen -lf /etc/ssh/ssh_host_$($kind.ToLowerInvariant())_key.pub"
        Write-UserLine ''
        if (-not (Read-UserConfirm -Prompt 'Is it the same?' -Default $false)) {
            Write-UserLine "Nothing was accepted. When you have compared them, run:  pinned-sync ssh $name"
            return $false
        }
    }

    $trust = Invoke-WslHelper -Distribution $Distribution -Verb 'trust' -Argument @($name) -TimeoutSeconds 60
    if ($trust.TimedOut -or $trust.ExitCode -ne 0) {
        Write-UserLine (Get-HelperFailure $trust)
        return $false
    }
    return $true
}

function Show-RemoteSetupScript {
    # Shows the commands for the Linux host and offers to put them on the clipboard.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] $Configuration,
        [Parameter(Mandatory = $true)] [string] $PublicKey
    )

    $commands = Get-RemoteSetupScript -Configuration $Configuration -PublicKey $PublicKey

    Write-UserLine ''
    Write-UserLine "Run the commands below on the Linux host, signed in as '$($Configuration.RemoteUser)': for example in a"
    Write-UserLine 'terminal where you are already connected to it. They create the destination folder and'
    Write-UserLine 'add the key to ~/.ssh/authorized_keys with a restriction, so that the key can write into'
    Write-UserLine 'that one folder and do nothing else. Running them twice does no harm.'
    Write-UserLine ''
    Write-UserLine '--------------------------- copy from the next line ---------------------------'
    foreach ($line in ($commands.TrimEnd("`n") -split "`n")) { Write-UserLine $line }
    Write-UserLine '------------------------------ to the line above ------------------------------'
    Write-UserLine ''

    if (Read-UserConfirm -Prompt 'Put those commands on the clipboard?' -Default $true) {
        if (Set-ClipboardText -Text $commands) {
            Write-UserLine 'They are on the clipboard: paste them into the terminal on the Linux host.'
        }
        else {
            Write-UserLine 'The clipboard is not available here. Select and copy the lines between the dashes.'
        }
    }
}
