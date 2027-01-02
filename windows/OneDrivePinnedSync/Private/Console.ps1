# Talking to the person at the console. Every question goes through Read-ConsoleLine and
# every line of text through Write-UserLine, so a whole conversation can be scripted in tests.

function Read-ConsoleLine {
    # Waits for one line of typing. Returns $null when there is no more input.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string] $Prompt = ''
    )

    try {
        if ($Prompt) { return (Read-Host -Prompt $Prompt) }
        return (Read-Host)
    }
    catch {
        return $null
    }
}

function Read-ConsoleSecret {
    # Waits for something typed that is not to be shown, a password, and returns it as
    # text. Returns $null when there is no more input.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)] [string] $Prompt
    )

    try {
        $typed = Read-Host -Prompt $Prompt -AsSecureString
        if ($null -eq $typed) { return $null }
        return (New-Object -TypeName System.Net.NetworkCredential -ArgumentList '', $typed).Password
    }
    catch {
        return $null
    }
}

function Write-UserLine {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'An interactive tool talks to the person at the console; this text is not data.')]
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)] [AllowEmptyString()] [string] $Text = ''
    )

    Write-Host $Text
    # A scheduled run has no window: what it says is kept in a log (see Start-UserLineLog).
    if ($script:UserLineLog -ne '') {
        try {
            $line = (Get-UtcStamp) + '  ' + $Text + "`r`n"
            [System.IO.File]::AppendAllText($script:UserLineLog, $line, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))
        }
        catch {
            Write-Verbose "The log could not be written: $($_.Exception.Message)"
        }
    }
}

function New-CancelException {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory object; changes nothing.')]
    [CmdletBinding()]
    [OutputType([System.OperationCanceledException])]
    param(
        [string] $Reason = 'Stopped at your request.'
    )

    return (New-Object -TypeName System.OperationCanceledException -ArgumentList $Reason)
}

function Read-UserText {
    # Asks for a line of text. Validate returns '' when the answer is fine, or a sentence
    # saying what is wrong with it.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Prompt,
        [string] $Default = '',
        [scriptblock] $Validate
    )

    $label = $Prompt
    if ($Default -ne '') { $label = "$Prompt [$Default]" }

    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        $answer = Read-ConsoleLine -Prompt $label
        if ($null -eq $answer) { throw (New-CancelException -Reason 'There was no more input.') }

        $answer = $answer.Trim()
        if ($answer -eq '') { $answer = $Default }
        if ($answer -eq '') {
            Write-UserLine '  Please type a value.'
            continue
        }

        # A check that says nothing has no complaint, the same as one that returns ''.
        $problem = ''
        if ($Validate) { $problem = "$(& $Validate $answer)" }
        if ($problem -eq '') { return $answer }
        Write-UserLine "  $problem"
    }
    throw (New-CancelException -Reason 'Too many answers could not be used.')
}

function Read-UserConfirm {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true, Position = 0)] [string] $Prompt,
        [bool] $Default = $false
    )

    $hint = '[y/N]'
    if ($Default) { $hint = '[Y/n]' }

    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        $answer = Read-ConsoleLine -Prompt "$Prompt $hint"
        if ($null -eq $answer) { throw (New-CancelException -Reason 'There was no more input.') }

        $answer = $answer.Trim()
        if ($answer -eq '') { return $Default }
        if ($answer -match '^(y|yes)$') { return $true }
        if ($answer -match '^(n|no)$') { return $false }
        Write-UserLine '  Please answer y or n.'
    }
    throw (New-CancelException -Reason 'Too many answers could not be used.')
}

function Read-UserChoice {
    # Shows a numbered list and returns the position (counting from 0) of the chosen item.
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)] [string[]] $Option,
        [string] $Prompt = 'Choose',
        [int] $Default = -1
    )

    for ($index = 0; $index -lt $Option.Count; $index++) {
        Write-UserLine ('  {0}) {1}' -f ($index + 1), $Option[$index])
    }
    Write-UserLine '  q) Cancel'

    $label = "$Prompt [1-$($Option.Count)]"
    if ($Default -ge 0) { $label = "$Prompt [1-$($Option.Count), Enter for $($Default + 1)]" }

    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        $answer = Read-ConsoleLine -Prompt $label
        if ($null -eq $answer) { throw (New-CancelException -Reason 'There was no more input.') }

        $answer = $answer.Trim()
        if ($answer -eq 'q') { throw (New-CancelException) }
        if ($answer -eq '' -and $Default -ge 0) { return $Default }

        $number = 0
        if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le $Option.Count) {
            return ($number - 1)
        }
        Write-UserLine "  Please type a number from 1 to $($Option.Count), or q."
    }
    throw (New-CancelException -Reason 'Too many answers could not be used.')
}
