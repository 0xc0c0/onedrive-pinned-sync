@{
    RootModule        = 'OneDrivePinnedSync.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '6f0a5c1e-7d1b-4c0e-9a55-3b0d8f1f2a47'
    Author            = 'onedrive-pinned-sync contributors'
    Copyright         = '(c) onedrive-pinned-sync contributors. MIT License.'
    Description       = 'Checks that a OneDrive-synced folder is fully kept on this device before it is pushed to a Linux host with rsync.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Format-PinnedSyncReport'
        'Get-CloudFileState'
        'Get-OneDriveSyncedLibrary'
        'Get-PinnedSyncPrerequisite'
        'Read-PinnedSyncConfig'
        'Test-OneDrivePinned'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('OneDrive', 'SharePoint', 'rsync', 'WSL', 'FilesOnDemand')
            LicenseUri = 'https://opensource.org/license/mit'
        }
    }
}
