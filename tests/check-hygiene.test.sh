#!/bin/sh
# Tests for build/check-hygiene.sh. Run: sh tests/check-hygiene.test.sh
#
# Every "bad" value is assembled at run time, so this file never contains one itself
# and passes the check it is testing.

set -eu

here=$(cd "$(dirname "$0")" && pwd)
checker="$here/../build/check-hygiene.sh"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM

passed=0
failures=0

new_repo() {
    rm -rf "$work/repo"
    mkdir "$work/repo"
    cd "$work/repo"
    git init -q
    git config user.name 'Test Author'
    git config user.email 'author@example.org'
    git config commit.gpgsign false
}

# stage NAME CONTENT - write a file and stage it.
stage() {
    mkdir -p "$(dirname "$1")"
    printf '%s\n' "$2" > "$1"
    git add -f -- "$1"
}

# expect STATUS DESCRIPTION ARGS... - run the checker and compare its exit status.
expect() {
    wanted=$1
    description=$2
    shift 2
    status=0
    sh "$checker" "$@" > "$work/out" 2>&1 || status=$?
    if [ "$status" -eq "$wanted" ]; then
        passed=$((passed + 1))
    else
        failures=$((failures + 1))
        printf 'FAILED: %s (wanted exit %s, got %s)\n' "$description" "$wanted" "$status"
        sed 's/^/    | /' "$work/out"
    fi
}

# shellcheck disable=SC1003
backslash='\'
dashes='-----'
filler='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'

# --- content that is fine ------------------------------------------------------------
new_repo
stage notes.md "Push to you@linux-host.example.org from C:${backslash}Users${backslash}you${backslash}Contoso."
stage more.md 'Library: https://contoso.sharepoint.com/sites/team. Test address 192.0.2.10, version 10.0.19041.'
stage clone.md 'git clone git@github.com:example/onedrive-pinned-sync.git into /home/you/src'
expect 0 'stand-ins are accepted' --staged

# --- generic rules ---------------------------------------------------------------------
new_repo
stage a.txt "host $(printf '%s.%s.%s.%s' 10 20 30 40)"
expect 1 'a private 10.x address is refused' --staged

new_repo
stage a.txt "host $(printf '%s.%s.%s.%s' 192 168 1 20):22"
expect 1 'a private 192.168.x address is refused' --staged

new_repo
stage a.txt "write to $(printf '%s@%s' alice mail.fabrikam.net)"
expect 1 'a real-looking e-mail address is refused' --staged

new_repo
stage a.txt "open https://$(printf '%s.%s.com' fabrikam sharepoint)/sites/x"
expect 1 'a tenant host name is refused' --staged

new_repo
stage a.txt "$(printf 'C:%sUsers%salice%sDocuments' "$backslash" "$backslash" "$backslash")"
expect 1 'a Windows home folder is refused' --staged

new_repo
stage a.txt "$(printf '/%s/%s/work' home alice)"
expect 1 'a Linux home folder is refused' --staged

new_repo
stage a.txt "$(printf '%sBEGIN OPENSSH PRIVATE KEY%s' "$dashes" "$dashes")"
expect 1 'private key material is refused' --staged

new_repo
stage a.txt "$(printf 'token gh%s_%s' p "$filler")"
expect 1 'an access token is refused' --staged

new_repo
stage a.json "$(printf '{ "%s": "%s" }' refresh_token "$filler")"
expect 1 'a stored sign-in secret is refused' --staged

# --- file names -----------------------------------------------------------------------
new_repo
stage windows/config.json '{}'
expect 1 'a config file is refused by name' --staged

new_repo
stage keys/id_ed25519.pub 'ssh-ed25519 AAAA'
expect 1 'a key file is refused by name' --staged

# --- the local deny-list --------------------------------------------------------------
new_repo
stage a.txt 'Synced from the Fabrikam Robotics library.'
expect 0 'an unlisted name passes without a deny-list' --staged
printf '%s\n' '# my organization' '' 'fabrikam robotics' > .hygiene-denylist
expect 1 'a deny-listed phrase is refused, whatever its case' --staged

new_repo
printf '%s\n' 'fabrikam' > .hygiene-denylist
stage docs/fabrikam-notes.md 'nothing special'
expect 1 'a deny-listed word in a file name is refused' --staged

new_repo
printf '%s\n' 'test author' > .hygiene-denylist
stage a.txt 'nothing special'
expect 1 'a deny-listed commit author is refused' --staged

new_repo
printf '%s\n' '# only comments' '   ' > .hygiene-denylist
stage a.txt 'nothing special'
expect 0 'a deny-list with no words changes nothing' --staged

# --- commit messages -------------------------------------------------------------------
new_repo
printf '%s\n' 'Add the pinned-files check' '' 'Co-Authored-By: Helper <noreply@anthropic.com>' > "$work/message"
expect 0 'an ordinary commit message passes' --message "$work/message"

printf '%s\n' "Fix path for $(printf '/%s/%s' home alice)" > "$work/message"
expect 1 'a commit message with a home folder is refused' --message "$work/message"

printf '%s\n' 'fabrikam' > .hygiene-denylist
printf '%s\n' 'Works with the Fabrikam library' > "$work/message"
expect 1 'a commit message with a deny-listed word is refused' --message "$work/message"

# --- tracked files and history ---------------------------------------------------------
new_repo
stage a.txt 'nothing special'
git commit -q -m 'First commit'
expect 0 'a clean repository passes the full check' --tracked --history

stage b.txt "host $(printf '%s.%s.%s.%s' 172 16 5 5)"
git commit -q --no-verify -m 'Second commit'
expect 1 'private content in a tracked file is refused' --tracked
expect 0 'history is judged on its messages alone' --history

new_repo
stage a.txt 'nothing special'
git commit -q --no-verify -m "Moved from $(printf '/%s/%s' home alice)"
expect 1 'private content in an old commit message is refused' --history

# --- usage -----------------------------------------------------------------------------
new_repo
expect 2 'an unknown option is a usage error' --everything
expect 2 'no option is a usage error'

printf '%s passed, %s failed\n' "$passed" "$failures"
[ "$failures" -eq 0 ]
