# Launchy on Proxmox VE

This guide covers [installer cccb2f3](https://github.com/gblydenburgh/ai-workbench/blob/cccb2f3b9e02e930185748481cf85206e2196c80/launchy-pve/launchy-pve.sh). It runs Launchy in Docker inside a Debian 13 LXC. Caddy handles HTTPS and renews certificates through ClouDNS DNS-01. The installer checks for application updates daily. You decide when to deploy them.

## Choose the right command

Replace `105` with your container ID (CTID). Run installer commands as root on the **Proxmox node** that owns the CT.

| Goal | Where | Command |
|---|---|---|
| Create a new CT | PVE node | `bash launchy-pve.sh` |
| Continue an unfinished, stopped CT | PVE node | `bash launchy-pve.sh --resume 105` |
| Migrate the original running Docker-only installation | PVE node | `bash launchy-pve.sh --upgrade 105` |
| Check an existing managed installation | PVE node | `pct exec 105 -- launchy status` |
| Update the managed Launchy application | Inside the CT | `launchy update` |

**Running the installer without arguments creates another CT.** If Launchy already works and you only need to fix HTTPS, go to [Troubleshooting](#troubleshooting).

## Download and verify

Run this on the PVE node. The URL selects the exact installer reviewed for this guide. The checksum must report `OK` before you run it.

```bash
curl -fSL https://raw.githubusercontent.com/gblydenburgh/ai-workbench/cccb2f3b9e02e930185748481cf85206e2196c80/launchy-pve/launchy-pve.sh -o launchy-pve.sh &&
echo 'b07078ace45de16298a1321f2797960c23a0a29acbd43aef3c5debe2094af9b1  launchy-pve.sh' | sha256sum -c - &&
bash -n launchy-pve.sh
```

If GitHub requires authentication, download the linked revision while signed in and transfer the file to the node. The [latest installer on main](launchy-pve.sh) may change and have a different checksum.

## Before you start

- Use an updated amd64 PVE node with quorum. The host needs Python 3 and, for an explicit resolver test, `dig` from `bind9-dnsutils`.
- A fresh CT uses DHCP on `vmbr0`, one CPU core, 1 GiB RAM, 512 MiB swap and a 12 GiB disk. It is unprivileged with nesting and keyctl enabled. Allow extra resources if the Caddy builder fallback runs.
- The installer picks the next available CTID and prefers active `local-lvm` disk storage and `local` template storage. Override individual settings if needed, for example `BRIDGE=vmbr1 STORAGE=fast TEMPLATE_STORAGE=local bash launchy-pve.sh`.
- Choose a hostname in a registered zone you manage at ClouDNS. Create a dedicated API user or sub-user under **API & Resellers** with access to that zone. Restrict source IPs if your outbound address is stable. Certificate transparency logs can reveal the hostname.
- Allow outbound DNS and web access for Debian, Docker, GitHub, Caddy, ClouDNS and ACME. Caddy uses `1.1.1.1` and `9.9.9.9` for DNS propagation checks. DNS-01 requires no inbound WAN forwarding or public A record.
- Control access to TCP 443 on your firewall. Caddy listens on all CT IPv4 interfaces without a client subnet filter. The Docker backend listens on `127.0.0.1:3080` inside the CT.

## Private network fetching

The installer defaults to `ALLOW_PRIVATE_FETCH=1` in `/opt/launchy/.env` so Launchy can retrieve icons for internal sites. This also lets other server-side fetch features reach private services. Limit access to trusted users, especially if you enable self-registration. Resuming or migrating preserves an explicit value, including `0`. Downloading the installer does not change an already running deployment.

To opt out on a managed CT, set `ALLOW_PRIVATE_FETCH=0` in that file and recreate the container as root inside the CT. Use the same procedure with `1` to enable it on an older installation.

```bash
LAUNCHY_IMAGE="launchy-local:$(cat /var/lib/launchy-manager/revision)" docker compose -p launchy -f /var/lib/launchy-manager/compose.yaml up -d --force-recreate --pull never
docker exec launchy printenv ALLOW_PRIVATE_FETCH
```

## Install and answer the prompts

Run the appropriate command from the table. For **migration**, take a full PVE backup first. The original Debian 13 CT must have the Launchy Git checkout, database, environment file and Docker container. Migration keeps the existing accounts, data, JWT secret and application revision. Use the management commands afterward. The old Compose file under `/opt/launchy` is obsolete.

| Prompt | What to enter |
|---|---|
| CT confirmation | For resume or migration, repeat the CTID. |
| DNS resolver IPv4 | For new or resumed installs, enter a resolver such as `192.168.1.1` or press Enter to inherit settings. You can also set `LAN_DNS`. Migration keeps the existing resolver. |
| Internal FQDN | Lowercase hostname, for example `home.example.com`. Omit the scheme and port. |
| ACME email | A working contact email for certificate issuance. |
| Allow users to create their own Launchy accounts via HTTPS? | **Yes** lets anyone who can reach the site register. **No** makes Caddy return HTTP 403 for registration. There is no default. Both choices support `launchy user-add` locally. |
| ClouDNS API ID | Enter the numeric API user ID, such as `12345`, or `sub:12345` for a sub-user. |
| ClouDNS API password | Enter the API password at the hidden prompt. The CT stores it in `/etc/launchy/dns.env`. Keep this file and full CT backups private. |

An explicit resolver must return IPv4 addresses for both Debian repository names from the PVE node. The CT then checks its default route, tests lookups as `_apt` and runs an IPv4 APT update before requesting credentials. After a failed DNS test, enter a replacement address or retry the same one. Type `q`, `quit` or `exit` to cancel. A blank retry repeats the prompt. Ctrl+C interrupts a pending query.

## First login and verification

1. Reserve the reported CT address in DHCP. In pfSense, add a **DNS Resolver → Host Override** mapping the hostname to that address. For `home.example.com`, enter host `home` and domain `example.com`.
2. Open **https://home.example.com** using your own hostname. The installer disables HTTP redirects. A connection refusal on plain HTTP can be normal.
3. For a fresh install, sign in as `admin`. Retrieve the generated password from the PVE node with `pct exec 105 -- cat /root/launchy-initial-password`. Change it in Launchy, verify the new login, then run `pct exec 105 -- rm /root/launchy-initial-password`. Migrated accounts retain their passwords.
4. Test from a workstation using your hostname. The second command sends an empty registration request and creates no account.

```bash
curl -I https://home.example.com/
curl -i -H 'Content-Type: application/json' -d '{}' https://home.example.com/api/auth/register
```

Expect HTTP 200 for the dashboard and either HTTP 403 if you chose **No** or an application error about missing fields if you chose **Yes**. Caddy enforces this setting only on HTTPS. The local API remains available. Downloading a newer installer does not change a running site's registration setting.

## Manage Launchy inside the LXC

Enter with `pct enter 105` on the node. Run as root.

| Command | Purpose |
|---|---|
| launchy status | Show current revision, last check, backup IDs and service status |
| launchy check | Compare against upstream main without deploying |
| launchy version | Print installed Git revision |
| launchy update | Manually build upstream main, back up, deploy, check and revert on failure |
| launchy backup | Briefly stop Launchy and save data and .env |
| launchy restore ID | Restore a selected local backup after confirmation |
| launchy rollback | Restore the snapshot from before the last deployment or restore |
| launchy user-add alice | Create an account with a hidden password prompt |
| launchy logs | Follow application logs |
| launchy restart | Restart and check Launchy |

Use a password of at least 12 characters for `launchy user-add`. Enter `RESTORE` when prompted to confirm a restore or rollback.

The daily timer checks main within an hour after midnight, with catch-up after downtime. Results appear in launchy status and the journal. There are no push notifications or automatic application deployments. Review main before updating. Caddy renews certificates automatically. Caddy binary, Docker and OS maintenance are separate manual tasks.

Backups are in /var/lib/launchy-manager/backups. They rely on the matching local Docker image. Avoid image pruning. Restores replace all application data including changes made since the snapshot. Keep independent full CT backups and monitor disk usage. There is no automatic backup deletion. A root-page HTTP check cannot verify every application feature.

## Brave, Chrome and Edge

New images built by this installer package the upstream Chromium extension before Docker builds the image. Download `/launchy-extension-chromium.zip` from your HTTPS site, extract it to a permanent folder, and open `brave://extensions` (or the equivalent browser extensions page). Enable Developer mode and choose **Load unpacked**. Select the folder containing `manifest.json`. Enter your HTTPS Launchy address and sign in. The extension requests access to all sites so it can connect to a self-hosted URL.

Older managed CTs retain their installed management script. Downloading this installer or restarting an existing container does not add the ZIP. If the server returns “Extension not found”, download the [upstream source](https://github.com/Progerance/launchy/archive/refs/heads/main.zip), extract it, and load the `extensions/chromium` folder directly. No server changes are required.

## Troubleshooting

Run the following inside the CT. Check for Caddy on port 443, a loopback-only Docker mapping and a working backend.

```bash
ip -br -4 addr show eth0
ss -nltp
curl -I http://127.0.0.1:3080/
systemctl status launchy-caddy --no-pager -l
```

If HTTPS works in curl but a browser refuses the connection, enter the full HTTPS URL and compare the client's DNS result with the CT address. Check whether browser Secure DNS or a proxy bypasses the local DNS override.


```bash
journalctl -u launchy-caddy -n 60
journalctl -u launchy-check -n 30
systemctl list-timers launchy-check.timer
docker port launchy
df -h /
```

For ACME failures check the API ID type, zone permissions, outbound IP restrictions, public DNS propagation and CAA. After editing /etc/launchy/dns.env run systemctl restart launchy-caddy. Caddy retries issuance. Do not rerun a fresh installation to fix certificate errors. If migration fails, inspect the CT and restore the pre-migration PVE backup if needed.

[ClouDNS module](https://github.com/caddy-dns/cloudns) · [Caddy HTTPS](https://caddyserver.com/docs/automatic-https) · [Launchy](https://github.com/Progerance/launchy)

### Resume an interrupted installation

Run `pct status 105` on the PVE node. The resume path requires a **stopped, unprivileged Debian 13 CT named launchy**. It supports two stages.

- Before Docker and application setup, including a failed DNS or APT check.
- After Docker, Caddy and management files were staged, but before deployment. Recovery preserves the JWT secret, checks D-Bus and Docker and reuses Caddy if the ClouDNS module is present. Re-enter the requested settings and credentials. Existing application data, a managed revision or a Launchy container prevent this recovery path.

When DNS fails inside the CT, the installer stops it before asking for another resolver. Quitting leaves it stopped. Use `bash launchy-pve.sh --resume 105` to continue. If the default route is missing, check the VLAN, DHCP gateway and bridge. If both root and `_apt` fail DNS, check access to the resolver on UDP and TCP 53.

If only `_apt` fails, inspect the reported directory and file modes. For new or resumed installs, the script corrects a root-owned, non-symlink CT `/etc` from 0700 to 0755 without changing its contents recursively. It can also restore read access to a root-owned regular `/etc/resolv.conf`. Other access failures stop with diagnostics.

### Repair a stale Caddy address

If the service journal says “cannot assign requested address” for an old DHCP address, run these commands as root inside the CT. They replace only an IPv4 bind line in the installer-generated configuration. Systemd validates the file on restart.

```bash
ip -4 -br addr show dev eth0
sed -Ei.bak 's/^[[:space:]]*bind [0-9.]+$/    bind 0.0.0.0/' /var/lib/launchy-caddy/Caddyfile
systemctl restart launchy-caddy
ss -lntp 'sport = :443'
```

Check the DNS override against the current eth0 address. The .bak file retains the previous configuration. No reinstall is needed.
