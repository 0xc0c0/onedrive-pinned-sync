# Changelog

## Unreleased

### Added

- `Test-OneDrivePinned`: checks that every file under a OneDrive-synced folder is set to
  "Always keep on this device" and fully downloaded, without opening any file.
- `Get-CloudFileState`: translates a Windows attribute value into a OneDrive state.
- `Get-OneDriveSyncedLibrary`: lists the folders the OneDrive client syncs.
- `windows/bootstrap.ps1`: a read-only prerequisite check for Windows, PowerShell, script
  policy, OneDrive, the config file, the pinned-files check, WSL and its tools, and the
  Linux host. It can redact its report for sharing.
- `build/check-hygiene.sh` with git hooks and CI, to keep private details out of the
  repository.
