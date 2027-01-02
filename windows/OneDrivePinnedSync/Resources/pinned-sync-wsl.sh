#!/bin/sh
# onedrive-pinned-sync helper for the Linux distribution inside WSL.
#
# The Windows side feeds this file to "sh -s", after one line that sets the request and
# its values (set -- <request> <values>), and reads the lines that start with @@ as
# name=value results. Nothing but that fixed command crosses wsl.exe's command line.
# (Before the "set" line comes one that does nothing, ": 2>/dev/null". It takes the blow
# if Windows put a byte order mark at the very start of what it sent.) After the "set"
# line there can be lines that set PINNED_SYNC_ values, which are described where they
# are used.
#
# The script keeps one folder per configuration under ~/.config/onedrive-pinned-sync,
# holding that configuration's SSH key and the accepted identity of its Linux host. It
# never asks a question and never reads the terminal. On this computer it writes nowhere
# else, and the requests that only look (probe, inspect) write nothing at all. The one
# exception is the request "install", which is only made after the person has agreed.
#
# Setup:
#
#   probe                                  which of the needed tools are installed
#   key     NAME                           make the key if there is none; print the public half
#   scan    NAME HOST PORT                 fetch the host's key; print its fingerprint
#   trust   NAME                           accept the key that scan fetched
#   login   NAME HOST PORT USER            test the sign-in and what the key may do
#   inspect NAME HOST PORT USER WINPATH    report everything the status check needs
#   remove  NAME                           delete the configuration's folder
#   install PACKAGE...                     as root: install packages this tool needs, with apt-get
#
# The VPN add-on. These run as root, because a tunnel needs root; what they keep is in
# root's own folder of the same kind, and is readable by root only.
#
#   vpn-probe  NAME                        is OpenVPN there, is there a tunnel device, is a profile stored
#   vpn-store  NAME PROFILE LOGIN KEYPASS  store the profile and what it needs to sign in (each as
#                                          base64, or - for none)
#   vpn-hold   NAME ADDRESS SECONDS        bring the tunnel up with a route to ADDRESS and nothing else,
#                                          and keep it up until standard input closes, "release"
#                                          arrives on it, or SECONDS have passed; then take it down
#   vpn-remove NAME                        delete what vpn-store stored
#
# The push. Each of these runs rsync against the destination folder on the Linux host. The
# Windows side decides what is copied and what is deleted, and hands that over as files in
# a working folder (RUN); SOURCE is the folder being copied. Both are Windows paths.
#
#   compare NAME HOST PORT USER RUN                    dry run: are the marker file and the list at the
#                                                      destination the ones this computer expects
#   mark    NAME HOST PORT USER RUN                    record at the destination that a push has started
#   delete  NAME HOST PORT USER RUN LIMIT real|dry     delete the files named in RUN/gone.rules, and no others
#   send    NAME HOST PORT USER RUN SOURCE files|content|again|fresh real|dry
#                                                      copy the files named in RUN/files.list (or again.list,
#                                                      or fresh.list)
#   audit   NAME HOST PORT USER RUN SOURCE quick|content
#                                                      dry run: what rsync makes of every file in the list
#   extras  NAME HOST PORT USER RUN SOURCE             dry run: what is at the destination and not in the source
#   finish  NAME HOST PORT USER RUN                    put the list and the record of the push at the destination
#
# PINNED_SYNC_VIA, if set, is the address at which the Linux host is reached through the
# tunnel. Requests then connect to that address, and still hold the host to the identity
# that was accepted under its name.
#
# Exit codes: 0 done, 1 failed, 3 the host did not answer, 64 an argument cannot be used.
# For the push requests, 0 means that rsync was run; how that went is in the answer.
#
# A note on connections. An SSH server counts the connections from a computer that end
# without a sign-in, or with a refused one, and turns that computer away for a while when
# there are many in a short time (OpenSSH 9.8 and later do this out of the box). So this
# script connects as little as it can: checking a configuration that works makes no such
# connection at all, and fetching a host's identity normally makes one.

set -u
# No value here is ever meant as a pattern for file names.
set -f

# Set to 1 by a Windows side that keeps its end of standard input open for as long as it
# is there. rsync is then ended as soon as that end closes: when the tool is stopped with
# Ctrl+C, when its window is closed, or when a scheduled run is ended. Without this,
# rsync would carry on inside the Linux distribution with nobody reading what it says.
GUARD=${PINNED_SYNC_GUARD:-}

# The number of the form of setup on the Linux host that this version of the tool makes;
# empty when the Windows side gave none. The setup commands leave the same number in the
# destination folder, in .pinned-sync/host, so a dry run can tell whether the commands
# that were run there are the current ones.
HOST_SETUP=${PINNED_SYNC_HOST_SETUP:-}
case "$HOST_SETUP" in
    *[!0-9]*) HOST_SETUP='' ;;
esac

# The address of the Linux host through the VPN tunnel; empty when no tunnel is in use.
VIA=${PINNED_SYNC_VIA:-}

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
    # Where to connect: the host itself, or its address through the tunnel.
    CONNECT=$HOST
    if [ -n "$VIA" ]; then
        use_address "$VIA"
        CONNECT=$VIA
    fi
    case "$CONNECT" in
        *:*) RSYNC_HOST="[$CONNECT]" ;;
        *) RSYNC_HOST=$CONNECT ;;
    esac
}

# An IP address, written out: nothing that has to be looked up, and nothing a shell or
# a program could take for an option.
use_address() {
    case "$1" in
        '' | [!0-9A-Fa-f]* | *[!0-9A-Fa-f.:]*) fail "This is not an address that can be used: $1" 64 ;;
    esac
    case "$1" in
        *.* | *:*) ;;
        *) fail "This is not an address that can be used: $1" 64 ;;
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
    # Through the tunnel the host is reached by address. It must still show the identity
    # that was accepted for it under its name.
    [ -z "$VIA" ] || SSH_OPTIONS="$SSH_OPTIONS -o HostKeyAlias=$KNOWN_AS"
}

make_folder() {
    mkdir -p "$DIR" || fail "Could not create $DIR"
    chmod 700 "$STATE_ROOT" "$DIR" || fail "Could not protect $DIR"
}

# A small folder that is offered to the Linux host in a dry run when the sign-in is
# tested. One file holds the configuration's name, as the marker file in a prepared
# destination folder does; the other holds the number of the setup the host should have.
# It is kept, so that a test of the sign-in has nothing to write.
make_probe() {
    mkdir -p "$DIR/probe/.pinned-sync" || fail "Could not create $DIR/probe"
    printf '%s\n' "$NAME" > "$DIR/probe/.pinned-sync/target" || fail "Could not write into $DIR/probe"
    if [ -n "$HOST_SETUP" ]; then
        printf '%s\n' "$HOST_SETUP" > "$DIR/probe/.pinned-sync/host" || fail "Could not write into $DIR/probe"
    else
        rm -f "$DIR/probe/.pinned-sync/host"
    fi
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
    # Where this is there, the Windows side can offer to install what is missing.
    if command -v apt-get >/dev/null 2>&1; then
        say manager apt-get
    fi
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
#
# And, when LOGIN is ok, SETUP to one of:
#   current       the commands that were run on the Linux host are the ones this version
#                 of the tool shows
#   old           they are earlier ones, or the host has no record of which they were
#   unknown       it cannot be told from here yet (the folder for the dry run was made
#                 by an earlier version of this tool; "pinned-sync ssh" renews it)
try_login() {
    LOGIN=failed
    SETUP=unknown
    ssh_options

    # An ordinary command must be refused: the key is meant to do nothing but rsync. The
    # command does a sum, so the answer below can only come from a shell that really ran
    # it, not from a message that repeats the request. ("true" would prove nothing:
    # rrsync accepts it as a connection test.)
    # shellcheck disable=SC2086,SC2016 # the options are meant to be split; the sum is for the far side
    said=$(ssh -n $SSH_OPTIONS -p "$PORT" -l "$ACCOUNT" "$CONNECT" 'echo pinned-sync-shell-$((40+2))' 2>&1)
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
            if [ -n "$HOST_SETUP" ] && [ "$(cat "$DIR/probe/.pinned-sync/host" 2>/dev/null)" = "$HOST_SETUP" ]; then
                SETUP=current
                if printf '%s\n' "$said" | grep -q '^item=\.pinned-sync/host$'; then
                    SETUP=old
                fi
            fi
        fi
    fi
}

do_login() {
    [ -s "$DIR/id_ed25519" ] || fail 'There is no key for this configuration inside WSL yet.'
    [ -s "$DIR/known_hosts" ] || fail "The Linux host's identity has not been accepted yet."
    make_probe
    try_login
    say login "$LOGIN"
    say hostsetup "$SETUP"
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
            say hostsetup "$SETUP"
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

# ---- Putting right what is missing ------------------------------------------------------

# Runs apt-get and passes on what it says as notes, so that the Windows side can show that
# something is happening. The last line is apt-get's exit code, under the name given as
# the first value.
run_apt() {
    result=$1
    shift
    {
        apt-get -o DPkg::Lock::Timeout=120 "$@" 2>&1
        printf '@@%s=%s\n' "$result" "$?"
    } | while IFS= read -r line; do
        case "$line" in
            "@@$result="*) printf '%s\n' "$line" ;;
            '') ;;
            *) say note "$line" ;;
        esac
    done
}

# Installs packages this tool needs inside the Linux distribution, and no others. It has
# to be run as root: from Windows, "wsl.exe --user root" is root without a password. Only
# apt-get is used, because that is the one package manager this has been tried with.
do_install() {
    for package in "$@"; do
        case "$package" in
            rsync | openssh-client | openvpn) ;;
            *) fail "This is not a package this tool installs: $package" 64 ;;
        esac
    done
    [ "$(id -u)" = 0 ] || fail 'Packages can only be installed as root inside the Linux distribution.'
    command -v apt-get >/dev/null 2>&1 ||
        fail 'This Linux distribution has no apt-get. Install the packages with its own package manager.'

    DEBIAN_FRONTEND=noninteractive
    export DEBIAN_FRONTEND
    # The lists of packages first: a distribution that was only just set up has none. If
    # one of its sources is out of reach, installing is tried all the same.
    run_apt refreshed update
    run_apt installed install -y --no-install-recommends "$@"
}

# ---- The VPN add-on ---------------------------------------------------------------------

need_root() {
    [ "$(id -u)" = 0 ] || fail 'The VPN tunnel is handled as root inside the Linux distribution.'
}

# What the VPN requests keep is in the home folder of the account they run as, which is
# root: always in .config there, whatever settings folder the environment may name. (The
# environment can be that of the account that asked.)
need_vpn_home() {
    need_home
    STATE_ROOT="$HOME/.config/onedrive-pinned-sync"
}

# Whether a process is there and running (not one that has ended and is waiting to be
# collected).
alive() {
    [ -d "/proc/$1" ] && ! grep -q '^State:[[:space:]]*Z' "/proc/$1/status" 2>/dev/null
}

# Decodes one stored value into a file that only root can read; "-" removes the file.
store_value() {
    if [ "$1" = - ]; then
        rm -f "$2"
        return 0
    fi
    case "$1" in
        *[!A-Za-z0-9+/=]*) fail 'A value for the VPN did not arrive whole.' 64 ;;
    esac
    ( umask 077 && printf '%s' "$1" | base64 -d > "$2.new" ) || fail "Could not write $2"
    mv -f "$2.new" "$2" || fail "Could not write $2"
    chmod 600 "$2"
}

do_vpn_probe() {
    root=no
    [ "$(id -u)" != 0 ] || root=yes
    say root "$root"
    program=$(command -v openvpn 2>/dev/null) || program=''
    say openvpn "$program"
    if [ -n "$program" ]; then
        say version "$(openvpn --version 2>/dev/null | head -n 1 | cut -c1-80)"
    fi
    # WSL 1 has no such device; WSL 2 does.
    if [ -c /dev/net/tun ]; then say tun yes; else say tun no; fi
    for part in conf auth keypass; do
        if [ -s "$DIR/vpn.$part" ]; then say "$part" yes; else say "$part" no; fi
    done
    say probe complete
}

do_vpn_store() {
    need_root
    mkdir -p "$DIR" || fail "Could not create $DIR"
    chmod 700 "$STATE_ROOT" "$DIR" || fail "Could not protect $DIR"
    store_value "$1" "$DIR/vpn.conf"
    store_value "$2" "$DIR/vpn.auth"
    store_value "$3" "$DIR/vpn.keypass"
    [ -s "$DIR/vpn.conf" ] || fail 'The VPN profile is empty.'
    say stored yes
}

do_vpn_remove() {
    need_root
    found=absent
    for part in conf auth keypass log pid; do
        if [ -e "$DIR/vpn.$part" ]; then
            found=yes
            rm -f "$DIR/vpn.$part" || fail "Could not delete $DIR/vpn.$part"
        fi
    done
    rmdir "$DIR" 2>/dev/null || true
    say removed "$found"
}

# Ends an OpenVPN that this script started for this configuration, if one is still there.
stop_tunnel() {
    old=$(cat "$DIR/vpn.pid" 2>/dev/null)
    case "$old" in
        '' | *[!0-9]*) rm -f "$DIR/vpn.pid"; return 0 ;;
    esac
    if alive "$old" && [ "$(cat "/proc/$old/comm" 2>/dev/null)" = openvpn ]; then
        kill -TERM "$old" 2>/dev/null
        waited=0
        while alive "$old" && [ "$waited" -lt 10 ]; do
            sleep 1
            waited=$((waited + 1))
        done
        ! alive "$old" || kill -KILL "$old" 2>/dev/null
    fi
    rm -f "$DIR/vpn.pid"
}

# Why the tunnel did not come up, going by what OpenVPN wrote, and the last of what it wrote.
tunnel_reasons() {
    cause=unknown
    if grep -q 'AUTH_FAILED' "$DIR/vpn.log" 2>/dev/null; then cause=login
    elif grep -qi 'private key password verification failed\|bad decrypt\|Error: private key password' "$DIR/vpn.log" 2>/dev/null; then cause=keypass
    elif grep -qi "neither stdin nor stderr are a tty\|can't ask for" "$DIR/vpn.log" 2>/dev/null; then cause=asks
    elif grep -qi 'Cannot open TUN/TAP dev\|Cannot allocate TUN/TAP dev\|TUNSETIFF' "$DIR/vpn.log" 2>/dev/null; then cause=device
    elif grep -q 'Options error' "$DIR/vpn.log" 2>/dev/null; then cause=profile
    elif grep -qi 'TLS key negotiation failed\|TLS handshake failed\|Connection refused\|Network is unreachable\|Cannot resolve host address\|RESOLVE:\|connect-retry-max' "$DIR/vpn.log" 2>/dev/null; then cause=server
    fi
    say cause "$cause"
    # Without the time at the front of each line.
    sed 's/^[0-9][0-9-]* [0-9:]* //' "$DIR/vpn.log" 2>/dev/null | details
}

# Brings the tunnel up and keeps it until the Windows side lets go of it.
#
# OpenVPN is given the stored profile, and on top of it: no routes and no name servers
# from the VPN server (--route-nopull), one route, to the address of the Linux host, and
# no programs to run (--script-security 1). So nothing but the push goes through the
# tunnel, and the rest of the computer's network stays as it is.
#
# It is kept up while standard input (number 3, see the last line of this file) stays
# open and no line "release" arrives on it. So it comes down when the push is over, and
# also when the tool is stopped or goes away. SECONDS is a last resort on top of that.
do_vpn_hold() {
    address=$1
    limit=$2
    need_root
    command -v openvpn >/dev/null 2>&1 || fail 'OpenVPN is not installed inside the Linux distribution.'
    [ -c /dev/net/tun ] || fail 'This Linux distribution has no tunnel device (/dev/net/tun). The VPN add-on needs WSL 2.'
    [ -s "$DIR/vpn.conf" ] || fail 'No VPN profile is stored for this configuration inside the Linux distribution.'

    stop_tunnel
    ( umask 077 && : > "$DIR/vpn.log" ) || fail "Could not write $DIR/vpn.log"

    set -- --config "$DIR/vpn.conf" --script-security 1 --route-nopull --auth-retry none --verb 3
    case "$address" in
        *:*) set -- "$@" --route-ipv6 "$address/128" ;;
        *) set -- "$@" --route "$address" 255.255.255.255 ;;
    esac
    [ ! -s "$DIR/vpn.auth" ] || set -- "$@" --auth-user-pass "$DIR/vpn.auth"
    [ ! -s "$DIR/vpn.keypass" ] || set -- "$@" --askpass "$DIR/vpn.keypass"

    openvpn "$@" >> "$DIR/vpn.log" 2>&1 </dev/null 3<&- &
    tunnel=$!
    echo "$tunnel" > "$DIR/vpn.pid"
    trap 'stop_tunnel' EXIT
    trap 'exit 1' INT TERM HUP

    # Up to a minute and a quarter for it to connect.
    state=slow
    waited=0
    while [ "$waited" -lt 75 ]; do
        if grep -q 'Initialization Sequence Completed' "$DIR/vpn.log" 2>/dev/null; then
            state=up
            break
        fi
        if ! alive "$tunnel"; then
            state=ended
            break
        fi
        sleep 1
        waited=$((waited + 1))
    done
    if [ "$state" != up ]; then
        say vpn failed
        say ended "$state"
        tunnel_reasons
        return 0
    fi
    say vpn up
    say waited "$waited"

    # Keep it until the Windows side lets go, OpenVPN ends by itself, or time is up.
    flag="$DIR/vpn.release"
    rm -f "$flag"
    (
        while IFS= read -r line <&3; do
            [ "$line" != release ] || break
        done
        : > "$flag"
    ) >/dev/null 2>&1 &
    watch=$!
    how=released
    kept=0
    while [ ! -e "$flag" ]; do
        if ! alive "$tunnel"; then
            how=ended
            break
        fi
        if [ "$kept" -ge "$limit" ]; then
            how=expired
            break
        fi
        sleep 1
        kept=$((kept + 1))
    done
    kill "$watch" 2>/dev/null
    rm -f "$flag"
    stop_tunnel
    say vpn down
    say how "$how"
}

# ---- The push --------------------------------------------------------------------------

# Turns a Windows path into the path the same folder has inside this Linux distribution,
# and leaves it in FOLDER. The first value says what the folder is, for the message.
use_folder() {
    command -v wslpath >/dev/null 2>&1 || fail 'This Linux distribution has no wslpath command, so it cannot find a Windows folder.'
    FOLDER=$(wslpath -u "$2" 2>/dev/null) || FOLDER=''
    case "$FOLDER" in
        /*) ;;
        *) fail "The Linux distribution cannot find $1: $2" ;;
    esac
    [ -d "$FOLDER" ] || fail "The Linux distribution cannot see $1: $2"
}

# What every push request starts with: the configuration, its key, and the working folder.
use_push() {
    need_home
    use_name "$1"
    use_target "$2" "$3"
    use_account "$4"
    [ -s "$DIR/id_ed25519" ] || fail 'There is no key for this configuration inside WSL yet.'
    [ -s "$DIR/known_hosts" ] || fail "The Linux host's identity has not been accepted yet."
    use_folder 'the folder this tool keeps its working files in' "$5"
    RUN=$FOLDER
    ssh_options
    REMOTE_SHELL="ssh $SSH_OPTIONS -p $PORT -l $ACCOUNT"
}

use_source() {
    use_folder 'the folder to copy' "$1"
    SOURCE=$FOLDER
}

need_file() {
    [ -f "$1" ] || fail "A working file for this step is missing: $1"
}

# Runs rsync and passes on what it says, as it says it. The lines rsync writes about a
# file start with @@ already (see --out-format in the requests below); anything else that
# rsync or ssh says is passed on as a note. The last line is rsync's exit code, under the
# name given as the first value.
#
# LC_ALL=C makes rsync write every byte of a file name that is not plain ASCII as \#ooo.
# So a name can never break a line or pass for a line of ours, and the Windows side can
# turn it back into exactly the name it was.
#
# Where the Windows side stands guard (see GUARD above), rsync runs beside a small loop
# that reads what is left of standard input, which is nothing until it closes. Then rsync
# is asked to stop. It closes its connection properly, so that the Linux host is not left
# waiting, and with --partial the host keeps what it had received of a file.
run_rsync() {
    result=$1
    shift
    {
        if [ "$GUARD" = 1 ]; then
            LC_ALL=C rsync --outbuf=L "$@" 2>&1 3<&- &
            job=$!
            (
                while IFS= read -r line <&3; do :; done
                kill -TERM "$job" 2>/dev/null
            ) >/dev/null 2>&1 &
            watch=$!
            wait "$job"
            code=$?
            kill "$watch" 2>/dev/null
            wait "$watch" 2>/dev/null
        else
            LC_ALL=C rsync --outbuf=L "$@" 2>&1
            code=$?
        fi
        printf '@@%s=%s\n' "$result" "$code"
    } | while IFS= read -r line; do
        case "$line" in
            '@@item='* | '@@extra='* | '@@proof='* | "@@$result="*) printf '%s\n' "$line" ;;
            '') ;;
            *) say note "$line" ;;
        esac
    done
}

# Nothing is written. The working folder holds a copy of the marker file a prepared
# destination has, and of the list this computer sent with its last push. rsync reports
# each as unchanged, new or different at the destination; with -ii it reports the
# unchanged ones too, so "the same" is something the Linux host said, not an absence.
do_compare() {
    need_file "$RUN/check/.pinned-sync/target"
    run_rsync rsync -n -ii -r -c --timeout=60 --out-format='@@item=%i %n' \
        -e "$REMOTE_SHELL" "$RUN/check/" "$RSYNC_HOST:"
}

# Writes the status file, which says from now on that a push is under way, and makes the
# folder rsync keeps a file in while it is arriving. That folder is emptied: what is in it
# was left by a push that was cut short. The rules name those two things; everything else
# at the destination is excluded, which for rsync also means: not to be deleted.
do_mark() {
    need_file "$RUN/begin/.pinned-sync/status"
    [ -d "$RUN/begin/.pinned-sync/tmp" ] || fail "A working folder for this step is missing: $RUN/begin/.pinned-sync/tmp"
    run_rsync rsync -r --delete --chmod=D755,F644 --timeout=60 \
        --include='/.pinned-sync/' --include='/.pinned-sync/status' \
        --include='/.pinned-sync/tmp/' --include='/.pinned-sync/tmp/**' --exclude='*' \
        --out-format='@@item=%i %n' -e "$REMOTE_SHELL" "$RUN/begin/" "$RSYNC_HOST:"
}

# Deletes, at the destination, the files that gone.rules names, and a folder on the way to
# one if that leaves it empty. Four things keep it to that:
#   - rsync is given an empty folder as its source, so it has nothing to copy, and the
#     only things it considers are the ones a rule includes;
#   - the last rule excludes everything else, and it is on the command line, so it holds
#     even if the file of rules is empty or cannot be made sense of;
#   - the folder this tool keeps at the destination is excluded before any other rule;
#   - --max-delete stops the Linux host at the number of deletions that was worked out.
# (--from0 has to come before --include-from: rsync reads the file as soon as it meets
# that option.)
do_delete() {
    limit=$1
    mode=$2
    need_file "$RUN/gone.rules"
    empty="$DIR/empty"
    mkdir -p "$empty" || fail "Could not create $empty"
    [ -z "$(ls -A "$empty" 2>/dev/null)" ] || fail "$empty is not empty. Delete what is in it, then try again."

    set -- -r --delete "--max-delete=$limit" --timeout=120 --exclude='/.pinned-sync/' \
        --from0 "--include-from=$RUN/gone.rules" --exclude='*' \
        --out-format='@@item=%i %n' -e "$REMOTE_SHELL" "$empty/" "$RSYNC_HOST:"
    [ "$mode" = real ] || set -- -n "$@"
    run_rsync rsync "$@"
}

# Copies the files in the list, and only those: rsync is not told to look through the
# source folder, it is handed names. Every name in the list starts with "./", because
# rsync takes a line that starts with # or ; for a comment. A file is complete at the
# destination or not there at all: while it arrives it is kept in .pinned-sync/tmp.
#
# With "files", rsync leaves alone a file that has the same size and time of last change
# at the destination. With "content" it compares the content instead (-c), for which both
# computers read every file. "again" is for the files in again.list, of which the copy may
# hold another version of the very same size: -I makes rsync send them regardless.
#
# "fresh" is for the files in fresh.list: the ones the copy did not hold after the last
# push that completed. If sending one of them is cut off, the Linux host keeps what it
# had received, under the file's own name (--partial), and the next push sends only the
# rest. That is not done for a file that replaces an older version: the older version
# stays whole until the new one is.
#
# (--timeout is how long rsync puts up with a connection on which nothing moves. While a
# computer reads a large file to compare its content, nothing does, so that gets longer.)
do_send() {
    which=$1
    mode=$2
    list=files
    case "$which" in
        again | fresh) list=$which ;;
    esac
    quiet=180
    [ "$which" != content ] || quiet=3600
    need_file "$RUN/$list.list"
    set -- --from0 "--files-from=$RUN/$list.list" -t -O --chmod=D755,F644 "--timeout=$quiet" \
        --out-format='@@item=%i %n' -e "$REMOTE_SHELL" "$SOURCE/" "$RSYNC_HOST:"
    case "$which" in
        again) set -- -I "$@" ;;
        content) set -- -c "$@" ;;
        fresh) set -- --partial "$@" ;;
    esac
    if [ "$mode" = real ]; then
        set -- --temp-dir=.pinned-sync/tmp "$@"
    else
        set -- -n "$@"
    fi
    run_rsync rsync "$@"
}

# Nothing is written. rsync is asked what it would do about each file in the list, and
# with -ii it answers for every one of them, also the ones it would leave alone. So the
# Windows side can require an answer of "the same" for each file it expects in the copy.
# "quick" compares size and time of last change; "content" compares the content, which
# has both computers read every file.
do_audit() {
    depth=$1
    quiet=180
    [ "$depth" = quick ] || quiet=3600
    need_file "$RUN/files.list"
    set -- -n -ii --from0 "--files-from=$RUN/files.list" -t "--timeout=$quiet" \
        --out-format='@@item=%i %n' -e "$REMOTE_SHELL" "$SOURCE/" "$RSYNC_HOST:"
    [ "$depth" = quick ] || set -- -c "$@"
    run_rsync rsync "$@"
}

# Nothing is written, and nothing is deleted: this is a dry run (-n), and its only use is
# the list it prints of what is at the destination and not in the source. The names this
# configuration skips are excluded from the source, and --delete-excluded has rsync list
# them too when they are at the destination. The folder this tool keeps there is protected.
do_extras() {
    need_file "$RUN/skip.rules"
    run_rsync rsync -n -r --delete --delete-excluded --filter='P /.pinned-sync/' \
        --from0 "--exclude-from=$RUN/skip.rules" --timeout=180 \
        --out-format='@@extra=%i %n' -e "$REMOTE_SHELL" "$SOURCE/" "$RSYNC_HOST:"
}

# Puts the list of what the copy holds, and the status file that says the push is
# complete, at the destination: the list first, so that the status never speaks of a list
# that is not there yet (rsync sends files in the order of their names). Then the Linux
# host is asked, in a dry run that compares content, whether it now holds exactly those
# two files.
do_finish() {
    need_file "$RUN/finish/.pinned-sync/manifest"
    need_file "$RUN/finish/.pinned-sync/status"
    run_rsync rsync -r --chmod=D755,F644 --timeout=120 \
        --include='/.pinned-sync/' --include='/.pinned-sync/manifest' --include='/.pinned-sync/status' --exclude='*' \
        --out-format='@@item=%i %n' -e "$REMOTE_SHELL" "$RUN/finish/" "$RSYNC_HOST:"
    run_rsync proved -n -ii -r -c --timeout=120 \
        --include='/.pinned-sync/' --include='/.pinned-sync/manifest' --include='/.pinned-sync/status' --exclude='*' \
        --out-format='@@proof=%i %n' -e "$REMOTE_SHELL" "$RUN/finish/" "$RSYNC_HOST:"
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
        install)
            [ $# -ge 1 ] || fail 'install needs the names of the packages.' 64
            do_install "$@"
            ;;
        vpn-probe | vpn-remove)
            [ $# -eq 1 ] || fail "$verb needs a configuration name." 64
            need_vpn_home
            use_name "$1"
            if [ "$verb" = vpn-probe ]; then do_vpn_probe; else do_vpn_remove; fi
            ;;
        vpn-store)
            [ $# -eq 4 ] || fail 'vpn-store needs a configuration name, a profile, a sign-in and a key password.' 64
            need_vpn_home
            use_name "$1"
            do_vpn_store "$2" "$3" "$4"
            ;;
        vpn-hold)
            [ $# -eq 3 ] || fail 'vpn-hold needs a configuration name, an address and a number of seconds.' 64
            need_vpn_home
            use_name "$1"
            use_address "$2"
            case "$3" in
                '' | *[!0-9]*) fail "This number of seconds cannot be used: $3" 64 ;;
            esac
            do_vpn_hold "$2" "$3"
            ;;
        compare | mark | finish)
            [ $# -eq 5 ] || fail "$verb needs a configuration name, a host, a port, an account and a working folder." 64
            use_push "$@"
            case "$verb" in
                compare) do_compare ;;
                mark) do_mark ;;
                *) do_finish ;;
            esac
            ;;
        delete)
            [ $# -eq 7 ] || fail 'delete needs a configuration name, a host, a port, an account, a working folder, a limit and a mode.' 64
            case "$6" in
                '' | *[!0-9]*) fail "This limit cannot be used: $6" 64 ;;
            esac
            case "$7" in
                real | dry) ;;
                *) fail "This mode cannot be used: $7" 64 ;;
            esac
            use_push "$@"
            do_delete "$6" "$7"
            ;;
        send)
            [ $# -eq 8 ] || fail 'send needs a configuration name, a host, a port, an account, a working folder, a source folder, a list and a mode.' 64
            case "$7" in
                files | content | again | fresh) ;;
                *) fail "This list cannot be used: $7" 64 ;;
            esac
            case "$8" in
                real | dry) ;;
                *) fail "This mode cannot be used: $8" 64 ;;
            esac
            use_push "$@"
            use_source "$6"
            do_send "$7" "$8"
            ;;
        audit)
            [ $# -eq 7 ] || fail 'audit needs a configuration name, a host, a port, an account, a working folder, a source folder and a depth.' 64
            case "$7" in
                quick | content) ;;
                *) fail "This depth cannot be used: $7" 64 ;;
            esac
            use_push "$@"
            use_source "$6"
            do_audit "$7"
            ;;
        extras)
            [ $# -eq 6 ] || fail 'extras needs a configuration name, a host, a port, an account, a working folder and a source folder.' 64
            use_push "$@"
            use_source "$6"
            do_extras
            ;;
        *)
            fail "Unknown request: $verb" 64
            ;;
    esac
}

# The commands above must not read this file when it arrives on standard input, so they
# get none. What standard input was is kept as number 3, for the guard in run_rsync. The
# two commands are on one line so that the shell has read all of this file before it
# runs the first of them, and nothing is left in the pipe for that guard to mistake.
main "$@" 3<&0 </dev/null; exit "$?"
