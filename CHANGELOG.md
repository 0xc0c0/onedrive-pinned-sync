# Changelog

## Unreleased

Nothing has been released yet. So far:

### Added

- `pinned-sync`, a command that sets everything up by asking, with no file to edit:
  - `add` asks what to copy, choosing from the folders OneDrive syncs (all of one, or a
    folder inside it), and where the copy goes on a Linux host;
  - `ssh` sets up SSH inside WSL for a configuration: a key of its own with no
    passphrase, the Linux host's identity confirmed by fingerprint, and the commands to
    run once on the Linux host, which limit the key to writing into one folder and stop
    if that folder already has files in it;
  - `list`, `edit` and `remove` manage the configurations, of which there can be several;
  - `check` reports, without changing anything, whether this computer and each
    configuration are ready. It can redact its report for sharing.
- `Test-OneDrivePinned`: checks that every file under a OneDrive-synced folder is set to
  "Always keep on this device" and fully downloaded, without opening any file.
- `Get-CloudFileState`: translates a Windows attribute value into a OneDrive state.
- `Get-OneDriveSyncedLibrary`: lists the folders the OneDrive client syncs.
- `build/check-hygiene.sh` with git hooks and CI, to keep private details out of the
  repository.
- Tests that run the whole setup against a real SSH server on Linux, and tests of the
  calls into WSL on Windows.
