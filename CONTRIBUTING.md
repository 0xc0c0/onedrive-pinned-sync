# Contributing

## Keep private details out

This repository is public, and the tool is used with other people's work files. Nothing
that identifies a person, an organization or a computer belongs in it: not in code,
examples, tests, commit messages or issues.

Use these stand-ins:

| For                    | Use                                             |
|------------------------|-------------------------------------------------|
| An organization        | Contoso, `contoso.sharepoint.com`               |
| A host name            | `linux-host.example.org`                        |
| A network address      | `192.0.2.10` (reserved for documentation)       |
| An e-mail address      | `someone@example.org`                           |
| An account name        | `you`, as in `C:\Users\you` or `/home/you`      |

Three things enforce this:

1. **Settings live outside the clone.** The settings file is
   `%APPDATA%\onedrive-pinned-sync\config.json`, keys live inside the WSL distribution,
   and `.gitignore` refuses `config.json`, key files and logs wherever they appear.
2. **`build/check-hygiene.sh`** refuses key material, access tokens, private network
   addresses, real-looking e-mail addresses, tenant names and home-folder paths. It runs
   in CI on every push and pull request.
3. **Your own word list.** The generic rules cannot know the name of your organization.
   Create `.hygiene-denylist` at the top of your clone (it is ignored by git) with one
   word or phrase per line, for example your organization, site, library, host and account
   names. The check then refuses those too, in files, file names, commit messages and
   the commit author.

Turn the check on for every commit, once per clone:

```sh
git config core.hooksPath .githooks
```

If the check stops a commit, replace what it found with a stand-in. Do not bypass it with
`--no-verify`.

## Run the checks

PowerShell (Windows PowerShell 5.1 or PowerShell 7, with Pester 5 and PSScriptAnalyzer
installed):

```powershell
./build/Invoke-Lint.ps1
./build/Invoke-Tests.ps1
```

Shell:

```sh
shellcheck windows/OneDrivePinnedSync/Resources/pinned-sync-wsl.sh
sh tests/check-hygiene.test.sh
sh build/check-hygiene.sh --tracked --history
```

Most tests run anywhere PowerShell does. Six files need more, and skip themselves where
they cannot run:

| File                              | Needs                                                   |
|-----------------------------------|---------------------------------------------------------|
| `tests/EndToEnd.Tests.ps1`        | Linux with `sshd`, `rsync` and `rrsync`                 |
| `tests/PushEndToEnd.Tests.ps1`    | The same, and `sha256sum` and `python3`                 |
| `tests/WslHelperScript.Tests.ps1` | The same as the first; part of it runs with only `sh` and `ssh` |
| `tests/Verify.Tests.ps1`          | Linux with `python3`                                    |
| `tests/RemoteSetupScript.Tests.ps1` | Linux; pastes the commands for the Linux host into each of `bash`, `dash`, `zsh` and `busybox sh` that is installed, and runs `shellcheck` over them if it is |
| `tests/Wsl.Tests.ps1`             | Windows with a Linux distribution in WSL, and `PINNED_SYNC_WSL_TESTS=1`. Its second part, a real push, also needs `sshd`, `rsync` with `rrsync`, `python3` and `sha256sum` inside the distribution |

The first three start an SSH server of their own on localhost, as your account, with
scratch folders for both home folders, and stop it afterwards. They are the only tests of
the setup and of the push from start to finish, so run them on Linux (or inside WSL)
before changing anything about SSH or rsync. CI sets `PINNED_SYNC_REQUIRE_LAB=1`, which
turns "skipped because a tool is missing" into a failure.

Those tests pretend three things: that the computer is Windows, `wsl.exe`, and the
listing of a OneDrive-synced folder. `tests/Wsl.Tests.ps1` pretends none of the first
two: on Windows it pushes a folder on the Windows drive through the real `wsl.exe` to an
SSH server that it starts inside the distribution, so it is the test to run on Windows
before changing how files are read, how paths are handed to WSL, or how rsync's answers
are read back.

`tests/PushEndToEnd.Tests.ps1` does not take the tool's word for a push. After each one it
reads the files at the destination and compares them with the source, puts the list the
push left there to `sha256sum --check`, and runs `linux/pinned-sync-verify` on the folder.
A test of a new way for a push to go wrong should do the same.

`tests/CutOff.Tests.ps1` cuts pushes off: it slows a transfer down, freezes it part-way
or ends it, and pushes again. It is the test to run before changing anything about how
rsync is started or stopped, or about the script for the Linux host.

`tests/Tunnel.Tests.ps1` brings a real OpenVPN tunnel up and down, to a VPN server that
`tests/vpn-lab.sh` sets up in a network of its own on the same computer. It is root and
changes the computer's network while it runs, so it has to be asked for with
`PINNED_SYNC_VPN_TESTS=1`, which CI sets. Everything else about the VPN add-on is tested
without a tunnel (`tests/Vpn.Tests.ps1`, `tests/VpnProfile.Tests.ps1`).

`tests/Wsl.Tests.ps1` works inside your real distribution, which is why it has to be asked
for. It creates two folders under `~/.config/onedrive-pinned-sync` and one under `/tmp`,
and starts an SSH server there as your account in the distribution, on a port of
localhost; it stops the server and removes the folders again. The top of the file says
exactly what it touches. One test has the tool install a package in the distribution;
it runs only with `PINNED_SYNC_WSL_INSTALL_TESTS=1` as well, which CI sets.

## How it is put together

- `windows/pinned-sync.cmd` starts `windows/pinned-sync.ps1`, which hands over to
  `Invoke-PinnedSyncCommand` in the module `windows/OneDrivePinnedSync`.
- **Settings** are one JSON file, read and written only by
  `Private/ConfigStore.ps1`. People change it through the commands, never by hand, so a
  file that does not validate is reported, not repaired.
- **Everything inside WSL** is done by one POSIX shell script,
  `Resources/pinned-sync-wsl.sh`. `Private/WslHelper.ps1` sends it to `sh -s` on standard
  input, after one line that sets the request and its values, and reads back lines of the
  form `@@name=value`. Nothing that varies goes on the command line of `wsl.exe`, which
  does not pass on a value with a space in it reliably.
- **The Linux host** is never changed by the setup. `Private/SshSetup.ps1` writes the
  commands for the person to run there.
- **A push** is one pass through `Invoke-PushRound` in `Private/PushRound.ps1`, whose
  header lists the steps and why they are in that order. Three things decide what it
  does, and rsync is only told the result:
  - the *list* (`Private/Manifest.ps1`): every file of the source with its SHA-256, read
    on Windows. rsync is handed the names in it (`--files-from`); it is never left to walk
    the source and decide for itself what to copy;
  - the *record* (`Private/PushState.ps1`): the list of the last complete push, kept on
    Windows outside the source. Only a path that is in the record (or in the note of a
    push that did not complete) and not in the new list is ever deleted, and rsync is
    handed those names as rules, with everything else excluded;
  - what the Linux host *answers*. Each step is a request to the helper script, which
    runs rsync with `--out-format` and passes on one line for each path. "The same" has
    to be said by the host for each file; silence does not count.
- **The copy's own folder**, `.pinned-sync` at the destination, holds the marker file
  from the setup (`target`, which a push compares and never writes), the list
  (`manifest`), the record of the push (`status`) and `tmp`, where rsync keeps a file
  while it arrives.
- **`linux/pinned-sync-verify`** is deliberately separate: one file, Python 3, standard
  library only, read-only, installed by the person. It shares no code with the Windows
  side; what it shares is the format of `manifest` and `status`.

## Conventions

- The Windows side must run on Windows PowerShell 5.1, the version included with
  Windows. Keep script files plain ASCII.
- Anything that touches the registry, processes, the clipboard, the Task Scheduler or
  `wsl.exe` goes through a small function in
  `windows/OneDrivePinnedSync/Private/HostProbe.ps1`, and anything
  that talks to a person goes through `Private/Console.ps1`, so the logic above them can
  be tested on any computer.
- The helper script must run in any POSIX `sh` (dash, bash, busybox): no bash-only
  syntax. It checks every value it is given, although the Windows side has checked it
  already. Add a request there rather than building a command line in PowerShell.
- Every request keeps the helper script's standard input open while it runs
  (`Invoke-NativeCommand -HoldInput`), and the script ends rsync when that input closes
  (`GUARD`). So whatever runs long inside WSL has to go through `run_rsync`, or watch the
  input the same way: nothing may carry on in there after the tool has gone.
- What the VPN add-on is given in trust (a profile with a private key, passwords) goes
  from the prompt to the Linux distribution on standard input and nowhere else: not onto
  a command line, not into the settings file, not into a log or a message. A profile is
  never used as it is: `ConvertTo-TunnelProfile` decides what of it is kept, and a line
  that could run a program as root is not.
- The script for the Linux host (`Resources/pinned-sync-receive.sh`) is carried inside
  the quoted block of commands a person pastes, so it may hold no single quote and no
  exclamation mark; a test checks that. It must run in dash, bash, zsh and busybox, which
  agree on less than one would think (see the note on `kill` in it). When the commands
  for the Linux host change in a way that matters to a host set up earlier, raise
  `$script:HostSetupVersion`: the push and the check then say that they should be run
  again, and `pinned-sync ssh` shows them.
- `check` is read-only, and that includes the Linux distribution and the Linux host. Code
  that changes something belongs in a setup command that says what it is about to do.
  Where the tool could put a finding right itself, the check attaches a repair to its
  result (`New-Repair`); only `fix` and the setup commands carry one out, after a yes.
- Connect to the Linux host as little as possible. SSH servers count connections that end
  without a sign-in, or with a refused one, and turn a computer away for a while after
  several (OpenSSH 9.8 and later do this out of the box). A check of a working
  configuration makes no such connection, and neither does a push; the tests count them.
- rsync with `--delete` is only ever run in two forms: as a dry run, to list what is at
  the destination, and with an empty folder as its source, rules that name each file to
  delete, a last rule on the command line that excludes everything else, and
  `--max-delete`. Keep it that way: in the second form a mistake in the rules deletes
  nothing, in any other form it can delete a copy. (`--from0` must come before
  `--include-from` or `--exclude-from`, because rsync reads the file when it meets the
  option.)
- File names go to rsync in files, ended by NUL, never on a command line; and rsync
  answers under `LC_ALL=C`, which makes it write every byte that is not plain ASCII as
  `\#ooo`, so that no name can break a line or pass for one of the helper's own.
- Names and paths are compared character by character (`-ceq`, ordinal comparers), never
  the way Windows compares file names. The Linux host tells `Plan.txt` from `plan.txt`.
- The source is listed and read through `ConvertTo-ExtendedLengthPath`
  (`Private/ExtendedPath.ps1`), which writes a path as `\\?\C:\...`. Without that,
  Windows PowerShell 5.1 cannot reach a path longer than 260 characters unless the
  long-path setting of Windows is on, which it rarely is. CI turns the setting off before
  the tests on Windows. In a test, make and remove such a path with .NET and that form, or
  from inside WSL: PowerShell's own commands may not reach it.
- Text shown to people: say what happened and what to do next, in plain words. Do not
  tell anyone to edit the settings file.
