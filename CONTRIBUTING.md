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

Most tests run anywhere PowerShell does. Four files need more, and skip themselves where
they cannot run:

| File                              | Needs                                                   |
|-----------------------------------|---------------------------------------------------------|
| `tests/EndToEnd.Tests.ps1`        | Linux with `sshd`, `rsync` and `rrsync`                 |
| `tests/WslHelperScript.Tests.ps1` | The same; part of it runs with only `sh` and `ssh`      |
| `tests/RemoteSetupScript.Tests.ps1` | Linux; pastes the commands for the Linux host into each of `bash`, `dash`, `zsh` and `busybox sh` that is installed, and runs `shellcheck` over them if it is |
| `tests/Wsl.Tests.ps1`             | Windows with a Linux distribution in WSL, and `PINNED_SYNC_WSL_TESTS=1` |

The first two start an SSH server of their own on localhost, as your account, with
scratch folders for both home folders, and stop it afterwards. They are the only tests of
the setup from start to finish, so run them on Linux (or inside WSL) before changing
anything about SSH. CI sets `PINNED_SYNC_REQUIRE_LAB=1`, which turns "skipped because a
tool is missing" into a failure.

`tests/Wsl.Tests.ps1` works inside your real distribution, which is why it has to be asked
for: it creates one folder under `~/.config/onedrive-pinned-sync` and removes it again.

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
- **The Linux host** is never changed by the tool. `Private/SshSetup.ps1` writes the
  commands for the person to run there.

## Conventions

- The Windows side must run on Windows PowerShell 5.1, the version included with
  Windows. Keep script files plain ASCII.
- Anything that touches the registry, processes, the clipboard or `wsl.exe` goes through
  a small function in `windows/OneDrivePinnedSync/Private/HostProbe.ps1`, and anything
  that talks to a person goes through `Private/Console.ps1`, so the logic above them can
  be tested on any computer.
- The helper script must run in any POSIX `sh` (dash, bash, busybox): no bash-only
  syntax. It checks every value it is given, although the Windows side has checked it
  already. Add a request there rather than building a command line in PowerShell.
- `check` is read-only, and that includes the Linux distribution and the Linux host. Code
  that changes something belongs in a setup command that says what it is about to do.
- Connect to the Linux host as little as possible. SSH servers count connections that end
  without a sign-in, or with a refused one, and turn a computer away for a while after
  several (OpenSSH 9.8 and later do this out of the box). A check of a working
  configuration makes no such connection; the tests count them.
- Text shown to people: say what happened and what to do next, in plain words. Do not
  tell anyone to edit the settings file.
