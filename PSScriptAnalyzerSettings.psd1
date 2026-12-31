@{
    Severity = @('Error', 'Warning')
    Rules    = @{
        # The Windows side must run on the PowerShell that ships with Windows.
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('5.1', '7.0')
        }
    }
}
