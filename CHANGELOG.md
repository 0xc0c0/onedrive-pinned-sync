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
    configuration are ready. It can redact its report for sharing;
  - `fix` runs that check and offers to put right what this tool can do itself: install
    rsync and the OpenSSH client inside a Linux distribution (with `apt-get`, as root),
    install WSL with Ubuntu, or stop a distribution that does not answer. It asks before
    it changes anything. `ssh` makes the same offer when it finds the tools missing.
- `pinned-sync push`, the copy itself, one way, with rsync from inside WSL:
  - it runs the pinned-files check first, and copies nothing if a file fails it;
  - it reads every file on Windows and makes a list of them with the SHA-256 of each,
    copies exactly the files in the list, and then has the Linux host confirm every one
    of them;
  - it deletes from the copy only what an earlier push put there and the source no longer
    has, and stops before a deletion of more than half of the copy unless told
    `-AllowLargeDeletion`;
  - it starts again, once, if files change while it runs, and marks the copy as being
    changed until a push completes;
  - it copies files whose path on Windows is longer than 260 characters, whether or not
    the long-path setting of Windows is on;
  - it copes with being cut off. Stopping the tool ends rsync inside WSL as well. A
    connection that does not hold is tried again, twice. Of a file that is new to the
    copy, the Linux host keeps the part that arrived, and the next push sends the rest.
    And the next push takes over at once from a push whose connection was lost, instead
    of being turned away by rrsync until the Linux host notices, which could take a
    quarter of an hour. For that, the key now runs a small script on the Linux host
    (`~/.local/share/onedrive-pinned-sync/receive`), which the setup commands put there.
    A host that was set up before keeps working; a push notes that the commands can be
    renewed with `pinned-sync ssh <name>`;
  - `-Preview` says what a push would do without changing anything, and `-Thorough`
    compares every file by content.
- `pinned-sync schedule`, which has Windows push every configuration on a schedule: one
  task in the Task Scheduler, running as the person while they are signed in, with no
  window unless asked for one. It asks how often, or takes `-Every 1h`, and `-Off`
  removes it. A scheduled run writes what it says to a log and leaves a record, which
  `check` reports. After making the task it offers to run it once, as the proof that it
  works on that computer.
- `pinned-sync vpn`, an optional add-on for a Linux host that is only reachable through a
  VPN: a push that cannot reach the host starts an OpenVPN tunnel inside WSL, goes
  through it, and closes it again, whatever the VPN client on Windows is doing. The
  tunnel carries nothing but the push, runs no program a profile names, and comes down
  when the tool goes away. The profile and its passwords are stored inside the Linux
  distribution for root only. `check` tries the tunnel when the host does not answer.
- `linux/pinned-sync-verify`, for the Linux host: checks a copy against the list that came
  with it (missing, changed and extra files), notices a push that did not complete, and
  can fail a copy that is older than a given number of hours. Python 3, no dependencies,
  read-only.
- `Invoke-PinnedSyncPush`, the push as a function of the PowerShell module.
- `Test-OneDrivePinned`: checks that every file under a OneDrive-synced folder is set to
  "Always keep on this device" and fully downloaded, without opening any file.
- `Get-CloudFileState`: translates a Windows attribute value into a OneDrive state.
- `Get-OneDriveSyncedLibrary`: lists the folders the OneDrive client syncs.
- `build/check-hygiene.sh` with git hooks and CI, to keep private details out of the
  repository.
- Tests that run the whole setup and real pushes against a real SSH server on Linux, and
  tests of the calls into WSL on Windows.
