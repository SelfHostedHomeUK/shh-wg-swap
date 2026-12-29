![SHH WG Swap: a penguin in a hoodie picking a VPN tunnel from a glowing screen](docs/banner.jpg)

# SHH WG Swap

Sends the devices you choose, and only those, through a commercial VPN. It runs on one small Linux box or VM, and gives you a web page to look after it.

It started as four scripts and two cron jobs that kept falling over each other. The story's on the blog: [I Built a Web App to Manage WireGuard Configs](https://selfhostedhome.co.uk/i-built-a-web-app-to-manage-wireguard-configs/).

<p align="center"><img src="docs/tunnels.png" width="560" alt="The status page saying All quiet, with three tunnels and the result of each one's last test"></p>

*Example names and addresses.*

## What it does

- **Shows if the VPN is working**, and which country you're coming out in.
- **Swaps tunnels by itself.** It checks every two minutes. If the one in use stops working, it tries the others until one does.
- **Tests your spares**, when you ask and every Sunday morning, so you find out about a dead one before you need it.
- **Takes a conf straight from your VPN provider.** It checks it, puts it in the right place, sets the permissions and tests it. If it doesn't work, the old one goes back.
- **Survives a reboot.** The firewall rules come and go with the tunnel.

It works with any provider that gives you WireGuard conf files. I use it with Mullvad.

**It isn't** a VPN server for getting into your home network from outside. For that, look at something like [wg-easy](https://github.com/wg-easy/wg-easy).

## How it works

```text
 TV  ──►  this box  ══ WireGuard tunnel ══►  VPN provider  ──►  internet

 everything else  ──►  your router  ──►  internet
```

This box becomes the gateway for a few devices. Everything else carries on using your router and never touches it.

For a device to use the VPN, **both** of these have to be true:

1. **Its IP address is in the range you gave the installer.**
2. **Its gateway is set to this box**, not your router.

The installer does its half. **It doesn't change your router, your DHCP server or your devices**, so the second half is up to you. See [Point your devices at it](#point-your-devices-at-it).

## What you need

- A Linux box or VM with systemd that's always on, connected to the same network as your devices. It's been run on Ubuntu 22.04.
- A fixed IP address for that box.
- One or more WireGuard conf files from your VPN provider. Two or more, on different servers, if you want failover to be any use.
- Somewhere to set the gateway for your devices: on the device itself, or in your DHCP server.

It's best on a box that does nothing else, because **all of that box's own internet traffic goes through the VPN too**.

On Debian or Ubuntu, this gets everything it needs:

```bash
sudo apt install wireguard-tools iptables iproute2 iputils-ping curl python3 sudo cron git
```

## Pick your range first

The installer asks which addresses should go through the VPN. Choose a small block at the end of your network, that your normal DHCP doesn't hand out.

| Range | Addresses in it |
| --- | --- |
| `192.168.1.250` | Just that one |
| `192.168.1.240/29` | `.240` to `.247` |
| `192.168.1.240/28` | `.240` to `.255` |

Blocks have to start on a multiple of their size, so you can't have any old start and end. If you type an address part way through a block, the installer uses the whole block and tells you. On most home networks, `.255` is reserved, so don't give that one to a device.

**Your normal DHCP pool shouldn't overlap the range.** A device that lands in it by accident won't go through the VPN unless its gateway is this box as well, but it makes for a confusing evening.

## Install

```bash
git clone https://github.com/SelfHostedHomeUK/shh-wg-swap.git
cd shh-wg-swap
sudo bash install.sh
```

It asks for:

- your range
- what the page should call your devices, such as "the TV"
- whether to restart the tunnel every night (see [What it does by itself](#what-it-does-by-itself))
- which confs to manage, if you already have some in `/etc/wireguard`. Only say yes to ones from a VPN provider, not a server you connect in to.
- a password for the web page

Then open `http://the-box:8090`, sign in, and add your first conf. The first one that works is used straight away.

<p align="center"><img src="docs/add.png" width="560" alt="The form for adding a tunnel, with a file picker, a name, and a box to test it first"></p>

## Point your devices at it

In these examples, this box is `192.168.1.50`, the router is `192.168.1.1` and the range is `192.168.1.240/28`.

### On the device

The simplest, if it lets you set a manual address:

| Setting | Value |
| --- | --- |
| IP address | One from your range, such as `192.168.1.241` |
| Subnet mask | `255.255.255.0` |
| **Gateway** | **This box, `192.168.1.50`** |
| DNS | Your usual one, such as `192.168.1.1` |

### With DHCP

Plenty of devices, TVs especially, won't let you set a gateway. Your DHCP server has to do it, by giving that device a fixed address in the range **and** a different gateway.

In dnsmasq, which Pi-hole also uses:

```ini
# this device gets an address in the range, and a tag
dhcp-host=AA:BB:CC:DD:EE:FF,set:vpn,192.168.1.241
# anything with the tag uses this box as its gateway
dhcp-option=tag:vpn,option:router,192.168.1.50
```

A lot of routers from broadband providers can fix a device's address but not its gateway. If yours is one of those, a fixed address isn't enough on its own. You'd need to use another DHCP server, or a spare access point or WiFi extender that has its own DHCP settings. I use an extender.

### Check it

Restart the device's network connection, then look up "what's my IP" on it. It should show the VPN's address and not your own.

## The firewall rules

These are the only rules it adds, with your own range, network interface and tunnel name filled in:

```bash
# let your range out through the tunnel
iptables -A FORWARD -s 192.168.1.240/28 -o vpn-sweden -j ACCEPT
# let the replies back in
iptables -A FORWARD -d 192.168.1.240/28 -i vpn-sweden -o eth0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
# make it look like it came from this box, so the VPN accepts it
iptables -t nat -A POSTROUTING -s 192.168.1.240/28 -o vpn-sweden -j MASQUERADE
```

They're added when a tunnel comes up and removed when it goes down. Nothing outside your range gets a rule.

If the box runs its own firewall, such as ufw, you'll also need to let your LAN reach port 8090.

## Know before you rely on it

- **It isn't a kill switch.** If the tunnel's down, your devices use your normal connection until it's back. That includes the nightly restart, tests and switching. Fine for a TV, not for anything where being seen matters.
- **IPv4 only.** A device with IPv6 can go straight out through your router and round the VPN. Turn IPv6 off on the device or your network if that matters.
- **DNS isn't changed.** Your devices keep using whatever DNS they're given.
- **The box's own traffic** uses the VPN as well.

## What it does by itself

| When | What |
| --- | --- |
| Every 2 minutes | Checks traffic is getting through by pinging `1.1.1.1` and `8.8.8.8` over the tunnel. Swaps tunnels if not, and puts back any missing rules |
| 03:01 every night | Takes the tunnel down for 90 seconds, then brings it back. I found streaming services behaved better for it. Optional |
| 03:05 on Sundays | Tests each spare for a few seconds, then goes back to the one you were on |

To turn off either of the last two, set `NIGHTLY_REFRESH=no` or `WEEKLY_TEST=no` in `/etc/wgswap.conf`.

If nothing works, it keeps trying: every five minutes at first, then less often, up to once an hour.

After swapping, it stays on the new tunnel. It doesn't go back to a favourite.

## What happens to your confs

An uploaded conf isn't used as it is. WireGuard confs can hold commands that run as root, so it reads the values it knows, checks them, and writes a new file from them.

- **Kept:** the keys, the IPv4 address, the server's address and port, and any keepalive
- **Set for you:** MTU of 1280, and `AllowedIPs` of `0.0.0.0/0`
- **Left out:** DNS, IPv6 addresses, and any commands

Whenever a conf is replaced or removed, the old one is kept in `/var/lib/wgswap/confs`.

## What the installer changes

| Where | What |
| --- | --- |
| `/usr/local/sbin/wgswap` | The tool itself |
| `/opt/shh-wg-swap` | The web page |
| `/etc/wgswap.conf`, `/etc/wgswap-web.json` | Settings |
| `/etc/wireguard` | Your confs. Any existing ones you said yes to get two lines added |
| `/etc/cron.d/wgswap` | The jobs above |
| `/etc/sysctl.d/99-wgswap.conf` | Turns on IP forwarding |
| `/etc/sudoers.d/wgswap` | Lets the web page run a short list of `wgswap` commands |
| `/etc/systemd/system/wgswap-web.service` | Starts the web page |
| `/etc/logrotate.d/wgswap` | Stops the log growing forever |
| `/var/lib/wgswap`, `/var/log/wgswap.log` | Old confs, test results and the log |

It also adds a user called `wgswap`, which runs the web page and can't log in, and turns on `wg-quick@` for one tunnel so it starts at boot. It saves a copy of your confs and firewall rules in `/root` before it starts.

## Commands

Everything on the page works over SSH too:

```text
wgswap                   what's up, and is it working
wgswap switch [N|name]   change tunnel
wgswap test <N|name>     try a tunnel, then go back (--all tries every spare)
wgswap off | on          turn the VPN off or on
wgswap list              your tunnels and their last test
wgswap log               recent log
wgswap help              the rest
```

## Update, change the password, or remove it

```bash
git pull && sudo bash install.sh       # update, keeps your settings and tunnels
sudo bash install.sh --password        # change the web password
sudo bash install.sh --uninstall       # remove it
```

Uninstalling turns the VPN off, removes the rules and stops anything starting at boot. Your confs stay in `/etc/wireguard`. **Set your devices' gateway back to your router as well**, as they'll still be pointing at this box.

## Security

- The web page only answers devices on your local network, and needs a password. It's plain HTTP, so don't put it on the internet.
- It never shows a private key.
- To find out where you're coming out, it asks `am.i.mullvad.net` through the tunnel, whichever provider you use. Nothing else is sent anywhere.

## If something's not right

| What you see | Try |
| --- | --- |
| "All quiet", but the device isn't using the VPN | Check its IP address is in your range, and its gateway is this box. It's nearly always one of those |
| "The server isn't answering" | The server may be down, or the key may have been deleted at your VPN provider |
| "Not forwarding" | Something has turned IP forwarding off. Run `sudo sysctl -w net.ipv4.ip_forward=1` |
| The page won't load | `journalctl -u wgswap-web -n 30` |

This is a hobby project, shared as it is. It does the job in my house, and I hope it does in yours.

## Licence

[MIT](LICENSE)

"WireGuard" is a registered trademark of Jason A. Donenfeld. This project isn't connected with or endorsed by WireGuard or Mullvad.

*From [Self Hosted Home](https://selfhostedhome.co.uk). Keep it local.*
