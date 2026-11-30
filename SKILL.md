---
name: personal-network-gateway
description: Build or repair a two-egress personal gateway (VPS + home NAS) with 3x-ui/Xray VLESS+REALITY, Tailscale and Dante, and a Clash (mihomo) client profile.
---

# Personal network gateway (US-VPS + US-HOME)

Use this skill to build, extend, debug or rebuild this kind of gateway. A Mac runs one ordinary REALITY client (Clash Verge Rev / mihomo) and connects to a public VPS. The client picks between two egress nodes by hand:

- **US-VPS**: client → VPS (Xray) → internet, using the VPS's own IP.
- **US-HOME**: client → VPS (Xray) → Tailscale → authenticated Dante SOCKS on the home NAS → home ISP.

The Mac does not need Tailscale, the NAS is not a Tailscale exit node, no router port forwards are needed, and no domain is required.

## Ground rules (non-negotiable)
- **Inspect before changing anything.** Every phase starts with a read-only inventory, then a written plan, then the owner's approval.
- **Approval wording:** when commands run on the owner's Mac (Remote Control / Claude Code with auto-mode), the permission check accepts only approval written in the owner's own words that **names the hosts**. A one-word "yes", a decision-card tap, or a relayed approval is refused. Ask for the exact sentence up front, e.g. "Yes, run Phase 2 on ssh vps and ssh nas as planned."
- **SSH from the owner's Mac** (`ssh <alias>`), so keys stay in their agent (e.g. 1Password). Never copy private keys into the cloud container.
- **Secrets** (UUIDs, REALITY private key, panel credentials, proxy password, Tailscale auth keys) are never printed, logged, committed or put in chat. Write them only to a mode-600 file on the Mac (e.g. `~/gateway-secrets/secrets.txt` in a 700 folder) and recommend the owner move them into a password manager.
- **Take a provider snapshot** (e.g. KiwiVM on BandwagonHost) before touching the VPS.
- **No silent fallback** between nodes: a failed US-HOME must fail, not quietly route through the VPS.
- **Single source of truth:** when a second agent runs on the device, it carries out steps only. All instructions to the owner come from one place, or the two will contradict each other.
- Keep a running **build log** (steps, commands, decisions with reasons, gotchas, no secrets) as you go.

## Phase 0: VPS OS + inventory
1. OS: Debian 12 x86_64 minimal (netinst: SSH server + standard utilities only).
2. Owner hardening: create a sudo user (NOPASSWD), key-only SSH, `PermitRootLogin no`, `PasswordAuthentication no`, `AllowUsers <user>`, lock passwords (`passwd -l`). **Provider web consoles (e.g. KiwiVM) can mangle some symbols, so edit sudoers over SSH, not in the console.**
3. Read-only inventory (no changes): os-release, arch, virt, CPU/RAM/disk, `ip -br addr`, routes, public IPv4/IPv6, `sudo ss -tulpn`, `sudo nft list ruleset`, `sudo sshd -T` key fields, running/failed services, which of curl/tailscale/xray/x-ui are installed, `apt-get -s upgrade`. The user's PATH may lack /usr/sbin, so use sudo or full paths.
4. On the Mac: installed proxy clients and versions, `tailscale version`, and `~/.ssh/config` host aliases (aliases and HostName only).

## Phase 1: VPS baseline + US-VPS node
1. `apt-get install -y curl unattended-upgrades ca-certificates`. Allow security updates only: comment out the plain `label=Debian` origin in `50unattended-upgrades`, set `Unattended-Upgrade::Automatic-Reboot "false";` in `52unattended-upgrades-local`, and enable it via `20auto-upgrades`.
2. BBR: `/etc/sysctl.d/90-bbr.conf` with `net.core.default_qdisc=fq` and `net.ipv4.tcp_congestion_control=bbr`, then `sysctl --system`.
3. nftables (`/etc/nftables.conf`, `systemctl enable nftables`): inet filter; input policy drop; accept lo, established/related, ICMP/ICMPv6, tcp 22, tcp 443 (Phase 2 adds udp 41641); forward drop; output accept.
   **Lockout-safe apply:** `sudo systemd-run --on-active=300 --unit=nft-revert /usr/sbin/nft flush ruleset`, then `sudo nft -f /etc/nftables.conf`, then open a **new** SSH session, and only then `sudo systemctl stop nft-revert.timer`.
4. 3x-ui: fetch `install.sh` from the latest **stable release tag** of MHSanaei/3x-ui (not master) and **read it before running**. Check for telemetry, scope creep, and SSH, user or firewall changes. Run it non-interactively. Then:
   - Bind the panel to 127.0.0.1 (random port/path/credentials) and reach it via `ssh -L <port>:127.0.0.1:<port> <vps>`. Disable the subscription service or bind it to localhost.
   - The installer writes `/etc/x-ui/install-result.env` (root-only, contains credentials and an API token). In v3.12+, logging in to the API needs a CSRF token, so use the API token instead. Settings live under `/panel/api/setting/*`. Use python3 for JSON (jq may be missing).
5. Inbound `US-VPS`: VLESS, port 443, security reality, flow `xtls-rprx-vision`, fresh x25519 keys + shortId, one client per device (the client `email` is the routing identity).
   - REALITY target: a large site with TLS 1.3 + H2, reachable from the VPS (checked with `curl -sI --tlsv1.3 --http2`). www.microsoft.com worked well. Confirm that a probe to VPS:443 with that SNI returns the real site.
   - Verify it survives `systemctl restart x-ui`.
6. Test from the Mac without touching the owner's client settings: run the client's bundled core on a temp config/port and `curl -x … https://ifconfig.me`, plus a 50 MB download.

## Phase 1b: Clash Verge Rev (mihomo) profile
- Profile: mixed-port (Clash Verge forces 7897 anyway), allow-lan false, ipv6 false, mode rule, fake-ip DNS (exclude `*.lan`, `*.local`).
- Proxy per node: `type: vless`, tcp, tls true, udp true, `flow: xtls-rprx-vision`, `servername: <REALITY SNI>`, `client-fingerprint: chrome`, and
  ```yaml
  reality-opts: { public-key: <pbk>, short-id: <sid>, support-x25519mlkem768: true }
  ```
  **Gotcha:** Xray ≥ 26.9.8 rejects REALITY ClientHellos without the post-quantum X25519MLKEM768 key share. mihomo omits it unless `support-x25519mlkem768: true`. Without that line, every request fails ("REALITY authentication failed"), so turning on System Proxy cuts off the whole network. Changing the fingerprint does not help.
- Groups (manual `select`, no url-test/fallback): `Proxy` = [US-VPS, US-HOME, DIRECT] for blocked/foreign sites; `Final` = [Proxy, DIRECT] for anything unmatched (Proxy in China, DIRECT in the US).
- Rules: private/LAN CIDRs and `100.64.0.0/10` (tailnet) DIRECT; `GEOSITE,private`, `apple@cn`, `microsoft@cn`, `category-games@cn`, `cn` DIRECT; `GEOSITE,gfw,Proxy`; `GEOSITE,geolocation-!cn,Proxy`; `GEOIP,CN,DIRECT,no-resolve`; `MATCH,Final`.
- Modes: no separate profiles needed. Clash Verge's built-in **Rule / Global / Direct** switch covers them. Global uses the auto `GLOBAL` selector (point it at US-VPS or US-HOME).
- China-safe DNS: `default-nameserver: [223.5.5.5, 119.29.29.29]`; `nameserver: ["https://1.1.1.1/dns-query#Proxy", "https://8.8.8.8/dns-query#Proxy"]`; `nameserver-policy: {"geosite:cn": ["https://223.5.5.5/dns-query", "https://doh.pub/dns-query"]}`. Direct DoH to 1.1.1.1/8.8.8.8 is blocked inside China.
- Edit Clash Verge's own profile copy (`~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/profiles/<id>.yaml`) after backing it up; the user then refreshes the profile in the app.
- **Always live-test** the profile with the client's own core (`verge-mihomo -d <tmp> -f <profile>` on a spare port + curl) before telling the owner to enable System Proxy. `mihomo -t` only checks syntax.
- **Share links / QR codes from 3x-ui** use the host the panel was opened on. Through the SSH tunnel that is `localhost`, so imported nodes time out (seen with Shadowrocket on iOS). Set the inbound's **External Proxy** (share address) to the VPS public IP, or edit the address in the client after import.
- **Other clients (iOS etc.):** they must support the X25519MLKEM768 key share for Xray ≥ 26.9.8 servers. If a client connects to the right IP but still fails the handshake, check its REALITY/post-quantum support first.
- Deliver as a local file import first. A subscription URL needs a new public HTTPS port and certificate, so add it only on request.

## Phase 2: home egress over Tailscale
### Tailscale policy (owner, admin console; the JSON editor tab is at the top right of Access controls)
Replace the default allow-all (`src: ["*"]` would give the tagged VPS access to everything) with:
```json
{
  "tagOwners": { "tag:gateway-vps": ["autogroup:admin"] },
  "hosts": { "nas": "<NAS tailscale IPv4>" },
  "grants": [
    { "src": ["autogroup:member"], "dst": ["*"],   "ip": ["*"] },
    { "src": ["tag:gateway-vps"],  "dst": ["nas"], "ip": ["tcp:1080"] }
  ],
  "ssh": [ { "action": "check", "src": ["autogroup:member"], "dst": ["autogroup:self"], "users": ["autogroup:nonroot", "root"] } ],
  "tests": [ { "src": "tag:gateway-vps", "accept": ["nas:1080"], "deny": ["nas:22", "nas:443", "<mac ts ip>:22"] } ]
}
```
Keep any custom rules the owner already has. Leave the NAS untagged, or Tailscale SSH rules based on user identity stop matching. Disable key expiry on the NAS machine.

### Auth key (owner)
Settings → Keys → Generate: reusable off, expiration 1 day, ephemeral off, tags on `tag:gateway-vps` (pre-approved only appears if device approval is enabled). Click Copy, then have the owner **type** (not paste) `pbpaste > ~/gateway-secrets/ts-authkey && chmod 600 …`. Pasting the command overwrites the clipboard. Verify with `grep -c tskey-auth- <file>` = 1.

### VPS
- Install from pkgs.tailscale.com: `…/stable/debian/bookworm.noarmor.gpg` → `/usr/share/keyrings/tailscale-archive-keyring.gpg`, `…/bookworm.tailscale-keyring.list` → `/etc/apt/sources.list.d/tailscale.list`.
- Join without exposing the key: `ssh vps 'umask 077; cat > /tmp/tskey' < keyfile`, then `sudo tailscale up --auth-key=file:/tmp/tskey --hostname=gateway-vps --accept-dns=false --accept-routes=false`, then `shred -u /tmp/tskey` and delete the Mac copy. A tagged node has key expiry disabled automatically.
- nftables: add `udp dport 41641 accept` (direct path instead of DERP). **Gotcha:** the file starts with `flush ruleset`, which also wipes tailscaled's chains, so run `systemctl restart tailscaled` after any `nft -f /etc/nftables.conf`.
- Verify: `tailscale ping <nas>` shows direct; `nc -vz <nas> 22` and `443` time out (policy); `1080` is refused until Dante runs.

### NAS: `scripts/setup-home-egress.sh` (owner runs it with sudo when the NAS sudo needs a password)
The script auto-detects the NAS's Tailscale IPv4 and internet-facing interface (override with `TS_IP=`/`EXT_IF=` after `sudo`). Copy it to the NAS and verify the sha256. The owner runs it **on the NAS** (one line from the Mac): `ssh -t nas 'sudo bash ~/setup-home-egress.sh install <VPS_TS_IP>'`. It must end with `DONE. danted listening on …`. Modes: `install | status | uninstall`. Re-running is idempotent.

Gotchas the script already handles:
- `$(tr … </dev/urandom | head -c N)` under `set -o pipefail` dies silently (SIGPIPE 141), so it uses `openssl rand -hex 16`.
- Dante 1.4.3: list keywords (`command:`, `socksmethod:`, `log:`) consume to end of line, so put one per line in `socks pass {}`.
- With `logoutput: syslog`, `danted -V` errors don't show in the terminal, so the script prints `journalctl -t danted` on failure.
- The systemd drop-in waits for the Tailscale IP before starting danted.
- `EXT_IF` is detected from the default route at install time. Re-run `install` if the NAS switches between Wi-Fi and Ethernet.

Verify from the VPS with a temp curl config (`curl -K`, credentials in a file, shredded afterwards): the exit IP is the home IP. Requests to the router/LAN, 127.0.0.1, localhost and the Mac's tailnet IP must be refused, and so must a wrong password.

## Phase 3: route US-HOME in Xray (3x-ui API, Xray template so it persists)
- Outbound `{"tag":"home","protocol":"socks","settings":{"servers":[{"address":"<nas ts ip>","port":1080,"users":[{"user":"homeproxy","pass":"<pass>"}]}]}}`. Store the password on the VPS at `/etc/x-ui/homeproxy.pass` (root 600).
- Add a second client to the **same** 443 inbound: email `<device>-home`, new UUID, Vision flow. No new public port.
- Routing rule `{"type":"field","user":["<device>-home"],"outboundTag":"home"}` after the api / geoip:private / bittorrent block rules. No balancer.
- Back up the template first, restart x-ui, and confirm the generated `/usr/local/x-ui/bin/config.json` contains the outbound, the client and the rule.
- Add `US-HOME` (same as US-VPS but with the new UUID) to the Clash profile and the `Proxy` group, then live-test both nodes.

## Acceptance tests
| ID | Test | Expect |
|---|---|---|
| T01/T02 | ifconfig.me via US-VPS / US-HOME | VPS IP / home IP |
| R1 | Rule mode, Proxy=US-VPS: google / baidu | google via US-VPS (gfw rule), baidu DIRECT |
| R2 | Global mode, GLOBAL=US-VPS | everything (incl. baidu) via US-VPS |
| T04 | 50 MB download each | works; US-HOME is capped by home upload |
| T06 | Mac/LAN → NAS:1080; wrong password; LAN targets via proxy | all refused |
| T07/T08 | owner: `ssh -t nas 'sudo systemctl stop danted'`, then start | US-HOME fails with no fallback, US-VPS keeps working; recovers with no client change |
| T09 | reboot VPS / NAS | everything returns |
| T11 | `tailscale ping` | direct path, latency recorded |
| T13 | `systemctl restart x-ui` | outbound/client/rule persist |
| China | from mainland China on a non-home network | both nodes work |
Also on the list: traffic accounting against the provider counter, and revoking a client.

## Rollback
- VPS: restore the Xray template backup or delete the home outbound, rule and client; `tailscale down`; `apt remove tailscale`; restore `/etc/nftables.conf.bak.phase1`; the provider snapshot is the last resort.
- NAS: `sudo bash setup-home-egress.sh uninstall <VPS_TS_IP>`.
- Tailscale admin: remove the tag, host, grant and tests entries and delete the VPS machine.

## Files in this skill
- `scripts/setup-home-egress.sh`: NAS-side Dante installer (`install | status | uninstall`). Auto-detects the host's Tailscale IPv4 and internet-facing interface; override with `sudo TS_IP=... EXT_IF=... bash setup-home-egress.sh install <VPS_TS_IP>`.
- `templates/tailscale-policy.json`: the tailnet policy above, with placeholders.
- `templates/clash-profile.example.yaml`: mihomo profile skeleton with both nodes.
