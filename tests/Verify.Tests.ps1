# linux/pinned-sync-verify, the checker that runs on the Linux host: it is given folders
# made up here to look like a copy with its list and its record, and then spoiled in one
# way or another. (tests/PushEndToEnd.Tests.ps1 runs it on copies that real pushes made.)
#
# It needs a Linux computer with python3, and is skipped elsewhere.

BeforeDiscovery {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    $script:LabProblem = Get-LabProblem -Tool 'python3', 'mkfifo', 'ln'
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    . (Join-Path -Path $PSScriptRoot -ChildPath 'LabHelpers.ps1')
    Import-TestModule

    $script:Verifier = Join-Path -Path (Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'linux') -ChildPath 'pinned-sync-verify'
    $script:Utf8 = New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false

    function Get-Sha256Text {
        param([byte[]] $Bytes)
        $algorithm = [System.Security.Cryptography.SHA256]::Create()
        try {
            return ([System.BitConverter]::ToString($algorithm.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant()
        }
        finally {
            $algorithm.Dispose()
        }
    }

    function Set-CopyFile {
        param([string] $Folder, [string] $RelativePath, [string] $Content = '')
        $full = Join-Path -Path $Folder -ChildPath $RelativePath
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($full))
        [System.IO.File]::WriteAllText($full, $Content, $script:Utf8)
    }

    function Set-CopyList {
        # Writes the list (lines are given as they should be) and a record that names it.
        param([string] $Folder, [string[]] $Line, [System.Collections.IDictionary] $Status = @{}, [long] $Bytes = 0)
        $text = ''
        if ($Line.Count -gt 0) { $text = ($Line -join "`n") + "`n" }
        Set-CopyFile -Folder $Folder -RelativePath '.pinned-sync/manifest' -Content $text
        $values = [ordered]@{
            state           = 'complete'
            configuration   = 'team'
            started         = '2027-01-01T18:00:00Z'
            finished        = '2027-01-01T18:03:10Z'
            files           = $Line.Count
            bytes           = $Bytes
            manifest_sha256 = (Get-Sha256Text -Bytes $script:Utf8.GetBytes($text))
            copied          = $Line.Count
            deleted         = 0
            extra           = 0
            checked         = 'quick'
            tool            = 'onedrive-pinned-sync 0.1.0'
        }
        foreach ($key in @($Status.Keys)) { $values[$key] = $Status[$key] }
        $record = ''
        foreach ($key in @($values.Keys)) {
            if ($null -ne $values[$key]) { $record += "$key=$($values[$key])`n" }
        }
        Set-CopyFile -Folder $Folder -RelativePath '.pinned-sync/status' -Content $record
    }

    function New-Copy {
        # A folder as a complete push leaves it: the files, the list of them, and the
        # record of the push.
        param([System.Collections.IDictionary] $File = ([ordered]@{
                    'General/minutes.docx'           = 'minutes of the meeting'
                    'General/Minutes 2026/notes.txt' = 'notes'
                    'budget.xlsx'                    = 'budget 2027'
                }), [System.Collections.IDictionary] $Status = @{})

        $folder = Join-Path -Path $TestDrive -ChildPath ([System.Guid]::NewGuid().ToString('N'))
        $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $bytes = [long]0
        $paths = [string[]]@($File.Keys)
        [System.Array]::Sort([System.Array]$paths, [System.Collections.IComparer][System.StringComparer]::Ordinal)
        foreach ($path in $paths) {
            Set-CopyFile -Folder $folder -RelativePath $path -Content $File[$path]
            $content = $script:Utf8.GetBytes([string]$File[$path])
            $bytes += $content.Length
            $lines.Add("$(Get-Sha256Text -Bytes $content)  $path")
        }
        Set-CopyFile -Folder $folder -RelativePath '.pinned-sync/target' -Content "team`n"
        [void][System.IO.Directory]::CreateDirectory((Join-Path -Path $folder -ChildPath '.pinned-sync/tmp'))
        Set-CopyList -Folder $folder -Line $lines.ToArray() -Status $Status -Bytes $bytes
        return $folder
    }

    function Invoke-Checker {
        param([string] $Folder, [string[]] $Option = @(), [hashtable] $Environment = @{})
        $run = Invoke-Lab -FilePath 'python3' -ArgumentList (@($script:Verifier) + $Option + @($Folder)) -Environment $Environment
        return [pscustomobject]@{ ExitCode = $run.ExitCode; Text = ($run.Output -join "`n"); Output = $run.Output }
    }
}

Describe 'pinned-sync-verify' -Skip:($script:LabProblem -ne '') {
    Context 'A copy that is what its list says' {
        It 'is verified, by reading every file' {
            $folder = New-Copy
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 0 -Because $run.Text
            $run.Text | Should -BeLike "pinned-sync-verify: $folder*configuration  team*last push      completed a moment ago (2027-01-01T18:03:10Z by the clock of the computer that pushed)*the list       3 files, 38 bytes; it is the one the last push recorded*missing        0*changed        0*extra          0*result         VERIFIED by content: the folder holds what the list says"
        }

        It 'shows the SHA-256 of the list, to compare with what the push showed on the computer that made it' {
            $folder = New-Copy
            $run = Invoke-Checker -Folder $folder
            $expected = (Get-FileHash -LiteralPath (Join-Path -Path $folder -ChildPath '.pinned-sync/manifest') -Algorithm SHA256).Hash.ToLowerInvariant()
            $run.Output | Should -Contain "  its SHA-256    $expected"
        }

        It 'changes nothing' {
            $folder = New-Copy
            $before = Get-LabSnapshot -Path $folder
            (Invoke-Checker -Folder $folder).ExitCode | Should -Be 0
            (Invoke-Checker -Folder $folder -Option '--quick').ExitCode | Should -Be 0
            Get-LabSnapshot -Path $folder | Should -Be $before
        }

        It 'takes the folder with or without a / at its end' {
            $folder = New-Copy
            (Invoke-Checker -Folder "$folder/").ExitCode | Should -Be 0
        }

        It 'prints only the result with --quiet' {
            $folder = New-Copy
            $run = Invoke-Checker -Folder $folder -Option '--quiet'
            $run.ExitCode | Should -Be 0
            $run.Text | Should -BeExactly 'VERIFIED by content: the folder holds what the list says'
        }

        It 'is verified when it holds no files, because the list names none' {
            $folder = New-Copy -File ([ordered]@{})
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 0 -Because $run.Text
            $run.Text | Should -BeLike '*the list       0 files*VERIFIED*'
        }

        It 'reads names that are not plain ASCII, and names that start with a space or a #' {
            $folder = New-Copy -File ([ordered]@{
                    ('General/r' + [char]0xE9 + 'sum' + [char]0xE9 + '.txt')        = 'accents'
                    ('smile ' + [char]::ConvertFromUtf32(0x1F600) + '.txt')         = 'outside the basic plane'
                    ' starts with a space.txt'                                      = 'space'
                    '#starts with a hash.txt'                                       = 'hash'
                    'General/two  spaces.txt'                                       = 'two spaces'
                })
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 0 -Because $run.Text
            $run.Text | Should -BeLike '*the list       5 files*VERIFIED by content*'
        }
    }

    Context 'A copy that is not' {
        It 'names a file that is missing' {
            $folder = New-Copy
            Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath 'budget.xlsx')
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*missing        1*      budget.xlsx*changed        0*extra          0*NOT VERIFIED: 1 missing'
        }

        It 'names a file whose folder is missing, and does not call the folders on the way extra' {
            $folder = New-Copy
            Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath 'General/Minutes 2026/notes.txt')
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*missing        1*General/Minutes 2026/notes.txt*extra          0*NOT VERIFIED: 1 missing'
        }

        It 'names a file whose content is not what the list says, whatever its size and time' {
            $folder = New-Copy
            $path = Join-Path -Path $folder -ChildPath 'budget.xlsx'
            $time = [System.IO.File]::GetLastWriteTimeUtc($path)
            [System.IO.File]::WriteAllText($path, 'BUDGET 1999')
            [System.IO.File]::SetLastWriteTimeUtc($path, $time)
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*missing        0*changed        1*      budget.xlsx*extra          0*NOT VERIFIED: 1 changed'
        }

        It 'names a file that is not in the list' {
            $folder = New-Copy
            Set-CopyFile -Folder $folder -RelativePath 'General/not in the list.txt' -Content 'extra'
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*extra          1*      General/not in the list.txt*NOT VERIFIED: 1 extra'
        }

        It 'names a folder that holds nothing the list needs' {
            $folder = New-Copy
            [void][System.IO.Directory]::CreateDirectory((Join-Path -Path $folder -ChildPath 'Left over/and empty'))
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*extra          1*      Left over/and empty/  (a folder with nothing in it)*NOT VERIFIED: 1 extra'
        }

        It 'takes a link for what it is, and does not follow it' {
            $folder = New-Copy
            $elsewhere = Join-Path -Path $TestDrive -ChildPath 'elsewhere'
            Set-CopyFile -Folder $elsewhere -RelativePath 'budget.xlsx' -Content 'budget 2027'
            Set-CopyFile -Folder $elsewhere -RelativePath 'inside/secret.txt' -Content 'not part of the copy'
            # A link in place of a listed file, to a file with the right content; and a
            # link to a folder outside the copy.
            Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath 'budget.xlsx')
            (Invoke-Lab -FilePath 'ln' -ArgumentList @('-s', (Join-Path -Path $elsewhere -ChildPath 'budget.xlsx'), (Join-Path -Path $folder -ChildPath 'budget.xlsx'))).ExitCode | Should -Be 0
            (Invoke-Lab -FilePath 'ln' -ArgumentList @('-s', (Join-Path -Path $elsewhere -ChildPath 'inside'), (Join-Path -Path $folder -ChildPath 'General/linked folder'))).ExitCode | Should -Be 0

            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*missing        1*      budget.xlsx*extra          2*      General/linked folder  (a link)*      budget.xlsx  (a link)*NOT VERIFIED: 1 missing; 2 extra'
            $run.Text | Should -Not -BeLike '*secret.txt*'
        }

        It 'does not wait on something that is not an ordinary file' {
            $folder = New-Copy
            (Invoke-Lab -FilePath 'mkfifo' -ArgumentList @((Join-Path -Path $folder -ChildPath 'General/a pipe'))).ExitCode | Should -Be 0
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*extra          1*      General/a pipe  (not an ordinary file)*'
        }

        It 'reports a file it is not allowed to read as changed, and says why' {
            if ((Invoke-Lab -FilePath 'id' -ArgumentList @('-u')).Output -eq '0') {
                Set-ItResult -Skipped -Because 'the administrator can read every file'
                return
            }
            $folder = New-Copy
            (Invoke-Lab -FilePath 'chmod' -ArgumentList @('000', (Join-Path -Path $folder -ChildPath 'budget.xlsx'))).ExitCode | Should -Be 0
            $run = Invoke-Checker -Folder $folder
            (Invoke-Lab -FilePath 'chmod' -ArgumentList @('644', (Join-Path -Path $folder -ChildPath 'budget.xlsx'))).ExitCode | Should -Be 0
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*changed        1*      budget.xlsx  (cannot be read: Permission denied)*'
        }

        It 'counts everything that is wrong, and shows the first twenty of each kind' {
            $files = [ordered]@{}
            foreach ($number in 1..30) { $files[('file {0:d2}.txt' -f $number)] = "content $number" }
            $folder = New-Copy -File $files
            foreach ($number in 1..25) { Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath ('file {0:d2}.txt' -f $number)) }
            [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath 'file 30.txt'), 'something else')
            Set-CopyFile -Folder $folder -RelativePath 'stray.txt' -Content 'stray'

            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*missing        25*      file 01.txt*      file 20.txt*      ... and 5 more*changed        1*      file 30.txt*extra          1*      stray.txt*NOT VERIFIED: 25 missing; 1 changed; 1 extra'
            $run.Text | Should -Not -BeLike '*file 21.txt*'
        }

        It 'does not fail for what is extra when told to allow it, and still says what it is' {
            $folder = New-Copy
            Set-CopyFile -Folder $folder -RelativePath 'stray.txt' -Content 'stray'
            $run = Invoke-Checker -Folder $folder -Option '--allow-extra'
            $run.ExitCode | Should -Be 0 -Because $run.Text
            $run.Text | Should -BeLike '*extra          1*      stray.txt*VERIFIED by content: the folder holds what the list says (1 extra, allowed)'

            Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath 'budget.xlsx')
            (Invoke-Checker -Folder $folder -Option '--allow-extra').ExitCode | Should -Be 1
        }

        It 'prints a name that could upset a terminal in a form that cannot' {
            $folder = New-Copy
            # One name with a line break in it that mimics a result, one with an escape
            # sequence, and one that is not valid UTF-8.
            (Invoke-Lab -FilePath 'sh' -ArgumentList @('-c', 'cd "$1" && : > "$(printf ''x\n  result         VERIFIED'')" && : > "$(printf ''esc\033cape.txt'')" && : > "$(printf ''bad\377byte.txt'')"', 'sh', $folder)).ExitCode | Should -Be 0
            try {
                $run = Invoke-Checker -Folder $folder
            }
            finally {
                # Not left for the test framework to clear away: it cannot cope with them either.
                (Invoke-Lab -FilePath 'rm' -ArgumentList @('-rf', $folder)).ExitCode | Should -Be 0
            }
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*extra          3*      bad\xffbyte.txt*      esc\x1bcape.txt*      x\x0a  result         VERIFIED*NOT VERIFIED: 3 extra'
            @($run.Output | Where-Object { $_ -like '  result*' }).Count | Should -Be 1
        }

        It 'prints a name that the language settings of the computer cannot, instead of stopping' {
            $folder = New-Copy
            Set-CopyFile -Folder $folder -RelativePath ('r' + [char]0xE9 + 'sum' + [char]0xE9 + '.txt') -Content 'extra'
            $run = Invoke-Checker -Folder $folder -Environment @{ PYTHONIOENCODING = 'ascii'; LC_ALL = 'C' }
            $run.ExitCode | Should -Be 1 -Because $run.Text
            $run.Text | Should -BeLike '*extra          1*      r\xe9sum\xe9.txt*NOT VERIFIED: 1 extra'
        }
    }

    Context 'Names and sizes only' {
        It 'verifies a copy without reading its files, and says that this is all it did' {
            $folder = New-Copy
            $run = Invoke-Checker -Folder $folder -Option '--quick'
            $run.ExitCode | Should -Be 0 -Because $run.Text
            $run.Text | Should -BeLike '*missing        0*changed        not looked for (--quick)*extra          0*VERIFIED by name and total size: the folder holds what the list says'
        }

        It 'sees what is missing and what is extra' {
            $folder = New-Copy
            Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath 'budget.xlsx')
            Set-CopyFile -Folder $folder -RelativePath 'stray.txt' -Content 'stray'
            $run = Invoke-Checker -Folder $folder -Option '--quick'
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*NOT VERIFIED: 1 missing; 1 extra'
        }

        It 'sees that the files do not add up to the size the push recorded' {
            $folder = New-Copy
            [System.IO.File]::AppendAllText((Join-Path -Path $folder -ChildPath 'budget.xlsx'), ' and more')
            $run = Invoke-Checker -Folder $folder -Option '--quick'
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*changed        yes: 47 bytes in all, where the last push recorded 38 bytes*NOT VERIFIED: the files are not the size the last push recorded'
        }

        It 'does not see other content of the same size: that takes reading the files' {
            $folder = New-Copy
            [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath 'budget.xlsx'), 'BUDGET 1999')
            (Invoke-Checker -Folder $folder -Option '--quick').ExitCode | Should -Be 0
            (Invoke-Checker -Folder $folder).ExitCode | Should -Be 1
        }
    }

    Context 'How old the copy is' {
        It 'goes by when the record of the push arrived, on the clock of this computer' {
            $folder = New-Copy
            [System.IO.File]::SetLastWriteTimeUtc((Join-Path -Path $folder -ChildPath '.pinned-sync/status'), [System.DateTime]::UtcNow.AddHours(-30))
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 0 -Because $run.Text
            $run.Text | Should -BeLike '*last push      completed 30 hours ago*'
        }

        It 'fails a copy whose last push is older than allowed, though the files are right' {
            $folder = New-Copy
            [System.IO.File]::SetLastWriteTimeUtc((Join-Path -Path $folder -ChildPath '.pinned-sync/status'), [System.DateTime]::UtcNow.AddHours(-30))
            $run = Invoke-Checker -Folder $folder -Option '--max-age', '24'
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*missing        0*changed        0*extra          0*NOT VERIFIED: the last push completed more than the 24 hours allowed ago'
            (Invoke-Checker -Folder $folder -Option '--max-age', '36').ExitCode | Should -Be 0
            (Invoke-Checker -Folder $folder -Option '--max-age', '0.5', '--quick').ExitCode | Should -Be 1
        }

        It 'refuses an age that is not one' {
            $folder = New-Copy
            (Invoke-Checker -Folder $folder -Option '--max-age', '-1').ExitCode | Should -Be 2
            (Invoke-Checker -Folder $folder -Option '--max-age', 'soon').ExitCode | Should -Be 2
            (Invoke-Checker -Folder $folder -Option '--max-age', 'nan').ExitCode | Should -Be 2
        }
    }

    Context 'A push that is under way' {
        It 'compares nothing, and says so with a code of its own' {
            $folder = New-Copy -Status ([ordered]@{ state = 'pushing'; finished = $null })
            Remove-Item -LiteralPath (Join-Path -Path $folder -ChildPath 'budget.xlsx')
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 3
            $run.Text | Should -BeLike '*last push      started a moment ago (2027-01-01T18:00:00Z) and has not completed: it is under way, or it was cut short*result         NOT CHECKED: a push is under way, or one was cut short. Try again when a push has completed.'
            $run.Text | Should -Not -BeLike '*missing*'
        }

        It 'counts as a failure once it has been under way for longer than a copy may be old' {
            $folder = New-Copy -Status ([ordered]@{ state = 'pushing'; finished = $null })
            [System.IO.File]::SetLastWriteTimeUtc((Join-Path -Path $folder -ChildPath '.pinned-sync/status'), [System.DateTime]::UtcNow.AddHours(-30))
            (Invoke-Checker -Folder $folder -Option '--max-age', '36').ExitCode | Should -Be 3
            $run = Invoke-Checker -Folder $folder -Option '--max-age', '24'
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*NOT VERIFIED: a push that started more than the 24 hours allowed ago has not completed'
        }

        It 'does not vouch for a copy when a push began while it was reading the files' {
            $folder = New-Copy
            # The checker is run with one change: as it reads the first file, a push
            # begins, which is to say the record of the push is replaced.
            $driver = @'
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("verify", sys.argv[1])
module = importlib.util.module_from_spec(importlib.util.spec_from_loader("verify", loader))
loader.exec_module(module)
read_one = module.sha256_of
def read_one_while_a_push_begins(path, seen):
    with open(sys.argv[2] + "/.pinned-sync/status", "w") as record:
        record.write("state=pushing\nconfiguration=team\nstarted=2027-01-02T09:00:00Z\n")
    return read_one(path, seen)
module.sha256_of = read_one_while_a_push_begins
sys.exit(module.main([sys.argv[2]]))
'@
            $run = Invoke-Lab -FilePath 'python3' -ArgumentList @('-c', $driver, $script:Verifier, $folder)
            $run.ExitCode | Should -Be 3 -Because ($run.Output -join "`n")
            ($run.Output -join "`n") | Should -BeLike '*NOT CHECKED: a push began while the copy was being read. Try again when it has completed.'
            ($run.Output -join "`n") | Should -Not -BeLike '*VERIFIED by*'
        }
    }

    Context 'A folder that cannot be checked' {
        It 'says so for <Case>' -ForEach @(
            @{ Case = 'a folder that does not exist'; Spoil = { param($Folder) Remove-Item -LiteralPath $Folder -Recurse -Force }; Expect = '*There is no folder *' }
            @{ Case = 'a folder no push has completed in'; Spoil = { param($Folder) Remove-Item -LiteralPath (Join-Path -Path $Folder -ChildPath '.pinned-sync/status') }; Expect = '*There is no record of a push (.pinned-sync/status) in *' }
            @{ Case = 'a folder that was never a destination'; Spoil = { param($Folder) Remove-Item -LiteralPath (Join-Path -Path $Folder -ChildPath '.pinned-sync') -Recurse -Force }; Expect = '*There is no record of a push (.pinned-sync/status) in *' }
            @{ Case = 'a record that does not say what state the copy is in'; Spoil = { param($Folder) [System.IO.File]::WriteAllText((Join-Path -Path $Folder -ChildPath '.pinned-sync/status'), "files=3`n") }; Expect = '*does not say that a push completed*' }
            @{ Case = 'a record that is not one'; Spoil = { param($Folder) [System.IO.File]::WriteAllBytes((Join-Path -Path $Folder -ChildPath '.pinned-sync/status'), [byte[]]@(0, 255, 254, 10, 0)) }; Expect = '*does not say that a push completed*' }
            @{ Case = 'a record that is a link'; Spoil = { param($Folder)
                    $status = Join-Path -Path $Folder -ChildPath '.pinned-sync/status'
                    Move-Item -LiteralPath $status -Destination "$status.real"
                    (Invoke-Lab -FilePath 'ln' -ArgumentList @('-s', "$status.real", $status)).ExitCode | Should -Be 0
                }; Expect = '*cannot be read*' }
            @{ Case = 'a complete push without its list'; Spoil = { param($Folder) Remove-Item -LiteralPath (Join-Path -Path $Folder -ChildPath '.pinned-sync/manifest') }; Expect = '*There is no list (.pinned-sync/manifest) in the folder.*' }
        ) {
            $folder = New-Copy
            & $Spoil $folder
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 2 -Because $run.Text
            $run.Text | Should -BeLike $Expect
            $run.Text | Should -BeLike '*CANNOT BE CHECKED*'
            $run.Text | Should -Not -BeLike '*VERIFIED*'
        }

        It 'refuses a list with <Case> in it' -ForEach @(
            @{ Case = 'a path that leads out of the folder'; Line = ('a' * 64) + '  ../outside.txt'; Expect = '*names a path that cannot be in a copy: ../outside.txt*' }
            @{ Case = 'a path from the top of the computer'; Line = ('a' * 64) + '  /etc/hostname'; Expect = '*names a path that cannot be in a copy*' }
            @{ Case = 'a path into the folder the tool keeps'; Line = ('a' * 64) + '  .pinned-sync/status'; Expect = '*names a path that cannot be in a copy*' }
            @{ Case = 'a path with an empty part'; Line = ('a' * 64) + '  General//minutes.docx'; Expect = '*names a path that cannot be in a copy*' }
            @{ Case = 'a line that is not a checksum and a path'; Line = 'budget.xlsx'; Expect = '*Line 1 of the list is not a checksum and a path.*' }
            @{ Case = 'a checksum in capitals'; Line = ('A' * 64) + '  budget.xlsx'; Expect = '*Line 1 of the list is not a checksum and a path.*' }
            @{ Case = 'a line in the other form sha256sum knows'; Line = ('a' * 64) + ' *budget.xlsx'; Expect = '*Line 1 of the list is not a checksum and a path.*' }
        ) {
            $folder = New-Copy
            Set-CopyList -Folder $folder -Line @($Line)
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 2 -Because $run.Text
            $run.Text | Should -BeLike $Expect
        }

        It 'refuses a list that names a path twice, or stops in the middle of a line' {
            $folder = New-Copy
            Set-CopyList -Folder $folder -Line @((('a' * 64) + '  budget.xlsx'), (('b' * 64) + '  budget.xlsx'))
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 2
            $run.Text | Should -BeLike '*names a path twice: budget.xlsx*'

            [System.IO.File]::WriteAllText((Join-Path -Path $folder -ChildPath '.pinned-sync/manifest'), ('a' * 64) + '  budget.xlsx')
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 2
            $run.Text | Should -BeLike '*The list ends in the middle of line 1.*'
        }
    }

    Context 'A list that is not the one the push left' {
        It 'does not verify against a list that was changed afterwards, even if the files match it' {
            $folder = New-Copy
            # Somebody adds a file and a line for it: the folder and the list agree, but
            # the list is not the one the push recorded.
            Set-CopyFile -Folder $folder -RelativePath 'added later.txt' -Content 'added'
            $line = "$(Get-Sha256Text -Bytes $script:Utf8.GetBytes('added'))  added later.txt"
            [System.IO.File]::AppendAllText((Join-Path -Path $folder -ChildPath '.pinned-sync/manifest'), "$line`n")

            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*the list       NOT the one the last push recorded: its checksum differs*missing        0*changed        0*extra          0*NOT VERIFIED: the list is not the one the last push recorded'
        }

        It 'does not verify against a list with another number of files than the push recorded' {
            $folder = New-Copy -Status ([ordered]@{ files = 4 })
            $run = Invoke-Checker -Folder $folder
            $run.ExitCode | Should -Be 1
            $run.Text | Should -BeLike '*the list       3 files; the last push recorded 4*NOT VERIFIED: the list does not have the number of files the last push recorded'
        }
    }

    Context 'What it is' {
        It 'runs on nothing but Python and its standard library' {
            $imports = @(Select-String -LiteralPath $script:Verifier -Pattern '^\s*(import|from)\s+(\S+)' | ForEach-Object { $_.Matches[0].Groups[2].Value } | Sort-Object -Unique)
            $imports | Should -Be @('argparse', 'hashlib', 'io', 'os', 're', 'stat', 'sys', 'time')
        }

        It 'never opens a file for writing, deletes, renames or runs anything' {
            # The two ways it opens a file are os.open with O_RDONLY, and os.fdopen on
            # what that returned; the built-in open, which can write, is not used.
            $source = (Get-Content -LiteralPath $script:Verifier -Raw).Replace('os.open(', '').Replace('os.fdopen(', '')
            foreach ($word in 'os.remove', 'os.unlink', 'os.rename', 'os.replace', 'os.rmdir', 'shutil', 'subprocess', 'os.system', 'O_WRONLY', 'O_RDWR', 'O_CREAT', 'O_TRUNC', 'O_APPEND', 'os.chmod', 'os.utime', 'os.mkdir', 'os.makedirs', 'open(') {
                $source.Contains($word) | Should -BeFalse -Because "the checker only reads, and '$word' would not"
            }
            @(Select-String -LiteralPath $script:Verifier -Pattern 'os\.open\(' | Where-Object { $_.Line -notmatch 'os\.O_RDONLY \| os\.O_NOFOLLOW \| os\.O_NONBLOCK' }).Count | Should -Be 0
        }

        It 'says what it is and how to use it' {
            $run = Invoke-Lab -FilePath 'python3' -ArgumentList @($script:Verifier, '--help')
            $run.ExitCode | Should -Be 0
            ($run.Output -join "`n") | Should -BeLike '*Changes nothing.*--quick*--max-age HOURS*--allow-extra*--quiet*Exit codes: 0 verified; 1 not verified; 2 cannot be checked; 3 a push is under*'
            (Invoke-Lab -FilePath 'python3' -ArgumentList @($script:Verifier, '--version')).Output | Should -Be 'pinned-sync-verify 0.1.0'
            (Invoke-Lab -FilePath 'python3' -ArgumentList @($script:Verifier)).ExitCode | Should -Be 2
        }

        It 'can be run as a program' {
            if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { return }
            Get-LabFileMode -Path $script:Verifier | Should -BeIn @('755', '775')
            (Get-Content -LiteralPath $script:Verifier -TotalCount 1) | Should -Be '#!/usr/bin/env python3'
        }
    }
}
