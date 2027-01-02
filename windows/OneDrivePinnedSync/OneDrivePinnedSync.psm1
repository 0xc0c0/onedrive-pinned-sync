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

# The layout of the settings file. It goes up when the layout changes.
$script:ConfigVersion = 1

# Every check, in the order it is reported. The first group is about this computer and is
# reported once; the second group is reported for each configuration.
$script:PrereqCatalog = [ordered]@{
    'os'               = 'Windows version'
    'powershell'       = 'PowerShell'
    'script-policy'    = 'Script execution policy'
    'onedrive-client'  = 'OneDrive client'
    'synced-locations' = 'OneDrive synced locations'
    'wsl'              = 'WSL and a Linux distribution'
    'wsl-tools'        = 'rsync and SSH inside WSL'
    'config'           = 'Configurations'
    'schedule'         = 'Pushing on a schedule'
    'source-folder'    = 'Source folder'
    'pinned-files'     = 'Files kept on this device'
    'wsl-source'       = 'Source folder visible from WSL'
    'vpn-tunnel'       = 'VPN tunnel inside WSL'
    'remote-host'      = 'Linux host reachable'
    'ssh-setup'        = 'SSH key and host identity inside WSL'
    'ssh-login'        = 'Sign-in to the Linux host'
}
$script:SystemCheck = @('os', 'powershell', 'script-policy', 'onedrive-client', 'synced-locations', 'wsl', 'wsl-tools', 'config', 'schedule')
# (A configuration that uses the VPN add-on has one more, vpn-tunnel, before remote-host.)
$script:ConfigurationCheck = @('source-folder', 'pinned-files', 'wsl-source', 'remote-host', 'ssh-setup', 'ssh-login')

# What the push needs inside the Linux distribution.
$script:WslTool = @('rsync', 'ssh', 'ssh-keygen', 'ssh-keyscan')

# The package that holds each tool, in Debian, Ubuntu and their relatives.
$script:WslPackage = @{
    'rsync'       = 'rsync'
    'ssh'         = 'openssh-client'
    'ssh-keygen'  = 'openssh-client'
    'ssh-keyscan' = 'openssh-client'
    'openvpn'     = 'openvpn'
}

# Set while packages are being installed, for the lines that say it is still at it.
$script:RepairClock = $null

# Set during a scheduled run: the file that every line for the person is also written to.
$script:UserLineLog = ''

# Distributions that other products register for their own use. They are not offered.
$script:InternalDistributionPattern = '^(docker-desktop(-data)?|rancher-desktop(-data)?|podman-.*)$'

# The script that does the work inside the Linux distribution (see Private/WslHelper.ps1).
$script:ModuleRoot = $PSScriptRoot
$script:WslHelperText = ''

# The script the setup commands put on the Linux host, and the number of the form of that
# setup. The number goes up when the commands change in a way that matters to a setup
# made earlier; the check then says that the commands should be run there again.
#   1  the key runs rrsync directly
#   2  the key runs the script, which ends a session that a cut-off push left behind
$script:ReceiveScriptText = ''
$script:HostSetupVersion = 2

# When the Linux host says that another session has the destination folder, a push waits
# for it: this often, this many seconds apart.
$script:BusyRetryCount = 15
$script:BusyRetrySeconds = 20

# How many times the copying is tried when the connection does not hold, and the pause
# between two tries.
$script:SendAttempts = 3
$script:SendRetrySeconds = 20

# Names that OneDrive itself does not sync. They are skipped by the check and by the push.
$script:DefaultExclude = @('~$*', '*.tmp', 'desktop.ini', 'Thumbs.db')

# The folder this tool keeps for itself at the top of a copy on the Linux host: the marker
# file that says which configuration the copy belongs to, the list of what the copy holds,
# and the record of the last push.
$script:RemoteStateFolder = '.pinned-sync'

# This tool's version, as written into the record of a push.
$script:ToolVersion = '0.1.0'

# While a push reads or copies many files, it says how far it has got this often.
$script:ProgressEverySeconds = 20

# Set while a step of a push is running, for the lines that say how far it has got.
$script:PushProgress = $null

$privateFiles = @(Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Private') -Filter '*.ps1' | Sort-Object -Property Name)
$publicFiles = @(Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Public') -Filter '*.ps1' | Sort-Object -Property Name)

foreach ($file in @($privateFiles) + @($publicFiles)) {
    . $file.FullName
}

# What the module offers to the outside is decided by FunctionsToExport in the manifest
# (OneDrivePinnedSync.psd1): one entry for each file in Public. There is deliberately no
# call here that exports by name as well: PSScriptAnalyzer 1.25 fails now and then on a
# module file that has one (several of its rules look that command up at the same time),
# and a lint that fails at random is worse than none. tests/Module.Tests.ps1 checks that
# the manifest and the Public folder agree.
