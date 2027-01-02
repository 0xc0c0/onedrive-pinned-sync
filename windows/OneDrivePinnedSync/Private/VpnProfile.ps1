# Reading an OpenVPN profile (.ovpn) and making of it the one this tool uses.
#
# The profile a person has was made for a VPN client that runs on their desktop and
# carries all their traffic. What this tool starts is narrower: a tunnel inside WSL that
# carries the push and nothing else, as root, with nobody there to answer a question. So
# the profile is not used as it is. ConvertTo-TunnelProfile keeps what says how to reach
# the VPN server and how to prove who is connecting, and leaves out:
#
#   - everything that runs a program (up, down, plugin and the like): such a line would
#     run as root inside the Linux distribution;
#   - routes and name servers: the tunnel gets one route, to the Linux host, which the
#     helper script adds when it starts OpenVPN;
#   - where to log and how to run in the background: the helper script decides that;
#   - settings that only mean something on Windows.
#
# Files the profile names (certificates, keys) are put inside it, so that the result is
# one text with no path in it. What the profile needs to sign in (a user name and
# password, the password of its key) is reported, for the setup to ask for.
#
# Nothing here writes anything. The profile holds a private key: the text is handed on
# in memory and never put in a file on the Windows side.

$script:ProfileRule = @{
    # Lines that run a program.
    Runs    = @('up', 'down', 'ipchange', 'route-up', 'route-pre-down', 'tls-verify', 'auth-user-pass-verify', 'client-connect',
        'client-disconnect', 'learn-address', 'tls-crypt-v2-verify', 'client-crresponse', 'dns-updown', 'plugin', 'iproute',
        'script-security', 'up-restart', 'up-delay', 'down-pre')
    # Routes and name servers.
    Routes  = @('redirect-gateway', 'redirect-private', 'route', 'route-ipv6', 'route-noexec', 'route-nopull', 'dhcp-option', 'dns',
        'block-outside-dns', 'register-dns', 'block-ipv6', 'ifconfig-noexec', 'allow-pull-fqdn')
    # Where to log and how to run.
    Running = @('daemon', 'log', 'log-append', 'syslog', 'status', 'status-version', 'writepid', 'cd', 'chroot', 'user', 'group', 'nice',
        'inetd', 'echo', 'machine-readable-output', 'verb', 'auth-retry')
    # Settings of the Windows client.
    Windows = @('ip-win32', 'route-method', 'win-sys', 'dhcp-renew', 'dhcp-release', 'dhcp-pre-release', 'show-net-up', 'tap-sleep',
        'pause-exit', 'service', 'windows-driver', 'dev-node', 'show-adapters', 'show-valid-subnets', 'allow-nonadmin')
    # Lines that name a file whose content can be written into the profile instead.
    Files   = @('ca', 'cert', 'key', 'extra-certs', 'dh', 'pkcs12', 'tls-auth', 'tls-crypt', 'tls-crypt-v2', 'secret', 'http-proxy-user-pass')
    # What may be written into a profile as a block.
    Blocks  = @('ca', 'cert', 'key', 'extra-certs', 'dh', 'pkcs12', 'tls-auth', 'tls-crypt', 'tls-crypt-v2', 'secret', 'crl-verify',
        'connection', 'peer-fingerprint', 'http-proxy-user-pass')
}

function Split-ProfileLine {
    # The words of one line of a profile, the way OpenVPN reads them: separated by
    # spaces, with quotes around a word that holds spaces, a backslash in front of a
    # character that is meant as itself, and the rest of the line dropped from a word
    # that starts with # or ;.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()] [AllowEmptyString()] [string] $Line
    )

    $words = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $word = New-Object -TypeName System.Text.StringBuilder
    $inWord = $false
    $quote = [char]0
    $text = [string]$Line
    for ($index = 0; $index -lt $text.Length; $index++) {
        $character = $text[$index]
        if ($quote -ne [char]0) {
            if ($character -eq $quote) { $quote = [char]0 }
            elseif ($character -eq '\' -and $quote -eq '"' -and $index + 1 -lt $text.Length) { $index++; [void]$word.Append($text[$index]) }
            else { [void]$word.Append($character) }
            continue
        }
        if ([char]::IsWhiteSpace($character)) {
            if ($inWord) { $words.Add($word.ToString()); [void]$word.Clear(); $inWord = $false }
            continue
        }
        if (-not $inWord -and ($character -eq '#' -or $character -eq ';')) { break }
        $inWord = $true
        if ($character -eq '"' -or $character -eq "'") { $quote = $character }
        elseif ($character -eq '\' -and $index + 1 -lt $text.Length) { $index++; [void]$word.Append($text[$index]) }
        else { [void]$word.Append($character) }
    }
    if ($inWord) { $words.Add($word.ToString()) }
    return $words.ToArray()
}

function Get-ProfileDirective {
    # What a line of a profile sets, and with which values. "--name" is the same as
    # "name", and "setenv opt name ..." is a way of writing "name ..." that OpenVPN
    # accepts, so both are taken for what they set.
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [string[]] $Word
    )

    # (A line with no words in it arrives here as nothing at all, not as an empty list.)
    $words = @($Word | Where-Object { $null -ne $_ })
    if ($words.Count -eq 0) { return $null }
    if ($words.Count -ge 3 -and $words[0].TrimStart('-').ToLowerInvariant() -eq 'setenv' -and $words[1].ToLowerInvariant() -eq 'opt') {
        $words = @($words | Select-Object -Skip 2)
    }
    $name = [string]$words[0]
    if ($name.Length -ge 3 -and $name.StartsWith('--')) { $name = $name.Substring(2) }
    return [pscustomobject]@{
        Name  = $name.ToLowerInvariant()
        Value = @($words | Select-Object -Skip 1)
    }
}

function Read-ProfileFile {
    # The content of a file a profile names, as text to put between its tags. A PKCS#12
    # file is not text, and is written the way OpenVPN takes it inside a profile.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [AllowEmptyString()] [string] $Folder = '',
        [switch] $Binary
    )

    $full = $Path
    if (-not [System.IO.Path]::IsPathRooted($full)) {
        if ($Folder -eq '') { return $null }
        $full = Join-Path -Path $Folder -ChildPath $Path
    }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $null }
    try {
        if ($Binary) {
            $encoded = [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($full))
            $lines = for ($start = 0; $start -lt $encoded.Length; $start += 64) { $encoded.Substring($start, [Math]::Min(64, $encoded.Length - $start)) }
            return ($lines -join "`n")
        }
        return ([System.IO.File]::ReadAllText($full).Replace("`r`n", "`n").Trim("`n", "`r", ' ', [char]0xFEFF))
    }
    catch {
        return $null
    }
}

function ConvertTo-TunnelProfile {
    # Makes of a person's profile the one this tool uses (see the top of this file).
    #
    #   Text          the profile to store inside the Linux distribution
    #   NeedsLogin    the VPN asks for a user name and password, and the profile has none
    #   Login         the user name and password it came with, as two lines; '' for none
    #   NeedsKeyPass  'yes' when its private key has a password, 'maybe' when that cannot
    #                 be told (a PKCS#12 file), 'no' otherwise
    #   KeyPass       the password of the key that the profile came with; '' for none
    #   LeftOut       what was left out: Kind (Runs, Routes, Running, Windows or Unknown)
    #                 and Name, one for each line
    #   Problems      why the profile cannot be used; empty when it can
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Text,
        # The folder the profile is in, for the files it names.
        [AllowEmptyString()] [string] $Folder = ''
    )

    $rule = $script:ProfileRule
    $kept = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $leftOut = New-Object -TypeName 'System.Collections.Generic.List[object]'
    $problems = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $needsLogin = $false
    $login = ''
    $keyPass = ''
    $encryptedKey = $false
    $hasPkcs12 = $false
    $asksKeyPass = $false
    $hasRemote = $false

    $lines = @(([string]$Text).Replace("`r`n", "`n").Replace("`r", "`n").TrimStart([char]0xFEFF).Split("`n"))
    for ($number = 0; $number -lt $lines.Count; $number++) {
        $line = [string]$lines[$number]
        $trimmed = $line.Trim()

        # --- A block: <name> ... </name> -------------------------------------------------
        if ($trimmed -cmatch '^<([A-Za-z0-9-]+)>$') {
            $tag = [string]$Matches[1]
            $name = $tag.ToLowerInvariant()
            $body = New-Object -TypeName 'System.Collections.Generic.List[string]'
            $closed = $false
            for ($number++; $number -lt $lines.Count; $number++) {
                if (([string]$lines[$number]).Trim() -ceq "</$tag>") { $closed = $true; break }
                $body.Add(([string]$lines[$number]).TrimEnd())
            }
            if (-not $closed) {
                $problems.Add("The profile has a block <$tag> that is not closed.")
                continue
            }
            if ($name -eq 'auth-user-pass') {
                $login = (@($body | Where-Object { $_.Trim() -ne '' } | Select-Object -First 2) -join "`n")
                continue
            }
            if ($rule.Blocks -notcontains $name) {
                $kind = 'Unknown'
                foreach ($candidate in 'Runs', 'Routes', 'Running', 'Windows') { if ($rule[$candidate] -contains $name) { $kind = $candidate } }
                $leftOut.Add([pscustomobject]@{ Kind = $kind; Name = $name })
                continue
            }
            if ($name -eq 'connection') {
                # What is in it says how to reach a server; anything else is left out.
                $inner = New-Object -TypeName 'System.Collections.Generic.List[string]'
                foreach ($item in $body) {
                    $directive = Get-ProfileDirective -Word (Split-ProfileLine -Line $item)
                    if ($null -eq $directive) { continue }
                    $kind = ''
                    foreach ($candidate in 'Runs', 'Routes', 'Running', 'Windows') { if ($rule[$candidate] -contains $directive.Name) { $kind = $candidate } }
                    if ($kind -ne '' -or $directive.Name -like 'management*') {
                        if ($kind -eq '') { $kind = 'Running' }
                        $leftOut.Add([pscustomobject]@{ Kind = $kind; Name = $directive.Name })
                        continue
                    }
                    if ($directive.Name -eq 'remote') { $hasRemote = $true }
                    $inner.Add($item.Trim())
                }
                $body = $inner
            }
            if ($name -eq 'key' -and (($body -join "`n") -match 'ENCRYPTED')) { $encryptedKey = $true }
            if ($name -eq 'pkcs12') { $hasPkcs12 = $true }
            $kept.Add("<$name>")
            foreach ($item in $body) { $kept.Add($item) }
            $kept.Add("</$name>")
            continue
        }

        # --- An ordinary line ---------------------------------------------------------------
        $directive = Get-ProfileDirective -Word (Split-ProfileLine -Line $line)
        if ($null -eq $directive) { continue }
        $name = [string]$directive.Name
        $values = @($directive.Value)

        if ($name -eq 'config') {
            $problems.Add('The profile takes in another file (a line that starts with config). Put that file''s lines into the profile itself.')
            continue
        }
        if ($name -eq 'cryptoapicert' -or $name -like 'pkcs11*') {
            $problems.Add('The profile takes its certificate from the Windows certificate store or from a smart card, which cannot be used inside WSL.')
            continue
        }
        if ($name -eq 'static-challenge') {
            $problems.Add('The VPN asks for a one-time code at every sign-in (static-challenge). Nobody is there to type one when a push runs by itself.')
            continue
        }
        if ($name -eq 'server' -or $name -eq 'tls-server' -or ($name -eq 'mode' -and $values.Count -gt 0 -and $values[0] -eq 'server')) {
            $problems.Add('This is the profile of a VPN server, not of a computer that connects to one.')
            continue
        }

        if ($name -eq 'auth-user-pass') {
            if ($values.Count -gt 0) {
                $content = Read-ProfileFile -Path $values[0] -Folder $Folder
                if ($null -eq $content) { $problems.Add("The profile names a file that is not there: $($values[0])") }
                else { $login = (@($content.Split("`n") | ForEach-Object { $_.TrimEnd("`r") } | Where-Object { $_ -ne '' } | Select-Object -First 2) -join "`n") }
            }
            else { $needsLogin = $true }
            continue
        }
        if ($name -eq 'askpass') {
            if ($values.Count -gt 0) {
                $content = Read-ProfileFile -Path $values[0] -Folder $Folder
                if ($null -eq $content) { $problems.Add("The profile names a file that is not there: $($values[0])") }
                else { $keyPass = [string]@($content.Split("`n"))[0].TrimEnd("`r") }
            }
            else { $asksKeyPass = $true }
            continue
        }

        $kind = ''
        foreach ($candidate in 'Runs', 'Routes', 'Running', 'Windows') { if ($rule[$candidate] -contains $name) { $kind = $candidate } }
        if ($name -like 'management*') { $kind = 'Running' }
        if ($kind -ne '') {
            $leftOut.Add([pscustomobject]@{ Kind = $kind; Name = $name })
            continue
        }

        if ($rule.Files -contains $name -and $values.Count -gt 0 -and $values[0] -ne '[inline]') {
            $content = Read-ProfileFile -Path $values[0] -Folder $Folder -Binary:($name -eq 'pkcs12')
            if ($null -eq $content) {
                $problems.Add("The profile names a file that is not there: $($values[0])")
                continue
            }
            if ($name -eq 'key' -and $content -match 'ENCRYPTED') { $encryptedKey = $true }
            if ($name -eq 'pkcs12') { $hasPkcs12 = $true }
            $kept.Add("<$name>")
            foreach ($item in $content.Split("`n")) { $kept.Add($item.TrimEnd("`r")) }
            $kept.Add("</$name>")
            # The direction that came after the file's name keeps its own line.
            if (($name -eq 'tls-auth' -or $name -eq 'secret') -and $values.Count -gt 1 -and $values[1] -match '^[01]$') {
                $kept.Add("key-direction $($values[1])")
            }
            continue
        }
        if ($name -eq 'crl-verify' -and $values.Count -gt 0 -and $values[0] -ne '[inline]') {
            # A list of withdrawn certificates in a file: the tunnel works without it.
            $leftOut.Add([pscustomobject]@{ Kind = 'Unknown'; Name = $name })
            continue
        }

        if ($name -eq 'remote') { $hasRemote = $true }
        $kept.Add($trimmed)
    }

    if (-not $hasRemote -and $problems.Count -eq 0) {
        $problems.Add('The profile names no VPN server (it has no line that starts with remote).')
    }

    $needsKeyPass = 'no'
    if ($keyPass -eq '') {
        if ($encryptedKey -or $asksKeyPass) { $needsKeyPass = 'yes' }
        elseif ($hasPkcs12) { $needsKeyPass = 'maybe' }
    }

    return [pscustomobject]@{
        Text         = (($kept -join "`n") + "`n")
        NeedsLogin   = ($needsLogin -and $login -eq '')
        Login        = $login
        NeedsKeyPass = $needsKeyPass
        KeyPass      = $keyPass
        LeftOut      = $leftOut.ToArray()
        Problems     = $problems.ToArray()
    }
}

function Format-ProfileLeftOut {
    # What was left out of a profile, in a sentence for each kind.
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [object[]] $LeftOut
    )

    $said = @{
        Runs    = 'lines that run a program: nothing of the kind is run here'
        Routes  = 'routes and name servers: only the push goes through this tunnel'
        Running = 'where to log and how to run: this tool sees to that'
        Windows = 'settings of the Windows client'
        Unknown = 'lines this tool does not use'
    }
    foreach ($kind in 'Runs', 'Routes', 'Running', 'Windows', 'Unknown') {
        $names = @($LeftOut | Where-Object { $null -ne $_ -and $_.Kind -eq $kind } | ForEach-Object { [string]$_.Name } | Select-Object -Unique)
        if ($names.Count -gt 0) { "$($said[$kind]) ($($names -join ', '))" }
    }
}

function Get-AddressProblem {
    # An IP address written out, version 4 or 6: '' when it is one.
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyString()] [string] $Value)

    $text = [string]$Value
    $parsed = $null
    if ($text -cmatch '^[0-9A-Fa-f][0-9A-Fa-f.:]{1,44}$' -and ($text.Contains('.') -or $text.Contains(':')) -and
        [System.Net.IPAddress]::TryParse($text, [ref]$parsed) -and $parsed.ToString() -ne '0.0.0.0') {
        # "192.0" is an address to the parser, and not to a person.
        if ($text.Contains(':') -or $text -cmatch '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$') { return '' }
    }
    return 'Type an IP address, such as 192.0.2.10: the address the Linux host has on the VPN. A name cannot be used here.'
}
