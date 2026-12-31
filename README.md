# onedrive-pinned-sync

Push a OneDrive-synced folder, such as a SharePoint document library, from a Windows
computer to a Linux host with rsync, and refuse to run unless every file in it is set to
**Always keep on this device** and has finished downloading.

> **Status: early development.** Setup works today: choosing what to copy and where to,
> SSH inside WSL, and a check that says whether everything is ready. The push itself, the
> Linux status command and scheduling are not written yet. See [Roadmap](#roadmap).

## Why

Some Linux hosts need a local copy of a SharePoint or OneDrive library, and signing a
third-party tool in to Microsoft 365 is not always possible or wanted. The OneDrive client
on Windows already keeps a synced copy, so this tool copies from that. It never signs in
to Microsoft 365 and never talks to SharePoint.

The catch is Files On-Demand. A synced folder can hold placeholders ("thin" or
online-only files) instead of real content. Copying from such a folder can fail part-way,
trigger a large download, or, with a mirroring copy, delete files at the destination that
merely were not downloaded yet. So the tool checks first and stops if anything is thin.

## How the pieces fit

```
Windows                         WSL (a Linux distribution)        Linux host
OneDrive-synced folder   --->   rsync over SSH, with a key  --->  one folder that the
checked: all files kept         made for this purpose             key may write into,
on this device                                                    and nothing else
```

rsync and SSH run inside WSL, which sees the Windows folder under `/mnt/c/...`. Each thing
you copy is a *configuration*: a source folder, a Linux host and a destination folder
there. You can have several.

## Requirements

- Windows 10 version 2004 or later, or Windows 11, with the OneDrive client syncing the
  folder.
- Windows PowerShell 5.1, which is included with Windows. PowerShell 7 works too.
- WSL with a Linux distribution that has `rsync` and the OpenSSH client. If WSL is
  missing, the tool tells you the command that installs it.
- A Linux host you can reach over SSH, with `rsync` installed. Its `rrsync` helper, which
  comes with rsync, is what limits the key to one folder; it needs Python 3.

## Quick start

1. Get the `windows` folder onto the Windows computer: clone this repository, or download
   and extract it.
2. Open a terminal in that folder and add a configuration:

   ```
   .\pinned-sync.cmd add
   ```

   It asks, in this order:

   - **What to copy.** It lists the folders OneDrive syncs on this computer. Choose one,
     then either all of it or one folder inside it, which you pick by walking the tree.
     It then checks that the files in it are kept on this device.
   - **A short name** for the configuration, used in commands.
   - **Where the copy goes:** the Linux host, the SSH port, your account there, and the
     destination folder. A folder given without a leading `/` is inside your home folder
     on the host.

   Nothing is saved until you confirm.
3. It then offers to set up SSH, in four steps:

   1. It picks the Linux distribution in WSL, asking only if you have several, and checks
      that rsync and the SSH tools are there.
   2. It makes an SSH key for this configuration inside that distribution.
   3. It shows the fingerprint of the Linux host's key, with the command that prints the
      same fingerprint on the host, and asks whether they match. If your WSL account has
      connected to the host before and already trusts that key, it does not ask.
   4. It shows a few commands to run **once on the Linux host**, signed in as your
      account there, and offers to put them on the clipboard. They create the destination
      folder and let the new key write into it, and nothing else. They stop without
      changing anything if that folder already has files in it. Paste them into a
      terminal on the host, come back, and press Enter: the tool tests the sign-in.
4. See whether everything is ready:

   ```
   .\pinned-sync.cmd check
   ```

Every step can be repeated. `pinned-sync ssh <name>` picks up wherever setup stopped, and
is also how you repair a setup after a host was reinstalled.

## Commands

| Command                     | What it does                                                              |
|-----------------------------|---------------------------------------------------------------------------|
| `pinned-sync add`           | Add a configuration, then set up SSH for it                               |
| `pinned-sync list`          | Show the configurations                                                   |
| `pinned-sync edit [name]`   | Change a configuration: folder, host, port, account, destination, names to skip |
| `pinned-sync ssh [name]`    | Set up, repair or test SSH inside WSL for a configuration                 |
| `pinned-sync check [name]`  | Report whether this computer and the configurations are ready             |
| `pinned-sync remove [name]` | Remove a configuration and, if you agree, its key                         |
| `pinned-sync help`          | Show the commands                                                         |

Where a name is left out and there are several configurations, the command asks which
one. `check` without a name covers all of them.

Settings are changed with these commands. The settings file is written by the tool and is
not meant to be edited by hand.

`check` changes nothing: not on this computer, not inside WSL, not on the Linux host. It
tests the sign-in with an rsync dry run. It reports each item as
`OK`, `WARNING`, `ACTION` (something you can fix, with the fix), `BLOCKED` (this
computer's policy or version prevents it) or `SKIPPED` (waiting on an earlier item). Its
exit code is 0 when ready, 1 when action is needed and 2 when blocked. The other commands
exit with 0 when they did what was asked and 1 when they did not.

## What the pinned-files check looks at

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
and will be skipped by the push. `pinned-sync edit` changes that list.

If files fail the check: in File Explorer, right-click the folder, choose **Always keep
on this device**, and wait for OneDrive to finish downloading.

## What setup changes, and where things are kept

| Where                 | What                                                                          |
|-----------------------|-------------------------------------------------------------------------------|
| Windows               | `%APPDATA%\onedrive-pinned-sync\config.json`: the configurations. No secrets. |
| The WSL distribution  | `~/.config/onedrive-pinned-sync/<name>/`: the configuration's SSH key, the identity of its Linux host that you accepted, and a one-line file used to test the sign-in |
| The Linux host        | Only what you paste there: the destination folder, a small marker file in it (`.pinned-sync/target`), and one line in `~/.ssh/authorized_keys` |

About the key:

- **It has no passphrase**, because the push has to run unattended. In exchange, the line
  that lets it in on the Linux host limits it: `command="rrsync -wo <folder>",restrict`.
  With that, the key can write into the one folder. It cannot open a shell, run a
  command, read the copy back, write anywhere else, or forward anything. The tool tests
  this each time it tests the sign-in, and reports a key that is let in without the
  limit.
- **It is used for nothing else, and nothing else is used.** Your own `~/.ssh/config`,
  keys and SSH agent inside WSL play no part, and are not changed. Your
  `~/.ssh/known_hosts` there is only read, to recognise a host you already trust.
- **The tool never edits `authorized_keys` itself.** It has no access to the Linux host
  until you give the key some, so you run that step, and you can read the commands first.
  Running them twice does no harm; they replace the earlier line for the same key.
- **The commands treat `authorized_keys` with care**, because that file decides who can
  sign in to your account. They check everything before they change anything. They build
  the new list beside the old one, and put it in place only if it holds every line the
  old one held, plus the one for this key. If writing it fails, they put the old content
  back and tell you where a copy of it is.

`pinned-sync remove` deletes the configuration and, if you agree, its key. It leaves the
copy on the Linux host alone, and tells you which line of `authorized_keys` there is no
longer needed.

The destination folder will be a mirror of the source: once the push exists, anything in
it that is not in the source is deleted. Use a folder that is used for nothing else. The
tool refuses two configurations that share a destination folder, or put one inside
another, on the same host. The commands for the Linux host refuse a folder that already
has files in it, a folder that was prepared for another configuration, and your home
folder or a settings folder in it such as `~/.ssh`.

## Sharing a report

The report names folders and hosts on your computer. Before pasting one into an issue,
run it with `-Redact`, which replaces those values, and read the result before you post
it:

```
.\pinned-sync.cmd check -Redact
```

## If something does not work

- **"The host is there, but it closed the connection."** SSH servers turn a computer away
  for a short while after several sign-ins in a row were refused. Wait a minute, then run
  the command again.
- **The Linux host does not answer from WSL, though it does from Windows.** A VPN on
  Windows is not always visible to WSL. The same goes for a host name that only the VPN
  knows.
- **"... already has files in it"** when you run the commands on the Linux host. The
  first push would delete those files, so the commands stop. Choose a new folder with
  `pinned-sync edit <name>`, or move the files out of that one, then run
  `pinned-sync ssh <name>` for the commands again.
- **"rrsync was not found"** when you run the commands on the Linux host. Install the
  `rsync` package there. Some systems package `rrsync` separately, and some older ones
  keep it outside the search path (for example in `/usr/share/doc/rsync/scripts`), where
  it has to be copied into `/usr/local/bin` and made executable first.
- **rsync or the SSH tools are missing inside WSL.** On Debian and Ubuntu:
  `sudo apt-get update && sudo apt-get install -y rsync openssh-client`.
- **Windows refuses to run the script.** Start it through `pinned-sync.cmd`, which allows
  it for that one run. If Group Policy forbids unsigned scripts, `check` reports that as
  `BLOCKED`.

## Using the PowerShell module directly

The commands are also functions of a PowerShell module, for use in your own scripts:

```powershell
Import-Module .\windows\OneDrivePinnedSync
Test-OneDrivePinned -Path 'C:\Users\you\Contoso\Team Site - Documents'
Get-PinnedSyncConfiguration
Get-PinnedSyncPrerequisite | Format-PinnedSyncReport
```

## What this tool does not do

- It does not sign in to Microsoft 365 or call any Microsoft API.
- It does not write into the synced folder, so it cannot change anything in SharePoint.
- It cannot tell whether OneDrive itself is behind. If OneDrive is paused or signed out,
  the Windows copy goes stale and so does anything copied from it. The OneDrive icon in
  the notification area shows that.
- It does not install WSL or packages for you yet; it tells you the commands.

## Roadmap

- [x] Pinned-files check
- [x] Read-only check of this computer and of each configuration
- [x] Setup from the command line: configurations, and SSH inside WSL with a key that can
      only write into one folder
- [ ] One-way push with rsync, with the pinned-files check before and after each run
- [ ] On the Linux host: a status command with the time of the last good push, and a timer
      that flags a stale copy
- [ ] Installing what is missing (WSL, rsync) and a scheduled task on Windows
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
