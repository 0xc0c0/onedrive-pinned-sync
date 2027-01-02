@{
    RootModule        = 'OneDrivePinnedSync.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '6f0a5c1e-7d1b-4c0e-9a55-3b0d8f1f2a47'
    Author            = 'onedrive-pinned-sync contributors'
    Copyright         = '(c) onedrive-pinned-sync contributors. MIT License.'
    Description       = 'Sets up and checks the push of a OneDrive-synced folder to a Linux host with rsync, which only runs when every file is kept on this device.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Add-PinnedSyncConfiguration'
        'Edit-PinnedSyncConfiguration'
        'Format-PinnedSyncReport'
        'Get-CloudFileState'
        'Get-OneDriveSyncedLibrary'
        'Get-PinnedSyncConfiguration'
        'Get-PinnedSyncPrerequisite'
        'Get-PinnedSyncSchedule'
        'Initialize-PinnedSyncSsh'
        'Initialize-PinnedSyncVpn'
        'Invoke-PinnedSyncCommand'
        'Invoke-PinnedSyncPush'
        'Remove-PinnedSyncConfiguration'
        'Repair-PinnedSyncPrerequisite'
        'Set-PinnedSyncSchedule'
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
