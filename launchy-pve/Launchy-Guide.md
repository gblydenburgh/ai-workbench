# Launchy on Proxmox VE

Run the script interactively as root on an updated amd64 PVE node with quorum. New installs use a Debian 13 unprivileged LXC with DHCP on vmbr0, 1 CPU, 1 GiB RAM, 512 MiB swap and 12 GiB disk. You can set CTID, STORAGE, TEMPLATE_STORAGE or BRIDGE for new installs. Existing containers retain their resources. Allow extra disk and memory if the Caddy builder fallback is needed.

## Prepare

1. Choose a lowercase hostname in a public zone you control at ClouDNS, such as start.example.com. Let's Encrypt certificates appear in public certificate transparency logs. No public A or AAAA record is required.
2. In ClouDNS API & Resellers, create a dedicated API credential with zone access limited to the needed zone. Restrict its source IP to your outbound public address if stable. Enter an API user ID such as 12345 or sub:12345 for an API sub-user, then the API password. The password is hidden and stored in /etc/launchy/dns.env inside the CT. Protect PVE backups accordingly.
3. Configure access to TCP 443 in your firewall. Caddy accepts requests from any client that can reach the CT. Allow outbound HTTPS, DNS and access to public DNS resolvers 1.1.1.1 and 9.9.9.9 for validation.
4. For migration, take a full PVE backup, check free disk space and confirm the original Launchy container is running. The migration assumes the original unmodified Debian 13 installation and image. It preserves users, JWT secret and data. It does not upgrade the application. Check or change the existing admin password.

## Install or migrate

Copy launchy-pve.sh to the PVE node. Run one command, replacing 123 with the actual CT ID for migration.

```bash
bash launchy-pve.sh --upgrade 123
# Or create a new LXC
bash launchy-pve.sh
```

The installer asks **Allow users to create their own Launchy accounts via HTTPS? (yes/no)**. You must choose explicitly. Answer yes to let anyone who can reach Launchy register, or no to block self-registration through Caddy. Either choice keeps `launchy user-add` available inside the CT. Updating the installer on disk does not change a running site.

Reserve the reported address in DHCP. In pfSense DNS Resolver add a host override pointing the chosen name to this address. Caddy listens on all CT IPv4 interfaces. If the address changes, update the DNS override. Docker remains bound to 127.0.0.1:3080. Use HTTPS explicitly. New installations store a random admin password in /root/launchy-initial-password inside the CT. Change it and remove the file. The old Compose file in a migrated checkout is obsolete. Do not run docker compose from /opt/launchy.

## Verify from a workstation

Replace the sample host and IP. Expect a valid certificate, a working dashboard and no direct connection on port 3080.

```bash
curl -I https://start.example.com/
curl -i -H 'Content-Type: application/json' -d '{}' https://start.example.com/api/auth/register
curl --connect-timeout 3 http://192.168.10.45:3080/
```

The empty registration request creates no account. Expect HTTP 403 if you answered no or a missing-fields error from Launchy if you answered yes. Processes inside the dedicated LXC can still reach the registration API directly. Anyone who can reach the server can view anonymous shared pages.

## Inside the LXC

Enter with `pct enter 123` on the node. Run as root.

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

The daily timer checks main within an hour after midnight, with catch-up after downtime. Results appear in launchy status and the journal. There are no push notifications or automatic application deployments. Review main before updating. Caddy renews certificates automatically. Caddy binary, Docker and OS maintenance are separate manual tasks.

Backups are in /var/lib/launchy-manager/backups. They rely on the matching local Docker image. Avoid image pruning. Restores replace all application data including changes made since the snapshot. Keep independent full CT backups and monitor disk usage. There is no automatic backup deletion. A root-page HTTP check cannot verify every application feature.

## Troubleshooting

```bash
journalctl -u launchy-caddy -n 60
journalctl -u launchy-check -n 30
systemctl list-timers launchy-check.timer
docker port launchy
df -h /
```

For ACME failures check the API ID type, zone permissions, outbound IP restrictions, public DNS propagation and CAA. After editing /etc/launchy/dns.env run systemctl restart launchy-caddy. Caddy retries issuance. Do not rerun a fresh installation to fix certificate errors. If migration fails, inspect the CT and restore the pre-migration PVE backup if needed.

[ClouDNS module](https://github.com/caddy-dns/cloudns) · [Caddy HTTPS](https://caddyserver.com/docs/automatic-https) · [Launchy](https://github.com/Progerance/launchy)

## Resume an interrupted installation

If a new installation stopped before Docker setup with “Temporary failure resolving”, reuse the stopped CT on its PVE node. For example, for CT 110 run:

```bash
bash launchy-pve.sh --resume 110
```

Confirm the ID and enter the LAN DNS resolver available to this VLAN, usually the pfSense interface address. Before creating or starting the CT, the PVE node uses dig (bind9-dnsutils) to query the specified resolver directly for IPv4 addresses for deb.debian.org and security.debian.org. Both must return an A record. Leave the first prompt blank to inherit DNS. After a failed check, enter another address, repeat the same address to retry, or type `q`, `quit` or `exit` to cancel. A blank retry repeats the prompt. Ctrl+C interrupts a pending query.

For fresh and resumed installations, if the host test passes but the CT fails DNS resolution, the installer stops the CT before prompting again. A successful replacement starts the same CT and repeats the checks. Quitting leaves it stopped for `--resume`. Missing routes, unreadable resolver files and unrelated APT failures stop with diagnostics. Upgrades leave the existing resolver untouched.

The installer then sets any specified CT nameserver before boot, checks for a default route and checks both Debian repository hosts as the _apt user and runs an IPv4 APT update before asking for ClouDNS credentials. To supply the resolver noninteractively, set LAN_DNS to its IPv4 address. Leaving it blank keeps the current resolver settings. This does not change the PVE node's DNS.

If the check fails, inspect the displayed routes and resolv.conf. Confirm pfSense DNS Resolver listens on the CT network, permits the subnet and allows UDP and TCP 53. Check DHCP gateway and VLAN configuration if the default route is missing. Resume supports a stopped Debian 13 CT named launchy before Docker setup or after the installer staged Docker, Caddy and the management files but before application deployment. For a system bus connection failure at that stage, rerun with --resume and the existing CT ID. Re-enter the requested settings and ClouDNS credentials. The installer preserves the JWT secret, checks D-Bus and Docker, and reuses the ClouDNS binary. It rejects a staged recovery if application data, a Launchy container or a managed revision already exists. It does not delete or recreate the disk. Use --upgrade only for the original running installation.

On failure the installer prints the CT route, resolver settings, and DNS results for root and _apt. A root-only success suggests checking resolver permissions. For new and resumed installs the script restores mode 0644 only on an unreadable, root-owned regular /etc/resolv.conf. It does not change a resolver symlink or disable the APT sandbox.

If root resolves names but _apt cannot traverse /etc, check the directory mode in the diagnostics. For new or resumed installations the installer repairs a non-symlink CT /etc owned by root:root with mode 0700 to 0755, then checks traversal as _apt. The repair is non-recursive and leaves the PVE host and existing application upgrades untouched.

## Repair a stale Caddy address

If the service journal says “cannot assign requested address” for an old DHCP address, run these commands as root inside the CT. They replace only an IPv4 bind line in the installer-generated configuration. Systemd validates the file on restart.

```bash
ip -4 -br addr show dev eth0
sed -Ei.bak 's/^[[:space:]]*bind [0-9.]+$/    bind 0.0.0.0/' /var/lib/launchy-caddy/Caddyfile
systemctl restart launchy-caddy
ss -lntp 'sport = :443'
```

Check the DNS override against the current eth0 address. The .bak file retains the previous configuration. No reinstall is needed.
