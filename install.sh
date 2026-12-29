#!/bin/bash
# SHH WG Swap installer
#   sudo bash install.sh               install, or update (a running tunnel stays up)
#   sudo bash install.sh --password    change the web password
#   sudo bash install.sh --uninstall   take it all off again (your confs are kept)
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
APP=/opt/shh-wg-swap
STATE=/var/lib/wgswap
CONF=/etc/wgswap.conf
WEBCONF=/etc/wgswap-web.json
[ "$(id -u)" -eq 0 ] || { echo "Run with sudo"; exit 1; }

case "${1:-}" in
--password)
    [ -f $WEBCONF ] || { echo "It isn't installed yet"; exit 1; }
    python3 $APP/server.py --set-password
    systemctl restart wgswap-web
    echo "Password changed"
    exit ;;
--uninstall)
    [ -f $CONF ] || { echo "It isn't installed"; exit 1; }
    . $CONF
    systemctl disable --now wgswap-web 2>/dev/null || true
    rm -f /etc/cron.d/wgswap
    /usr/local/sbin/wgswap off || true
    for i in $INTERFACES; do
        systemctl disable "wg-quick@$i" 2>/dev/null || true
        [ -f "/etc/wireguard/$i.conf" ] && sed -i '\#/usr/local/sbin/wgswap rules#d' "/etc/wireguard/$i.conf"
    done
    rm -f /etc/systemd/system/wgswap-web.service /etc/sudoers.d/wgswap /etc/logrotate.d/wgswap /etc/sysctl.d/99-wgswap.conf
    rm -f /usr/local/sbin/wgswap /etc/wgswap.conf /etc/wgswap-web.json
    rm -f /run/wgswap.off /run/wgswap.lock /run/wgswap.tries
    rm -rf /opt/shh-wg-swap
    systemctl daemon-reload
    userdel wgswap 2>/dev/null || true
    echo "Removed. The VPN is off and won't start at boot."
    echo "Your confs are still in /etc/wireguard, and older copies are in $STATE/confs."
    exit ;;
"") ;;
*) echo "Options: --password, --uninstall, or nothing to install"; exit 1 ;;
esac

missing=""
for c in python3 wg wg-quick iptables ip ping curl sudo visudo systemctl flock; do command -v $c >/dev/null || missing="$missing $c"; done
[ -d /etc/cron.d ] || missing="$missing cron"
if [ -n "$missing" ]; then
    echo "Missing:$missing"
    echo "On Debian or Ubuntu, this gets everything it needs:"
    echo "  sudo apt install wireguard-tools iptables iproute2 iputils-ping curl python3 sudo cron"
    exit 1
fi
LAN_IF=$(ip -4 route show default | awk '{print $5; exit}')
[ -n "$LAN_IF" ] || { echo "Could not work out which network interface is your LAN"; exit 1; }
LAN_ADDR=$(ip -4 -o addr show dev "$LAN_IF" | awk '{print $4; exit}')
DEVICES="your devices"

if [ ! -f $CONF ]; then
    echo "This box is ${LAN_ADDR%/*} on $LAN_IF."
    echo
    echo "Which addresses should go through the VPN? Give a range, such as 192.168.1.240/28,"
    echo "or a single address. Only devices in it will use the tunnel."
    while :; do
        read -rp "Range: " SUBNET
        # tidies it up, and turns down anything that isn't a sensible IPv4 range
        SUBNET=$(python3 - "$SUBNET" "$LAN_ADDR" <<'EOF'
import ipaddress, sys
try:
    n = ipaddress.IPv4Network(sys.argv[1].strip(), strict=False)
except ValueError:
    sys.exit("That isn't a range I understand. Try something like 192.168.1.240/28")
lan = ipaddress.IPv4Interface(sys.argv[2]).network
if n.prefixlen < 16:
    sys.exit("That's far too big. Pick a small range on your own network")
if not n.subnet_of(lan):
    print("Note: %s isn't on this network (%s), so check it's right" % (n, lan), file=sys.stderr)
print(n)
EOF
        ) && break
    done
    echo "   Using $SUBNET"
    echo
    read -rp "What should the page call them? For example, the TV [your devices]: " a
    a=$(printf %s "$a" | tr -cd "[:alnum:] '-" | cut -c1-40); DEVICES=${a:-your devices}
    read -rp "Restart the tunnel for 90 seconds at 03:01 every night? [Y/n] " a
    NIGHTLY=yes; [[ "$a" =~ ^[Nn] ]] && NIGHTLY=no
    found=""
    install -d -m 700 /etc/wireguard
    for f in /etc/wireguard/*.conf; do
        [ -e "$f" ] || continue
        n=$(basename "$f" .conf); [[ "$n" =~ ^[a-z][a-z0-9-]{0,14}$ ]] || continue
        [ -z "$found" ] && [ -z "${told:-}" ] && { echo; echo "You already have WireGuard confs. Only say yes to ones from a VPN provider."; told=1; }
        read -rp "Manage $n? [y/N] " a
        if [[ "$a" =~ ^[Yy] ]]; then found="${found:+$found }$n"; fi
    done
    echo
    echo ">> Backing up"
    B=/root/wgswap-backup-$(date +%Y%m%d-%H%M%S)
    install -d -m 700 "$B" $STATE
    cp -a /etc/wireguard "$B/wireguard"
    iptables-save > "$B/iptables.txt"
    echo "   $B"
    cat > $CONF <<EOF
# Settings for SHH WG Swap. Reboot after changing SUBNET or LAN_IF; the rest applies straight away.
INTERFACES="$found"
SUBNET="$SUBNET"
LAN_IF="$LAN_IF"
MTU=1280
NIGHTLY_REFRESH=$NIGHTLY
WEEKLY_TEST=yes
EOF
    echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/99-wgswap.conf
    sysctl -q -p /etc/sysctl.d/99-wgswap.conf
fi

echo ">> Installing wgswap"
install -d -m 700 $STATE
install -m 755 wgswap /usr/local/sbin/.wgswap.new && mv -f /usr/local/sbin/.wgswap.new /usr/local/sbin/wgswap
. $CONF
for i in $INTERFACES; do
    c=/etc/wireguard/$i.conf; [ -f "$c" ] || continue
    grep -q 'wgswap rules' "$c" || sed -i 's|^\[Interface\]|[Interface]\nPostUp = /usr/local/sbin/wgswap rules up %i\nPostDown = /usr/local/sbin/wgswap rules down %i|' "$c"
    chmod 600 "$c"
done
cat > /etc/cron.d/wgswap <<'EOF'
# SHH WG Swap. Turn the nightly refresh or weekly test off in /etc/wgswap.conf
1 3 * * *   root /usr/local/sbin/wgswap refresh --scheduled >/dev/null 2>&1
5 3 * * 0   root /usr/local/sbin/wgswap test --all --scheduled >/dev/null 2>&1
*/2 * * * * root /usr/local/sbin/wgswap check >/dev/null 2>&1
EOF
chmod 644 /etc/cron.d/wgswap
printf '/var/log/wgswap.log {\n  monthly\n  rotate 6\n  compress\n  missingok\n  notifempty\n}\n' > /etc/logrotate.d/wgswap
echo "$(date '+%F %T') SHH WG Swap installed" >> /var/log/wgswap.log

echo ">> Installing the web page"
id wgswap &>/dev/null || useradd --system --no-create-home --shell /usr/sbin/nologin wgswap
rm -rf /opt/shh-wg-swap; mkdir -p $APP
cp -r web/server.py web/static $APP/
chown -R root:root $APP; chmod -R u=rwX,go=rX $APP

T=$(mktemp)
cat > "$T" <<'EOF'
# The web page may run these wgswap commands and nothing else
Cmnd_Alias WGSWAP_WEB = /usr/local/sbin/wgswap status --json, \
  /usr/local/sbin/wgswap list --json, /usr/local/sbin/wgswap events, /usr/local/sbin/wgswap where, \
  /usr/local/sbin/wgswap on, /usr/local/sbin/wgswap off, /usr/local/sbin/wgswap refresh, \
  /usr/local/sbin/wgswap switch *, /usr/local/sbin/wgswap import *, /usr/local/sbin/wgswap remove *, \
  /usr/local/sbin/wgswap test *
Defaults:wgswap !requiretty
Defaults!WGSWAP_WEB !syslog, !pam_session
wgswap ALL=(root) NOPASSWD: WGSWAP_WEB
EOF
visudo -cqf "$T" || { echo "The sudo rule didn't check out, stopping"; rm -f "$T"; exit 1; }
install -o root -g root -m 440 "$T" /etc/sudoers.d/wgswap; rm -f "$T"

if [ ! -f $WEBCONF ]; then
    (umask 077; python3 - "$LAN_ADDR" "$DEVICES" > $WEBCONF <<'EOF'
import ipaddress, json, sys
print(json.dumps({"port": 8090, "allow": [str(ipaddress.ip_network(sys.argv[1], strict=False))], "devices": sys.argv[2]}, indent=2))
EOF
    )
fi
if ! grep -q '"hash"' $WEBCONF; then echo; python3 $APP/server.py --set-password; echo; fi
chown root:wgswap $WEBCONF; chmod 640 $WEBCONF

cat > /etc/systemd/system/wgswap-web.service <<EOF
[Unit]
Description=SHH WG Swap web page
After=network-online.target
Wants=network-online.target

[Service]
User=wgswap
ExecStart=/usr/bin/env python3 $APP/server.py
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable wgswap-web >/dev/null 2>&1
systemctl restart wgswap-web
PORT=$(python3 -c "import json;print(json.load(open('$WEBCONF')).get('port',8090))")
for _ in 1 2 3 4 5; do sleep 1; curl -fsS -o /dev/null "http://127.0.0.1:$PORT/" 2>/dev/null && ok=1 && break; done
if [ -n "${ok:-}" ]; then
    echo "Done. Open http://${LAN_ADDR%/*}:$PORT"
    [ -n "$INTERFACES" ] || echo "Next, sign in and add your first conf."
else
    echo "Everything's installed, but the web page isn't answering. See: journalctl -u wgswap-web -n 30"
fi
