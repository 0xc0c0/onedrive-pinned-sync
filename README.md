# onedrive-pinned-sync

Push a OneDrive-synced folder, such as a SharePoint document library, from a Windows
computer to a Linux host with rsync, and refuse to run unless every file in it is set to
**Always keep on this device** and has finished downloading.

> **Status: early development.** What works today: setup (what to copy and where to, SSH
> inside WSL), a check that says whether everything is ready, the push, and a program for
> the Linux host that checks the copy. Scheduling is not written yet. The push has had
> little use on real libraries so far: start with `-Preview`. See [Roadmap](#roadmap).

## Why

Some Linux hosts need a local copy of a SharePoint or OneDrive library, and signing a
third-party tool in to Microsoft 365 is not always possible or wanted. The OneDrive client
on Windows already keeps a synced copy, so this tool copies from that. It never signs in
to Microsoft 365 and never talks to SharePoint.

The catch is Files On-Demand. A synced folder can hold placeholders ("thin" or
online-only files) instead of real content. Copying from such a folder can fail part-way,
trigger a large download, or, with a mirroring copy, delete files at the destination that
merely were not downloaded yet. So the tool checks first and stops if anything is thin.

It also does not take the file system's word for what arrived. Before copying, it reads
every file on Windows and makes a list of them with a checksum of each. The list travels
with the copy, and on the Linux host the copy can be checked against it at any time: every
file that should be there, with exactly that content, and nothing else.

## How the pieces fit

```
Windows                         WSL (a Linux distribution)        Linux host
OneDrive-synced folder   --->   rsync over SSH, with a key  --->  one folder that the
1. checked: all files kept      made for this purpose             key may write into,
   on this device                                                 and nothing else
2. every file read, and
   listed with its SHA-256      the list goes with the files ---> pinned-sync-verify
                                                                  checks the copy
                                                                  against the list
```

rsync and SSH run inside WSL, which sees the Windows folder under `/mnt/c/...`. Each thing
you copy is a *configuration*: a source folder, a Linux host and a destination folder
there. You can have several.

## Requirements

- Windows 10 version 2004 or later, or Windows 11, with the OneDrive client syncing the
  folder.
- Windows PowerShell 5.1, which is included with Windows. PowerShell 7 works too.
- WSL with a Linux distribution that has `rsync` and the OpenSSH client. Where something
  is missing, `pinned-sync fix` offers to install it.
- A Linux host you can reach over SSH, with `rsync` installed. Its `rrsync` helper, which
  comes with rsync, is what limits the key to one folder; it needs Python 3. So does
  `pinned-sync-verify`, the program that checks the copy there.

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

   Where the check finds something this tool can put right itself, such as rsync missing
   inside WSL, it says so, and `.\pinned-sync.cmd fix` does it after asking you.
5. Push. The first line says what a push would do and changes nothing; the second does it:

   ```
   .\pinned-sync.cmd push team -Preview
   .\pinned-sync.cmd push team
   ```
6. On the Linux host, [install `pinned-sync-verify`](#checking-the-copy-on-the-linux-host)
   and check the copy with it:

   ```
   pinned-sync-verify ~/pinned-sync/team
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
| `pinned-sync vpn [name]`    | Set up or test a VPN tunnel inside WSL that a push starts when it needs it |
| `pinned-sync check [name]`  | Report whether this computer and the configurations are ready             |
| `pinned-sync fix [name]`    | Offer to put right what the check found and this tool can do itself       |
| `pinned-sync push [name]`   | Copy the source folder to the Linux host, and check the result            |
| `pinned-sync schedule`      | Have Windows push every configuration on a schedule, or stop that         |
| `pinned-sync remove [name]` | Remove a configuration and, if you agree, its key                         |
| `pinned-sync help`          | Show the commands                                                         |

Where a name is left out and there are several configurations, the command asks which
one. `check`, `fix` and `push` without a name cover all of them. `check` and `push` ask
nothing.

Settings are changed with these commands. The settings file is written by the tool and is
not meant to be edited by hand.

`check` changes nothing: not on this computer, not inside WSL, not on the Linux host. It
tests the sign-in with an rsync dry run. It reports each item as
`OK`, `WARNING`, `ACTION` (something you can fix, with the fix), `BLOCKED` (this
computer's policy or version prevents it) or `SKIPPED` (waiting on an earlier item). Its
exit code is 0 when ready, 1 when action is needed and 2 when blocked. The other commands
exit with 0 when they did what was asked and 1 when they did not.

`fix` runs the same check, lists what it could do about the results, and asks once before
it does any of it. Then it checks again and shows the report, and exits with that
check's code. What it can do:

- install what is missing inside a Linux distribution: `rsync` and the OpenSSH client.
  It runs `apt-get` as root inside the distribution, which from Windows needs no
  password. So this works in Debian, Ubuntu and their relatives; for another
  distribution the report names the packages and you install them with its own package
  manager. `pinned-sync ssh` makes the same offer when it finds them missing;
- install WSL with Ubuntu, where WSL has no Linux distribution yet. It runs
  `wsl --install -d Ubuntu` in the same window. Windows asks for an administrator's
  consent and may need a restart, and Ubuntu asks you to make up a Linux user name and
  password;
- stop a Linux distribution that does not answer (`wsl --terminate`), so that it starts
  afresh.

Everything else stays with you, each with its fix in the report: the commands for the
Linux host, and files that OneDrive has not downloaded.

## What a push does

`pinned-sync push <name>` makes the destination folder hold the files of the source
folder. It works in a fixed order and stops at the first thing that is not right:

1. **The check.** Every file in the source must be kept on this device
   ([below](#what-the-pinned-files-check-looks-at)). If one is not, nothing is copied and
   the Linux host is not even contacted.
2. **The list.** It reads every file once, on Windows, and records its path, size, time
   of last change and SHA-256. This list is what the copy must hold. A file that cannot
   be read, or that changes while it is read, stops the push.
3. **What changes.** It compares the list with its own record of what it put in the copy
   before. Files that are in the record and no longer in the source are to be deleted
   from the copy.
4. **The destination.** It asks the Linux host whether the destination is the folder that
   was prepared for this configuration. If not, it stops. If another session has the
   folder there, it waits for it, for up to five minutes.
5. **The copying.** From here on the copy changes, and it is marked as being changed
   until the push completes. Files to be deleted are deleted; then rsync copies exactly
   the files in the list. A file is complete at the destination or not there at all,
   with one exception, for a file that is new to the copy
   ([below](#when-a-push-is-cut-off)). If the connection does not hold, the copying is
   tried again, twice.
6. **The source again.** It lists the source once more. If a file was added, removed or
   changed since the list was made, what was copied may not be what the list says, so
   the push starts again, once.
7. **The check of the copy.** It asks the Linux host about every file in the list, and
   each has to come back as there, with the same size and time as in the source. It also
   asks what the destination holds besides.
8. **The list goes to the destination**, with a record that the push completed, into the
   folder `.pinned-sync` there. Only then does this computer update its own record.

A push that stops in step 5 or later leaves the copy marked as being changed, which
`pinned-sync-verify` reports. Push again; it picks up from what is there. Whatever a push
said on the way, its last line says how it ended: `Done. ...` or `Not pushed: ...` with
the reason.

```
Push 'team':  C:\Users\you\Contoso\Team Site - Documents  ->  you@linux-host.example.org:pinned-sync/team

Checking that every file is kept on this device...
  1204 files, all kept on this device.
Reading every file, to make the list of what the copy must hold...
  1204 files, 2.3 GB.
  Since the last push (2027-01-03T07:00:38Z): 3 new, 1 changed, 2 no longer in the source.
Connecting to the Linux host...
Deleting what is no longer in the source (2 files)...
  2 files deleted.
Copying...
  4 files copied; the other 1200 were there already, with the same size and time.
Checking the copy against the list...
  1204 files checked: each is at the destination, with the same size and time as in the source.

Done. The copy holds what the source holds, 1204 files (2.3 GB), and the list to check it against.
  SHA-256 of the list:  3f1c...
  To check the copy on the Linux host at any time:  pinned-sync-verify ~/pinned-sync/team
```

| Option                | What it does                                                               |
|-----------------------|----------------------------------------------------------------------------|
| `-Preview`            | Says what a push would copy and delete, and changes nothing anywhere        |
| `-Thorough`           | Compares every file by content instead of by size and time. Both computers read every file, so it takes about as long as copying everything. It also repairs a file that was changed at the destination without its size or time changing. |
| `-AllowLargeDeletion` | Lets this push delete more than half of the copy (see below)               |

What a push deletes, and what it never does:

- **It deletes only what it put there.** A file is deleted from the copy when an earlier
  push of this computer copied it and the source no longer has it, and a folder when that
  leaves it empty. Anything else the destination holds is left alone and named at the end
  of the push as not being in the source. (A file of the same path as one in the source
  is replaced by it.)
- **It stops before deleting most of a copy.** If ten files or more would go, they are
  more than half of what it put there, and their content is nowhere in the source any
  more, the push stops before changing anything and says so. Run it again with
  `-AllowLargeDeletion` if that is what you mean. Files that were only moved or renamed
  do not count.
- **It never writes outside the destination folder**, and cannot: the key is limited to
  it. It never writes into the source folder either; what it needs to remember is kept
  under `%LOCALAPPDATA%`.

### When a push is cut off

A connection drops, a laptop goes to sleep, or you stop the tool. None of that loses what
was copied, and none of it should keep the next push out:

- **Stopping the tool stops rsync.** Ctrl+C, closing the window, or ending a scheduled
  run ends rsync inside WSL as well, and rsync closes its connection properly, so the
  Linux host is not left waiting.
- **What has arrived stays.** A file that arrived whole is not sent again. Of a file that
  is new to the copy, the Linux host keeps the part that arrived, under the file's own
  name, and the next push sends only the rest. That matters for large files on a slow
  connection. A file that replaces an older version is different: the older version
  stays whole until the new one has arrived. Until a push completes, the copy is marked
  as being changed, and `pinned-sync-verify` says so.
- **A connection that does not hold is tried again**, twice, twenty seconds apart. If
  that does not help, the push ends with `Not pushed: ...`, and the next push carries on
  from what is there.
- **The next push takes over from one that was cut off.** When a connection is lost
  without a word, the Linux host can take a quarter of an hour to notice, and until then
  rsync there keeps the destination folder to itself. The small script that the key runs
  on the Linux host ends such a leftover session of the same key first: it asks it to
  stop, which has rsync keep the part of a file it had, and stops it after five seconds
  if it has not. A session of another key is another computer at work, and is left
  alone; then the push waits, trying every twenty seconds for up to five minutes.

That script is part of the commands for the Linux host since this version. A host that
was set up before has the key run rrsync directly. Pushes work as they did, and a push
says so in a note; to renew the commands, run `pinned-sync ssh <name>`, which shows them.

Good to know:

- Names the configuration skips (`~$*`, `*.tmp`, `desktop.ini` and `Thumbs.db` unless you
  changed the list) are not copied, and neither are empty folders or links.
- A file whose path is longer than 260 characters is copied like any other, as libraries
  often have them. The long-path setting of Windows does not have to be on. (Only the
  path of the source folder itself has to be one that Windows accepts as it is.)
- Files keep the time of their last change. At the destination they belong to your
  account there and are created as `rw-r--r--` (folders `rwxr-xr-x`), less whatever the
  umask of that account takes away.
- When it cannot be sure that the copy is what it left there (its own record is gone, or
  the list at the destination is not the one it sent), it compares everything by content
  that time, as with `-Thorough`, and says so.
- Only one push of a configuration runs at a time; a second one says so and does nothing.

## Pushing on a schedule

```
.\pinned-sync.cmd schedule
```

asks how often (every 15 minutes, every hour, every 4 hours, once a day) and whether to
show a window, makes one task in the Windows Task Scheduler, and offers to run it once:
that run is the proof that it works on your computer. Without questions:

```
.\pinned-sync.cmd schedule -Every 1h
.\pinned-sync.cmd schedule -Every 15m -ShowWindow
.\pinned-sync.cmd schedule -Off
```

What the task does, and how:

- **It pushes every configuration, one after the other**, each with the same checks as a
  push you start yourself. A push that is refused, say because OneDrive has not finished
  downloading, is tried again at the next turn.
- **It runs as you, while you are signed in to Windows.** So it needs no password and no
  administrator, and it is not running when nobody is signed in. It runs on battery too.
  A run that was missed while the computer was asleep is made up for once, and a run that
  is still going when the next one is due is left to finish.
- **Nothing appears on the screen**, unless you ask for a window. The task starts the
  PowerShell that is part of Windows through `conhost.exe --headless`, which gives it a
  console that is not shown. With `-ShowWindow` it starts PowerShell directly, and a
  console window is there while the push runs.
- **What a run says goes to a log**, `scheduled.log` in the state folder (below), with the
  time in front of every line. `pinned-sync check` says how the last run went, and
  `pinned-sync schedule` shows it too.
- **It runs the copy of the tool it was made from.** If you move that folder, run
  `pinned-sync schedule` again; `check` tells you when the task points at a copy that is
  gone.

The task is called `onedrive-pinned-sync` and is an ordinary task: you can look at it,
run it and turn it off in the Task Scheduler of Windows. On the Linux host,
`pinned-sync-verify --max-age` is the other half: it fails when the last push is older
than you allow, whatever the reason.

## A VPN tunnel for the push

If the Linux host is only reachable through a VPN, a push can bring the tunnel up itself:
inside WSL, for the length of the push, whatever the VPN client on Windows is doing.

```
.\pinned-sync.cmd vpn team
```

asks for your OpenVPN profile (an `.ovpn` file) and for the address the Linux host has on
the VPN, and tests the tunnel. From then on:

- **A push that cannot reach the host starts the tunnel, goes through it, and closes it.**
  That goes for a scheduled push as well. The tunnel also comes down when the tool is
  stopped or its window is closed: it is only up while the tool holds it.
- **A push that reaches the host without the tunnel does not start it.** That is the case
  while a VPN client on Windows is connected, or on the host's own network. Two
  connections with one profile would cut each other off.
- **Nothing but the push goes through the tunnel.** Its one route is to the Linux host.
  The routes and name servers a VPN server hands out are not taken, so the rest of WSL,
  and Windows, use the network as before.
- **The host's identity is checked as before.** Through the tunnel the host is reached by
  its address, because a name that only the VPN knows cannot be looked up from inside
  WSL. It still has to show the identity you accepted for it under its name.

What it makes of your profile, and where that is kept:

- Your profile is not changed. The tool makes a copy for itself: files the profile names
  (certificates, keys) are put inside it, and lines that run programs, set routes or name
  servers, say where to log, or only mean something on Windows are left out. It tells
  you which. OpenVPN is started with no leave to run programs at all.
- If the VPN wants a user name and password, or the key in the profile has a password,
  the tool asks for them once, without showing them.
- The copy and those passwords are stored inside the Linux distribution, in root's
  folder `~/.config/onedrive-pinned-sync/<name>`, readable by root only. They are not in
  the settings file. Anyone who can use your Windows account can be root in its Linux
  distributions and read them: the same as for the profile on Windows.

What it needs: WSL 2 (WSL 1 has no tunnel device), OpenVPN inside the distribution, which
the tool offers to install, and a profile that can sign in without a person. A VPN that
asks for a one-time code at every sign-in cannot be used this way, and neither can a
certificate that lives in the Windows certificate store or on a smart card.

`pinned-sync vpn <name>` again tests the tunnel or takes another profile;
`pinned-sync vpn <name> -Off` stops using it and deletes what was stored.
`pinned-sync check` tries the tunnel when the host does not answer without it.

## Checking the copy on the Linux host

Every complete push leaves two files in the folder `.pinned-sync` at the top of the copy:

- `manifest`, the list: one line for each file, with its SHA-256, in the format of
  `sha256sum`. The checksums were computed on Windows, from the files OneDrive keeps
  there, before anything was copied.
- `status`, the record of the push: when it started and finished, how many files and
  bytes, and the SHA-256 of the list.

Because the list is a plain `sha256sum` list, this already tells you whether every file in
it is there and has the right content, with nothing but what is on every Linux system:

```sh
cd ~/pinned-sync/team && sha256sum --check --quiet .pinned-sync/manifest
```

`pinned-sync-verify` does that and the rest: it also finds what is in the folder and *not*
in the list, notices a push that is under way or was cut short, checks that the list is the
one the push recorded, and can fail a copy that has not been refreshed for too long. It is
one file of Python 3 with no dependencies, and it only reads.

Install it on the Linux host (or copy `linux/pinned-sync-verify` there from a clone):

```sh
mkdir -p ~/.local/bin
curl -fsSL -o ~/.local/bin/pinned-sync-verify https://raw.githubusercontent.com/0xc0c0/onedrive-pinned-sync/main/linux/pinned-sync-verify
chmod +x ~/.local/bin/pinned-sync-verify
```

The push does not put it there for you, on purpose: the key can only write into the
destination folder, and a checker that arrived the same way as the files it checks would
prove little.

```
$ pinned-sync-verify ~/pinned-sync/team
pinned-sync-verify: /home/you/pinned-sync/team
  configuration  team
  last push      completed 3 hours ago (2027-01-04T07:00:41Z by the clock of the computer that pushed)
  the list       1204 files, 2.3 GB; it is the one the last push recorded
  its SHA-256    3f1c...
  missing        0
  changed        0
  extra          0
  result         VERIFIED by content: the folder holds what the list says
```

| Exit code | Meaning                                                                            |
|-----------|------------------------------------------------------------------------------------|
| 0         | The folder holds exactly what the list says                                        |
| 1         | It does not (something is missing, changed or extra), or the last push is too old  |
| 2         | It cannot be checked: no such folder, no push on record, or the list is unusable   |
| 3         | A push is under way or was cut short, so nothing was compared. (With `--max-age`, a push that started longer ago than that and never completed gives 1.) |

| Option            | What it does                                                                   |
|-------------------|--------------------------------------------------------------------------------|
| `--quick`         | Compares names and total size only, without reading the files                  |
| `--max-age HOURS` | Also fails if the last push completed more than that many hours ago, or if one started that long ago and never completed. The age is measured on the Linux host's own clock. |
| `--allow-extra`   | Reports what is in the folder and not in the list, but does not fail for it    |
| `--quiet`         | Prints only the result                                                         |

To have a stale or damaged copy show up without anyone looking, run it on a timer. The
example below fails when the copy is not what the list says, and when no push has
completed for 26 hours, whether because none was started or because one was cut short.
With systemd, as your own account on the Linux host:

```ini
# ~/.config/systemd/user/pinned-sync-verify.service
[Unit]
Description=Check the copy made by onedrive-pinned-sync

[Service]
Type=oneshot
ExecStart=%h/.local/bin/pinned-sync-verify --max-age 26 %h/pinned-sync/team
# 3 means that a push was running at that moment, which is not a failure.
SuccessExitStatus=3
```

```ini
# ~/.config/systemd/user/pinned-sync-verify.timer
[Unit]
Description=Check the copy made by onedrive-pinned-sync, once a day

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now pinned-sync-verify.timer
systemctl --user status pinned-sync-verify.service    # the last result, with the report
```

(For the timer to run while you are signed out, your account needs
`loginctl enable-linger`.)

How much each check proves:

| Check                         | Runs                    | Compares                                   |
|-------------------------------|-------------------------|--------------------------------------------|
| The push's own check          | At the end of each push | Every file in the list: there, with the size and time it has in the source |
| `push -Thorough`              | When you ask for it     | Every file in the list, by content, as rsync compares it |
| `pinned-sync-verify`          | Any time, on the host   | Every file in the list by the SHA-256 that Windows computed, and everything else in the folder |

What none of them proves: the list is not signed. Someone who can write to your account
on the Linux host can change the copy and the list together. The push shows the SHA-256
of the list it made and the checker shows the SHA-256 of the list it used, so the two can
be compared; and the next push notices by itself when the list at the destination is not
the one it left there.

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
and by the push. `pinned-sync edit` changes that list.

If files fail the check: in File Explorer, right-click the folder, choose **Always keep
on this device**, and wait for OneDrive to finish downloading.

## What is changed, and where things are kept

| Where                 | What                                                                          |
|-----------------------|-------------------------------------------------------------------------------|
| Windows               | `%APPDATA%\onedrive-pinned-sync\config.json`: the configurations. No secrets. |
| Windows               | `%LOCALAPPDATA%\onedrive-pinned-sync\state\<name>\`: what this computer remembers about its pushes (the last list, with sizes and times), and the working files of the push that is running. No secrets. Without it a push still works; it then deletes nothing. |
| Windows, if you schedule pushes | One task in the Task Scheduler, `onedrive-pinned-sync`, and in `%LOCALAPPDATA%\onedrive-pinned-sync\state\` the log of the scheduled runs (`scheduled.log`, started afresh at about 1 MB) and the record of the last one (`scheduled-last.txt`) |
| The WSL distribution  | `~/.config/onedrive-pinned-sync/<name>/`: the configuration's SSH key, the identity of its Linux host that you accepted, a one-line file used to test the sign-in, and an empty folder the push uses when it deletes |
| The WSL distribution, for root, if you use the VPN add-on | `/root/.config/onedrive-pinned-sync/<name>/`: the copy of the OpenVPN profile the tool uses, the user name and password or the password of the key if the VPN needs them, and the log of the last tunnel. Readable by root only. |
| The Linux host, by you | What you paste there during setup: the destination folder, two small files in it (`.pinned-sync/target`, which names the configuration, and `.pinned-sync/host`, which says which form of the commands was run), one line in `~/.ssh/authorized_keys`, and the script that line names, `~/.local/share/onedrive-pinned-sync/receive` |
| The Linux host, by a push | The files of the copy and, in `.pinned-sync/`, the list (`manifest`), the record of the push (`status`) and a folder for files that are arriving (`tmp`) |

The source folder is only ever read.

About the key:

- **It has no passphrase**, because the push has to run unattended. In exchange, the line
  that lets it in on the Linux host limits it:
  `command="/bin/sh <the script> <name> <folder> <rrsync> <a word for the key>",restrict`.
  The script ends a session that a cut-off push of the same key left behind, and then
  runs `rrsync -wo <folder>`. With that, the key can write into the one folder. It
  cannot open a shell, run a command, read the copy back, write anywhere else, or forward
  anything. The tool tests this each time it tests the sign-in, and reports a key that
  is let in without the limit. The script is in a folder the key cannot write into, it
  writes nothing itself, and it is short enough to read:
  [`pinned-sync-receive.sh`](windows/OneDrivePinnedSync/Resources/pinned-sync-receive.sh).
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

The destination folder is meant to hold the copy and nothing else. A push deletes there
only what an earlier push of the same computer put there, but a file that has the path of
one in the source is replaced by it, and `pinned-sync-verify` counts anything else in the
folder as a difference. So use a folder that is used for nothing else. The tool refuses
two configurations that share a destination folder, or put one inside another, on the
same host. The commands for the Linux host refuse a folder that already has files in it,
a folder that was prepared for another configuration, and your home folder or a settings
folder in it such as `~/.ssh`.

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
- **"... already has files in it"** when you run the commands on the Linux host. A push
  would replace files there that have the path of a file in the source, and the copy
  could never be verified with other files in it, so the commands stop. Choose a new
  folder with `pinned-sync edit <name>`, or move the files out of that one, then run
  `pinned-sync ssh <name>` for the commands again.
- **"Not pushed: The Linux host does not answer, and the VPN tunnel did not come up."**
  The lines above it say why: the VPN server did not answer, it refused the sign-in, or
  OpenVPN does not accept the profile. `pinned-sync vpn <name>` tests the tunnel on its
  own and takes another profile. If the VPN on Windows was connected and the host still
  did not answer, the tunnel was tried beside it, and the two got in each other's way:
  try again.
- **"Another instance of rrsync is already accessing this directory"**, or **"another
  session has the destination folder"**. A push was cut off, and the Linux host has not
  noticed yet that its connection is gone; or another computer is pushing to the same
  folder. With the current commands on the Linux host, a push takes over from a cut-off
  one of its own at once, so this only comes up for a host that was set up with an
  earlier version, or for another computer. The push waits up to five minutes. To renew
  the commands, run `pinned-sync ssh <name>`. Without that, it clears by itself within
  about a quarter of an hour.
- **"Not pushed: Not every file in the source is kept on this device."** In File Explorer,
  right-click the folder, choose **Always keep on this device**, wait for OneDrive to
  finish, and push again. Nothing was copied.
- **"Not pushed: Not every folder in the source could be read."** The push names each such
  folder and what Windows said about it, most often that the account may not open it. A
  copy made without it would be missing files, so nothing was copied. Put that right and
  push again.
- **"Not pushed: The source folder has no files in it."** An empty source is never pushed,
  because that would empty the copy. If OneDrive no longer syncs the folder, or it was
  moved, choose it again with `pinned-sync edit <name>`.
- **"The source is still changing."** Files were added, removed or saved while the push
  ran, twice in a row. Push again when OneDrive has finished syncing. Until a push
  completes, the copy is marked as being changed.
- **"Not pushed: The push would delete more than half of the copy."** Nothing was changed.
  If the files were meant to go, run the push again with `-AllowLargeDeletion`. If not,
  find out why they are missing from the source first: a folder that was un-synced or
  moved looks the same as one that was emptied.
- **The push names things at the destination that are not in the source.** It did not put
  them there and leaves them alone. Delete them on the Linux host if they do not belong;
  `pinned-sync-verify` counts them as a difference until then (or pass it
  `--allow-extra`).
- **`pinned-sync-verify` says a push is under way, and none is.** A push was cut short:
  the computer went to sleep, the connection dropped, or it was stopped. Run the push
  again.
- **The push says of every file that the time of its last change differs.** The file
  system of the destination folder does not keep times to the second (FAT and exFAT do
  not). Use a folder on another file system.
- **"rrsync was not found"** when you run the commands on the Linux host. Install the
  `rsync` package there. Some systems package `rrsync` separately, and some older ones
  keep it outside the search path (for example in `/usr/share/doc/rsync/scripts`), where
  it has to be copied into `/usr/local/bin` and made executable first.
- **rsync or the SSH tools are missing inside WSL.** Run `.\pinned-sync.cmd fix`, which
  offers to install them. By hand, on Debian and Ubuntu:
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
$result = Invoke-PinnedSyncPush -Name team
$result.Pushed    # $true when the copy is complete and was checked
```

## What this tool does not do

- It does not sign in to Microsoft 365 or call any Microsoft API.
- It does not write into the synced folder, so it cannot change anything in SharePoint.
- It cannot tell whether OneDrive itself is behind. If OneDrive is paused or signed out,
  the Windows copy goes stale and so does anything copied from it. The OneDrive icon in
  the notification area shows that.
- It does not copy empty folders, links, or anything about a file except its content and
  the time of its last change.
- It does not push when nobody is signed in to Windows: the scheduled task runs as you,
  in your session.
- Its VPN tunnel is OpenVPN only, and only for a profile that signs in without a person.
- It installs nothing without asking, and inside WSL only with `apt-get`.

## Roadmap

- [x] Pinned-files check
- [x] Read-only check of this computer and of each configuration
- [x] Setup from the command line: configurations, and SSH inside WSL with a key that can
      only write into one folder
- [x] One-way push with rsync: the pinned-files check first, a list of every file with
      its SHA-256, and a check of the copy against the list at the end
- [x] On the Linux host: `pinned-sync-verify`, which checks the copy against the list and
      says when the last push completed (with example units for a timer)
- [x] `pinned-sync fix`: installing what is missing (WSL, rsync and the OpenSSH client
      inside it), after asking
- [x] `pinned-sync schedule`: a task in the Windows Task Scheduler that pushes every
      configuration
- [x] `pinned-sync vpn`: an OpenVPN tunnel inside WSL, up for the length of a push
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

The tests of the push run real pushes, with a real rsync, against an SSH server they start
themselves on localhost; they need Linux.

## License

[MIT](LICENSE)
