#!/bin/sh
# onedrive-pinned-sync helper for the Linux distribution inside WSL.
#
# The Windows side feeds this file to "sh -s", after one line that sets the request and
# its values (set -- <request> <values>), and reads the lines that start with @@ as
# name=value results. Nothing but that fixed command crosses wsl.exe's command line.
# (Before the "set" line comes one that does nothing, ": 2>/dev/null". It takes the blow
# if Windows put a byte order mark at the very start of what it sent.)
#
# The script keeps one folder per configuration under ~/.config/onedrive-pinned-sync,
# holding that configuration's SSH key and the accepted identity of its Linux host. It
# never asks a question and never reads the terminal. It writes nowhere else, and the
# requests that only look (probe, inspect) write nothing at all.
#
#   probe                                  which of the needed tools are installed
#   key     NAME                           make the key if there is none; print the public half
#   scan    NAME HOST PORT                 fetch the host's key; print its fingerprint
#   trust   NAME                           accept the key that scan fetched
#   login   NAME HOST PORT USER            test the sign-in and what the key may do
#   inspect NAME HOST PORT USER WINPATH    report everything the status check needs
#   remove  NAME                           delete the configuration's folder
#
# Exit codes: 0 done, 1 failed, 3 the host did not answer, 64 an argument cannot be used.
#
# A note on connections. An SSH server counts the connections from a computer that end
# without a sign-in, or with a refused one, and turns that computer away for a while when
# there are many in a short time (OpenSSH 9.8 and later do this out of the box). So this
# script connects as little as it can: checking a configuration that works makes no such
# connection at all, and fetching a host's identity normally makes one.

set -u

say() {
    printf '@@%s=%s\n' "$1" "$2"
}

fail() {
    say error "$1"
    exit "${2:-1}"
}

# Passes on the last few lines of a command's output, read from standard input, as
# detail lines.
details() {
    grep -v '^[[:space:]]*$' | tail -n 3 | while IFS= read -r line; do
        say detail "$line"
    done
}

need_home() {
    if [ -z "${HOME:-}" ]; then
        HOME=$(getent passwd "$(id -un)" 2>/dev/null | cut -d: -f6)
        export HOME
    fi
    [ -n "${HOME:-}" ] || fail 'The Linux distribution did not say where your home folder is.'
    STATE_ROOT="${XDG_CONFIG_HOME:-$HOME/.config}/onedrive-pinned-sync"
}

# Every value is checked again here, although the Windows side has already checked it:
# they end up in file names and on command lines.
use_name() {
    case "$1" in
        '' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) fail "This configuration name cannot be used: $1" 64 ;;
    esac
    NAME=$1
    DIR="$STATE_ROOT/$NAME"
    case "$DIR" in
        *[!A-Za-z0-9._/-]*) fail "The settings folder inside WSL has a path this tool cannot use: $DIR" ;;
    esac
}

use_target() {
    case "$1" in
        '' | [!A-Za-z0-9]* | *[!A-Za-z0-9.:_-]*) fail "This host name cannot be used: $1" 64 ;;
    esac
    case "$2" in
        '' | *[!0-9]*) fail "This port cannot be used: $2" 64 ;;
    esac
    HOST=$1
    PORT=$2
    # The way the host is written in a known_hosts file, and in an rsync destination.
    KNOWN_AS=$HOST
    [ "$PORT" = 22 ] || KNOWN_AS="[$HOST]:$PORT"
    case "$HOST" in
        *:*) RSYNC_HOST="[$HOST]" ;;
        *) RSYNC_HOST=$HOST ;;
    esac
}

use_account() {
    case "$1" in
        '' | [!A-Za-z_]* | *[!A-Za-z0-9._-]*) fail "This account name cannot be used: $1" 64 ;;
    esac
    ACCOUNT=$1
}

# Nothing is taken from ~/.ssh/config or the SSH agent: only this configuration's key is
# offered, and only the host identity that was accepted during setup is trusted.
ssh_options() {
    SSH_OPTIONS="-F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityFile=$DIR/id_ed25519"
    SSH_OPTIONS="$SSH_OPTIONS -o UserKnownHostsFile=$DIR/known_hosts -o GlobalKnownHostsFile=/dev/null"
    SSH_OPTIONS="$SSH_OPTIONS -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o PreferredAuthentications=publickey"
    SSH_OPTIONS="$SSH_OPTIONS -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4"
}

make_folder() {
    mkdir -p "$DIR" || fail "Could not create $DIR"
    chmod 700 "$STATE_ROOT" "$DIR" || fail "Could not protect $DIR"
}

# A small folder that is offered to the Linux host in a dry run when the sign-in is
# tested. Its one file holds the configuration's name, as the marker file in a prepared
# destination folder does. It is kept, so that a test of the sign-in has nothing to write.
make_probe() {
    mkdir -p "$DIR/probe/.pinned-sync" || fail "Could not create $DIR/probe"
    printf '%s\n' "$NAME" > "$DIR/probe/.pinned-sync/target" || fail "Could not write into $DIR/probe"
}

# Makes one connection that stops before any sign-in, and keeps what ssh said in ANSWER.
# With nothing on record about the host, ssh refuses to go on as soon as the host has
# shown its key: so "host key verification failed" means that an SSH server is there.
knock() {
    ANSWER=$(ssh -n -F /dev/null -o BatchMode=yes -o StrictHostKeyChecking=yes \
        -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null \
        -o ConnectTimeout=15 -p "$PORT" "$HOST" true 2>&1)
    printf '%s\n' "$ANSWER" | grep -qi 'host key verification failed'
}

# Turns "type key" lines into the names ssh-keyscan has for those types of key.
scan_names() {
    awk '
        $1 == "ssh-ed25519" { print "ed25519" }
        index($1, "ecdsa-sha2-") == 1 { print "ecdsa" }
        $1 == "ssh-rsa" { print "rsa" }' | sort -u | tr '\n' ',' | sed 's/,$//'
}

# Fetches the host's keys of the given types into a file. One connection for each type.
fetch_keys() {
    ssh-keyscan -T 10 -p "$PORT" -t "$1" "$HOST" 2>/dev/null | grep -v '^#' > "$2"
}

do_probe() {
    for tool in rsync ssh ssh-keygen ssh-keyscan; do
        if command -v "$tool" >/dev/null 2>&1; then
            say tool "$tool"
        fi
    done
    say probe complete
}

do_key() {
    make_folder
    make_probe
    private="$DIR/id_ed25519"
    created=no
    if [ ! -s "$private" ]; then
        rm -f "$private" "$private.pub"
        # No passphrase: the push runs unattended. The Linux host limits what the key may do.
        ssh-keygen -q -t ed25519 -N '' -C "onedrive-pinned-sync:$NAME" -f "$private" >/dev/null 2>&1 ||
            fail 'ssh-keygen could not create a key.'
        created=yes
    fi
    chmod 600 "$private" || fail "Could not protect $private"
    if [ "$(stat -c %a "$private" 2>/dev/null)" != 600 ]; then
        fail "The key file cannot be protected where it is ($private). Keep your Linux home folder on the Linux file system, not on a Windows drive."
    fi

    # The public half is rebuilt from the private key every time, so it cannot drift.
    blob=$(ssh-keygen -y -f "$private" 2>/dev/null | cut -d' ' -f1,2)
    [ -n "$blob" ] || fail 'The key file inside WSL cannot be read.'
    printf '%s onedrive-pinned-sync:%s\n' "$blob" "$NAME" > "$private.pub"

    say created "$created"
    say public "$blob onedrive-pinned-sync:$NAME"
    say fingerprint "$(ssh-keygen -l -f "$private.pub" | cut -d' ' -f2)"
}

do_scan() {
    make_folder
    scanned="$DIR/scan.tmp"
    pending="$DIR/known_hosts.new"
    rm -f "$scanned" "$pending"

    # The keys there is already reason to trust: the one accepted for this configuration,
    # and any that this Linux account has on record from its own connections to the host.
    accepted_key=''
    if [ -s "$DIR/known_hosts" ]; then
        accepted_key=$(awk 'NF >= 3 { print $2 " " $3; exit }' "$DIR/known_hosts")
    fi
    trusted=''
    if [ -f "$HOME/.ssh/known_hosts" ]; then
        trusted=$(ssh-keygen -F "$KNOWN_AS" -f "$HOME/.ssh/known_hosts" 2>/dev/null |
            awk '$1 !~ /^[#@]/ && NF >= 3 { print $2 " " $3 }')
    fi

    # The host is asked for the types of key that matter, which is one connection in the
    # usual case, and for the other types only if it has none of those.
    first=$(printf '%s\n%s\n' "$accepted_key" "$trusted" | scan_names)
    [ -n "$first" ] || first=ed25519
    fetch_keys "$first" "$scanned"
    if [ ! -s "$scanned" ]; then
        rest=''
        for kind in ed25519 ecdsa rsa; do
            case ",$first," in
                *",$kind,"*) ;;
                *) rest="${rest:+$rest,}$kind" ;;
            esac
        done
        [ -z "$rest" ] || fetch_keys "$rest" "$scanned"
    fi
    if [ ! -s "$scanned" ]; then
        rm -f "$scanned"
        if knock; then
            fail "The SSH server at $HOST port $PORT offered no key this tool can use."
        fi
        printf '%s\n' "$ANSWER" | details
        fail "No SSH server answered at $HOST port $PORT." 3
    fi

    # The key accepted before comes first: if the host still shows it, nothing has changed.
    # Next, a key this Linux account already trusts is the best evidence there is. Only
    # the one key chosen here is kept, never the others the host offers.
    accepted=none
    known=none
    chosen=''
    if [ -n "$accepted_key" ]; then
        accepted=changed
        chosen=$(awk -v key="$accepted_key" '($2 " " $3) == key { print; exit }' "$scanned")
        [ -z "$chosen" ] || accepted=same
    fi
    if [ -n "$trusted" ]; then
        known=differ
        match=$(printf '%s\n' "$trusted" | awk '
            NR == FNR { seen[$0] = 1; next }
            (($2 " " $3) in seen) { print; exit }' - "$scanned")
        if [ -n "$match" ]; then
            known=match
            [ -n "$chosen" ] || chosen=$match
        fi
    fi

    # Otherwise one key is put forward for the person to compare, the strongest kind first.
    if [ -z "$chosen" ]; then
        for kind in ssh-ed25519 ecdsa-sha2- ssh-rsa; do
            chosen=$(awk -v kind="$kind" 'index($2, kind) == 1 { print; exit }' "$scanned")
            [ -z "$chosen" ] || break
        done
    fi
    rm -f "$scanned"
    [ -n "$chosen" ] || fail "The SSH server at $HOST port $PORT offered no key this tool can use."

    printf '%s\n' "$chosen" > "$pending"
    chmod 600 "$pending"

    say hostkey "$(ssh-keygen -l -f "$pending" | awk '{ kind = $NF; gsub(/[()]/, "", kind); print kind " " $2 }')"
    say known "$known"
    say accepted "$accepted"
}

do_trust() {
    [ -s "$DIR/known_hosts.new" ] || fail 'There is no fetched key waiting to be accepted. Run the setup again.'
    mv -f "$DIR/known_hosts.new" "$DIR/known_hosts" || fail "Could not write $DIR/known_hosts"
    chmod 600 "$DIR/known_hosts"
    say trusted yes
}

# Sets LOGIN to one of:
#   ok            the key signs in, may only run rsync, and writes into a folder that was
#                 prepared for this configuration
#   denied        the Linux host refused the key
#   unrestricted  the Linux host let the key run an ordinary command
#   marker        rsync works, but the folder it writes into was not prepared for this
#                 configuration
#   hostkey       the host's identity is not the one accepted during setup
#   unreachable   no connection
#   failed        anything else; detail lines say what
try_login() {
    LOGIN=failed
    ssh_options

    # An ordinary command must be refused: the key is meant to do nothing but rsync. The
    # command does a sum, so the answer below can only come from a shell that really ran
    # it, not from a message that repeats the request. ("true" would prove nothing:
    # rrsync accepts it as a connection test.)
    # shellcheck disable=SC2086,SC2016 # the options are meant to be split; the sum is for the far side
    said=$(ssh -n $SSH_OPTIONS -p "$PORT" -l "$ACCOUNT" "$HOST" 'echo pinned-sync-shell-$((40+2))' 2>&1)
    code=$?

    if printf '%s\n' "$said" | grep -q 'pinned-sync-shell-42'; then
        LOGIN=unrestricted
    elif [ "$code" -eq 255 ]; then
        if printf '%s\n' "$said" | grep -qi -e 'host key verification failed' -e 'identification has changed' -e 'host key is known'; then
            LOGIN=hostkey
        elif printf '%s\n' "$said" | grep -qi 'permission denied'; then
            LOGIN=denied
        else
            LOGIN=unreachable
        fi
        printf '%s\n' "$said" | details
    elif [ "$(cat "$DIR/probe/.pinned-sync/target" 2>/dev/null)" != "$NAME" ]; then
        say detail 'The setup inside WSL is not complete.'
    else
        # A dry run that would send one small file. Nothing is written. If the Linux host
        # reports that the file would be new or different, the folder the key writes into
        # is not the one prepared for this configuration.
        said=$(rsync -n -r -c --timeout=30 --out-format='item=%n' \
            -e "ssh $SSH_OPTIONS -p $PORT -l $ACCOUNT" \
            "$DIR/probe/" "$RSYNC_HOST:" 2>&1)
        code=$?
        if [ "$code" -ne 0 ]; then
            printf '%s\n' "$said" | details
        elif printf '%s\n' "$said" | grep -q '^item=\.pinned-sync/target$'; then
            LOGIN=marker
        else
            LOGIN=ok
        fi
    fi
}

do_login() {
    [ -s "$DIR/id_ed25519" ] || fail 'There is no key for this configuration inside WSL yet.'
    [ -s "$DIR/known_hosts" ] || fail "The Linux host's identity has not been accepted yet."
    make_probe
    try_login
    say login "$LOGIN"
}

do_inspect() {
    linux_path=''
    if command -v wslpath >/dev/null 2>&1; then
        linux_path=$(wslpath -u "$1" 2>/dev/null) || linux_path=''
    fi
    say path "$linux_path"
    if [ -n "$linux_path" ] && [ -d "$linux_path" ]; then
        say visible yes
    else
        say visible no
    fi

    have_key=no
    have_hostkey=no
    [ ! -s "$DIR/id_ed25519" ] || have_key=yes
    [ ! -s "$DIR/known_hosts" ] || have_hostkey=yes
    say key "$have_key"
    say identity "$have_hostkey"

    if [ "$have_key" = yes ] && [ "$have_hostkey" = yes ]; then
        # The sign-in test is also the test that the host answers. Looking at the host
        # first would be one more connection that does not sign in.
        try_login
        if [ "$LOGIN" = unreachable ]; then
            say reach no
            say login skipped
        else
            say reach yes
            say login "$LOGIN"
        fi
    else
        if knock; then
            say reach yes
        else
            say reach no
            printf '%s\n' "$ANSWER" | details
        fi
        say login skipped
    fi
}

do_remove() {
    if [ -d "$DIR" ]; then
        if [ -s "$DIR/id_ed25519.pub" ]; then
            say public "$(cat "$DIR/id_ed25519.pub")"
        fi
        rm -rf "$DIR" || fail "Could not delete $DIR"
        say removed yes
    else
        say removed absent
    fi
}

main() {
    verb=${1:-}
    [ $# -eq 0 ] || shift

    case "$verb" in
        probe)
            do_probe
            ;;
        key)
            [ $# -eq 1 ] || fail 'key needs a configuration name.' 64
            need_home
            use_name "$1"
            do_key
            ;;
        scan)
            [ $# -eq 3 ] || fail 'scan needs a configuration name, a host and a port.' 64
            need_home
            use_name "$1"
            use_target "$2" "$3"
            do_scan
            ;;
        trust)
            [ $# -eq 1 ] || fail 'trust needs a configuration name.' 64
            need_home
            use_name "$1"
            do_trust
            ;;
        login)
            [ $# -eq 4 ] || fail 'login needs a configuration name, a host, a port and an account.' 64
            need_home
            use_name "$1"
            use_target "$2" "$3"
            use_account "$4"
            do_login
            ;;
        inspect)
            [ $# -eq 5 ] || fail 'inspect needs a configuration name, a host, a port, an account and a folder.' 64
            need_home
            use_name "$1"
            use_target "$2" "$3"
            use_account "$4"
            do_inspect "$5"
            ;;
        remove)
            [ $# -eq 1 ] || fail 'remove needs a configuration name.' 64
            need_home
            use_name "$1"
            do_remove
            ;;
        *)
            fail "Unknown request: $verb" 64
            ;;
    esac
}

# The commands above must not read the rest of this file when it arrives on standard input.
main "$@" </dev/null
exit "$?"
