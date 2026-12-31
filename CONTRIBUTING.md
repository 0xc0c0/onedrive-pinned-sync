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

1. **Settings live outside the clone.** The config file is read from
   `%APPDATA%\onedrive-pinned-sync\config.json`, and `.gitignore` refuses `config.json`,
   key files and logs wherever they appear.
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
sh tests/check-hygiene.test.sh
sh build/check-hygiene.sh --tracked --history
```

## Conventions

- The Windows side must run on Windows PowerShell 5.1, the version included with
  Windows. Keep script files plain ASCII.
- Anything that touches the registry, processes or `wsl.exe` goes through a small
  function in `windows/OneDrivePinnedSync/Private/HostProbe.ps1`, so the logic above it
  can be tested on any computer.
- The checks are read-only. Code that changes a computer belongs in a separate, clearly
  named setup step that says what it is about to do.
