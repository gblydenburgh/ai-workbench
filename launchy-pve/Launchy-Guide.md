# Launchy for Proxmox VE

[Download the standalone installer](https://raw.githubusercontent.com/gblydenburgh/ai-workbench/7048f96cda5907360ce644713498f7f9f3011ec7/launchy-pve/launchy-pve.sh) · [View source](https://github.com/gblydenburgh/ai-workbench/blob/7048f96cda5907360ce644713498f7f9f3011ec7/launchy-pve/launchy-pve.sh)

The default creates a dedicated, unprivileged Debian 13 LXC running Launchy directly under Node.js 22 and systemd. Docker is optional. Both paths include Caddy, Let's Encrypt DNS-01 through ClouDNS, Chromium extension packaging and daily update checks. Application deployment remains manual.

## Fresh native installation

**Before deleting an old CT**, take an independent full Proxmox backup if you want to keep its users, bookmarks, JWT secret or certificates. A fresh install starts with a blank dashboard, new credentials and a new certificate. It does not import the old database. Avoid pointing the same name at two active deployments.

Run on the target amd64 PVE node as root, with quorum and working internet access. The following selects the reviewed installer revision. Run the install command only after the checksum reports OK.

```bash
curl -fSL https://raw.githubusercontent.com/gblydenburgh/ai-workbench/7048f96cda5907360ce644713498f7f9f3011ec7/launchy-pve/launchy-pve.sh -o launchy-pve.sh &&
echo '8b7803f7593d4ae494e602898aa70cddaef1571e318f36b5119f0a194afeae73  launchy-pve.sh' | sha256sum -c - &&
bash launchy-pve.sh --native
```

If the repository requires authentication, download the file through GitHub while signed in and transfer it to the node. The installer itself is pinned above. It fetches upstream Launchy main and current package dependencies during installation.

## Installer choices

Run `bash launchy-pve.sh` for the menu. Press Enter to select native. Replace 105 in these commands with the actual CT ID.

| PVE command | Effect |
|---|---|
| `bash launchy-pve.sh --native` | Create a new native CT with systemd nesting enabled and no Docker |
| `bash launchy-pve.sh --docker` | Create a Docker CT with nesting and keyctl |
| `bash launchy-pve.sh --migrate 105` | Convert a running managed Docker install in place |
| `bash launchy-pve.sh --update-tools 105` | Replace only the management command in a running managed CT |
| `bash launchy-pve.sh --resume 105` | Continue an unfinished, stopped installation |
| `bash launchy-pve.sh --upgrade 105` | Adopt the original unmanaged Debian 13 Docker installation into managed Docker |

## Prepare

- Defaults are one CPU, 1 GiB RAM, 512 MiB swap, a 12 GiB disk and DHCP on vmbr0. Disk and template storage prefer local-lvm and local. Allow extra resources for source builds. Optional overrides include `CTID`, `BRIDGE`, `STORAGE`, `TEMPLATE_STORAGE` and `LAN_DNS`. Example for an unused ID is `CTID=120 BRIDGE=vmbr0 bash launchy-pve.sh --native`.
- The PVE node needs Python 3 and dig (bind9-dnsutils) for explicit resolver tests. The CT requires outbound access for Debian, GitHub, npm, NodeSource, Caddy, ClouDNS and ACME. Docker installs also need Docker repositories. Caddy checks DNS propagation through 1.1.1.1 and 9.9.9.9.
- Choose a lowercase hostname in a public DNS zone you manage. In ClouDNS API & Resellers, create a dedicated API user or sub-user, restrict it to the relevant zone and restrict source IP where practical. Certificate transparency logs can reveal the hostname. DNS-01 does not require WAN forwarding or a public A record.
- Caddy accepts connections on the CT's IPv4 interfaces, with TCP 80 for redirects and TCP 443 for HTTPS. Control access using your firewall. The application binds to 127.0.0.1:3080. No client subnet list is required.

## Prompts

| Prompt | Answer |
|---|---|
| CT confirmation | For existing installations, repeat the ID after checking your backup |
| Resolver | Enter the resolver IPv4 address or leave the first prompt blank to inherit settings |
| Internal FQDN | For example, home.example.com without scheme or port |
| ACME email | Your certificate contact email |
| Allow self-registration | Yes or no, with no default. No blocks the registration path through Caddy. Local user creation remains available |
| ClouDNS API ID | Numeric ID or `sub:12345` for a sub-user |
| API password | Enter at the hidden prompt. Protect /etc/launchy/dns.env and any CT backups |

Explicit resolvers must return IPv4 addresses for both Debian repository hosts. Enter a new IP or repeat the same IP after a failure. Type q, quit or exit to cancel. The installer also checks the CT route, DNS as _apt and actual APT repository access before requesting credentials.

**Private network fetching defaults to enabled.** This permits internal favicon retrieval and other server-side URL requests to private services. Limit access to trusted users, particularly if self-registration is enabled. Use `launchy private-fetch disable` to turn it off.

## First login

Reserve the reported IP in DHCP and configure your pfSense DNS Resolver host override. For home.example.com set host home, domain example.com and the new CT address. If replacing an old CT, check its MAC reservation and update the DNS record.

On the PVE node, replace 105 with the reported CTID.

```bash
pct exec 105 -- cat /root/launchy-initial-password
pct exec 105 -- launchy status
```

Open the HTTPS hostname and sign in as admin with the generated password. Change it, verify the new login and remove the initial password file with `pct exec 105 -- rm /root/launchy-initial-password`. Existing installations retain their passwords during migration.

From a workstation, verify the dashboard, redirect and registration policy. The empty request creates no account.

```bash
curl -I https://home.example.com/
curl -I http://home.example.com/
curl -i -H 'Content-Type: application/json' -d '{}' https://home.example.com/api/auth/register
```

Expect a successful HTTPS response and a redirect from HTTP on new installs. Registration returns 403 when blocked or a missing-fields error when allowed.

## Management

Enter the CT with `pct enter 105`. Run these commands as root **inside** the CT.

| Command | Purpose |
|---|---|
| `launchy status` | Show services, revision, last check and backup IDs |
| `launchy version` | Print the installed application Git revision |
| `launchy check` | Check upstream main without deploying |
| `launchy update` | Build, back up and deploy a changed revision with rollback on failure |
| `launchy self-update` | Fetch the manager from this repository's main branch, display its hash and require UPDATE to install |
| `launchy extensions` | Rebuild the Chromium ZIP from the installed revision |
| `launchy registration enable` / `disable` | Change Caddy registration policy and restart Caddy |
| `launchy private-fetch enable` / `disable` | Change the application environment and restart or recreate the backend |
| `launchy user-add alice` | Create a user with a password of at least 12 characters |
| `launchy backup` | Briefly stop Launchy and save its data and environment |
| `launchy restore ID` | Restore a listed backup after typing RESTORE |
| `launchy rollback` | Restore the previous deployment snapshot after confirmation |
| `launchy restart` | Restart and check the application |
| `launchy logs` | Follow application logs |

Check results are local, with a daily timer and up to an hour of randomized delay. No automatic application deployment or push notification is configured. Caddy renews certificates automatically. Maintain Caddy, the OS and runtime separately. Review changes before updating tools. If the repository is private, use a downloaded installer with --update-tools instead of self-update.

The native manager stages releases under /opt/launchy/releases and switches /opt/launchy/current. It adjusts the upstream listener to loopback and refuses an unrecognized listener pattern. App data and secrets remain in /opt/launchy/data and /opt/launchy/.env. Local backups in /var/lib/launchy-manager/backups require a matching native release or Docker image. Restores replace application data, including changes since the backup. Keep separate full CT backups, monitor free space and retain needed releases and images. Automatic deletion is disabled.

## Browser extension

In Brave, download `https://home.example.com/launchy-extension-chromium.zip` using your actual hostname. Extract it to a permanent folder. Open `brave://extensions`, enable Developer mode and choose **Load unpacked**. Select the directory containing manifest.json, enter your HTTPS address and sign in. Chrome and Edge use equivalent extension pages. The upstream extension requests access to all sites.

For an older managed CT, run `bash launchy-pve.sh --update-tools 105` on PVE and then `pct exec 105 -- launchy extensions`. A ZIP copied into an old Docker container may need rebuilding after container recreation. Newly built images include it. Firefox signing is not included.

## In-place migration

Back up the entire running managed Docker CT first. Run `bash launchy-pve.sh --migrate 105` on PVE and confirm the ID. The installer prepares the same Git revision under Node.js, captures a local backup, stops the Docker app, disables its automatic restart and switches to systemd. It retains the existing Caddy configuration, certificate storage, registration policy and credentials. Older Caddy configurations may still disable redirects. Docker and its stopped container remain installed. Do not start both against the same database.

If activation fails, the installer attempts to restore the Docker snapshot. Use your full PVE backup for a complete reversal. The application rollback command restores application state within the active runtime. Migration is unnecessary for a clean installation.

## Troubleshooting

- **DNS failure** — Verify DHCP, VLAN, default route and resolver access over UDP/TCP 53. The preflight reports root and _apt results. New and resumed CTs repair a root-owned 0700 /etc directory non-recursively and restore read access to an unreadable regular resolver file where applicable.
- **Interrupted setup** — Resume requires a stopped unprivileged Debian 13 CT named launchy. Preserve its launchy-native or launchy-docker tag. Resume is for pre-deployment failures. It rejects an existing database or managed release on native installs. For deployed instances inspect the services instead.
- **HTTPS unavailable** — Check the DNS override and Caddy logs. Caddy retries ACME. Check API user type, zone permission, outbound IP restrictions, propagation and CAA records. After correcting credentials restart launchy-caddy. Do not post the contents of dns.env.
- **Older Caddy bind failure** — If a previous version pinned an obsolete DHCP address, change only that bind directive to `bind 0.0.0.0` in /var/lib/launchy-caddy/Caddyfile, then restart launchy-caddy.

Run inside the CT for diagnostics.

```bash
ip -br -4 addr show eth0
ss -nltp
curl -I http://127.0.0.1:3080/
journalctl -u launchy-caddy -n 60 --no-pager
journalctl -u launchy-check -n 30 --no-pager
systemctl list-timers launchy-check.timer
df -h /
```

For native services use `journalctl -u launchy -n 60 --no-pager`. For Docker use `docker logs --tail 60 launchy`.

[Launchy upstream](https://github.com/Progerance/launchy) · [ClouDNS module](https://github.com/caddy-dns/cloudns) · [Caddy HTTPS](https://caddyserver.com/docs/automatic-https)

### Systemd 257 nesting warning on older native CTs

New native CTs enable nesting for systemd service isolation. To correct an existing CT, wait for installation to finish, shut down the CT, then open **Options → Features → Edit** in Proxmox. Enable **Nesting**, preserve the other feature selections, and start the CT again. Check `launchy status` inside the CT. This requires no reinstall. Docker CTs already enable nesting and keyctl.
