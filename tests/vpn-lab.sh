#!/bin/sh
# A VPN to connect to, for the tests of the VPN add-on.
#
#   vpn-lab.sh up DIR [OWNER]     as root: set it up; print what the tests need as name=value
#   vpn-lab.sh down DIR           as root: take it all away again
#
# An OpenVPN server needs a network of its own to be a VPN at all. So "up" makes one on
# this computer: a network namespace (pinned-sync-vpn-lab) joined to the computer by a
# pair of virtual network cards, with an OpenVPN server inside it. Behind that server, at
# an address that is reached through the tunnel and in no other way, a small web server
# listens: the stand-in for the Linux host.
#
#   this computer  198.51.100.1 ---- 198.51.100.2  the namespace: OpenVPN server, port 1194
#                                    192.0.2.77  (only inside it) a listener on port 8077
#                  tunnel addresses  203.0.113.0/24
#
# The addresses are from the ranges that are set aside for examples and routed nowhere,
# so that they cannot be the addresses of anything real on this computer's networks.
#
# DIR gets the keys, the server's files, and client.ovpn: the profile a person would have.
# That profile is written the way real ones are, with lines the add-on has to leave out
# (all traffic through the tunnel, a program to run, a name server).
#
# Everything "up" makes is removed by "down": the namespace, the network cards, the two
# programs it started (by the numbers it noted in DIR), and DIR itself. It needs ip,
# openvpn 2.6 or later, openssl and python3.

set -eu

action=${1:-}
dir=${2:-}
owner=${3:-root}
space=pinned-sync-vpn-lab

[ "$(id -u)" = 0 ] || { echo "error=this has to be run as root"; exit 1; }
case "$dir" in
    /*) ;;
    *) echo "error=give the folder as a full path"; exit 64 ;;
esac
case "$dir" in
    *[!A-Za-z0-9._/-]*) echo "error=the path of the folder has characters this cannot handle"; exit 64 ;;
esac

fingerprint() {
    openssl x509 -in "$1" -noout -fingerprint -sha256 | cut -d= -f2
}

stop_noted() {
    # Ends a program whose number was noted in a file, if it is still that program.
    noted=$(cat "$1" 2>/dev/null || true)
    case "$noted" in
        '' | *[!0-9]*) return 0 ;;
    esac
    if [ -d "/proc/$noted" ] && grep -q "$2" "/proc/$noted/cmdline" 2>/dev/null; then
        kill "$noted" 2>/dev/null || true
    fi
}

down() {
    stop_noted "$dir/server.pid" openvpn
    stop_noted "$dir/listener.pid" http.server
    ip netns del "$space" 2>/dev/null || true
    ip link del pslab0 2>/dev/null || true
    rm -rf "$dir"
    echo "down=yes"
}

up() {
    for tool in ip openvpn openssl python3; do
        command -v "$tool" >/dev/null 2>&1 || { echo "error=$tool is not installed"; exit 1; }
    done
    [ -c /dev/net/tun ] || { echo "error=there is no tunnel device (/dev/net/tun)"; exit 1; }
    mkdir -p "$dir/www"
    chmod 755 "$dir"
    echo "reached through the tunnel" > "$dir/www/index.html"

    ip netns add "$space"
    ip link add pslab0 type veth peer name pslab1
    ip link set pslab1 netns "$space"
    ip addr add 198.51.100.1/30 dev pslab0
    ip link set pslab0 up
    ip netns exec "$space" ip addr add 198.51.100.2/30 dev pslab1
    ip netns exec "$space" ip link set pslab1 up
    ip netns exec "$space" ip link set lo up
    ip netns exec "$space" ip addr add 192.0.2.77/32 dev lo

    # A certificate each, signed by nobody: each side knows the other by its fingerprint.
    for who in server client; do
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 \
            -subj "/CN=pinned-sync-lab-$who" -keyout "$dir/$who.key" -out "$dir/$who.crt" 2>/dev/null
    done

    cat > "$dir/server.conf" <<EOF
dev tun
proto udp
local 198.51.100.2
port 1194
topology subnet
server 203.0.113.0 255.255.255.0
dh none
cert $dir/server.crt
key $dir/server.key
<peer-fingerprint>
$(fingerprint "$dir/client.crt")
</peer-fingerprint>
keepalive 5 20
verb 3
EOF
    ip netns exec "$space" openvpn --config "$dir/server.conf" --daemon --writepid "$dir/server.pid" --log "$dir/server.log"
    waited=0
    until grep -q 'Initialization Sequence Completed' "$dir/server.log" 2>/dev/null; do
        waited=$((waited + 1))
        if [ "$waited" -gt 30 ]; then
            echo "error=the OpenVPN server did not start: $(tail -n 3 "$dir/server.log" 2>/dev/null | tr '\n' ' ')"
            exit 1
        fi
        sleep 1
    done

    # What stands in for the Linux host: something that answers, behind the tunnel. It
    # gets a session of its own and nothing of this one's to hold on to: inside WSL, a
    # program that is left running in the session that started it ends with that session.
    # (It notes its own number, which is the number it keeps.)
    # shellcheck disable=SC2016 # the inner shell is to read these, not this one
    ip netns exec "$space" setsid sh -c 'echo "$$" > "$1/listener.pid"; exec python3 -m http.server 8077 --bind 192.0.2.77 --directory "$1/www"' sh "$dir" \
        </dev/null >/dev/null 2>&1 &
    waited=0
    until [ -s "$dir/listener.pid" ]; do
        waited=$((waited + 1))
        [ "$waited" -le 20 ] || { echo "error=the listener behind the tunnel did not start"; exit 1; }
        sleep 1
    done

    {
        echo '# A profile as a person has one: for a desktop client that sends everything'
        echo '# through the VPN.'
        echo 'client'
        echo 'dev tun'
        echo 'proto udp'
        echo 'remote 198.51.100.2 1194'
        echo 'nobind'
        echo 'persist-key'
        echo 'persist-tun'
        echo 'redirect-gateway def1'
        echo 'dhcp-option DNS 192.0.2.53'
        echo 'script-security 2'
        echo 'up /bin/false'
        echo 'block-outside-dns'
        echo 'verb 1'
        echo '<cert>'
        cat "$dir/client.crt"
        echo '</cert>'
        echo '<key>'
        cat "$dir/client.key"
        echo '</key>'
        echo '<peer-fingerprint>'
        fingerprint "$dir/server.crt"
        echo '</peer-fingerprint>'
    } > "$dir/client.ovpn"
    chown "$owner" "$dir/client.ovpn"
    chmod 600 "$dir/client.ovpn"

    echo "address=192.0.2.77"
    echo "port=8077"
    echo "profile=$dir/client.ovpn"
    echo "ready=yes"
}

case "$action" in
    up) up ;;
    down) down ;;
    *) echo "error=say up or down"; exit 64 ;;
esac
