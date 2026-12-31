#!/bin/sh
# check-hygiene.sh - refuses content that must not reach a public repository.
#
# Usage:
#   build/check-hygiene.sh --staged           what is about to be committed (pre-commit hook)
#   build/check-hygiene.sh --message FILE     one commit message (commit-msg hook)
#   build/check-hygiene.sh --tracked          every tracked file (CI)
#   build/check-hygiene.sh --history          every commit message so far (CI)
#
# Options can be combined. There are two layers:
#
#   1. Generic rules, below: key material, access tokens, private network addresses,
#      real-looking e-mail addresses, Microsoft 365 tenant names and home-folder paths.
#      Examples in this repository use reserved stand-ins (example.org, contoso,
#      192.0.2.x, the account name "you"), which the rules let through.
#
#   2. Your own words, in .hygiene-denylist at the top of your clone. That file is never
#      committed. Put one word or phrase per line (case does not matter): the names of
#      your organization, sites, libraries, hosts and accounts. Lines starting with # are
#      comments.
#
# Exit status: 0 clean, 1 something was found, 2 wrong usage, 3 a search could not run.

set -eu

usage() {
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
}

want_staged=0
want_tracked=0
want_history=0
message_file=''

while [ $# -gt 0 ]; do
    case "$1" in
        --staged) want_staged=1 ;;
        --tracked) want_tracked=1 ;;
        --history) want_history=1 ;;
        --message)
            shift
            [ $# -gt 0 ] || { echo 'check-hygiene: --message needs a file' >&2; exit 2; }
            message_file=$1
            ;;
        -h | --help) usage; exit 0 ;;
        *) echo "check-hygiene: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

if [ "$want_staged$want_tracked$want_history" = '000' ] && [ -z "$message_file" ]; then
    usage >&2
    exit 2
fi

case "$message_file" in
    '' | /*) ;;
    *) message_file="$PWD/$message_file" ;;
esac

root=$(git rev-parse --show-toplevel)
cd "$root"
denylist="$root/.hygiene-denylist"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT INT TERM

failed=0
scope=''
scope_file=''

# flag LABEL FINDINGS - record and print findings, if there are any.
flag() {
    [ -n "$2" ] || return 0
    failed=1
    printf '\n%s\n' "$1" >&2
    printf '%s\n' "$2" | sed 's/^/    /' >&2
}

# search PATTERN - print "where:match" for every match of an extended regular expression.
search() {
    status=0
    case "$scope" in
        staged) found=$(git grep --cached -I -n -o -E -e "$1" -- .) || status=$? ;;
        tracked) found=$(git grep -I -n -o -E -e "$1" -- .) || status=$? ;;
        file) found=$(grep -n -o -E -e "$1" -- "$scope_file") || status=$? ;;
        *) echo 'check-hygiene: internal error: no scope' >&2; exit 3 ;;
    esac
    if [ "$status" -gt 1 ]; then
        echo "check-hygiene: the search for a rule could not run: $1" >&2
        exit 3
    fi
    printf '%s' "$found"
}

# rule LABEL PATTERN [ALLOWED] - ALLOWED describes the end of a match that is fine.
rule() {
    hits=$(search "$2")
    if [ -n "$hits" ] && [ -n "${3:-}" ]; then
        hits=$(printf '%s\n' "$hits" | grep -v -E -e "$3" || true)
    fi
    flag "$1" "$hits"
}

generic_rules() {
    rule 'Private key material:' \
        '-----BEGIN [A-Z ]*PRIVATE KEY-----'

    rule 'Access token:' \
        '(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16})'

    rule 'Stored sign-in secret:' \
        '"(access_token|refresh_token|client_secret)"[[:space:]]*:[[:space:]]*"[^"]{12,}"'

    rule 'Private network address (examples should use 192.0.2.x):' \
        '(^|[^0-9.])(10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|192\.168\.[0-9]{1,3}\.[0-9]{1,3}|172\.(1[6-9]|2[0-9]|3[01])\.[0-9]{1,3}\.[0-9]{1,3})([^0-9.]|$)'

    rule 'E-mail address (examples should use an example.org address):' \
        '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}' \
        '@([A-Za-z0-9-]+\.)*example\.(com|org|net)$|:git@github\.com$|[:<]noreply@anthropic\.com$|@users\.noreply\.github\.com$'

    rule 'Microsoft 365 tenant name (examples should use contoso):' \
        '[A-Za-z0-9-]+\.(sharepoint(-mil)?|onmicrosoft)\.(com|us)' \
        ':(contoso|contoso-my|tenant|example)\.(sharepoint(-mil)?|onmicrosoft)\.(com|us)$'

    rule 'Home folder of a real-looking account (examples should use "you"):' \
        '[A-Za-z]:[\\/]+Users[\\/]+[A-Za-z0-9._-]+|/(home|Users)/[A-Za-z0-9._-]+' \
        '[\\/](Users|home)[\\/]+(you|user|username|runner|runneradmin|example|Public|Default)$'
}

# The usable lines of the local deny-list, or an empty file when there is none.
words="$scratch/words"
: > "$words"
if [ -f "$denylist" ]; then
    sed -e 's/\r$//' -e 's/[[:space:]]*$//' "$denylist" | grep -v -E '^[[:space:]]*(#|$)' > "$words" || true
fi

denylist_rule() {
    [ -s "$words" ] || return 0
    status=0
    case "$scope" in
        staged) hits=$(git grep --cached -I -n -i -F -f "$words" -- .) || status=$? ;;
        tracked) hits=$(git grep -I -n -i -F -f "$words" -- .) || status=$? ;;
        file) hits=$(grep -n -i -F -f "$words" -- "$scope_file") || status=$? ;;
    esac
    if [ "$status" -gt 1 ]; then
        echo 'check-hygiene: the deny-list search could not run' >&2
        exit 3
    fi
    flag 'Word from your local deny-list (.hygiene-denylist):' "$hits"
}

name_rule() {
    case "$scope" in
        staged) names=$(git diff --cached --name-only --diff-filter=ACMR) ;;
        tracked) names=$(git ls-files) ;;
        *) return 0 ;;
    esac
    [ -n "$names" ] || return 0

    hits=$(printf '%s\n' "$names" |
        grep -E '(^|/)(config\.json|\.hygiene-denylist|known_hosts|authorized_keys|id_(rsa|dsa|ecdsa|ed25519)(\.pub)?|[^/]*\.(pem|pfx|p12|key|kdbx))$' || true)
    flag 'File that should stay on your computer:' "$hits"

    if [ -s "$words" ]; then
        hits=$(printf '%s\n' "$names" | grep -i -F -f "$words" || true)
        flag 'File name contains a word from your local deny-list:' "$hits"
    fi
}

identity_rule() {
    [ -s "$words" ] || return 0
    identity=$(
        git var GIT_AUTHOR_IDENT 2> /dev/null || true
        git var GIT_COMMITTER_IDENT 2> /dev/null || true
    )
    hits=$(printf '%s\n' "$identity" | sed 's/> .*/>/' | grep -i -F -f "$words" || true)
    flag 'The commit author or committer contains a word from your local deny-list:' "$hits"
}

if [ "$want_staged" -eq 1 ]; then
    scope='staged'
    generic_rules
    denylist_rule
    name_rule
    identity_rule
fi

if [ "$want_tracked" -eq 1 ]; then
    scope='tracked'
    generic_rules
    denylist_rule
    name_rule
fi

if [ -n "$message_file" ]; then
    [ -f "$message_file" ] || { echo "check-hygiene: no such file: $message_file" >&2; exit 2; }
    scope='file'
    scope_file=$message_file
    generic_rules
    denylist_rule
fi

if [ "$want_history" -eq 1 ] && git rev-parse -q --verify HEAD > /dev/null; then
    git log --format='%B' > "$scratch/history"
    scope='file'
    scope_file="$scratch/history"
    generic_rules
    denylist_rule
fi

if [ "$failed" -ne 0 ]; then
    printf '\nHygiene check failed. Replace the items above with stand-ins, or keep them in a file that is not committed.\n' >&2
    exit 1
fi

echo 'Hygiene check passed.'
