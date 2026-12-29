#!/usr/bin/env bash
# Run interactively on the PVE node: bash launchy-pve.sh (default: native)
# Fresh installs support CTID, STORAGE, TEMPLATE_STORAGE and BRIDGE overrides.
set -Eeuo pipefail
umask 022
die() { echo "Launchy: $*" >&2; exit 1; }
[[ $EUID == 0 && $(uname -m) == x86_64 ]] || die "Requires amd64 and root."
if [[ ${1:-} == --help || ${1:-} == -h ]]; then
  echo 'bash launchy-pve.sh [--native | --docker | --resume ID | --migrate ID | --update-tools ID | --upgrade ID]'
  exit 0
fi
for tool in pct pveam pvesh pvesm ip python3; do command -v "$tool" >/dev/null || die "Missing $tool. Run on the PVE host."; done
mode=new
backend=native
self=$(readlink -f "${BASH_SOURCE[0]}")
guest() { pct exec "$id" -- "$@"; }
usage() { echo 'bash launchy-pve.sh [--native | --docker | --resume ID | --migrate ID | --update-tools ID | --upgrade ID]'; }
if (( ! $# )); then
  printf '%s\n' 'Launchy for Proxmox VE' '1. Native Node.js (default)' '2. Docker' '3. Migrate managed Docker to native' '4. Update management tools' '5. Resume unfinished CT' '6. Exit'
  read -rp 'Selection [1]: ' pick
  case ${pick:-1} in
    1) set -- --native ;;
    2) set -- --docker ;;
    3|4|5) read -rp 'CT ID: ' ct
      case $pick in 3) set -- --migrate "$ct";; 4) set -- --update-tools "$ct";; 5) set -- --resume "$ct";; esac ;;
    6|q) exit 0 ;;
    *) die "Invalid selection" ;;
  esac
fi
case $1 in
  --native|--docker) [[ $# == 1 ]] || die "Unexpected argument"; backend=${1#--} ;;
  --upgrade|--resume|--migrate|--update-tools)
    [[ $# == 2 && $2 =~ ^[1-9][0-9]{2,8}$ ]] || die "Provide a numeric CT ID"
    id=$2; mode=${1#--}; backend=docker ;;
  --help|-h) usage; exit 0 ;;
  *) usage; exit 1 ;;
esac
extract_section() {
  awk -v start="# BEGIN $1" -v end="# END $1" '$0==end {exit} inside {print} $0==start {inside=1}' "$self"
}
if [[ $mode == update-tools || $mode == migrate ]]; then
  guest bash -ec 'test -s /var/lib/launchy-manager/revision && test -x /usr/local/sbin/launchy && test -f /opt/launchy/data/launchy.db && test -f /etc/launchy/dns.env' || die 'A running managed CT is required.'
  read -rp "Back up CT $id. Type $id to confirm $mode: " confirm
  [[ $confirm == "$id" ]] || die "Cancelled"
  if [[ $mode == migrate ]]; then
    guest bash -ec 'test ! -e /var/lib/launchy-manager/native && test -f /var/lib/launchy-manager/compose.yaml && test ! -e /etc/systemd/system/launchy.service && test "$(docker inspect -f "{{.State.Running}}" launchy)" = true'
    extract_section NATIVE | guest bash -se
  fi
  extract_section TOOLS | guest bash -se
  if [[ $mode == migrate ]]; then guest /usr/local/sbin/launchy _migrate; fi
  guest /usr/local/sbin/launchy status
  exit 0
fi
if [[ $mode == upgrade ]]; then
  guest bash -ec 'test -d /opt/launchy/.git && test -f /opt/launchy/data/launchy.db && test -f /opt/launchy/.env && test ! -e /var/lib/launchy-manager && docker inspect launchy >/dev/null && grep -q "^VERSION_CODENAME=trixie" /etc/os-release' || die "Expected a running original Launchy Debian 13 CT. Already managed? Use launchy update."
  read -rp "Back up CT $id first. Type its ID to migrate it in place: " confirm
  [[ $confirm == "$id" ]] || die "Cancelled"
fi
if [[ $mode == resume ]]; then
  config=$(pct config "$id")
  if grep -Eq '^tags: .*launchy-native' <<<"$config"; then backend=native; fi
  grep -qx 'hostname: launchy' <<<"$config" && grep -qx 'unprivileged: 1' <<<"$config" &&
    grep -qx 'ostype: debian' <<<"$config" && [[ $(pct status "$id") == 'status: stopped' ]] ||
    die "Resume requires a stopped unprivileged Debian CT named launchy."
  read -rp "Confirm unfinished Launchy installation by typing CT ID $id: " confirm
  [[ $confirm == "$id" ]] || die "Cancelled"
fi
test_resolver() {
  local host answer ipv4
  python3 - "$dns" <<'DNS' || return 1
import ipaddress,sys
try: ipaddress.IPv4Address(sys.argv[1])
except ValueError: sys.exit('Enter a valid IPv4 address.')
DNS
  command -v dig >/dev/null || die "Install bind9-dnsutils on the PVE node to test a specific resolver."
  for host in deb.debian.org security.debian.org; do
    echo "Testing DNS from the PVE node: $host via $dns ..."
    if ! answer=$(dig -r "@$dns" "$host." A +time=3 +tries=2 +noall +answer); then
      echo "DNS query to $dns failed for $host." >&2
      return 1
    fi
    ipv4=$(awk '$4=="A" {print $5; exit}' <<<"$answer")
    if [[ -z $ipv4 ]]; then
      echo "Resolver $dns returned no IPv4 address for $host." >&2
      return 1
    fi
    echo "DNS OK: $host -> $ipv4"
  done
}
choose_resolver() {
  local prompt='DNS resolver IPv4 (blank to inherit, q to quit): '
  local retry='Enter another DNS server IPv4 (q to quit): '
  if [[ $1 == retry ]]; then prompt=$retry; dns=''; fi
  while true; do
    if [[ -z $dns ]]; then
      read -rp "$prompt" dns || { echo 'Input closed. Exiting.' >&2; exit 1; }
    fi
    case ${dns,,} in
      q|quit|exit) echo 'Cancelled DNS setup.'; exit 0 ;;
      '') if [[ $prompt != "$retry" ]]; then
            echo "Testing inherited DNS inside the CT after startup."
            return 0
          fi ;;
      *) if test_resolver; then return 0; fi ;;
    esac
    dns=''
    prompt=$retry
  done
}
dns=${LAN_DNS:-}
if [[ $mode != upgrade ]]; then choose_resolver initial; fi
if [[ $mode == new ]]; then
id=${CTID:-$(pvesh get /cluster/nextid)}
bridge=${BRIDGE:-vmbr0}
[[ $id =~ ^[1-9][0-9]{2,8}$ ]] || die "Invalid CTID"
[[ $bridge =~ ^[a-zA-Z0-9_.-]+$ ]] && ip link show dev "$bridge" >/dev/null || die "Check BRIDGE"
pvesh get /cluster/nextid --vmid "$id" >/dev/null || die "ID $id unavailable"
choose_storage() {
  local rows
  rows=$(pvesm status --content "$1" --enabled 1) || return 1
  awk -v want="$2" -v preferred="$3" '
    $3=="active" && (!want || $1==want) {
      if (!selected || $1==preferred) selected=$1
    }
    END {if (!selected) exit 1; print selected}' <<<"$rows"
}
disk=$(choose_storage rootdir "${STORAGE:-}" local-lvm) || die "Check STORAGE for container disks"
cache=$(choose_storage vztmpl "${TEMPLATE_STORAGE:-}" local) || die "Check TEMPLATE_STORAGE"
echo "Creating Launchy CT $id on $disk, DHCP via $bridge. Template storage: $cache"
pveam update
template=$(pveam available --section system | awk '$2 ~ /^debian-13-standard_.*_amd64.tar.(zst|xz|gz)$/ {print $2}' | sort -V | tail -1)
[[ -n $template ]] || die "Debian 13 template unavailable. Update Proxmox."
volume="$cache:vztmpl/$template"
if ! pveam list "$cache" | awk -v v="$volume" '$1==v {found=1} END {exit !found}'; then
  pveam download "$cache" "$template"
fi
options=(--features nesting=1 --tags launchy-native)
if [[ $backend == docker ]]; then options=(--features nesting=1,keyctl=1 --tags launchy-docker); fi
pct create "$id" "$volume" --hostname launchy --rootfs "$disk:12" \
  --cores 1 --memory 1024 --swap 512 --unprivileged 1 "${options[@]}" \
  --net0 "name=eth0,bridge=$bridge,ip=dhcp,type=veth" --onboot 0
fi
if [[ $mode != upgrade ]]; then
if [[ -n $dns ]]; then pct set "$id" --nameserver "$dns"; fi
failed() {
  echo "Installation failed. Stopping CT $id and retaining it for inspection. Check pct status $id." >&2
  pct stop "$id" || true
  exit 1
}
trap failed ERR INT TERM
pct start "$id"
else
  trap 'echo "Migration interrupted. Inspect CT $id before retrying. Keep the PVE backup." >&2' ERR
fi
while true; do
for i in {1..60}; do
  addr=$(guest ip -4 -o addr show dev eth0 scope global | awk 'NR==1 {split($4,x,"/");print x[1]}') || addr=''
  [[ -n $addr ]] && break
  sleep 2
done
python3 - "$addr" <<'ADDRESS'
import ipaddress as ip,sys
a=ip.IPv4Address(sys.argv[1])
ADDRESS
if [[ $mode == resume ]]; then
  guest bash -ec '
    grep -q "^VERSION_CODENAME=trixie" /etc/os-release || exit 1
    if [[ $1 == native ]]; then
      test ! -e /var/lib/launchy-manager/revision
      test ! -e /opt/launchy/.git
      test ! -e /opt/launchy/data/launchy.db
      test ! -e /var/lib/docker
      exit 0
    fi
    if [[ ! -e /opt/launchy && ! -e /var/lib/launchy-manager && ! -e /etc/launchy && ! -e /var/lib/docker ]] && ! command -v docker; then
      exit 0
    fi
    # Only recover our staged installer before Launchy has ever been deployed.
    test -f /var/lib/launchy-manager/compose.yaml
    test -x /usr/local/sbin/launchy
    test -f /etc/systemd/system/launchy-caddy.service
    test -f /opt/launchy/.env
    grep -q "^JWT_SECRET=." /opt/launchy/.env
    test ! -e /opt/launchy/.git
    test ! -e /var/lib/launchy-manager/revision
    test -d /opt/launchy/data
    test -z "$(ls -A /opt/launchy/data)"
    systemctl start docker
    containers=$(docker ps -aq --filter name=^/launchy$)
    test -z "$containers"
    echo "Resuming staged installation. Preserving the existing JWT secret."
  ' _ "$backend" </dev/null || { echo "Refusing resume. Expected an unfinished Debian 13 Launchy CT with no deployed application." >&2; failed; }
  mode=new
fi
result=$(trap - ERR; guest bash -se -- "$mode" <<'PREFLIGHT'
set -euo pipefail
exec 3>&1 1>&2
umask 022
diagnose() {
  echo 'CT networking at failure:' >&2
  ip -4 route >&2
  ls -ld / /etc /etc/resolv.conf /etc/nsswitch.conf /etc/hosts >&2 || :
  for file in /etc/resolv.conf /etc/nsswitch.conf /etc/hosts; do
    if ! runuser -u _apt -- test -r "$file"; then
      echo "_apt cannot read $file" >&2
    fi
  done
  stat -Lc 'Resolver target: %a %U:%G' /etc/resolv.conf >&2 || :
  cat /etc/resolv.conf >&2 || :
  for host in deb.debian.org security.debian.org; do
    for account in root _apt; do
      if timeout 8 runuser -u "$account" -- getent ahostsv4 "$host" >/dev/null; then
        echo "$account lookup $host OK" >&2
      else
        echo "$account lookup $host FAILED" >&2
      fi
    done
  done
}
echo 'Checking DNS access inside the CT as _apt ...'
# Earlier installs could leave the guest's /etc inaccessible to non-root users.
# Repair only the directory itself on an unfinished Launchy CT.
if [[ $1 == new && -d /etc && ! -L /etc && $(stat -c '%u:%g:%a' /etc) == 0:0:700 ]]; then
  echo 'Restoring CT /etc directory permissions from 0700 to 0755 (non-recursive).'
  chmod 0755 /etc
fi
for dir in / /etc; do
  if ! runuser -u _apt -- test -x "$dir"; then
    echo "The _apt account cannot traverse $dir. Check the CT directory permissions." >&2
    diagnose
    exit 1
  fi
done
if [[ $1 == new && -f /etc/resolv.conf && ! -L /etc/resolv.conf && -O /etc/resolv.conf ]] &&
   ! runuser -u _apt -- test -r /etc/resolv.conf; then
  echo 'Restoring read access to the CT resolver file for _apt.'
  chmod 0644 /etc/resolv.conf
fi
if ! runuser -u _apt -- test -r /etc/resolv.conf; then
  diagnose
  exit 1
fi
ready=no
for attempt in {1..2}; do
  if ip -4 route show default | grep -q '^default' &&
     timeout 8 runuser -u _apt -- getent ahostsv4 deb.debian.org >/dev/null &&
     timeout 8 runuser -u _apt -- getent ahostsv4 security.debian.org >/dev/null; then
    ready=yes
    break
  fi
  sleep 2
done
dns_failure() {
  diagnose
  if [[ $1 == new ]] && ip -4 route show default | grep -q '^default'; then
    echo RETRY_DNS >&3
    exit 0
  fi
  exit 1
}
if [[ $ready != yes ]]; then dns_failure "$1"; fi
log=$(mktemp)
trap 'rm -f "$log"' EXIT
if ! LC_ALL=C apt-get -o Acquire::ForceIPv4=true -o Acquire::Retries=2 update --error-on=any </dev/null 2>&1 | tee "$log"; then
  if grep -Eq 'Temporary failure resolving|Could not resolve' "$log"; then dns_failure "$1"; fi
  diagnose
  exit 1
fi
echo 'Debian repository access verified by APT.'
PREFLIGHT
)
if [[ $result != *RETRY_DNS* ]]; then break; fi
echo "CT $id DNS lookup failed. Stopping the CT before retrying. You can resume it with --resume $id."
pct stop "$id"
trap - ERR INT TERM
choose_resolver retry
pct set "$id" --nameserver "$dns"
trap failed ERR INT TERM
pct start "$id"
done
read -rp 'Internal FQDN in your registered DNS zone: ' fqdn
read -rp 'ACME email: ' email
while true; do
  read -rp 'Allow users to create their own Launchy accounts via HTTPS? (yes/no): ' choice || die "Registration choice required."
  case ${choice,,} in
    y|yes) registration=allow; break ;;
    n|no) registration=block; break ;;
    *) echo 'Please answer yes or no. There is no default.' >&2 ;;
  esac
done
read -rp 'ClouDNS API user ID, or sub:12345 for a sub-user: ' authid
key=CLOUDNS_AUTH_ID
if [[ $authid == sub:* ]]; then key=CLOUDNS_SUB_AUTH_ID; authid=${authid#sub:}; fi
[[ $authid =~ ^[0-9]+$ ]] || die "Expected a numeric ClouDNS API ID"
python3 - "$fqdn" "$email" <<'VALIDATE'
import re,sys
host,email=sys.argv[1:]
labels=host.split('.')
if len(host)>253 or len(labels)<2 or not all(re.fullmatch('[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?',x) for x in labels):
    sys.exit('Use a lowercase DNS hostname')
if not re.fullmatch(r'[a-zA-Z0-9_.+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}',email):
    sys.exit('Invalid email')
VALIDATE
IFS= read -rsp 'ClouDNS API password (hidden): ' token
echo
[[ -n $token ]] || die "Missing API password"
guest bash -se -- "$mode" "$fqdn" "$email" "$registration" "$backend" <<'GUEST'
set -euo pipefail
mode=$1 fqdn=$2 email=$3 registration=$4 backend=$5
umask 022
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8
apt-get -o Acquire::ForceIPv4=true -o Acquire::Retries=5 install -y ca-certificates curl git openssl python3 iproute2
if [[ $backend == native ]]; then
# BEGIN NATIVE
set -euo pipefail
umask 022
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8
apt-get -o Acquire::Retries=3 update --error-on=any </dev/null
apt-get install -y ca-certificates curl gnupg build-essential python3 git openssl dbus </dev/null
install -d -m 755 /etc/apt/keyrings
curl -fsSL --retry 3 https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --batch --yes --dearmor -o /etc/apt/keyrings/launchy-node.gpg
chmod 644 /etc/apt/keyrings/launchy-node.gpg
echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/launchy-node.gpg] https://deb.nodesource.com/node_22.x nodistro main' >/etc/apt/sources.list.d/launchy-node.list
apt-get -o Acquire::Retries=3 update --error-on=any </dev/null
apt-get install -y nodejs </dev/null
node -e 'if(process.versions.node.split(".")[0] !== "22") process.exit(1)'
for user in launchy launchy-build; do
  id "$user" >/dev/null 2>&1 || useradd -r -U -M -d /nonexistent -s /usr/sbin/nologin "$user"
done
install -d -m 755 /opt/launchy /opt/launchy/releases
cat >/etc/systemd/system/launchy.service <<'UNIT'
[Unit]
Description=Launchy native dashboard
After=network.target
[Service]
User=launchy
Group=launchy
WorkingDirectory=/opt/launchy/current
EnvironmentFile=/opt/launchy/.env
ExecStart=/usr/bin/env PORT=3080 NODE_ENV=production /usr/bin/node server.js
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=/opt/launchy/data
PrivateTmp=true
ProtectHome=true
UMask=0077
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
# END NATIVE
fi
if [[ $mode == new && ! -f /opt/launchy/.env ]]; then
if [[ $backend == docker ]]; then
install -d -m 0755 /etc/apt/keyrings
curl -fsSL --retry 4 https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
chmod 644 /etc/apt/keyrings/docker.asc
echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable' > /etc/apt/sources.list.d/docker.list
apt-get -o Acquire::ForceIPv4=true -o Acquire::Retries=5 update --error-on=any
apt-get -o Acquire::ForceIPv4=true -o Acquire::Retries=5 install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
fi
  mkdir -p /opt/launchy/data
  secret=$(openssl rand -hex 48)
  (umask 077; printf 'JWT_SECRET=%s\n' "$secret" > /opt/launchy/.env)
  unset secret
fi
echo "Checking the CT system bus..."
systemctl daemon-reload
if ! systemctl is-active --quiet dbus.service; then
  systemctl start dbus.socket dbus.service || {
    journalctl -u dbus.service -n 30 --no-pager >&2
    exit 1
  }
fi
systemctl is-active dbus.service
if [[ $backend == docker ]]; then docker info >/dev/null; fi
chmod 600 /opt/launchy/.env
# Keep explicit administrator choices when resuming or migrating.
if ! grep -Eq '^[[:space:]]*(export[[:space:]]+)?ALLOW_PRIVATE_FETCH([[:space:]]*=|[[:space:]]*$)' /opt/launchy/.env; then
  printf '\nALLOW_PRIVATE_FETCH=1\n' >> /opt/launchy/.env
fi
echo 'Private network fetching defaults to enabled for all server-side URL requests. Review /opt/launchy/.env if users are untrusted.'
install -d -m 700 /etc/launchy /var/lib/launchy-manager/backups
if [[ $backend == native ]]; then
  echo 1 >/var/lib/launchy-manager/native
  install -d -o launchy -g launchy -m 700 /opt/launchy/data
fi
id launchy-caddy >/dev/null 2>&1 || useradd -r -d /var/lib/launchy-caddy -s /usr/sbin/nologin launchy-caddy
install -d -o launchy-caddy -g launchy-caddy -m 700 /var/lib/launchy-caddy
bin=/usr/local/bin/launchy-caddy
if [[ -x $bin ]] && "$bin" list-modules | grep -Fx dns.providers.cloudns; then
  echo "Reusing installed Caddy with ClouDNS."
elif ! (curl -fsSL --retry 2 --max-time 180 'https://caddyserver.com/api/download?os=linux&arch=amd64&p=github.com%2Fcaddy-dns%2Fcloudns' -o "$bin" &&
      chmod 755 "$bin" && "$bin" list-modules | grep -Fx dns.providers.cloudns); then
  if [[ $backend == native ]]; then
    echo "Building Caddy with ClouDNS locally using xcaddy..."
    apt-get install -y golang-go </dev/null
    tmp=$(mktemp -d)
    chown launchy-build:launchy-build "$tmp"
    runuser -u launchy-build -- env HOME="$tmp" GOBIN="$tmp" GOTOOLCHAIN=auto GOMAXPROCS=1 GOMEMLIMIT=600MiB bash -ec '
      cd "$HOME"
      go install github.com/caddyserver/xcaddy/cmd/xcaddy@latest
      ./xcaddy build --with github.com/caddy-dns/cloudns --output "$HOME/caddy"
    ' </dev/null
    install -m 755 "$tmp/caddy" "$bin"
    rm -rf -- "$tmp"
    "$bin" list-modules | grep -Fx dns.providers.cloudns
  else
  echo "Building the ClouDNS module with the official Caddy builder..."
  tmp=$(mktemp -d)
  docker run --rm --pull always -e GOMAXPROCS=1 -e GOMEMLIMIT=600MiB -v "$tmp:/out" caddy:builder \
    xcaddy build --with github.com/caddy-dns/cloudns --output /out/caddy </dev/null
  install -m 755 "$tmp/caddy" "$bin"
  rm -f "$tmp/caddy"; rmdir "$tmp"
  "$bin" list-modules | grep -Fx dns.providers.cloudns
  fi
fi
if [[ $backend == docker ]]; then
cat >/var/lib/launchy-manager/compose.yaml <<'YAML'
services:
  launchy:
    image: ${LAUNCHY_IMAGE:?Use the launchy command}
    container_name: launchy
    restart: unless-stopped
    ports:
      - "127.0.0.1:3080:3000"
    volumes:
      - /opt/launchy/data:/app/data
    env_file: /opt/launchy/.env
    environment:
      NODE_ENV: production
      PORT: "3000"
YAML
fi
case "$registration" in
  allow) signup_rules='' ;;
  block) signup_rules='    @signup path_regexp signup (?i)^/+api/+auth/+register/*
    respond @signup 403' ;;
  *) echo 'Missing registration choice' >&2; exit 1 ;;
esac
cat >/var/lib/launchy-caddy/Caddyfile <<CADDY
{
    admin off
    email $email
    acme_ca https://acme-v02.api.letsencrypt.org/directory
}
$fqdn {
    bind 0.0.0.0
    tls {
        dns cloudns
        resolvers 1.1.1.1 9.9.9.9
    }
$signup_rules
    reverse_proxy 127.0.0.1:3080
}
CADDY
cat >/etc/systemd/system/launchy-caddy.service <<'SERVICE'
[Unit]
Description=Launchy HTTPS (Caddy)
After=network-online.target
Wants=network-online.target
[Service]
User=launchy-caddy
Group=launchy-caddy
Environment=HOME=/var/lib/launchy-caddy
EnvironmentFile=/etc/launchy/dns.env
ExecStartPre=/usr/local/bin/launchy-caddy validate --config /var/lib/launchy-caddy/Caddyfile --adapter caddyfile
ExecStart=/usr/local/bin/launchy-caddy run --config /var/lib/launchy-caddy/Caddyfile --adapter caddyfile
Restart=on-failure
RestartSec=10
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ReadWritePaths=/var/lib/launchy-caddy
ProtectHome=yes
PrivateTmp=yes
UMask=0077
[Install]
WantedBy=multi-user.target
SERVICE
cat >/etc/systemd/system/launchy-check.service <<'SERVICE'
[Unit]
Description=Compare Launchy Git revisions without applying updates
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/launchy check
SERVICE
cat >/etc/systemd/system/launchy-check.timer <<'TIMER'
[Unit]
Description=Daily Launchy update check
[Timer]
OnCalendar=daily
RandomizedDelaySec=1h
Persistent=true
[Install]
WantedBy=timers.target
TIMER
# BEGIN TOOLS
set -euo pipefail
umask 022
tool=$(mktemp /usr/local/sbin/.launchy.XXXXXX)
cat >"$tool" <<'MANAGER'
#!/usr/bin/python3
"""Local Launchy management for a dedicated Debian LXC."""
import datetime, fcntl, getpass, json, os, re, shutil, subprocess, sys, tempfile, time
from pathlib import Path
from urllib.request import urlopen, Request
from urllib.error import HTTPError

root = Path('/opt/launchy')
state = Path('/var/lib/launchy-manager')
backups = state / 'backups'
current = state / 'revision'
repo = 'https://github.com/Progerance/launchy.git'
compose = ['docker','compose','-p','launchy','-f',str(state/'compose.yaml')]
usage = 'launchy check | version | update | backup | restore ID | rollback | status | logs | restart | user-add [NAME] | extensions | self-update | registration enable|disable | private-fetch enable|disable'

def run(*args, capture=False, **kw):
    p = subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE if capture else None, **kw)
    if capture:
        return p.stdout.strip()

def write(path, value):
    temp = path.with_suffix('.new')
    temp.write_text(value+'\n')
    temp.replace(path)

def revision():
    return current.read_text().strip()

def image(rev):
    if not re.fullmatch('[0-9a-f]{40}',rev):
        raise ValueError('Invalid revision')
    return 'launchy-local:'+rev

def check():
    latest = run('git','ls-remote','--exit-code',repo,'refs/heads/main',capture=True,timeout=90).split()[0]
    image(latest)
    report = f"{datetime.datetime.now(datetime.timezone.utc).isoformat()} Installed {revision()}  main {latest}  "
    report += 'Up to date' if latest == revision() else 'Revision differs. Review upstream, then run launchy update manually.'
    write(state/'last-check',report)
    print(report)
    return latest

def package_chromium(checkout):
    import zipfile
    src = checkout / 'extensions/chromium'
    manifest = json.loads((src/'manifest.json').read_text())
    popup = manifest['action']['default_popup']
    for name in [popup, 'popup.js', 'popup.css', *manifest['icons'].values()]:
        if not (src/name).is_file():
            raise ValueError('Missing extension file: '+name)
    archive = checkout/'public/launchy-extension-chromium.zip'
    with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED) as z:
        for item in sorted(src.rglob('*')):
            if item.is_file() and not item.is_symlink():
                z.write(item, item.relative_to(src))
        z.write(checkout/'LICENSE', 'LICENSE')
    # The Docker build runs with a restrictive umask. Serve the ZIP as a public asset.
    archive.chmod(0o644)

def native():
    return (state/'native').exists()

def release(rev):
    image(rev)
    return root/'releases'/rev

def prepare_native(rev):
    dest=release(rev)
    if (dest/'.ready').is_file():
        return
    with tempfile.TemporaryDirectory(dir='/var/tmp') as tmp:
        path=Path(tmp)
        run('git','init','-q',tmp)
        run('git','-C',tmp,'fetch','--depth=1',repo,rev)
        run('git','-C',tmp,'checkout','-q','--detach','FETCH_HEAD')
        if run('git','-C',tmp,'rev-parse','HEAD',capture=True)!=rev:
            raise ValueError('Wrong checkout')
        shutil.rmtree(path/'.git')
        server=path/'server.js'
        source=server.read_text()
        if source.count('app.listen(PORT, () => {')!=1:
            raise ValueError('Upstream listener changed. Review before deploying.')
        server.write_text(source.replace('app.listen(PORT, () => {',"app.listen(PORT, '127.0.0.1', () => {"))
        run('chown','-R','launchy-build:launchy-build',tmp)
        run('runuser','-u','launchy-build','--','env','HOME='+tmp,'npm_config_jobs=1',
            'npm','ci','--omit=dev','--no-audit','--no-fund',cwd=tmp,stdin=subprocess.DEVNULL)
        shutil.rmtree(path/'.npm',ignore_errors=True)
        run('chown','-R','root:root',tmp)
        run('chmod','-R','u+rwX,go+rX,go-w',tmp)
        package_chromium(path)
        if (path/'data').is_dir():
            (path/'data').rmdir()
        (path/'data').symlink_to(root/'data',target_is_directory=True)
        (path/'.ready').touch()
        stage=dest.with_suffix('.staging')
        if stage.exists(): shutil.rmtree(stage)
        shutil.copytree(path,stage,symlinks=True)
        stage.rename(dest)

def activate(rev):
    dest=release(rev)
    if not (dest/'.ready').is_file(): raise ValueError('Missing native release')
    if (root/'data').is_symlink(): raise ValueError('Unexpected data symlink')
    run('chown','-R','launchy:launchy',root/'data')
    link=root/'.next'
    link.unlink(missing_ok=True)
    link.symlink_to(dest)
    link.replace(root/'current')
    run('systemctl','restart','launchy.service')
    health()
    sockets=run('ss','-H','-lnt','sport = :3080',capture=True).splitlines()
    if len(sockets)!=1 or sockets[0].split()[3]!='127.0.0.1:3080':
        run('systemctl','stop','launchy.service')
        raise RuntimeError('Unexpected listener for native backend')
    write(current,rev)

def service(action):
    if native(): run('systemctl',action,'launchy.service')
    else: run('docker',action,'launchy')

def migrate():
    if native(): raise ValueError('Already native')
    rev=revision()
    prepare_native(rev)
    previous=snapshot()
    try:
        run('docker','update','--restart=no','launchy')
        write(state/'native','1')
        activate(rev)
        run('systemctl','enable','launchy.service')
        write(state/'rollback',previous.name)
    except BaseException:
        subprocess.run(['systemctl','disable','--now','launchy.service'])
        (state/'native').unlink(missing_ok=True)
        apply_backup(previous)
        raise
    print('Native launch succeeded. Docker container stopped and retained. Backup:',previous.name)

def extensions():
    with tempfile.TemporaryDirectory(dir=state) as tmp:
        path=Path(tmp)
        rev=revision()
        run('git','init','-q',tmp)
        run('git','-C',tmp,'fetch','--depth=1',repo,rev)
        run('git','-C',tmp,'checkout','-q','--detach','FETCH_HEAD')
        package_chromium(path)
        name='launchy-extension-chromium.zip'
        if native():
            shutil.copyfile(path/'public'/name,release(rev)/'public'/name)
            (release(rev)/'public'/name).chmod(0o644)
        else:
            run('docker','cp',path/'public'/name,'launchy:/app/public/'+name)
        print('Download /'+name+' from the dashboard host.')

def toggle(cmd,action):
    if action not in ('enable','disable'): raise ValueError(usage)
    enabled=action=='enable'
    if cmd=='private-fetch':
        p=root/'.env'
        before=p.read_text()
        cleaned=re.sub(r'(?m)^\s*(?:export\s+)?ALLOW_PRIVATE_FETCH\s*=.*$','',before)
        write(p,cleaned.rstrip()+'\nALLOW_PRIVATE_FETCH='+str(int(enabled)))
        try: up(revision())
        except BaseException:
            write(p,before.rstrip('\n'))
            up(revision())
            raise
    else:
        p=Path('/var/lib/launchy-caddy/Caddyfile')
        before=p.read_text()
        lines=[l for l in before.splitlines() if not l.strip().startswith(('@signup ','respond @signup '))]
        matches=[i for i,l in enumerate(lines) if l.strip()=='reverse_proxy 127.0.0.1:3080']
        if len(matches)!=1: raise ValueError('Unexpected Caddyfile')
        i=matches[0]
        if not enabled:
            lines[i:i]=['    @signup path_regexp signup (?i)^/+api/+auth/+register/*','    respond @signup 403']
        def save(text):
            p.write_text(text)
            run('systemctl','restart','launchy-caddy')
        try: save('\n'.join(lines)+'\n')
        except BaseException:
            save(before)
            raise
    print(cmd,action+'d')

def self_update():
    import hashlib
    url='https://raw.githubusercontent.com/gblydenburgh/ai-workbench/main/launchy-pve/launchy-pve.sh'
    with urlopen(url,timeout=30) as response:
        data=response.read().decode()
    code=data.split("<<'MANAGER'\n",1)[1].split('\nMANAGER\n',1)[0]+'\n'
    compile(code,'launchy','exec')
    if 'def native()' not in code: raise ValueError('Incompatible manager')
    print('New manager SHA256',hashlib.sha256(code.encode()).hexdigest())
    if input('Type UPDATE to replace the local management command: ')!='UPDATE': return
    target=Path('/usr/local/sbin/launchy')
    shutil.copy2(target,state/'launchy.previous')
    write(target,code.rstrip('\n'))
    target.chmod(0o755)

def build(rev):
    if native():
        rev=rev or run('git','ls-remote','--exit-code',repo,'refs/heads/main',capture=True).split()[0]
        prepare_native(rev)
        return rev
    # The build context must never contain production data or .env.
    with tempfile.TemporaryDirectory(dir=state) as tmp:
        run('git','clone','--depth','1','--branch','main',repo,tmp)
        actual = run('git','-C',tmp,'rev-parse','HEAD',capture=True)
        if rev and actual != rev:
            raise ValueError('main moved during download. Review and retry.')
        package_chromium(Path(tmp))
        run('docker','build','--pull','-t',image(actual),tmp)
        return actual

def health():
    for _ in range(45):
        try:
            with urlopen('http://127.0.0.1:3080/',timeout=3) as response:
                if response.status == 200:
                    return
        except OSError:
            pass
        time.sleep(2)
    raise RuntimeError('Launchy did not respond on loopback')

def up(rev):
    if native(): return activate(rev)
    run(*compose,'up','-d','--force-recreate','--pull','never',env=dict(os.environ,LAUNCHY_IMAGE=image(rev)))
    if run('docker','port','launchy','3000/tcp',capture=True) != '127.0.0.1:3080':
        service('stop')
        raise RuntimeError('Unexpected Docker port mapping')
    health()
    write(current,rev)

def snapshot():
    name = datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%S%fZ')
    dest = backups/name
    dest.mkdir()
    service('stop')
    try:
        run('tar','-C',root,'-czf',dest/'app.tgz','data','.env')
        write(dest/'revision',revision())
    except BaseException:
        shutil.rmtree(dest,ignore_errors=True)
        service('start')
        raise
    print('Backup',name,flush=True)
    return dest

def verify(dest):
    if not re.fullmatch('[0-9]{8}T[0-9]{12}Z',dest.name) or dest.parent != backups:
        raise ValueError('Use an ID from launchy status')
    rev = (dest/'revision').read_text().strip()
    if native():
        if not (release(rev)/'.ready').is_file(): raise ValueError('Matching native release is missing')
    else: run('docker','image','inspect',image(rev),capture=True)
    run('tar','-tzf',dest/'app.tgz',capture=True)
    return rev

def apply_backup(dest):
    rev = verify(dest)
    if native(): service('stop')
    elif run('docker','ps','-aq','--filter','name=^/launchy$',capture=True):
        run('docker','rm','-f','launchy')
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        run('tar','-xzf',dest/'app.tgz','-C',tmp)
        if not (Path(tmp)/'data/launchy.db').is_file() or not (Path(tmp)/'.env').is_file():
            raise ValueError('Incomplete snapshot')
        if (root/'data').exists():
            (root/'data').rename(Path(tmp)/'previous')
        (Path(tmp)/'data').rename(root/'data')
        (Path(tmp)/'.env').replace(root/'.env')
    up(rev)

def change(target=None):
    if target:
        verify(target)
        print('Restore replaces all app data, accounts and settings with the selected snapshot.')
        if input('Type RESTORE to proceed: ') != 'RESTORE':
            return
    else:
        rev = check()
        if rev == revision():
            return
        build(rev)
    previous = snapshot()
    try:
        if target:
            apply_backup(target)
        else:
            up(rev)
        write(state/'rollback',previous.name)
    except BaseException:
        print('Change failed. Restoring',previous.name,file=sys.stderr)
        apply_backup(previous)
        raise
    print('Running',revision())

def add_user():
    name = sys.argv[2] if len(sys.argv)>2 else input('Username: ').strip()
    password = getpass.getpass('New password (12+ characters): ')
    if not name or len(password)<12 or password != getpass.getpass('Repeat password: '):
        raise ValueError('Check username, password length and confirmation')
    data = json.dumps(dict(username=name,password=password,language='en')).encode()
    try:
        with urlopen(Request('http://127.0.0.1:3080/api/auth/register',data,{'Content-Type':'application/json'}),timeout=20):
            print('Created',name)
    except HTTPError as exc:
        raise ValueError('Registration failed, HTTP '+str(exc.code)) from None

def main():
    cmd = sys.argv[1] if len(sys.argv)>1 else 'help'
    if cmd in ('help','--help','-h'):
        print(usage)
        return
    if os.geteuid():
        raise ValueError('Run as root inside the Launchy LXC')
    os.umask(0o077)
    os.environ['NO_PROXY']='127.0.0.1,localhost'
    if cmd == 'logs':
        if native(): os.execvp('journalctl',['journalctl','-u','launchy.service','-n','100','-f'])
        os.execvp('docker',['docker','logs','--tail','100','-f','launchy'])
    lock = (state/'lock').open('w')
    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    if cmd == '_install' and not current.exists():
        if native():
            up(build(None))
        elif (root/'.git').exists():
            rev = run('git','-C',root,'rev-parse','HEAD',capture=True)
            run('docker','tag',run('docker','inspect','-f','{{.Image}}','launchy',capture=True),image(rev))
            write(current,rev)
            saved = snapshot()
            write(state/'rollback',saved.name)
            up(rev)
        else:
            up(build(None))
    elif cmd == '_migrate': migrate()
    elif cmd == 'self-update': self_update()
    elif cmd == 'extensions': extensions()
    elif cmd in ('registration','private-fetch') and len(sys.argv)==3: toggle(cmd,sys.argv[2])
    elif cmd == 'version': print(revision())
    elif cmd == 'check': check()
    elif cmd == 'update': change()
    elif cmd == 'backup':
        snapshot()
        service('start')
        health()
    elif cmd == 'rollback': change(backups/(state/'rollback').read_text().strip())
    elif cmd == 'restore' and len(sys.argv)==3: change(backups/sys.argv[2])
    elif cmd == 'restart':
        service('restart')
        health()
    elif cmd == 'user-add': add_user()
    elif cmd == 'status':
        print('Installed',revision())
        if (state/'last-check').exists(): print('Last check:',(state/'last-check').read_text().strip())
        print('Backup IDs:',*[p.name for p in sorted(backups.iterdir()) if (p/'revision').exists()])
        if native(): run('systemctl','is-active','launchy.service')
        else: run('docker','ps','-a','--filter','name=^/launchy$')
        run('systemctl','is-active','launchy-caddy','launchy-check.timer')
        health()
    else: raise ValueError(usage)

if __name__ == '__main__':
    try: main()
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError,EOFError) as exc:
        sys.exit('Launchy: '+str(exc))
MANAGER
python3 -c 'import sys; compile(open(sys.argv[1]).read(),"launchy","exec")' "$tool"
chmod 755 "$tool"
if [[ -f /usr/local/sbin/launchy ]]; then cp -p /usr/local/sbin/launchy /var/lib/launchy-manager/launchy.previous; fi
mv -f "$tool" /usr/local/sbin/launchy
# END TOOLS
chmod 644 /var/lib/launchy-caddy/Caddyfile
systemctl daemon-reload
GUEST
# Pass credentials over stdin only, never via pct command arguments.
{
  printf '%s=%s\n' "$key" "$authid"
  printf '%s\n' "$token" | python3 -c 'import sys; s=sys.stdin.readline().rstrip("\n"); print("CLOUDNS_AUTH_PASSWORD=\""+s.replace("\\","\\\\").replace(chr(34),"\\"+chr(34))+"\"")'
} | guest bash -ec 'umask 077; cat >/etc/launchy/dns.env; chmod 600 /etc/launchy/dns.env'
unset token
guest bash -se -- "$mode" <<'FINISH'
set -euo pipefail
echo "Deploying Launchy..."
/usr/local/sbin/launchy _install </dev/null
if [[ $1 == new ]]; then
  umask 077
  openssl rand -hex 20 >/root/launchy-initial-password
  if [[ -f /var/lib/launchy-manager/native ]]; then
    cd /opt/launchy/current
    js=(runuser -u launchy -- /usr/bin/node)
    systemctl enable launchy.service
  else
    js=(docker exec -i launchy node)
  fi
  "${js[@]}" -e '
    const db = require("better-sqlite3")("./data/launchy.db");
    const hash = require("bcryptjs").hashSync(require("fs").readFileSync(0,"utf8").trim(), 10);
    if (db.prepare("UPDATE users SET password=? WHERE username=?").run(hash,"admin").changes !== 1) process.exit(1);
  ' </root/launchy-initial-password
fi
if ! systemctl enable --now launchy-check.timer launchy-caddy.service; then
  journalctl -u launchy-caddy.service -n 25 --no-pager >&2
  exit 1
fi
systemctl start --no-block launchy-check.service
FINISH
if [[ $mode == new ]]; then pct set "$id" --onboot 1; fi
trap - ERR INT TERM
echo "CT $id: reserve $addr and set a pfSense host override for $fqdn to $addr."
echo "Open https://$fqdn. Access is controlled by your firewall."
if [[ $mode == new ]]; then
  echo "Username admin. Read once with: pct exec $id -- cat /root/launchy-initial-password"
  echo "Change it, then delete /root/launchy-initial-password in the CT."
fi
echo "Management: pct exec $id -- launchy status"
echo "Checking ACME issuance and HTTPS for up to 3 minutes..."
if guest bash -c 'for i in {1..36}; do
  if curl --noproxy "*" --resolve "$1:443:$2" -s --max-time 4 -o /dev/null -w "%{http_code}" "https://$1/" | grep -Eq "^(200|30[1278])$"; then exit 0; fi
  sleep 5
done; exit 1' _ "$fqdn" "$addr"; then
  echo "TLS certificate verified. Test access from a client."
else
  echo "HTTPS not verified. Caddy retries ACME automatically. Inspect: pct exec $id -- journalctl -u launchy-caddy -n 60" >&2
  exit 1
fi
