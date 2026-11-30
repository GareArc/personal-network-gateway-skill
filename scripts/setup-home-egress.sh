#!/usr/bin/env bash
# setup-home-egress.sh — install an authenticated SOCKS5 egress (Dante) on the home NAS,
# reachable ONLY over Tailscale from the gateway VPS. Part of the personal network gateway (Phase 2).
#
# Usage (on the NAS; TS_IP and EXT_IF are auto-detected, override via env):
#   sudo bash setup-home-egress.sh install   <VPS_TAILSCALE_IP>
#   sudo bash setup-home-egress.sh status
#   sudo bash setup-home-egress.sh uninstall <VPS_TAILSCALE_IP>
#
# What install does (and nothing else):
#   - apt install dante-server
#   - creates system user 'homeproxy' (no login, no home) with a random 32-hex-char password
#   - writes /etc/danted.conf (backup of the old file kept as /etc/danted.conf.bak.<time>)
#   - systemd drop-in so danted waits for the Tailscale IP and restarts on failure
#   - one ufw rule: allow tcp/1080 on tailscale0 from the VPS only (only if ufw is active)
#   - writes the proxy password to ~<sudo user>/homeproxy.pass (mode 600) for one-time pickup
# It does not touch SSH, Tailscale settings, Docker, or any other service.
set -euo pipefail

TS_IP="${TS_IP:-$(tailscale ip -4 2>/dev/null | head -n1 || true)}"   # this host's Tailscale IPv4 (override with TS_IP=...)
PORT=1080
EXT_IF="${EXT_IF:-$(ip route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)}"   # internet-facing interface (override with EXT_IF=...)
PROXY_USER="homeproxy"
CONF=/etc/danted.conf
DROPIN_DIR=/etc/systemd/system/danted.service.d
UFW_COMMENT="home-egress-vps"

die(){ echo "ERROR: $*" >&2; exit 1; }
[[ $EUID -eq 0 ]] || die "run with sudo"
CMD="${1:-}"; VPS_IP="${2:-}"
valid_ts_ip(){ [[ "$1" =~ ^100\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; }

[[ -n "$TS_IP" ]] || die "could not detect this host's Tailscale IPv4; set TS_IP=100.x.y.z"

case "$CMD" in
install)
  valid_ts_ip "$VPS_IP" || die "give the VPS Tailscale IPv4 (100.x.y.z) as the 2nd argument"
  ip -4 addr show tailscale0 | grep -q "inet $TS_IP/" || die "tailscale0 does not have $TS_IP"
  [[ -n "$EXT_IF" ]] && ip link show "$EXT_IF" >/dev/null 2>&1 || die "internet-facing interface not found; set EXT_IF=..."

  echo "== installing dante-server"
  DEBIAN_FRONTEND=noninteractive apt-get install -y dante-server >/dev/null
  # the package auto-starts with a default config on some releases; stop until configured
  systemctl stop danted 2>/dev/null || true

  echo "== proxy user"
  if ! id "$PROXY_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$PROXY_USER"
  fi
  PASS="$(openssl rand -hex 16)"   # 32 hex chars; avoids tr|head SIGPIPE under pipefail
  echo "$PROXY_USER:$PASS" | chpasswd

  echo "== $CONF"
  [[ -f $CONF ]] && cp -a "$CONF" "$CONF.bak.$(date +%Y%m%d%H%M%S)"
  cat >"$CONF" <<CONF
# Managed by setup-home-egress.sh — personal network gateway (US-HOME egress)
logoutput: syslog
internal: $TS_IP port = $PORT
external: $EXT_IF
clientmethod: none
socksmethod: username
user.privileged: root
user.unprivileged: nobody

# Only the gateway VPS may connect at all.
client pass  { from: $VPS_IP/32 to: 0.0.0.0/0 log: error }
client block { from: 0.0.0.0/0  to: 0.0.0.0/0 log: connect error }

# Never reach home LAN, router, tailnet, loopback or link-local.
socks block { from: 0.0.0.0/0 to: 10.0.0.0/8      log: connect error }
socks block { from: 0.0.0.0/0 to: 172.16.0.0/12   log: connect error }
socks block { from: 0.0.0.0/0 to: 192.168.0.0/16  log: connect error }
socks block { from: 0.0.0.0/0 to: 100.64.0.0/10   log: connect error }
socks block { from: 0.0.0.0/0 to: 127.0.0.0/8     log: connect error }
socks block { from: 0.0.0.0/0 to: 169.254.0.0/16  log: connect error }
socks block { from: 0.0.0.0/0 to: 0.0.0.0/8       log: connect error }
socks block { from: 0.0.0.0/0 to: localhost       log: connect error }

# Everything else: TCP CONNECT only, authenticated.
# (Dante 1.4.3: list keywords like command:/socksmethod: run to end of line, so one per line.)
socks pass {
  from: $VPS_IP/32 to: 0.0.0.0/0
  command: connect
  socksmethod: username
  log: error
}
socks block { from: 0.0.0.0/0  to: 0.0.0.0/0 log: connect error }
CONF
  danted -V -f "$CONF" || { journalctl -t danted -n 5 --no-pager; die "danted config check failed (old config backed up)"; }

  echo "== systemd drop-in"
  mkdir -p "$DROPIN_DIR"
  cat >"$DROPIN_DIR/override.conf" <<UNIT
[Unit]
After=network-online.target tailscaled.service
Wants=network-online.target tailscaled.service

[Service]
ExecStartPre=/bin/sh -c 'for i in \$(seq 1 60); do ip -4 addr show tailscale0 2>/dev/null | grep -q "inet $TS_IP/" && exit 0; sleep 2; done; echo "tailscale IP not up"; exit 1'
Restart=on-failure
RestartSec=10
UNIT
  systemctl daemon-reload
  systemctl enable --now danted
  sleep 1
  systemctl is-active --quiet danted || die "danted failed to start: journalctl -u danted -n 50"

  echo "== ufw"
  if ufw status | grep -q '^Status: active'; then
    ufw allow in on tailscale0 from "$VPS_IP" to "$TS_IP" port "$PORT" proto tcp comment "$UFW_COMMENT" >/dev/null
    ufw status | grep "$UFW_COMMENT" || true
  else
    echo "ufw not active; skipped"
  fi

  OWNER="${SUDO_USER:-root}"
  OUT="$(getent passwd "$OWNER" | cut -d: -f6)/homeproxy.pass"
  umask 077; printf '%s\n' "$PASS" >"$OUT"; chown "$OWNER": "$OUT"; chmod 600 "$OUT"
  echo
  echo "DONE. danted listening on $TS_IP:$PORT for $VPS_IP only."
  echo "Proxy user: $PROXY_USER. Password saved to $OUT (pick it up, then delete it)."
  ;;

status)
  systemctl --no-pager status danted | head -n 5 || true
  ss -tlnp | grep ":$PORT " || echo "nothing listening on :$PORT"
  ufw status | grep "$UFW_COMMENT" || echo "no ufw rule"
  ;;

uninstall)
  systemctl disable --now danted 2>/dev/null || true
  rm -rf "$DROPIN_DIR"; systemctl daemon-reload
  if valid_ts_ip "$VPS_IP" && ufw status | grep -q "$UFW_COMMENT"; then
    ufw delete allow in on tailscale0 from "$VPS_IP" to "$TS_IP" port "$PORT" proto tcp >/dev/null || true
  fi
  apt-get remove -y dante-server >/dev/null || true
  id "$PROXY_USER" >/dev/null 2>&1 && userdel "$PROXY_USER"
  echo "Removed. Backups of $CONF (if any) are left in /etc."
  ;;

*) die "usage: sudo bash $0 install|status|uninstall <VPS_TAILSCALE_IP>";;
esac
