Set-StrictMode -Version Latest

# Windows file-attribute bits that describe how a cloud-synced file is stored.
# Names follow the Windows SDK (FILE_ATTRIBUTE_*).
$script:CloudAttribute = @{
    Directory          = 0x00000010
    ReparsePoint       = 0x00000400
    Offline            = 0x00001000
    RecallOnOpen       = 0x00040000
    Pinned             = 0x00080000
    Unpinned           = 0x00100000
    RecallOnDataAccess = 0x00400000
}

# Every prerequisite check, in the order it is reported.
$script:PrereqCatalog = [ordered]@{
    'os'               = 'Windows version'
    'powershell'       = 'PowerShell'
    'script-policy'    = 'Script execution policy'
    'onedrive-client'  = 'OneDrive client'
    'synced-locations' = 'OneDrive synced locations'
    'config'           = 'Config file'
    'source-folder'    = 'Source folder'
    'pinned-files'     = 'Files kept on this device'
    'wsl'              = 'WSL and a Linux distribution'
    'wsl-tools'        = 'rsync and SSH inside WSL'
    'wsl-source'       = 'Source folder visible from WSL'
    'remote-host'      = 'Linux host reachable'
}

# Names that OneDrive itself does not sync. They are skipped by the check and by the push.
$script:DefaultExclude = @('~$*', '*.tmp', 'desktop.ini', 'Thumbs.db')

$privateFiles = @(Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Private') -Filter '*.ps1' | Sort-Object -Property Name)
$publicFiles = @(Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Public') -Filter '*.ps1' | Sort-Object -Property Name)

foreach ($file in @($privateFiles) + @($publicFiles)) {
    . $file.FullName
}

Export-ModuleMember -Function @($publicFiles | ForEach-Object { $_.BaseName })
