# onedrive-pinned-sync: what a push key may run on this Linux host.
#
# The setup commands of onedrive-pinned-sync put this file here and name it in
# ~/.ssh/authorized_keys, as the one thing a push key is allowed to run:
#
#   sh receive NAME DEST RRSYNC KEY
#
# NAME is the configuration, DEST the folder its copy is kept in, RRSYNC the path of the
# rrsync program that comes with rsync, and KEY a word that stands for the key.
#
# It runs rrsync, which lets rsync write into DEST and do nothing else.
#
# Before that, it ends a session that an earlier push with the same key left behind. A
# push that loses its connection leaves rsync waiting here for a computer that is no
# longer there, for a quarter of an hour or more, and rrsync lets only one session at a
# time into the folder. The leftover session is asked to stop, which has rsync keep what
# it had received of a file. rsync then waits for a last word from the other computer,
# which is not coming, so after five seconds what is left of the session is stopped.
#
# A session of another key is left alone: that is another computer at work. Sessions are
# told apart by the last word of the command they were started with, which is why this
# script stays there while rrsync runs. It writes nothing, here or anywhere else.
#
# To renew this file, run the setup commands again. It holds no single quote and no
# exclamation mark, because those commands carry it inside a quoted block.
#
# shellcheck shell=sh

if [ "$#" -ne 4 ]; then
    echo "pinned-sync receive: expected a name, a folder, the path of rrsync and a word for the key." >&2
    exit 64
fi
name=$1
dest=$2
tool=$3
key=$4

# The group of processes a process belongs to: the third value after the name in its
# line of /proc. A session that sshd starts has a group of its own.
group_of() {
    sed "s/^.*) //" "/proc/$1/stat" 2>/dev/null | cut -d" " -f3
}

mine=$(group_of "$$")
if [ -n "$mine" ] && [ -z "$(printf %s "$mine" | tr -d 0-9)" ]; then
    # Every process whose command names this key; of those, the ones that are this
    # script with exactly these values, in another group than this session.
    groups=""
    # shellcheck disable=SC2013 # the names it prints have no spaces in them
    for entry in $(grep -l -F -- "$key" /proc/[0-9]*/cmdline 2>/dev/null); do
        other=${entry#/proc/}
        other=${other%/cmdline}
        # (One of them is the search itself, and is gone by now: hence the braces, which
        # keep the complaint about a file that is not there to themselves.)
        if { tr "\000" " " < "$entry"; } 2>/dev/null | grep -q -F -- "$0 $name $dest $tool $key "; then
            group=$(group_of "$other")
            if [ -n "$group" ] && [ -z "$(printf %s "$group" | tr -d 0-9)" ] && [ "$group" -gt 1 ] && [ "$group" -ne "$mine" ]; then
                case " $groups " in
                    *" $group "*) ;;
                    *) groups="$groups $group" ;;
                esac
            fi
        fi
    done

    # (Written without "--" and without "-s": that is the one form the kill of dash,
    # bash, zsh and busybox all take for a group of processes.)
    for group in $groups; do
        kill -TERM "-$group" 2>/dev/null
    done
    for group in $groups; do
        waited=0
        while kill -0 "-$group" 2>/dev/null && [ "$waited" -lt 5 ]; do
            sleep 1
            waited=$((waited + 1))
        done
        if kill -0 "-$group" 2>/dev/null; then
            kill -KILL "-$group" 2>/dev/null
            sleep 1
        fi
    done
fi

"$tool" -wo "$dest"
exit "$?"
