# What to tell a person about a folder that did not pass the check (Test-OneDrivePinned).
# The push, the check of a configuration and the setup say the same, in their own layout.

function Get-PinnedCheckAdvice {
    # For a folder that did not pass:
    #   NotKept  whether files in it are not kept on this device
    #   Problem  why it is not pushed, in one sentence
    #   Fix      what the person can do about it; empty where the reasons of the check and
    #            what is said beside each item are all there is to say
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)] $Gate
    )

    $notKept = [int](Get-PropertyValue $Gate 'OnlineOnly' 0) + [int](Get-PropertyValue $Gate 'PinnedPending' 0) + [int](Get-PropertyValue $Gate 'NotPinned' 0)
    $unreadable = [int](Get-PropertyValue $Gate 'Unreadable' 0)

    $problem = 'The source folder has no files in it.'
    $fix = ''
    if ($notKept -gt 0) {
        $problem = 'Not every file in the source is kept on this device.'
        $fix = 'In File Explorer, right-click the folder, choose "Always keep on this device", and wait for OneDrive to finish downloading.'
    }
    elseif ($unreadable -gt 0) {
        $problem = 'Not every folder in the source could be read.'
    }

    return [pscustomobject]@{
        NotKept = ($notKept -gt 0)
        Problem = $problem
        Fix     = $fix
    }
}

function Format-PinnedCheckOffender {
    # One text for each item that did not pass: where it is, what is wrong with it and,
    # for a folder that could not be read, what the system said.
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()] [AllowEmptyCollection()] [object[]] $Offender
    )

    foreach ($item in @($Offender | Where-Object { $null -ne $_ })) {
        $where = [string](Get-PropertyValue $item 'RelativePath' '')
        if ($where -eq '') { $where = '(the folder itself)' }
        $what = [string](Get-PropertyValue $item 'State' '')
        $detail = [string](Get-PropertyValue $item 'Detail' '')
        if ($detail -ne '') { $what = "${what}: $detail" }
        "$where  ($what)"
    }
}
