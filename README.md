# personal-network-gateway

An agent skill (Claude Code `SKILL.md` format) for building and maintaining a small personal gateway with two manually selectable egress nodes:

- **US-VPS**: client → VPS (3x-ui / Xray, VLESS + REALITY + Vision on 443) → internet, using the VPS's IP.
- **US-HOME**: client → VPS → Tailscale → authenticated Dante SOCKS5 on a home Linux NAS → home ISP.

```
Mac (Clash Verge Rev / mihomo)
   │  VLESS+REALITY :443
   ▼
VPS ── client A ──► direct outbound ──────────────────────────► internet (VPS IP)
    └─ client B ──► socks outbound ─► Tailscale ─► NAS Dante :1080 ─► internet (home IP)
```

Design choices:
- One public port (443). US-HOME is a second client on the same inbound, routed by user.
- The VPS joins the tailnet as `tag:gateway-vps` and is only allowed to reach `nas:1080`.
- Dante listens only on the NAS's Tailscale IP, accepts only the VPS, requires a password, and refuses LAN, tailnet, loopback and link-local destinations.
- No automatic fallback between nodes. The client needs no Tailscale, the NAS isn't an exit node, and no router port-forwards or domain are required.

## Contents
| Path | What |
|---|---|
| `SKILL.md` | The skill: phases, approval/safety rules, commands, gotchas, acceptance tests, rollback |
| `scripts/setup-home-egress.sh` | NAS-side installer for Dante (`install` / `status` / `uninstall`) |
| `templates/tailscale-policy.json` | Tailnet policy with least-privilege grant and policy tests |
| `templates/clash-profile.example.yaml` | mihomo profile: both nodes, Proxy/Final groups for split routing (Rule mode) plus Global mode, China-safe DNS |

## Use
Copy this folder into your skills directory (e.g. `~/.claude/skills/personal-network-gateway/`), or read `SKILL.md` as a runbook.

## Notable gotchas captured
- Xray ≥ 26.9.8 needs `support-x25519mlkem768: true` in mihomo `reality-opts`. Without it, every connection fails.
- Dante 1.4.3 list keywords (`command:`, `socksmethod:`) consume to end of line, so put one per line.
- `tr … | head` under `set -o pipefail` dies silently with SIGPIPE.
- Re-applying an nftables file that starts with `flush ruleset` wipes Tailscale's chains, so restart `tailscaled` afterwards.

## Disclaimer
An egress IP is not a physical location. Use this only on infrastructure you own, and within the terms of the services you use. No secrets are included. Keep yours (UUIDs, keys, passwords, auth keys) out of version control.
