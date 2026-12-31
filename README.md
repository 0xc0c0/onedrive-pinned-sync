# onedrive-pinned-sync

Push a OneDrive-synced folder, such as a SharePoint document library, from a Windows
computer to a Linux host with rsync, and refuse to run unless every file in it is set to
**Always keep on this device** and has finished downloading.

> **Status: early development.** The pinned-files check and the read-only prerequisite
> check work today. The rsync push, the Linux receiving side and scheduling are not
> written yet. See [Roadmap](#roadmap).

## Why

Some Linux hosts need a local copy of a SharePoint or OneDrive library, and signing a
third-party tool in to Microsoft 365 is not always possible or wanted. The OneDrive client
on Windows already keeps a synced copy, so this tool copies from that. It never signs in
to Microsoft 365 and never talks to SharePoint.

The catch is Files On-Demand. A synced folder can hold placeholders ("thin" or
online-only files) instead of real content. Copying from such a folder can fail part-way,
trigger a large download, or, with a mirroring copy, delete files at the destination that
merely were not downloaded yet. So the tool checks first and stops if anything is thin.

## What the check looks at

OneDrive records how each file is stored in its Windows attributes. The check reads those
attributes from directory listings. It never opens a file, so it never causes a download
and never changes anything.

| State           | In File Explorer                               | Verdict |
|-----------------|------------------------------------------------|---------|
| `Pinned`        | Solid green circle: always keep on this device | Pass    |
| `PinnedPending` | Set to always keep, still downloading          | Fail    |
| `NotPinned`     | Green outline: on this device, may be removed  | Fail    |
| `OnlineOnly`    | Cloud: placeholder only                        | Fail    |

The check also fails when a folder cannot be read or when the source folder has no files,
because a copy made from either would be missing files. Names that OneDrive itself does
not sync (`~$*`, `*.tmp`, `desktop.ini`, `Thumbs.db` by default) are skipped by the check
and will be skipped by the push.

## Requirements

- Windows 10 version 2004 or later, or Windows 11, with the OneDrive client syncing the
  folder.
- Windows PowerShell 5.1 (included with Windows) or PowerShell 7.
- For the push, when it arrives: WSL with rsync and an SSH client, and a Linux host you
  can reach over SSH.

## Quick start: check this computer

1. Get the `windows` folder onto the Windows computer (clone the repository, or download
   and extract it).
2. Copy `windows\config.example.json` to `%APPDATA%\onedrive-pinned-sync\config.json`
   and fill it in. You can skip this at first; the report then tells you which folders
   OneDrive syncs, which helps you fill it in.
3. Run the check:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\bootstrap.ps1
   ```

The check is read-only. It reports each requirement as `OK`, `WARNING`, `ACTION`
(something you can fix, with the fix), `BLOCKED` (this computer's policy or version
prevents it) or `SKIPPED` (waiting on an earlier item). The exit code is 0 when ready,
1 when action is needed and 2 when blocked.

To check a single folder without a config file:

```powershell
Import-Module .\windows\OneDrivePinnedSync
Test-OneDrivePinned -Path 'C:\Users\you\Contoso\Team Site - Documents'
```

If files fail the check: in File Explorer, right-click the folder, choose **Always keep
on this device**, and wait for OneDrive to finish downloading.

## Configuration

Settings live in one JSON file outside the repository, by default
`%APPDATA%\onedrive-pinned-sync\config.json`:

| Setting            | Meaning                                                             |
|--------------------|---------------------------------------------------------------------|
| `source`           | Full path of the OneDrive-synced folder to push                     |
| `remote.host`      | Host name or address of the Linux host                              |
| `remote.port`      | SSH port; 22 if left out                                            |
| `remote.user`      | Account on the Linux host                                           |
| `wsl.distribution` | WSL distribution to use; empty for the default                      |
| `exclude`          | Names to skip; `*` and `?` are the only wildcards, case matters     |

## Sharing a report

The report names folders and hosts on your computer. Before pasting one into an issue,
run it with `-Redact`, which replaces those values, and read the result before you post
it:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\bootstrap.ps1 -Redact
```

## What this tool does not do

- It does not sign in to Microsoft 365 or call any Microsoft API.
- It does not write into the synced folder, so it cannot change anything in SharePoint.
- It cannot tell whether OneDrive itself is behind. If OneDrive is paused or signed out,
  the Windows copy goes stale and so does anything copied from it. The OneDrive icon in
  the notification area shows that.

## Roadmap

- [x] Pinned-files check
- [x] Read-only prerequisite check for Windows
- [ ] Linux receiving side: an SSH key that can only write into one folder, a status
      command with the time of the last good push, and a timer that flags a stale copy
- [ ] Setup mode for the Windows bootstrapper: WSL, rsync, the key and a scheduled task
- [ ] One-way push with rsync, with the check before and after each run
- [ ] A guarded two-way mode, designed on paper first

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md). In short:

```powershell
./build/Invoke-Lint.ps1     # PSScriptAnalyzer
./build/Invoke-Tests.ps1    # Pester 5
```

```sh
sh tests/check-hygiene.test.sh
```

## License

[MIT](LICENSE)
