# The list of what a copy must hold, and what is worked out from it: which files to
# copy, which to delete, and the rules that tell rsync so. No computer but this one is
# involved; the same rules are put to a real rsync in tests/PushEndToEnd.Tests.ps1.

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-TestModule

    function New-Entry {
        param([string] $Path, [string] $Hash = ('a' * 64), [long] $Size = 10, [long] $Ticks = 1000)
        [pscustomobject]@{ Path = $Path; Size = $Size; Ticks = $Ticks; Hash = $Hash }
    }

    function New-SourceFile {
        # Creates a file below the test source folder and returns its entry as the
        # listing of a synced folder would give it.
        param([string] $RelativePath, [string] $Content = 'content')
        $full = Join-Path -Path $script:Source -ChildPath $RelativePath
        New-Item -Path (Split-Path -Parent $full) -ItemType Directory -Force | Out-Null
        [System.IO.File]::WriteAllText($full, $Content)
        $info = Get-Item -LiteralPath $full
        [pscustomobject]@{ RelativePath = $RelativePath; Length = [long]$info.Length; LastWriteTicks = [long]$info.LastWriteTimeUtc.Ticks }
    }

    function Get-Manifest {
        param([object[]] $File)
        InModuleScope OneDrivePinnedSync -Parameters @{ Source = $script:Source; File = $File } {
            New-PushManifest -Source $Source -File $File
        }
    }

    function Split-Rule {
        # The rules in a text where each ends with a NUL.
        param([string] $Text)
        return @($Text.Split([char]0) | Where-Object { $_ -ne '' })
    }
}

Describe 'Checksums' {
    It 'gives the SHA-256 of a text as it is written to a file' {
        InModuleScope OneDrivePinnedSync { Get-TextSha256 -Text 'abc' } |
            Should -Be 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
        InModuleScope OneDrivePinnedSync { Get-TextSha256 -Text '' } |
            Should -Be 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
    }

    It 'gives the SHA-256 of a file and the number of bytes it read' {
        $path = Join-Path -Path $TestDrive -ChildPath 'abc.bin'
        [System.IO.File]::WriteAllBytes($path, [byte[]]@(0x61, 0x62, 0x63))
        $read = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $path } { Get-FileSha256 -LiteralPath $Path }
        $read.Hash | Should -Be 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
        $read.Length | Should -Be 3
    }

    It 'reads a file that is larger than one read, and an empty one' {
        $large = Join-Path -Path $TestDrive -ChildPath 'large.bin'
        $bytes = New-Object -TypeName byte[] -ArgumentList 3000000
        for ($index = 0; $index -lt $bytes.Length; $index += 997) { $bytes[$index] = [byte]($index % 251) }
        [System.IO.File]::WriteAllBytes($large, $bytes)
        $read = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $large } { Get-FileSha256 -LiteralPath $Path }
        $read.Length | Should -Be 3000000
        $read.Hash | Should -Be (Get-FileHash -LiteralPath $large -Algorithm SHA256).Hash.ToLowerInvariant()

        $empty = Join-Path -Path $TestDrive -ChildPath 'empty.bin'
        [System.IO.File]::WriteAllBytes($empty, [byte[]]@())
        $read = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $empty } { Get-FileSha256 -LiteralPath $Path }
        $read.Length | Should -Be 0
        $read.Hash | Should -Be 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'
    }

    It 'reads a file that another program holds open for writing' {
        $path = Join-Path -Path $TestDrive -ChildPath 'open.bin'
        [System.IO.File]::WriteAllText($path, 'being written')
        $other = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
        try {
            $read = InModuleScope OneDrivePinnedSync -Parameters @{ Path = $path } { Get-FileSha256 -LiteralPath $Path }
            $read.Length | Should -Be 13
        }
        finally {
            $other.Dispose()
        }
    }
}

Describe 'Order' {
    It 'puts texts in the order of their characters, capitals before small letters, on any computer' {
        $sorted = InModuleScope OneDrivePinnedSync { Get-OrdinalOrder -Text @('b/minutes', 'b/Minutes', '#a', 'a', 'B', '.x') }
        $sorted | Should -Be @('#a', '.x', 'B', 'a', 'b/Minutes', 'b/minutes')
    }

    It 'gives back nothing for nothing' {
        @(InModuleScope OneDrivePinnedSync { Get-OrdinalOrder -Text @() }).Count | Should -Be 0
    }
}

Describe 'New-PushManifest' {
    BeforeEach {
        $script:Source = Join-Path -Path $TestDrive -ChildPath ([System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $script:Source -ItemType Directory -Force | Out-Null
    }

    It 'records every file with its path, size, time and SHA-256' {
        $files = @(
            New-SourceFile -RelativePath 'a.txt' -Content 'abc'
            New-SourceFile -RelativePath (Join-Path -Path 'General' -ChildPath 'minutes.docx') -Content 'minutes of the meeting'
        )
        $manifest = Get-Manifest -File $files

        $manifest.Problems | Should -BeNullOrEmpty
        $manifest.FileCount | Should -Be 2
        $manifest.ByteCount | Should -Be 25
        $manifest.Entries[0].Path | Should -Be 'General/minutes.docx'
        $manifest.Entries[1].Path | Should -Be 'a.txt'
        $manifest.Entries[1].Hash | Should -Be 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
        $manifest.Entries[1].Size | Should -Be 3
        $manifest.Entries[1].Ticks | Should -Be $files[0].LastWriteTicks
    }

    It 'writes paths with /, whatever this computer uses' {
        $manifest = Get-Manifest -File @(New-SourceFile -RelativePath (Join-Path -Path (Join-Path -Path 'One' -ChildPath 'Two') -ChildPath 'three.txt'))
        $manifest.Entries[0].Path | Should -Be 'One/Two/three.txt'
        $manifest = Get-Manifest -File @([pscustomobject]@{ RelativePath = 'One\Two\three.txt'; Length = [long]7; LastWriteTicks = (Get-Item -LiteralPath (Join-Path -Path $script:Source -ChildPath 'One/Two/three.txt')).LastWriteTimeUtc.Ticks })
        if ([System.IO.Path]::DirectorySeparatorChar -eq '\') {
            $manifest.Entries[0].Path | Should -Be 'One/Two/three.txt'
        }
    }

    It 'puts the entries in the order of their paths, capitals before small letters' {
        $files = @(
            New-SourceFile -RelativePath 'b.txt'
            New-SourceFile -RelativePath (Join-Path -Path 'General' -ChildPath 'zebra.txt')
            New-SourceFile -RelativePath (Join-Path -Path 'General' -ChildPath 'Apple.txt')
            New-SourceFile -RelativePath '#first.txt'
            New-SourceFile -RelativePath 'B.txt' -Content 'capital'
        )
        if (@(Get-ChildItem -LiteralPath $script:Source -Filter 'b.txt').Count -gt 1 -or (Get-Content -LiteralPath (Join-Path -Path $script:Source -ChildPath 'b.txt')) -eq 'capital') {
            # Where names that differ only in capitals are one file, leave that pair out.
            $files = @($files | Where-Object { $_.RelativePath -notin 'b.txt', 'B.txt' })
            @((Get-Manifest -File $files).Entries | ForEach-Object { $_.Path }) | Should -Be @('#first.txt', 'General/Apple.txt', 'General/zebra.txt')
        }
        else {
            @((Get-Manifest -File $files).Entries | ForEach-Object { $_.Path }) | Should -Be @('#first.txt', 'B.txt', 'General/Apple.txt', 'General/zebra.txt', 'b.txt')
        }
    }

    It 'keeps each entry with its own path and checksum when it sorts them' {
        $files = @(
            New-SourceFile -RelativePath 'z.txt' -Content 'zzz'
            New-SourceFile -RelativePath 'a.txt' -Content 'abc'
            New-SourceFile -RelativePath 'm.txt' -Content 'mmm'
        )
        $manifest = Get-Manifest -File $files
        foreach ($entry in $manifest.Entries) {
            $entry.Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path -Path $script:Source -ChildPath $entry.Path) -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }

    It 'reports a file that is not the size the listing gave, as a file in flux' {
        $file = New-SourceFile -RelativePath 'growing.txt' -Content 'short'
        $file.Length = [long]99
        $manifest = Get-Manifest -File @($file)
        $manifest.FileCount | Should -Be 0
        $manifest.Problems | Should -Be @('A file changed while it was being read: growing.txt')
        $manifest.InFlux | Should -Be 1
    }

    It 'reports a file whose time is not the one the listing gave' {
        $file = New-SourceFile -RelativePath 'touched.txt'
        $file.LastWriteTicks = [long]($file.LastWriteTicks - 10000000)
        (Get-Manifest -File @($file)).Problems | Should -Be @('A file changed while it was being read: touched.txt')
    }

    It 'reports a file that has gone since the listing, as a file in flux' {
        $file = New-SourceFile -RelativePath 'gone.txt'
        Remove-Item -LiteralPath (Join-Path -Path $script:Source -ChildPath 'gone.txt')
        $manifest = Get-Manifest -File @($file)
        $manifest.Problems | Should -Be @('A file disappeared before it could be read: gone.txt')
        $manifest.InFlux | Should -Be 1
    }

    It 'reports a file in a folder that has gone since the listing' {
        $file = New-SourceFile -RelativePath (Join-Path -Path 'Folder' -ChildPath 'gone.txt')
        Remove-Item -LiteralPath (Join-Path -Path $script:Source -ChildPath 'Folder') -Recurse
        $manifest = Get-Manifest -File @($file)
        $manifest.Problems | Should -Be @('A file disappeared before it could be read: Folder/gone.txt')
        $manifest.InFlux | Should -Be 1
    }

    It 'still records the files that are fine when one is not' {
        $good = New-SourceFile -RelativePath 'good.txt'
        $bad = New-SourceFile -RelativePath 'bad.txt'
        $bad.Length = [long]1
        $manifest = Get-Manifest -File @($good, $bad)
        $manifest.FileCount | Should -Be 1
        @($manifest.Problems).Count | Should -Be 1
    }

    It 'refuses a source that has a folder called .pinned-sync at its top' {
        $file = New-SourceFile -RelativePath (Join-Path -Path '.pinned-sync' -ChildPath 'manifest')
        $manifest = Get-Manifest -File @($file)
        $manifest.FileCount | Should -Be 0
        $manifest.Problems[0] | Should -BeLike '*.pinned-sync*its own folder*'
        $manifest.InFlux | Should -Be 0
    }

    It 'accepts a folder called .pinned-sync further down' {
        $file = New-SourceFile -RelativePath (Join-Path -Path (Join-Path -Path 'Old' -ChildPath '.pinned-sync') -ChildPath 'manifest')
        (Get-Manifest -File @($file)).FileCount | Should -Be 1
    }

    It 'refuses a name with <Case> in it, without trying to read the file' -ForEach @(
        @{ Case = 'a line break'; Name = "two`nlines.txt"; Expect = '*control character*two?lines.txt' }
        @{ Case = 'a tab'; Name = "tab`there.txt"; Expect = '*control character*tab?here.txt' }
        @{ Case = 'half of a character pair'; Name = ('broken' + [char]0xD83D + '.txt'); Expect = '*not valid Unicode*broken?.txt' }
    ) {
        $manifest = Get-Manifest -File @([pscustomobject]@{ RelativePath = $Name; Length = [long]1; LastWriteTicks = [long]1 })
        $manifest.FileCount | Should -Be 0
        $manifest.Problems[0] | Should -BeLike $Expect
    }

    It 'accepts a name with a character outside the basic plane' {
        $name = 'smile-' + [char]::ConvertFromUtf32(0x1F600) + '.txt'
        $manifest = Get-Manifest -File @(New-SourceFile -RelativePath $name)
        $manifest.Problems | Should -BeNullOrEmpty
        $manifest.Entries[0].Path | Should -Be $name
    }

    It 'refuses the same path twice' {
        $file = New-SourceFile -RelativePath 'twice.txt'
        $manifest = Get-Manifest -File @($file, $file)
        $manifest.FileCount | Should -Be 1
        $manifest.Problems | Should -Be @('The same path was listed twice: twice.txt')
    }

    It 'makes an empty list from no files' {
        $manifest = Get-Manifest -File @()
        $manifest.FileCount | Should -Be 0
        $manifest.ByteCount | Should -Be 0
        $manifest.Problems | Should -BeNullOrEmpty
    }

    It 'says now and then how far it has got' {
        $files = @(New-SourceFile -RelativePath 'one.txt'; New-SourceFile -RelativePath 'two.txt'; New-SourceFile -RelativePath 'three.txt')
        $script:Progress = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $report = { param($Done, $Total) $script:Progress.Add("$Done/$Total") }

        # Within the usual twenty seconds between two reports: nothing.
        InModuleScope OneDrivePinnedSync -Parameters @{ Source = $script:Source; File = $files; Report = $report } {
            $null = New-PushManifest -Source $Source -File $File -OnProgress $Report
        }
        $script:Progress.Count | Should -Be 0

        InModuleScope OneDrivePinnedSync -Parameters @{ Source = $script:Source; File = $files; Report = $report } {
            $usual = $script:ProgressEverySeconds
            $script:ProgressEverySeconds = 0
            try {
                $null = New-PushManifest -Source $Source -File $File -OnProgress $Report
            }
            finally {
                $script:ProgressEverySeconds = $usual
            }
        }
        $script:Progress | Should -Be @('1/3', '2/3', '3/3')
    }
}

Describe 'The list as the Linux host gets it' {
    It 'is one sha256sum line for each file' {
        $text = InModuleScope OneDrivePinnedSync -Parameters @{ Entry = @((New-Entry 'General/minutes.docx' ('1' * 64)), (New-Entry ' lead.txt' ('2' * 64))) } {
            ConvertTo-ManifestText -Entry $Entry
        }
        $text | Should -Be ("$('1' * 64)  General/minutes.docx`n$('2' * 64)   lead.txt`n")
    }

    It 'is empty for no files' {
        InModuleScope OneDrivePinnedSync { ConvertTo-ManifestText -Entry @() } | Should -Be ''
    }
}

Describe 'The files to copy, for rsync' {
    It 'puts ./ before each path and a NUL after it' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-FileListText -Path @('#top.txt', ';semi.txt', 'General/a b.txt') }
        $text | Should -Be ("./#top.txt`0./;semi.txt`0./General/a b.txt`0")
    }

    It 'lets no entry start with a character rsync takes for the start of a comment' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-FileListText -Path @('#a', ';b', ' c', '-d', '--e') }
        foreach ($entry in (Split-Rule $text)) { $entry | Should -BeLike './*' }
    }
}

Describe 'The names to skip, for rsync' {
    It 'writes each pattern as an exclude rule that ends with a NUL' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-SkipRuleText -Pattern @('~$*', '*.tmp', 'desktop.ini') }
        $text | Should -Be ("- ~`$*`0- *.tmp`0- desktop.ini`0")
    }

    It 'writes nothing for no patterns' {
        InModuleScope OneDrivePinnedSync { ConvertTo-SkipRuleText -Pattern @() } | Should -Be ''
    }
}

Describe 'A path as an rsync pattern' {
    It 'writes <Path> as <Expected>' -ForEach @(
        @{ Path = 'General/minutes.docx'; Expected = 'General/minutes.docx' }
        @{ Path = 'Projects/[draft] plans/plan [v2].txt'; Expected = 'Projects/\[draft] plans/plan \[v2].txt' }
        @{ Path = 'what?.txt'; Expected = 'what\?.txt' }
        @{ Path = 'star*.txt'; Expected = 'star\*.txt' }
        # A backslash is only special to rsync in a pattern that has a wildcard in it.
        @{ Path = 'back\slash.txt'; Expected = 'back\slash.txt' }
        @{ Path = 'back\slash [1].txt'; Expected = 'back\\slash \[1].txt' }
        @{ Path = 'close] only.txt'; Expected = 'close] only.txt' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Path = $Path } { ConvertTo-RsyncPattern -Path $Path } | Should -BeExactly $Expected
    }
}

Describe 'The rules for deleting' {
    It 'names every file that is gone, and every folder on the way to one' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-DeletionRuleText -GonePath @('General/Old/a.txt', 'top.txt', 'General/b.txt') }
        Split-Rule $text | Should -Be @('+ /General/', '+ /General/Old/', '+ /General/Old/a.txt', '+ /General/b.txt', '+ /top.txt')
    }

    It 'does not itself exclude anything: the caller puts that rule on the command line' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-DeletionRuleText -GonePath @('a.txt') }
        Split-Rule $text | Should -Be @('+ /a.txt')
    }

    It 'anchors every rule at the top of the destination' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-DeletionRuleText -GonePath @('a/b/c.txt', 'x.txt') }
        foreach ($rule in (Split-Rule $text)) { $rule | Should -BeLike '+ /*' }
    }

    It 'keeps folders apart that differ only in capitals' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-DeletionRuleText -GonePath @('Old/a.txt', 'old/b.txt') }
        Split-Rule $text | Should -BeExactly @('+ /Old/', '+ /old/', '+ /Old/a.txt', '+ /old/b.txt')
    }

    It 'takes the special meaning from characters rsync would read as wildcards' {
        $text = InModuleScope OneDrivePinnedSync { ConvertTo-DeletionRuleText -GonePath @('Projects/[draft] plans/plan [v2].txt') }
        Split-Rule $text | Should -BeExactly @('+ /Projects/', '+ /Projects/\[draft] plans/', '+ /Projects/\[draft] plans/plan \[v2].txt')
    }

    It 'is empty when nothing is gone' {
        InModuleScope OneDrivePinnedSync { ConvertTo-DeletionRuleText -GonePath @() } | Should -Be ''
    }
}

Describe 'Compare-PushManifest' {
    BeforeAll {
        function Compare-Entry {
            param([object[]] $Previous = @(), [object[]] $Attempted = @(), [object[]] $Current = @())
            InModuleScope OneDrivePinnedSync -Parameters @{ Previous = $Previous; Attempted = $Attempted; Current = $Current } {
                Compare-PushManifest -Previous $Previous -Attempted $Attempted -Current $Current
            }
        }
    }

    It 'finds nothing to delete when there is no record' {
        $plan = Compare-Entry -Current @((New-Entry 'a.txt'), (New-Entry 'b.txt'))
        $plan.Gone | Should -BeNullOrEmpty
        $plan.GoneForGood | Should -Be 0
        $plan.Added | Should -Be 2
        $plan.PreviousCount | Should -Be 0
    }

    It 'counts what is new, what changed and what did not, by content' {
        $plan = Compare-Entry -Previous @((New-Entry 'same.txt' ('1' * 64)), (New-Entry 'changed.txt' ('2' * 64))) `
            -Current @((New-Entry 'same.txt' ('1' * 64)), (New-Entry 'changed.txt' ('3' * 64) 20 2000), (New-Entry 'new.txt' ('4' * 64)))
        $plan.Unchanged | Should -Be 1
        $plan.Changed | Should -Be 1
        $plan.Added | Should -Be 1
        $plan.Gone | Should -BeNullOrEmpty
        $plan.SameSizeChanged | Should -BeNullOrEmpty
    }

    It 'lists what was in the copy and is no longer in the source, in order' {
        $plan = Compare-Entry -Previous @((New-Entry 'z.txt' ('1' * 64)), (New-Entry 'keep.txt' ('2' * 64)), (New-Entry 'A.txt' ('3' * 64))) -Current @((New-Entry 'keep.txt' ('2' * 64)))
        $plan.Gone | Should -Be @('A.txt', 'z.txt')
        $plan.GoneForGood | Should -Be 2
        $plan.PreviousCount | Should -Be 3
    }

    It 'does not count a file that was moved or renamed as gone for good' {
        $plan = Compare-Entry -Previous @((New-Entry 'Old/report.docx' ('7' * 64)), (New-Entry 'really-gone.txt' ('8' * 64))) -Current @((New-Entry 'New/report.docx' ('7' * 64)))
        $plan.Gone | Should -Be @('Old/report.docx', 'really-gone.txt')
        $plan.GoneForGood | Should -Be 1
    }

    It 'tells paths apart that differ only in capitals' {
        $plan = Compare-Entry -Previous @((New-Entry 'Readme.txt' ('1' * 64))) -Current @((New-Entry 'readme.txt' ('1' * 64)))
        $plan.Gone | Should -BeExactly @('Readme.txt')
        $plan.Added | Should -Be 1
    }

    It 'picks out content that changed although the size did not, whatever the time says' {
        $plan = Compare-Entry -Previous @((New-Entry 'quiet.txt' ('1' * 64) 10 1000), (New-Entry 'a-touched.txt' ('2' * 64) 10 1000), (New-Entry 'grown.txt' ('3' * 64) 10 1000)) `
            -Current @((New-Entry 'quiet.txt' ('9' * 64) 10 1000), (New-Entry 'a-touched.txt' ('8' * 64) 10 2000), (New-Entry 'grown.txt' ('7' * 64) 11 2000))
        $plan.Changed | Should -Be 3
        $plan.SameSizeChanged | Should -Be @('a-touched.txt', 'quiet.txt')
    }

    It 'treats what an unfinished push may have put there as its own to delete' {
        $plan = Compare-Entry -Previous @((New-Entry 'a.txt' ('1' * 64))) `
            -Attempted @((New-Entry 'a.txt' ('1' * 64)), (New-Entry 'half-sent.txt' ('2' * 64)), (New-Entry 'still-there.txt' ('3' * 64))) `
            -Current @((New-Entry 'a.txt' ('1' * 64)), (New-Entry 'still-there.txt' ('3' * 64)))
        $plan.Gone | Should -Be @('half-sent.txt')
        $plan.GoneForGood | Should -Be 1
        $plan.PreviousCount | Should -Be 3
        $plan.Added | Should -Be 1
        $plan.SameSizeChanged | Should -BeNullOrEmpty
    }

    It 'knows a file an unfinished push sent, and that was moved since, as moved' {
        $plan = Compare-Entry -Attempted @((New-Entry 'Old/report.docx' ('7' * 64))) -Current @((New-Entry 'New/report.docx' ('7' * 64)))
        $plan.Gone | Should -Be @('Old/report.docx')
        $plan.GoneForGood | Should -Be 0
    }

    It 'sends again a file that an unfinished push may have left with other content of the same size' {
        # Not in the record at all: only the note of the unfinished push knows of it.
        $plan = Compare-Entry -Attempted @((New-Entry 'new.txt' ('2' * 64) 10)) -Current @((New-Entry 'new.txt' ('3' * 64) 10))
        $plan.SameSizeChanged | Should -Be @('new.txt')
        $plan.Added | Should -Be 1
    }

    It 'sends again a file that is as the record has it, when an unfinished push sent another version in between' {
        $plan = Compare-Entry -Previous @((New-Entry 'back.txt' ('1' * 64) 10)) `
            -Attempted @((New-Entry 'back.txt' ('2' * 64) 10), (New-Entry 'back.txt' ('1' * 64) 10)) `
            -Current @((New-Entry 'back.txt' ('1' * 64) 10))
        $plan.Unchanged | Should -Be 1
        $plan.SameSizeChanged | Should -Be @('back.txt')
    }

    It 'leaves a file to rsync when nothing the copy may hold has its size' {
        $plan = Compare-Entry -Previous @((New-Entry 'grown.txt' ('1' * 64) 10)) -Attempted @((New-Entry 'grown.txt' ('2' * 64) 11)) -Current @((New-Entry 'grown.txt' ('3' * 64) 12))
        $plan.Changed | Should -Be 1
        $plan.SameSizeChanged | Should -BeNullOrEmpty
    }

    It 'compares two empty lists' {
        $plan = Compare-Entry
        $plan.Gone | Should -BeNullOrEmpty
        $plan.Added | Should -Be 0
    }
}

Describe 'The limit on deleting' {
    It 'says <Expected> to deleting <Gone> of <Previous>' -ForEach @(
        @{ Gone = 0; Previous = 100; Expected = $false }
        @{ Gone = 9; Previous = 9; Expected = $false }      # a small folder can be emptied
        @{ Gone = 10; Previous = 10; Expected = $true }
        @{ Gone = 10; Previous = 20; Expected = $false }    # exactly half
        @{ Gone = 11; Previous = 20; Expected = $true }
        @{ Gone = 50; Previous = 1000; Expected = $false }
        @{ Gone = 501; Previous = 1000; Expected = $true }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Gone = $Gone; Previous = $Previous } {
            Test-TooManyDeletion -GoneForGood $Gone -PreviousCount $Previous
        } | Should -Be $Expected
    }
}

Describe 'What rsync prints' {
    It 'turns <Text> back into the name <Expected>' -ForEach @(
        @{ Text = 'plain name.txt'; Expected = 'plain name.txt' }
        @{ Text = 'r\#303\#251sum\#303\#251.txt'; Expected = ('r' + [char]0xE9 + 'sum' + [char]0xE9 + '.txt') }
        @{ Text = '\#342\#200\#223 dash'; Expected = ([char]0x2013 + ' dash') }
        @{ Text = 'smile \#360\#237\#230\#200.txt'; Expected = ('smile ' + [char]::ConvertFromUtf32(0x1F600) + '.txt') }
        # A backslash that could be taken for the start of such a code is written as one.
        @{ Text = 'literal \#134#303 here'; Expected = 'literal \#303 here' }
        @{ Text = 'back\slash and #hash'; Expected = 'back\slash and #hash' }
        @{ Text = 'ends with \#'; Expected = 'ends with \#' }
        @{ Text = 'not octal \#999'; Expected = 'not octal \#999' }
    ) {
        InModuleScope OneDrivePinnedSync -Parameters @{ Text = $Text } { ConvertFrom-RsyncName -Text $Text } | Should -BeExactly $Expected
    }

    It 'reads <Line> as <Kind>, <Change>' -ForEach @(
        @{ Line = '<f+++++++++ General/new.txt'; Kind = 'File'; Change = 'New'; Path = 'General/new.txt'; IsFolder = $false }
        @{ Line = '<f.st...... General/changed.txt'; Kind = 'File'; Change = 'Content'; Path = 'General/changed.txt'; IsFolder = $false }
        @{ Line = '<fc........ General/content.txt'; Kind = 'File'; Change = 'Content'; Path = 'General/content.txt'; IsFolder = $false }
        @{ Line = '<f......... forced.txt'; Kind = 'File'; Change = 'Content'; Path = 'forced.txt'; IsFolder = $false }
        @{ Line = '.f          General/same.txt'; Kind = 'File'; Change = 'Same'; Path = 'General/same.txt'; IsFolder = $false }
        @{ Line = '.f..t...... General/time.txt'; Kind = 'File'; Change = 'Attribute'; Path = 'General/time.txt'; IsFolder = $false }
        @{ Line = 'cd+++++++++ General/New folder/'; Kind = 'Folder'; Change = 'New'; Path = 'General/New folder'; IsFolder = $true }
        @{ Line = '.d          General/'; Kind = 'Folder'; Change = 'Same'; Path = 'General'; IsFolder = $true }
        @{ Line = '*deleting   General/old.txt'; Kind = 'Deleted'; Change = ''; Path = 'General/old.txt'; IsFolder = $false }
        @{ Line = '*deleting   Old folder/'; Kind = 'Deleted'; Change = ''; Path = 'Old folder'; IsFolder = $true }
        # A name that starts with a space: the code is eleven characters, then one space.
        @{ Line = '.f           lead.txt'; Kind = 'File'; Change = 'Same'; Path = ' lead.txt'; IsFolder = $false }
        @{ Line = '.f          ./#top.txt'; Kind = 'File'; Change = 'Same'; Path = '#top.txt'; IsFolder = $false }
        @{ Line = 'cL+++++++++ a link'; Kind = 'Other'; Change = 'New'; Path = 'a link'; IsFolder = $false }
    ) {
        $item = @(InModuleScope OneDrivePinnedSync -Parameters @{ Line = $Line } { ConvertFrom-RsyncItem -Line @($Line) })
        $item.Count | Should -Be 1
        $item[0].Kind | Should -Be $Kind
        $item[0].Change | Should -Be $Change
        $item[0].Path | Should -BeExactly $Path
        $item[0].IsFolder | Should -Be $IsFolder
    }

    It 'turns the name in a line back into what it was' {
        $item = @(InModuleScope OneDrivePinnedSync { ConvertFrom-RsyncItem -Line @('.f          \#303\#234n/r\#303\#251sum\#303\#251.txt') })
        $item[0].Path | Should -BeExactly (([string][char]0xDC) + 'n/r' + [char]0xE9 + 'sum' + [char]0xE9 + '.txt')
    }

    It 'leaves out lines that are not in that form' {
        $items = @(InModuleScope OneDrivePinnedSync { ConvertFrom-RsyncItem -Line @('', 'short', 'sending incremental file list', '.f          kept.txt', $null) })
        $items.Count | Should -Be 1
        $items[0].Path | Should -Be 'kept.txt'
    }

    It 'reads many lines in one go' {
        $lines = @(1..500 | ForEach-Object { ".f          folder/file $_.txt" })
        $items = @(InModuleScope OneDrivePinnedSync -Parameters @{ Lines = $lines } { ConvertFrom-RsyncItem -Line $Lines })
        $items.Count | Should -Be 500
        $items[499].Path | Should -Be 'folder/file 500.txt'
    }
}
