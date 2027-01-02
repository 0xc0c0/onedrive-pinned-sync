# How the VPN add-on reads an OpenVPN profile and makes of it the one it uses: what it
# keeps, what it leaves out, and what it refuses. Nothing is run here. The keys and
# certificates in these profiles are made-up text in the right shape.

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    $script:Folder = Join-Path -Path $TestDrive -ChildPath 'OpenVPN config'
    New-Item -Path $script:Folder -ItemType Directory -Force | Out-Null

    $script:Basic = @(
        'client'
        'dev tun'
        'proto udp'
        'remote vpn.example.org 1194'
        'nobind'
        'persist-key'
        'remote-cert-tls server'
        '<ca>'
        '-----BEGIN CERTIFICATE-----'
        'bWFkZS11cCBjZXJ0aWZpY2F0ZQ=='
        '-----END CERTIFICATE-----'
        '</ca>'
        '<cert>'
        '-----BEGIN CERTIFICATE-----'
        'YW5vdGhlciBtYWRlLXVwIG9uZQ=='
        '-----END CERTIFICATE-----'
        '</cert>'
        '<key>'
        'the first line of a made-up key'
        'bm90IGEga2V5'
        'its last line'
        '</key>'
    )

    function Convert-Profile {
        param([string[]] $Line, [string] $Folder = $script:Folder)
        InModuleScope OneDrivePinnedSync -Parameters @{ Text = ($Line -join "`r`n"); Folder = $Folder } {
            ConvertTo-TunnelProfile -Text $Text -Folder $Folder
        }
    }

    function Get-Kept {
        # The lines of the profile that is made, without the blocks.
        param($Made)
        $lines = @($Made.Text.Split("`n") | Where-Object { $_ -ne '' })
        $kept = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $inside = $false
        foreach ($line in $lines) {
            if ($line -cmatch '^</') { $inside = $false; continue }
            if ($line -cmatch '^<') { $inside = $true; continue }
            if (-not $inside) { $kept.Add($line) }
        }
        return $kept.ToArray()
    }
}

Describe 'The words of a line of a profile' {
    It 'reads <Line> as <Expected>' -ForEach @(
        @{ Line = 'remote vpn.example.org 1194 udp'; Expected = @('remote', 'vpn.example.org', '1194', 'udp') }
        @{ Line = "   dev`ttun   "; Expected = @('dev', 'tun') }
        @{ Line = 'ca "my files/ca.crt"'; Expected = @('ca', 'my files/ca.crt') }
        @{ Line = "verify-x509-name 'Server One' name"; Expected = @('verify-x509-name', 'Server One', 'name') }
        @{ Line = 'ca C:\\Users\\you\\ca.crt'; Expected = @('ca', 'C:\Users\you\ca.crt') }
        @{ Line = 'ca "C:\\Program Files\\OpenVPN\\ca.crt"'; Expected = @('ca', 'C:\Program Files\OpenVPN\ca.crt') }
        @{ Line = 'proto udp # the usual one'; Expected = @('proto', 'udp') }
        @{ Line = 'proto udp ; the usual one'; Expected = @('proto', 'udp') }
        @{ Line = '# a comment'; Expected = @() }
        @{ Line = ';remote other.example.org 1194'; Expected = @() }
        @{ Line = ''; Expected = @() }
        @{ Line = 'setenv opt block-outside-dns'; Expected = @('setenv', 'opt', 'block-outside-dns') }
        @{ Line = 'push "route 192.0.2.0 255.255.255.0"'; Expected = @('push', 'route 192.0.2.0 255.255.255.0') }
        @{ Line = 'http-proxy proxy.example.org 8080 a#b'; Expected = @('http-proxy', 'proxy.example.org', '8080', 'a#b') }
    ) {
        $words = @(InModuleScope OneDrivePinnedSync -Parameters @{ Line = $Line } { Split-ProfileLine -Line $Line })
        $words | Should -Be $Expected
    }
}

Describe 'The profile the VPN add-on makes of a profile' {
    It 'keeps what says how to reach the server and who is connecting' {
        $made = Convert-Profile -Line $script:Basic
        $made.Problems | Should -BeNullOrEmpty
        $made.LeftOut | Should -BeNullOrEmpty
        $made.NeedsLogin | Should -BeFalse
        $made.NeedsKeyPass | Should -Be 'no'
        Get-Kept $made | Should -Be @('client', 'dev tun', 'proto udp', 'remote vpn.example.org 1194', 'nobind', 'persist-key', 'remote-cert-tls server')
        $made.Text | Should -BeLike "*<ca>`n-----BEGIN CERTIFICATE-----`nbWFkZS11cCBjZXJ0aWZpY2F0ZQ==`n-----END CERTIFICATE-----`n</ca>*<cert>*</cert>*<key>`nthe first line of a made-up key`nbm90IGEga2V5`nits last line`n</key>`n"
        # Unix line ends, whatever the profile had.
        $made.Text | Should -Not -Match "`r"
    }

    It 'leaves out <Case>' -ForEach @(
        @{ Case = 'a program to run when the tunnel comes up'; Line = 'up /etc/openvpn/update-resolv-conf'; Kind = 'Runs'; Name = 'up' }
        @{ Case = 'the same, written with two dashes'; Line = '--up "C:\\scripts\\up.bat"'; Kind = 'Runs'; Name = 'up' }
        @{ Case = 'the same, written so that a client that does not know it carries on'; Line = 'setenv opt up /bin/x'; Kind = 'Runs'; Name = 'up' }
        @{ Case = 'the same, in capitals'; Line = 'UP /bin/x'; Kind = 'Runs'; Name = 'up' }
        @{ Case = 'a program to run when it goes down'; Line = 'down /etc/openvpn/update-resolv-conf'; Kind = 'Runs'; Name = 'down' }
        @{ Case = 'leave to run programs'; Line = 'script-security 2'; Kind = 'Runs'; Name = 'script-security' }
        @{ Case = 'a plug-in'; Line = 'plugin /usr/lib/openvpn/plugin.so'; Kind = 'Runs'; Name = 'plugin' }
        @{ Case = 'another program in place of ip'; Line = 'iproute /tmp/x'; Kind = 'Runs'; Name = 'iproute' }
        @{ Case = 'a program to check the server with'; Line = 'tls-verify /tmp/x'; Kind = 'Runs'; Name = 'tls-verify' }
        @{ Case = 'all traffic through the tunnel'; Line = 'redirect-gateway def1'; Kind = 'Routes'; Name = 'redirect-gateway' }
        @{ Case = 'a route'; Line = 'route 192.0.2.0 255.255.255.0'; Kind = 'Routes'; Name = 'route' }
        @{ Case = 'a name server'; Line = 'dhcp-option DNS 192.0.2.53'; Kind = 'Routes'; Name = 'dhcp-option' }
        @{ Case = 'a line that stops routes from being made'; Line = 'route-noexec'; Kind = 'Routes'; Name = 'route-noexec' }
        @{ Case = 'a Windows setting about name servers'; Line = 'block-outside-dns'; Kind = 'Routes'; Name = 'block-outside-dns' }
        @{ Case = 'the same, written for clients that do not know it'; Line = 'setenv opt block-outside-dns'; Kind = 'Routes'; Name = 'block-outside-dns' }
        @{ Case = 'running in the background'; Line = 'daemon'; Kind = 'Running'; Name = 'daemon' }
        @{ Case = 'a log file'; Line = 'log-append /var/log/openvpn.log'; Kind = 'Running'; Name = 'log-append' }
        @{ Case = 'another account to run as'; Line = 'user nobody'; Kind = 'Running'; Name = 'user' }
        @{ Case = 'how much to say'; Line = 'verb 0'; Kind = 'Running'; Name = 'verb' }
        @{ Case = 'a way in for another program'; Line = 'management 127.0.0.1 7505'; Kind = 'Running'; Name = 'management' }
        @{ Case = 'asking again after a refusal'; Line = 'auth-retry interact'; Kind = 'Running'; Name = 'auth-retry' }
        @{ Case = 'a network adapter of Windows'; Line = 'dev-node "OpenVPN TAP"'; Kind = 'Windows'; Name = 'dev-node' }
        @{ Case = 'how Windows sets the address'; Line = 'ip-win32 dynamic'; Kind = 'Windows'; Name = 'ip-win32' }
    ) {
        $made = Convert-Profile -Line ($script:Basic + @($Line))
        $made.Problems | Should -BeNullOrEmpty
        @($made.LeftOut).Count | Should -Be 1
        $made.LeftOut[0].Kind | Should -Be $Kind
        $made.LeftOut[0].Name | Should -Be $Name
        # Nothing of that line is in what is made.
        Get-Kept $made | Should -Be @('client', 'dev tun', 'proto udp', 'remote vpn.example.org 1194', 'nobind', 'persist-key', 'remote-cert-tls server')
    }

    It 'leaves out a block that is not one a profile has, whatever is in it' {
        $made = Convert-Profile -Line ($script:Basic + @('<up>', '/bin/sh -c "id > /tmp/x"', '</up>', '<not-a-block>', 'x', '</not-a-block>'))
        $made.Problems | Should -BeNullOrEmpty
        @($made.LeftOut | ForEach-Object { "$($_.Kind) $($_.Name)" }) | Should -Be @('Runs up', 'Unknown not-a-block')
        $made.Text | Should -Not -BeLike '*/bin/sh*'
        $made.Text | Should -Not -BeLike '*not-a-block*'
    }

    It 'keeps, of a block that says how to reach a server, only what says that' {
        $made = Convert-Profile -Line @('client', 'dev tun', '<connection>', 'remote vpn.example.org 1194 udp', 'up /bin/x', 'explicit-exit-notify 1', '</connection>') + @($script:Basic | Select-Object -Skip 7)
        $made.Problems | Should -BeNullOrEmpty
        $made.Text | Should -BeLike "*<connection>`nremote vpn.example.org 1194 udp`nexplicit-exit-notify 1`n</connection>*"
        @($made.LeftOut | ForEach-Object { $_.Name }) | Should -Be @('up')
    }

    It 'says what was left out, a sentence for each kind' {
        $made = Convert-Profile -Line ($script:Basic + @('up /bin/x', 'down /bin/x', 'redirect-gateway def1', 'verb 4', 'ip-win32 dynamic'))
        $said = @(InModuleScope OneDrivePinnedSync -Parameters @{ LeftOut = $made.LeftOut } { Format-ProfileLeftOut -LeftOut $LeftOut })
        $said | Should -Be @(
            'lines that run a program: nothing of the kind is run here (up, down)'
            'routes and name servers: only the push goes through this tunnel (redirect-gateway)'
            'where to log and how to run: this tool sees to that (verb)'
            'settings of the Windows client (ip-win32)'
        )
    }

    Context 'files the profile names' {
        BeforeAll {
            Set-Content -LiteralPath (Join-Path -Path $script:Folder -ChildPath 'ca.crt') -Value @('-----BEGIN CERTIFICATE-----', 'ZnJvbSBhIGZpbGU=', '-----END CERTIFICATE-----')
            Set-Content -LiteralPath (Join-Path -Path $script:Folder -ChildPath 'ta.key') -Value @('-----BEGIN OpenVPN Static key V1-----', '0123456789abcdef', '-----END OpenVPN Static key V1-----')
            [System.IO.File]::WriteAllBytes((Join-Path -Path $script:Folder -ChildPath 'client.p12'), [byte[]](1..100))
            Set-Content -LiteralPath (Join-Path -Path $script:Folder -ChildPath 'login.txt') -Value @('a user', 'a pass word')
            Set-Content -LiteralPath (Join-Path -Path $script:Folder -ChildPath 'keypass.txt') -Value @('the key password')
        }

        It 'puts a certificate that is in a file beside the profile inside it' {
            $made = Convert-Profile -Line (@('ca ca.crt') + @($script:Basic | Where-Object { $_ -notmatch 'ca>|bWFkZS11|^-----(BEGIN|END) CERTIFICATE' -or $false }))
            $made.Problems | Should -BeNullOrEmpty
            $made.Text | Should -BeLike "<ca>`n-----BEGIN CERTIFICATE-----`nZnJvbSBhIGZpbGU=`n-----END CERTIFICATE-----`n</ca>`n*"
            $made.Text | Should -Not -BeLike '*ca.crt*'
        }

        It 'keeps the direction that came with a key file, on a line of its own' {
            $made = Convert-Profile -Line ($script:Basic + @('tls-auth ta.key 1'))
            $made.Problems | Should -BeNullOrEmpty
            $made.Text | Should -BeLike "*<tls-auth>`n-----BEGIN OpenVPN Static key V1-----`n0123456789abcdef`n-----END OpenVPN Static key V1-----`n</tls-auth>`nkey-direction 1`n"
        }

        It 'writes a PKCS#12 file the way a profile holds one, and cannot tell whether it has a password' {
            $made = Convert-Profile -Line @('client', 'remote vpn.example.org 1194', 'pkcs12 client.p12')
            $made.Problems | Should -BeNullOrEmpty
            $made.NeedsKeyPass | Should -Be 'maybe'
            $made.Text -match "(?s)<pkcs12>\n(.*)\n</pkcs12>" | Should -BeTrue
            [System.Convert]::FromBase64String(($Matches[1] -replace "`n", '')) | Should -Be ([byte[]](1..100))
        }

        It 'takes a full path too, and a path with spaces in it' {
            $full = Join-Path -Path $script:Folder -ChildPath 'ca.crt'
            $made = Convert-Profile -Line @('client', 'remote vpn.example.org 1194', ('ca "{0}"' -f $full.Replace('\', '\\'))) -Folder ''
            $made.Problems | Should -BeNullOrEmpty
            $made.Text | Should -BeLike '*ZnJvbSBhIGZpbGU=*'
        }

        It 'takes the user name and password from the file the profile names for them' {
            $made = Convert-Profile -Line ($script:Basic + @('auth-user-pass login.txt'))
            $made.NeedsLogin | Should -BeFalse
            $made.Login | Should -Be "a user`na pass word"
            # Neither the line nor what was in the file is in the profile that is made.
            $made.Text | Should -Not -BeLike '*auth-user-pass*'
            $made.Text | Should -Not -BeLike '*a pass word*'
        }

        It 'takes the password of the key from the file the profile names for it' {
            $made = Convert-Profile -Line ($script:Basic + @('askpass keypass.txt'))
            $made.KeyPass | Should -Be 'the key password'
            $made.NeedsKeyPass | Should -Be 'no'
            $made.Text | Should -Not -BeLike '*askpass*'
            $made.Text | Should -Not -BeLike '*the key password*'
        }

        It 'says which file is missing, and makes no profile to use' {
            $made = Convert-Profile -Line ($script:Basic + @('tls-crypt missing.key'))
            $made.Problems | Should -Be @('The profile names a file that is not there: missing.key')
        }
    }

    Context 'what the VPN needs to sign in' {
        It 'reports that a user name and password are asked for' {
            $made = Convert-Profile -Line ($script:Basic + @('auth-user-pass'))
            $made.NeedsLogin | Should -BeTrue
            $made.Login | Should -Be ''
            $made.Text | Should -Not -BeLike '*auth-user-pass*'
        }

        It 'takes a user name and password that are written into the profile' {
            $made = Convert-Profile -Line ($script:Basic + @('<auth-user-pass>', 'someone', 'secret words', '</auth-user-pass>'))
            $made.NeedsLogin | Should -BeFalse
            $made.Login | Should -Be "someone`nsecret words"
            $made.Text | Should -Not -BeLike '*secret words*'
        }

        It 'reports a key that has a password' {
            # What a key with a password says of itself, in its first lines.
            $lines = @($script:Basic | ForEach-Object { $_ -replace 'the first line of a made-up key', 'Proc-Type: 4,ENCRYPTED' })
            (Convert-Profile -Line $lines).NeedsKeyPass | Should -Be 'yes'
            (Convert-Profile -Line ($script:Basic + @('askpass'))).NeedsKeyPass | Should -Be 'yes'
        }
    }

    Context 'a profile that cannot be used' {
        It 'refuses <Case>' -ForEach @(
            @{ Case = 'one that takes in another file'; Line = 'config more.conf'; Like = '*takes in another file*' }
            @{ Case = 'one whose certificate is in the Windows certificate store'; Line = 'cryptoapicert "SUBJ:you"'; Like = '*Windows certificate store or from a smart card*' }
            @{ Case = 'one that wants a smart card'; Line = 'pkcs11-providers /usr/lib/x.so'; Like = '*Windows certificate store or from a smart card*' }
            @{ Case = 'one that asks for a one-time code'; Line = 'static-challenge "Enter the code" 1'; Like = '*one-time code at every sign-in*' }
            @{ Case = 'the profile of a server'; Line = 'server 192.0.2.0 255.255.255.0'; Like = '*profile of a VPN server*' }
        ) {
            $made = Convert-Profile -Line ($script:Basic + @($Line))
            @($made.Problems).Count | Should -Be 1
            $made.Problems[0] | Should -BeLike $Like
        }

        It 'refuses one that names no server' {
            $made = Convert-Profile -Line @($script:Basic | Where-Object { $_ -notlike 'remote *' })
            $made.Problems | Should -Be @('The profile names no VPN server (it has no line that starts with remote).')
        }

        It 'refuses one with a block that is not closed' {
            $made = Convert-Profile -Line @('client', 'remote vpn.example.org 1194', '<ca>', 'x')
            $made.Problems | Should -Be @('The profile has a block <ca> that is not closed.')
        }

        It 'makes nothing of an empty file' {
            (Convert-Profile -Line @('')).Problems | Should -Be @('The profile names no VPN server (it has no line that starts with remote).')
        }
    }

    It 'copes with a byte order mark, and leaves out comments and empty lines' {
        $lines = @(([string][char]0xFEFF + '# made by a VPN server'), '; another comment', '', '   ') + $script:Basic + @('', '# the end')
        $made = Convert-Profile -Line $lines
        $made.Problems | Should -BeNullOrEmpty
        $made.LeftOut | Should -BeNullOrEmpty
        $made.Text | Should -BeLike "client`ndev tun`n*</key>`n"
        $made.Text | Should -Not -BeLike '*made by a VPN server*'
        $made.Text | Should -Not -BeLike '*another comment*'
        $made.Text | Should -Not -Match "`n`n"
    }
}

Describe 'The address of the Linux host on the VPN' {
    It 'takes <Value>' -ForEach @(
        @{ Value = '192.0.2.10' }
        @{ Value = '198.51.100.20' }
        @{ Value = 'fd00::1' }
        @{ Value = '2001:db8::10' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-AddressProblem -Value $Value | Should -Be '' }
    }

    It 'does not take <Value>' -ForEach @(
        @{ Value = '' }
        @{ Value = 'linux-host.example.org' }
        @{ Value = '192.0' }
        @{ Value = '192.0.2.10/24' }
        @{ Value = '192.0.2.999' }
        @{ Value = '0.0.0.0' }
        @{ Value = '-oProxyCommand=id' }
        @{ Value = '192.0.2.10; id' }
        @{ Value = 'you@192.0.2.10' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Value = $Value } { Get-AddressProblem -Value $Value | Should -BeLike 'Type an IP address*' }
    }
}
