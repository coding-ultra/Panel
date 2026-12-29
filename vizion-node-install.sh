#!/usr/bin/env bash
# ==============================================================================
#  VIZION REMOTE NODE INSTALLER — FULL PTERODACTYL-STYLE DAEMON (v8.7 PRO)
#  Supports: Ubuntu 20.04/22.04/24.04/26.04 & Debian 11/12/13 (VPS & LXC/Docker)
#  Auto-Installs:
#    1. Node.js 22 LTS + Zero-Dep Daemon Agent (Docker + Native JDK Dual Mode)
#    2. Docker Engine + Pre-pulled Pterodactyl Yolks Images (java_25, java_21)
#    3. Eclipse Temurin Java JDK 21 & 25 (+ optional 17 & 8 via --java-all)
#    4. Dedicated OpenSSH SFTP Server (Port 2022, leaves SSH Port 22 untouched!)
#    5. MariaDB / MySQL Server (localhost 127.0.0.1:3306 or --db-remote 0.0.0.0)
#    6. Optional Cloudflare Tunnel (cloudflared via --cf-token=...)
# ==============================================================================
set -euo pipefail

PANEL_URL=""
NODE_ID=""
NODE_TOKEN=""
DAEMON_PORT="8443"
SFTP_PORT="2022"
DB_PORT="3306"
DB_REMOTE="0"
NODE_FQDN=""
CF_TOKEN=""
JAVA_ALL="0"
SKIP_DOCKER="0"
SKIP_DB="0"
SKIP_SFTP="0"
UNINSTALL="0"
DATA_DIR="/var/lib/vizion-node"
APP_DIR="/opt/vizion-node"
LOG_FILE="/var/log/vizion-node.log"

RED='\033[0;31m'
GRN='\033[0;32m'
YLW='\033[1;33m'
CYN='\033[0;36m'
RST='\033[0m'

info()  { echo -e "${CYN}[VizionNode]${RST} $*"; }
ok()    { echo -e "${GRN}[OK]${RST} $*"; }
warn()  { echo -e "${YLW}[WARN]${RST} $*"; }
err()   { echo -e "${RED}[ERROR]${RST} $*" >&2; }

for arg in "$@"; do
  case "$arg" in
    --panel=*)     PANEL_URL="${arg#*=}" ;;
    --node-id=*)   NODE_ID="${arg#*=}" ;;
    --token=*)     NODE_TOKEN="${arg#*=}" ;;
    --port=*)      DAEMON_PORT="${arg#*=}" ;;
    --sftp-port=*) SFTP_PORT="${arg#*=}" ;;
    --db-port=*)   DB_PORT="${arg#*=}" ;;
    --db-remote)   DB_REMOTE="1" ;;
    --fqdn=*)      NODE_FQDN="${arg#*=}" ;;
    --cf-token=*)  CF_TOKEN="${arg#*=}" ;;
    --data-dir=*)  DATA_DIR="${arg#*=}" ;;
    --java-all)    JAVA_ALL="1" ;;
    --no-docker)   SKIP_DOCKER="1" ;;
    --no-db)       SKIP_DB="1" ;;
    --no-sftp)     SKIP_SFTP="1" ;;
    --uninstall)   UNINSTALL="1" ;;
    --help|-h)
      echo "Usage: bash vizion-node-install.sh --panel=https://panel.example.com --node-id=node_xxx --token=vn_xxx [options]"
      echo "Options: --port=8443 --sftp-port=2022 --db-port=3306 --db-remote --fqdn=node1.example.com --cf-token=TOKEN --java-all --no-docker --no-db --no-sftp --uninstall"
      exit 0
      ;;
  esac
done

echo -e "${CYN}"
echo "=================================================================="
echo "  VIZION STORE — OWN PANEL REMOTE NODE INSTALLER (v8.7 PRO)       "
echo "  Docker + Java JDK + Real SFTP + MariaDB/MySQL + CF Tunnel       "
echo "=================================================================="
echo -e "${RST}"

if [ "$(id -u)" -ne 0 ]; then
  warn "Not running as root — re-run with sudo for Docker, SFTP, MariaDB & systemd setup."
fi

if [ "$UNINSTALL" = "1" ]; then
  info "Stopping and removing Vizion Remote Node services..."
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl stop vizion-node.service vizion-sftp.service 2>/dev/null || true
    systemctl disable vizion-node.service vizion-sftp.service 2>/dev/null || true
    rm -f /etc/systemd/system/vizion-node.service /etc/systemd/system/vizion-sftp.service
    systemctl daemon-reload 2>/dev/null || true
  fi
  if command -v pm2 >/dev/null 2>&1; then
    pm2 delete vizion-node 2>/dev/null || true
    pm2 save 2>/dev/null || true
  fi
  pkill -f "/opt/vizion-node/agent.js" 2>/dev/null || true
  rm -rf "$APP_DIR"
  ok "Vizion Node agent removed. Server files & databases preserved in ${DATA_DIR}."
  exit 0
fi

if [ -z "$PANEL_URL" ] && [ -t 0 ]; then
  read -rp "Own Panel URL (e.g. https://panel.yourdomain.com): " PANEL_URL
fi
if [ -z "$NODE_ID" ] && [ -t 0 ]; then
  read -rp "Node ID (from Admin -> Nodes -> Node Config): " NODE_ID
fi
if [ -z "$NODE_TOKEN" ] && [ -t 0 ]; then
  read -rp "Node Auth Token (vn_...): " NODE_TOKEN
fi

PANEL_URL="${PANEL_URL%/}"
if [ -z "$PANEL_URL" ] || [ -z "$NODE_ID" ] || [ -z "$NODE_TOKEN" ]; then
  err "Missing required arguments: --panel, --node-id, --token"
  exit 1
fi

ARCH="$(uname -m)"
OS_NAME="Linux"
if [ -f /etc/os-release ]; then
  . /etc/os-release
  OS_NAME="${PRETTY_NAME:-Linux}"
fi
info "Detected System: ${OS_NAME} (${ARCH})"

IS_CONTAINER="0"
if [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then
  IS_CONTAINER="1"
fi

# 1. Install Base Packages
info "Installing base system utilities..."
export DEBIAN_FRONTEND=noninteractive
if command -v apt-get >/dev/null 2>&1; then
  apt-get update -qq || true
  apt-get install -y -qq curl wget unzip tar jq git ca-certificates gnupg lsof iproute2 screen procps python3 openssl util-linux >/dev/null || warn "Some base apt packages failed — continuing."
else
  warn "apt-get not detected — assuming curl, tar, unzip, openssl are already available."
fi

# 2. Install Node.js 22 LTS if missing or < v18
NEED_NODE="1"
if command -v node >/dev/null 2>&1; then
  NODE_MAJ="$(node -v | sed 's/^v//' | cut -d. -f1)"
  if [ "${NODE_MAJ:-0}" -ge 18 ]; then
    NEED_NODE="0"
    ok "Node.js $(node -v) already installed."
  fi
fi
if [ "$NEED_NODE" = "1" ] && command -v apt-get >/dev/null 2>&1; then
  info "Installing Node.js 22 LTS..."
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null 2>&1 || true
  apt-get install -y -qq nodejs >/dev/null || { err "Failed to install Node.js."; exit 1; }
  ok "Installed Node.js $(node -v)"
fi

# 3. Install Eclipse Temurin Java JDK (Java 21 + Java 25, optional 17 & 8)
mkdir -p /opt/vizion-node/java
install_adoptium_jdk() {
  local MAJ="$1"
  local DEST="/opt/vizion-node/java/java-${MAJ}"
  if [ -x "${DEST}/bin/java" ]; then
    ok "Temurin Java JDK ${MAJ} already installed."
    return 0
  fi
  local JARCH="x64"
  if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then
    JARCH="aarch64"
  fi
  local API_URL="https://api.adoptium.net/v3/binary/latest/${MAJ}/ga/linux/${JARCH}/jdk/hotspot/normal/eclipse"
  info "Downloading Eclipse Temurin Java JDK ${MAJ} (${JARCH})..."
  local TMP_TGZ="/tmp/temurin-jdk-${MAJ}.tar.gz"
  if curl -fSL --retry 2 --connect-timeout 25 -o "$TMP_TGZ" "$API_URL"; then
    mkdir -p "$DEST"
    tar -xzf "$TMP_TGZ" -C "$DEST" --strip-components=1
    rm -f "$TMP_TGZ"
    ok "Installed Temurin Java JDK ${MAJ} at ${DEST}/bin/java"
  else
    warn "JDK ${MAJ} download failed — trying JRE fallback..."
    local JRE_URL="https://api.adoptium.net/v3/binary/latest/${MAJ}/ga/linux/${JARCH}/jre/hotspot/normal/eclipse"
    if curl -fSL --retry 2 --connect-timeout 25 -o "$TMP_TGZ" "$JRE_URL"; then
      mkdir -p "$DEST"
      tar -xzf "$TMP_TGZ" -C "$DEST" --strip-components=1
      rm -f "$TMP_TGZ"
      ok "Installed Temurin Java JRE ${MAJ} at ${DEST}/bin/java"
    else
      warn "Failed to download Java ${MAJ}; continuing."
      rm -f "$TMP_TGZ"
    fi
  fi
}

install_adoptium_jdk 21
install_adoptium_jdk 25
if [ "$JAVA_ALL" = "1" ]; then
  install_adoptium_jdk 17
  install_adoptium_jdk 8
fi

# 4. Install Docker Engine (Pterodactyl-compatible Containers!)
DOCKER_OK="0"
if [ "$SKIP_DOCKER" = "1" ]; then
  info "Skipping Docker installation (--no-docker)."
elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  DOCKER_OK="1"
  ok "Docker Engine already installed & running: $(docker --version)"
elif [ "$IS_CONTAINER" = "1" ]; then
  warn "Container environment detected — skipping nested Docker install (agent will use Native Java JDK Mode)."
elif command -v apt-get >/dev/null 2>&1 && [ "$(id -u)" -eq 0 ]; then
  info "Installing Docker Engine for Pterodactyl-compatible containers..."
  if curl -fsSL https://get.docker.com | sh >/dev/null 2>&1 || apt-get install -y -qq docker.io >/dev/null 2>&1; then
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      systemctl enable docker >/dev/null 2>&1 || true
      systemctl start docker >/dev/null 2>&1 || true
    fi
    if docker info >/dev/null 2>&1; then
      DOCKER_OK="1"
      ok "Docker Engine ready: $(docker --version)"
    else
      warn "Docker installed but daemon not reachable yet (agent will auto-fallback to Native Java JDK Mode until Docker runs)."
    fi
  else
    warn "Docker install failed — agent will use Native Java JDK Mode."
  fi
fi

if [ "$DOCKER_OK" = "1" ]; then
  info "Pulling Pterodactyl Docker images (java_25 & java_21)..."
  docker pull ghcr.io/pterodactyl/yolks:java_25 >/dev/null 2>&1 && ok "Pulled ghcr.io/pterodactyl/yolks:java_25" || warn "Could not pre-pull java_25 (will pull on first start)."
  docker pull ghcr.io/pterodactyl/yolks:java_21 >/dev/null 2>&1 && ok "Pulled ghcr.io/pterodactyl/yolks:java_21" || warn "Could not pre-pull java_21 (will pull on first start)."
fi

# 5. Configure Dedicated OpenSSH SFTP Server (Port ${SFTP_PORT}, keeps main SSH Port 22 SAFE!)
SFTP_OK="0"
mkdir -p "$APP_DIR" "$DATA_DIR/servers" "$DATA_DIR/backups" "$DATA_DIR/sftp"
chmod 750 "$APP_DIR"

if [ "$SKIP_SFTP" = "1" ]; then
  info "Skipping SFTP server setup (--no-sftp)."
elif [ "$(id -u)" -eq 0 ] && command -v apt-get >/dev/null 2>&1; then
  info "Setting up dedicated Pterodactyl-style SFTP server on port ${SFTP_PORT}..."
  if ! command -v sshd >/dev/null 2>&1; then
    apt-get install -y -qq openssh-server >/dev/null || warn "Could not install openssh-server."
  fi
  if command -v sshd >/dev/null 2>&1; then
    groupadd -f vizion-sftp
    mkdir -p /run/sshd "$APP_DIR/ssh_keys"
    if [ ! -f "$APP_DIR/ssh_keys/ssh_host_ed25519_key" ]; then
      ssh-keygen -t ed25519 -f "$APP_DIR/ssh_keys/ssh_host_ed25519_key" -N "" -q
    fi
    if [ ! -f "$APP_DIR/ssh_keys/ssh_host_rsa_key" ]; then
      ssh-keygen -t rsa -b 2048 -f "$APP_DIR/ssh_keys/ssh_host_rsa_key" -N "" -q
    fi
    cat << SFTP_CFG > "$APP_DIR/sshd_config"
Port ${SFTP_PORT}
ListenAddress 0.0.0.0
HostKey ${APP_DIR}/ssh_keys/ssh_host_ed25519_key
HostKey ${APP_DIR}/ssh_keys/ssh_host_rsa_key
PidFile /run/vizion-sftp.pid
PermitRootLogin no
PasswordAuthentication yes
KbdInteractiveAuthentication no
PubkeyAuthentication no
UsePAM no
AllowGroups vizion-sftp
Subsystem sftp internal-sftp
Match Group vizion-sftp
    ChrootDirectory %h
    ForceCommand internal-sftp -u 0002 -d /files
    AllowTcpForwarding no
    X11Forwarding no
    PermitTunnel no
SFTP_CFG
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      cat << SFTP_SVC > /etc/systemd/system/vizion-sftp.service
[Unit]
Description=Vizion Panel Dedicated SFTP Server (Port ${SFTP_PORT})
After=network.target

[Service]
Type=simple
ExecStart=$(command -v sshd) -D -f ${APP_DIR}/sshd_config
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SFTP_SVC
      systemctl daemon-reload
      systemctl enable vizion-sftp.service >/dev/null 2>&1 || true
      systemctl restart vizion-sftp.service && SFTP_OK="1" && ok "Dedicated SFTP server live on port ${SFTP_PORT} (SSH port 22 untouched)!" || warn "vizion-sftp service failed to start."
    else
      pkill -f "sshd.*${APP_DIR}/sshd_config" 2>/dev/null || true
      "$(command -v sshd)" -f "$APP_DIR/sshd_config" && SFTP_OK="1" && ok "Dedicated SFTP daemon started on port ${SFTP_PORT}!" || warn "Could not start SFTP daemon in container."
    fi
  fi
fi

# 6. Install & Configure MariaDB / MySQL Server (localhost 127.0.0.1:${DB_PORT} or 0.0.0.0)
DB_OK="0"
DB_HOST_CFG="127.0.0.1"
DB_ADMIN_USER="vizion_admin"
DB_ADMIN_PASS=""
if [ -f "$APP_DIR/config.json" ]; then
  DB_ADMIN_PASS="$(node -e "try{const c=require('${APP_DIR}/config.json');console.log(c.dbAdminPass||'');}catch(_){}" 2>/dev/null || true)"
fi
if [ -z "$DB_ADMIN_PASS" ]; then
  DB_ADMIN_PASS="$(openssl rand -hex 16 2>/dev/null || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
fi

if [ "$SKIP_DB" = "1" ]; then
  info "Skipping MariaDB / MySQL installation (--no-db)."
elif [ "$(id -u)" -eq 0 ] && command -v apt-get >/dev/null 2>&1; then
  info "Setting up MariaDB / MySQL database server (port ${DB_PORT})..."
  apt-get install -y -qq mariadb-server mariadb-client >/dev/null || apt-get install -y -qq mysql-server mysql-client >/dev/null || warn "Could not install MariaDB/MySQL."

  DB_BIND="127.0.0.1"
  DB_REMOTE_SQL=""
  if [ "$DB_REMOTE" = "1" ]; then
    DB_BIND="0.0.0.0"
    DB_HOST_CFG="${NODE_FQDN:-127.0.0.1}"
    DB_REMOTE_SQL="CREATE USER IF NOT EXISTS '${DB_ADMIN_USER}'@'%' IDENTIFIED BY '${DB_ADMIN_PASS}'; ALTER USER '${DB_ADMIN_USER}'@'%' IDENTIFIED BY '${DB_ADMIN_PASS}'; GRANT ALL PRIVILEGES ON *.* TO '${DB_ADMIN_USER}'@'%' WITH GRANT OPTION;"
  fi

  mkdir -p /etc/mysql/mariadb.conf.d
  if [ -d /etc/mysql/mariadb.conf.d ]; then
    cat << MY_CFG > /etc/mysql/mariadb.conf.d/99-vizion-node.cnf
[mysqld]
bind-address = ${DB_BIND}
port = ${DB_PORT}
max_connections = 200
MY_CFG
  fi

  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    systemctl enable mariadb >/dev/null 2>&1 || systemctl enable mysql >/dev/null 2>&1 || true
    systemctl restart mariadb >/dev/null 2>&1 || systemctl restart mysql >/dev/null 2>&1 || true
  else
    service mariadb start >/dev/null 2>&1 || service mysql start >/dev/null 2>&1 || true
  fi
  sleep 2

  MYSQL_CLI="$(command -v mariadb || command -v mysql || true)"
  if [ -n "$MYSQL_CLI" ]; then
    if "$MYSQL_CLI" -u root -e "
      CREATE USER IF NOT EXISTS '${DB_ADMIN_USER}'@'localhost' IDENTIFIED BY '${DB_ADMIN_PASS}';
      ALTER USER '${DB_ADMIN_USER}'@'localhost' IDENTIFIED BY '${DB_ADMIN_PASS}';
      GRANT ALL PRIVILEGES ON *.* TO '${DB_ADMIN_USER}'@'localhost' WITH GRANT OPTION;
      CREATE USER IF NOT EXISTS '${DB_ADMIN_USER}'@'127.0.0.1' IDENTIFIED BY '${DB_ADMIN_PASS}';
      ALTER USER '${DB_ADMIN_USER}'@'127.0.0.1' IDENTIFIED BY '${DB_ADMIN_PASS}';
      GRANT ALL PRIVILEGES ON *.* TO '${DB_ADMIN_USER}'@'127.0.0.1' WITH GRANT OPTION;
      ${DB_REMOTE_SQL}
      FLUSH PRIVILEGES;
    " >/dev/null 2>&1; then
      DB_OK="1"
      ok "MariaDB/MySQL ready (bind: ${DB_BIND}:${DB_PORT}, admin user: ${DB_ADMIN_USER})."
    else
      warn "Could not auto-create MariaDB admin user (root auth may already be password-protected)."
    fi
  fi
fi

# 7. Optional Cloudflare Tunnel (cloudflared)
if [ -n "$CF_TOKEN" ]; then
  info "Setting up Cloudflare Tunnel (cloudflared)..."
  if ! command -v cloudflared >/dev/null 2>&1; then
    CF_ARCH="amd64"
    if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then CF_ARCH="arm64"; fi
    if curl -fSL -o /usr/local/bin/cloudflared "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}"; then
      chmod +x /usr/local/bin/cloudflared
      ok "Installed cloudflared binary."
    else
      warn "Failed to download cloudflared."
    fi
  fi
  if command -v cloudflared >/dev/null 2>&1; then
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      cloudflared service install "$CF_TOKEN" >/dev/null 2>&1 || warn "cloudflared service install returned non-zero (may already exist)."
      ok "Cloudflare Tunnel service configured."
    else
      nohup cloudflared tunnel --no-autoupdate run --token "$CF_TOKEN" >/var/log/vizion-cloudflared.log 2>&1 &
      ok "Cloudflare Tunnel started in background (log: /var/log/vizion-cloudflared.log)."
    fi
  fi
fi

# 8. Save node configuration (`config.json` mode 0600)
node -e "
const fs = require('fs');
fs.writeFileSync('${APP_DIR}/config.json', JSON.stringify({
  panelUrl: process.argv[1],
  nodeId: process.argv[2],
  token: process.argv[3],
  daemonPort: Number(process.argv[4]) || 8443,
  sftpPort: Number(process.argv[5]) || 2022,
  fqdn: process.argv[6] || '',
  dataDir: process.argv[7],
  dbHost: process.argv[8] || '127.0.0.1',
  dbPort: Number(process.argv[9]) || 3306,
  dbAdminUser: process.argv[10] || 'vizion_admin',
  dbAdminPass: process.argv[11] || '',
  dbEnabled: process.argv[12] === '1',
  sftpEnabled: process.argv[13] === '1',
  dockerPreferred: process.argv[14] === '1'
}, null, 2), { mode: 0o600 });
" "$PANEL_URL" "$NODE_ID" "$NODE_TOKEN" "$DAEMON_PORT" "$SFTP_PORT" "$NODE_FQDN" "$DATA_DIR" "$DB_HOST_CFG" "$DB_PORT" "$DB_ADMIN_USER" "$DB_ADMIN_PASS" "$DB_OK" "$SFTP_OK" "$DOCKER_OK"
ok "Saved node configuration to ${APP_DIR}/config.json"

# 9. Write zero-dependency Node.js Daemon Agent (`agent.js`)
cat << 'AGENT_EOF' > "${APP_DIR}/agent.js"
'use strict';
const http = require('http');
const fs = require('fs');
const path = require('path');
const os = require('os');
const crypto = require('crypto');
const { spawn, spawnSync, execFileSync } = require('child_process');

const AGENT_VERSION = '2.0.0';
const CFG_PATH = path.join(__dirname, 'config.json');
const CFG = JSON.parse(fs.readFileSync(CFG_PATH, 'utf8'));
const DATA_DIR = CFG.dataDir || '/var/lib/vizion-node';
const SERVERS_DIR = path.join(DATA_DIR, 'servers');
const BACKUPS_DIR = path.join(DATA_DIR, 'backups');
const SFTP_ROOT_DIR = path.join(DATA_DIR, 'sftp');
const META_PATH = path.join(DATA_DIR, 'servers.json');
fs.mkdirSync(SERVERS_DIR, { recursive: true });
fs.mkdirSync(BACKUPS_DIR, { recursive: true });
fs.mkdirSync(SFTP_ROOT_DIR, { recursive: true });

const RUNTIME = new Map();

function loadMeta() {
  try {
    if (fs.existsSync(META_PATH)) return JSON.parse(fs.readFileSync(META_PATH, 'utf8')) || {};
  } catch (_) {}
  return {};
}
function saveMeta(m) {
  fs.writeFileSync(META_PATH, JSON.stringify(m, null, 2), 'utf8');
}
function safeId(id) {
  const s = String(id || '').trim();
  if (!/^[a-zA-Z0-9_-]{2,80}$/.test(s)) throw new Error('Invalid server identifier.');
  return s;
}
function safeSqlIdent(raw) {
  const s = String(raw || '').trim().toLowerCase().replace(/[^a-z0-9_]/g, '');
  if (!/^[a-z0-9_]{1,48}$/.test(s)) throw new Error('Invalid database identifier (letters, numbers, underscore only).');
  return s;
}
function srvDir(id) {
  const d = path.resolve(SERVERS_DIR, safeId(id));
  if (!d.startsWith(path.resolve(SERVERS_DIR) + path.sep)) throw new Error('Invalid server directory.');
  fs.mkdirSync(d, { recursive: true });
  return d;
}
function safeRelPath(id, rel) {
  const base = srvDir(id);
  const clean = String(rel || '/').replace(/\\/g, '/').replace(/^\/+/, '');
  const full = path.resolve(base, clean);
  if (full !== base && !full.startsWith(base + path.sep)) throw new Error('Path traversal denied.');
  return full;
}

function findBin(name) {
  for (const pd of String(process.env.PATH || '').split(':')) {
    if (!pd) continue;
    const cand = path.join(pd, name);
    if (fs.existsSync(cand)) return cand;
  }
  return '';
}

function checkDockerAvailable() {
  const dBin = findBin('docker');
  if (!dBin) return { ok: false, version: '' };
  try {
    const r = spawnSync(dBin, ['info', '--format', '{{.ServerVersion}}'], { timeout: 3500, encoding: 'utf8' });
    if (r.status === 0 && String(r.stdout || '').trim()) {
      return { ok: true, bin: dBin, version: String(r.stdout || '').trim() };
    }
  } catch (_) {}
  return { ok: false, version: '' };
}

function detectJavaRuntimes() {
  const found = [];
  const seen = new Set();
  const tryBin = (binPath) => {
    if (!binPath || seen.has(binPath) || !fs.existsSync(binPath)) return;
    try {
      const r = spawnSync(binPath, ['-version'], { timeout: 3000, encoding: 'utf8' });
      const out = String(r.stdout || '') + '\n' + String(r.stderr || '');
      const m = out.match(/version\s+"(\d+)(?:\.(\d+))?/i);
      if (!m) return;
      const maj = Number(m[1]) === 1 ? Number(m[2] || 8) : Number(m[1]);
      if (maj > 0) {
        seen.add(binPath);
        found.push({ major: maj, path: binPath, raw: (out.split(/\r?\n/)[0] || '').trim() });
      }
    } catch (_) {}
  };
  for (const jdir of ['/opt/vizion-node/java', '/usr/lib/jvm']) {
    if (fs.existsSync(jdir)) {
      for (const name of fs.readdirSync(jdir)) {
        tryBin(path.join(jdir, name, 'bin', 'java'));
      }
    }
  }
  const sysJava = findBin('java');
  if (sysJava) tryBin(sysJava);
  return found.sort((a, b) => b.major - a.major);
}

function pickJavaBin(wantMajor = 21) {
  const runtimes = detectJavaRuntimes();
  if (runtimes.length === 0) return 'java';
  const exact = runtimes.find(r => r.major === Number(wantMajor));
  if (exact) return exact.path;
  const gte = runtimes.filter(r => r.major >= Number(wantMajor)).sort((a, b) => a.major - b.major);
  if (gte.length > 0) return gte[0].path;
  return runtimes[0].path;
}

function pickJavaMajorForMc(verStr) {
  const s = String(verStr || '').trim().toLowerCase();
  if (!s || s === 'latest' || s === 'newest') return 25;
  const yr = s.match(/^(\d{2,})\.(\d+)/);
  if (yr && Number(yr[1]) >= 26) return 25;
  const m = s.match(/^1\.(\d+)(?:\.(\d+))?/);
  if (m) {
    const minor = Number(m[1]) || 0;
    const patch = Number(m[2]) || 0;
    if (minor >= 22) return 25;
    if (minor >= 21 || (minor === 20 && patch >= 5)) return 21;
    if (minor >= 17) return 17;
    return 8;
  }
  return 25;
}

function getDiskStats() {
  try {
    const rDf = spawnSync('df', ['-BM', SERVERS_DIR], { timeout: 3000, encoding: 'utf8' });
    const linesDf = String(rDf.stdout || '').trim().split('\n');
    const parts = (linesDf[linesDf.length - 1] || '').split(/\s+/);
    return { totalMb: parseInt(parts[1], 10) || 0, usedMb: parseInt(parts[2], 10) || 0 };
  } catch (_) {
    return { totalMb: 0, usedMb: 0 };
  }
}

function getDirSizeBytes(dir) {
  let total = 0;
  try {
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      const p = path.join(dir, ent.name);
      if (ent.isDirectory()) total += getDirSizeBytes(p);
      else if (ent.isFile()) {
        try { total += fs.statSync(p).size; } catch (_) {}
      }
    }
  } catch (_) {}
  return total;
}

function getProcMemoryBytes(pid) {
  try {
    const txt = fs.readFileSync(`/proc/${pid}/status`, 'utf8');
    const m = txt.match(/VmRSS:\s+(\d+)\s+kB/);
    if (m) return Number(m[1]) * 1024;
  } catch (_) {}
  return 0;
}

function getRt(id) {
  if (!RUNTIME.has(id)) {
    RUNTIME.set(id, { proc: null, state: 'offline', runtime: 'native', containerName: '', logs: [], sseClients: new Set(), startedAt: 0 });
  }
  return RUNTIME.get(id);
}

function emitLog(id, line) {
  const rt = getRt(id);
  const text = String(line || '').replace(/\r?\n$/, '');
  if (!text) return;
  rt.logs.push(text);
  if (rt.logs.length > 500) rt.logs.splice(0, rt.logs.length - 500);
  const payload = `data: ${JSON.stringify({ event: 'console output', line: text })}\n\n`;
  for (const res of rt.sseClients) {
    try { res.write(payload); } catch (_) {}
  }
}

function emitState(id, state) {
  const rt = getRt(id);
  rt.state = state;
  const payload = `data: ${JSON.stringify({ event: 'status', state, runtime: rt.runtime })}\n\n`;
  for (const res of rt.sseClients) {
    try { res.write(payload); } catch (_) {}
  }
}

function findMysqlClient() {
  return findBin('mariadb') || findBin('mysql') || '';
}

function checkDbAvailable() {
  const bin = findMysqlClient();
  if (!bin || !CFG.dbAdminUser || !CFG.dbAdminPass) return false;
  try {
    const r = spawnSync(bin, [
      '-h', '127.0.0.1',
      '-P', String(Number(CFG.dbPort) || 3306),
      '-u', String(CFG.dbAdminUser),
      '-e', 'SELECT 1;'
    ], { env: Object.assign({}, process.env, { MYSQL_PWD: String(CFG.dbAdminPass) }), timeout: 3000, encoding: 'utf8' });
    return r.status === 0;
  } catch (_) {
    return false;
  }
}

function runMysql(sql) {
  const bin = findMysqlClient();
  if (!bin) throw new Error('MariaDB / MySQL client is not installed on this node.');
  if (!CFG.dbAdminUser || !CFG.dbAdminPass) throw new Error('Database admin credentials missing in /opt/vizion-node/config.json.');
  const r = spawnSync(bin, [
    '-h', '127.0.0.1',
    '-P', String(Number(CFG.dbPort) || 3306),
    '-u', String(CFG.dbAdminUser),
    '-N', '-B',
    '-e', sql
  ], { env: Object.assign({}, process.env, { MYSQL_PWD: String(CFG.dbAdminPass) }), timeout: 8000, encoding: 'utf8' });
  if (r.status !== 0) {
    throw new Error(String(r.stderr || r.stdout || 'MySQL command failed').trim().slice(0, 220));
  }
  return String(r.stdout || '');
}

function sanitizeLinuxUsername(raw) {
  const s = String(raw || '').toLowerCase().replace(/[^a-z0-9_]/g, '').slice(0, 28);
  return s || 'sftp_user';
}

function ensureSftpUserForServer(sid, usernameRaw, passwordRaw) {
  if (!findBin('sshd') || !findBin('useradd') || !findBin('chpasswd')) {
    return { ok: false, supported: false, error: 'OpenSSH SFTP daemon is not installed on this node.' };
  }
  if (process.getuid && process.getuid() !== 0) {
    return { ok: false, supported: false, error: 'Agent must run as root to manage Linux SFTP accounts.' };
  }
  const username = sanitizeLinuxUsername(usernameRaw);
  const password = String(passwordRaw || '');
  if (password.length < 6) throw new Error('SFTP password must be at least 6 characters.');

  const chrootHome = path.resolve(SFTP_ROOT_DIR, safeId(sid));
  const filesMount = path.join(chrootHome, 'files');
  const actualSrvDir = srvDir(sid);

  fs.mkdirSync(filesMount, { recursive: true });
  try { fs.chownSync(chrootHome, 0, 0); } catch (_) {}
  try { fs.chmodSync(chrootHome, 0o755); } catch (_) {}

  spawnSync(findBin('groupadd') || 'groupadd', ['-f', 'vizion-sftp']);

  const chk = spawnSync('id', ['-u', username], { encoding: 'utf8' });
  if (chk.status !== 0) {
    const rAdd = spawnSync(findBin('useradd'), ['-M', '-d', chrootHome, '-s', '/usr/sbin/nologin', '-G', 'vizion-sftp', username], { encoding: 'utf8' });
    if (rAdd.status !== 0) {
      throw new Error('Failed to create SFTP user: ' + String(rAdd.stderr || '').trim().slice(0, 140));
    }
  } else {
    spawnSync(findBin('usermod') || 'usermod', ['-d', chrootHome, '-aG', 'vizion-sftp', username]);
  }

  const rPw = spawnSync(findBin('chpasswd'), [], { input: `${username}:${password}\n`, encoding: 'utf8' });
  if (rPw.status !== 0) {
    throw new Error('Failed to set SFTP password.');
  }

  const mountCheck = spawnSync('mountpoint', ['-q', filesMount]);
  if (mountCheck.status !== 0 && findBin('mount')) {
    spawnSync(findBin('mount'), ['--bind', actualSrvDir, filesMount]);
  }

  const idRes = spawnSync('id', ['-u', username], { encoding: 'utf8' });
  const gidRes = spawnSync('id', ['-g', username], { encoding: 'utf8' });
  const uid = parseInt(String(idRes.stdout || '').trim(), 10);
  const gid = parseInt(String(gidRes.stdout || '').trim(), 10);
  if (Number.isFinite(uid) && Number.isFinite(gid)) {
    spawnSync('chown', ['-R', `${uid}:${gid}`, actualSrvDir]);
  }
  return { ok: true, supported: true, username, port: Number(CFG.sftpPort) || 2022 };
}

async function fetchJson(url) {
  const res = await fetch(url, { headers: { 'User-Agent': 'VizionNodeAgent/' + AGENT_VERSION } });
  if (!res.ok) throw new Error(`HTTP ${res.status} fetching ${url}`);
  return await res.json();
}
async function downloadFile(url, destPath) {
  const res = await fetch(url, { redirect: 'follow', headers: { 'User-Agent': 'VizionNodeAgent/' + AGENT_VERSION } });
  if (!res.ok) throw new Error(`HTTP ${res.status} downloading ${url}`);
  const buf = Buffer.from(await res.arrayBuffer());
  fs.writeFileSync(destPath, buf);
  return buf.length;
}

function renderStartupTemplate(startupTpl, envMap, ramMb, port) {
  let cmd = String(startupTpl || 'java -Xms128M -Xmx{{SERVER_MEMORY}}M -jar {{SERVER_JARFILE}} nogui').trim();
  const merged = Object.assign({
    SERVER_MEMORY: String(ramMb || 1024),
    SERVER_PORT: String(port || 25565),
    SERVER_JARFILE: 'server.jar',
    BUILD_NUMBER: 'latest',
    MINECRAFT_VERSION: 'latest'
  }, envMap || {});
  cmd = cmd.replace(/\{\{\s*([A-Za-z0-9_]+)\s*\}\}/g, (_m, k) => (merged[k] !== undefined ? String(merged[k]) : ''));
  return cmd;
}

function runDockerInstallScript(id, cfg) {
  const docker = checkDockerAvailable();
  if (!docker.ok || !cfg.installScript) return false;
  const dir = srvDir(id);
  const instDir = path.join(DATA_DIR, 'installers', safeId(id));
  fs.mkdirSync(instDir, { recursive: true });
  fs.writeFileSync(path.join(instDir, 'install.sh'), String(cfg.installScript).replace(/\r\n/g, '\n'), { mode: 0o755 });

  const containerImg = String(cfg.installContainer || 'ghcr.io/pterodactyl/installers:alpine').trim();
  const entrySh = String(cfg.installEntrypoint || 'ash').trim() || 'bash';
  const args = ['run', '--rm', '-v', `${dir}:/mnt/server`, '-v', `${instDir}:/mnt/install:ro`];
  const envMerged = Object.assign({
    SERVER_MEMORY: String(cfg.ram || 1024),
    SERVER_PORT: String(cfg.port || 25565),
    SERVER_IP: '0.0.0.0',
    MINECRAFT_VERSION: String(cfg.version || 'latest')
  }, cfg.env || {});
  for (const [k, v] of Object.entries(envMerged)) {
    if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(k)) args.push('-e', `${k}=${String(v ?? '')}`);
  }
  args.push(containerImg, entrySh, '/mnt/install/install.sh');

  emitLog(id, `[VizionNode] Running official Egg installation script in Docker (${containerImg})...`);
  emitState(id, 'installing');
  return new Promise((resolve) => {
    const p = spawn(docker.bin, args, { stdio: ['ignore', 'pipe', 'pipe'] });
    const pipe = (c) => { for (const ln of c.toString('utf8').split(/\r?\n/)) { if (ln) emitLog(id, ln); } };
    p.stdout.on('data', pipe);
    p.stderr.on('data', pipe);
    p.on('close', (code) => {
      emitLog(id, `[VizionNode] Egg installation finished (exit code ${code}).`);
      try { fs.rmSync(instDir, { recursive: true, force: true }); } catch (_) {}
      resolve(code === 0);
    });
    p.on('error', (err) => {
      emitLog(id, `[VizionNode] Docker install failed: ${err.message}`);
      resolve(false);
    });
  });
}

async function provisionServerSoftware(id, cfg) {
  if (cfg.installScript && checkDockerAvailable().ok) {
    const ok = await runDockerInstallScript(id, cfg);
    if (ok) return { ok: true, via: 'docker-egg-script' };
  }
  const dir = srvDir(id);
  const soft = String(cfg.software || cfg.eggName || 'paper').toLowerCase();
  const verRaw = String(cfg.version || 'latest').trim();
  const jarPath = path.join(dir, cfg.jarFile || 'server.jar');
  emitLog(id, `[VizionNode] Provisioning software "${soft}" (version: ${verRaw})...`);
  try {
    if (soft.includes('purpur')) {
      const pMeta = await fetchJson('https://api.purpurmc.org/v2/purpur');
      const versions = Array.isArray(pMeta.versions) ? pMeta.versions : [];
      const chosen = (verRaw && verRaw !== 'latest' && versions.includes(verRaw)) ? verRaw : versions[versions.length - 1];
      await downloadFile(`https://api.purpurmc.org/v2/purpur/${encodeURIComponent(chosen)}/latest/download`, jarPath);
      return { ok: true, version: chosen };
    }
    if (soft.includes('folia')) {
      const pMeta = await fetchJson('https://api.papermc.io/v2/projects/folia');
      const versions = Array.isArray(pMeta.versions) ? pMeta.versions : [];
      const chosen = (verRaw && verRaw !== 'latest' && versions.includes(verRaw)) ? verRaw : versions[versions.length - 1];
      const bMeta = await fetchJson(`https://api.papermc.io/v2/projects/folia/versions/${encodeURIComponent(chosen)}`);
      const build = bMeta.builds[bMeta.builds.length - 1];
      await downloadFile(`https://api.papermc.io/v2/projects/folia/versions/${encodeURIComponent(chosen)}/builds/${build}/downloads/folia-${chosen}-${build}.jar`, jarPath);
      return { ok: true, version: chosen };
    }
    if (soft.includes('fabric')) {
      const gMeta = await fetchJson('https://meta.fabricmc.net/v2/versions/game');
      const stable = gMeta.filter(x => x.stable);
      const chosen = (verRaw && verRaw !== 'latest' && gMeta.some(x => x.version === verRaw)) ? verRaw : (stable[0] ? stable[0].version : gMeta[0].version);
      const lMeta = await fetchJson('https://meta.fabricmc.net/v2/versions/loader');
      const iMeta = await fetchJson('https://meta.fabricmc.net/v2/versions/installer');
      await downloadFile(`https://meta.fabricmc.net/v2/versions/loader/${encodeURIComponent(chosen)}/${encodeURIComponent(lMeta[0].version)}/${encodeURIComponent(iMeta[0].version)}/server/jar`, jarPath);
      return { ok: true, version: chosen };
    }
    if (soft.includes('vanilla')) {
      const mMeta = await fetchJson('https://launchermeta.mojang.com/mc/game/version_manifest.json');
      const chosen = (verRaw && verRaw !== 'latest') ? verRaw : mMeta.latest.release;
      const ent = mMeta.versions.find(v => v.id === chosen) || mMeta.versions[0];
      const vMeta = await fetchJson(ent.url);
      await downloadFile(vMeta.downloads.server.url, jarPath);
      return { ok: true, version: ent.id };
    }
    if (soft.includes('node') || soft.includes('python')) {
      const ep = path.join(dir, soft.includes('node') ? 'index.js' : 'main.py');
      if (!fs.existsSync(ep)) {
        fs.writeFileSync(ep, soft.includes('node')
          ? "console.log('Node.js server online!'); setInterval(() => {}, 60000);\n"
          : "import time\nprint('Python server online!', flush=True)\nwhile True: time.sleep(60)\n");
      }
      return { ok: true, version: 'runtime' };
    }
    const pMeta = await fetchJson('https://api.papermc.io/v2/projects/paper');
    const versions = Array.isArray(pMeta.versions) ? pMeta.versions : [];
    const chosen = (verRaw && verRaw !== 'latest' && versions.includes(verRaw)) ? verRaw : versions[versions.length - 1];
    const bMeta = await fetchJson(`https://api.papermc.io/v2/projects/paper/versions/${encodeURIComponent(chosen)}`);
    const build = bMeta.builds[bMeta.builds.length - 1];
    await downloadFile(`https://api.papermc.io/v2/projects/paper/versions/${encodeURIComponent(chosen)}/builds/${build}/downloads/paper-${chosen}-${build}.jar`, jarPath);
    return { ok: true, version: chosen };
  } catch (err) {
    emitLog(id, `[VizionNode] Provision warning: ${err.message}`);
    return { ok: false, error: err.message };
  }
}

function writeDefaultMinecraftFiles(dir, port) {
  const sp = path.join(dir, 'server.properties');
  if (!fs.existsSync(sp)) fs.writeFileSync(sp, `server-port=${port || 25565}\nonline-mode=false\nmotd=Hosted on Vizion Panel\nenable-query=true\n`);
  const eula = path.join(dir, 'eula.txt');
  if (!fs.existsSync(eula)) fs.writeFileSync(eula, 'eula=true\n');
}

function startServerProc(id) {
  const meta = loadMeta();
  const cfg = meta[id];
  if (!cfg) throw new Error('Server config not found on node.');
  const rt = getRt(id);
  if (rt.proc && !rt.proc.killed && rt.state !== 'offline') return { ok: true, alreadyRunning: true };

  const dir = srvDir(id);
  const soft = String(cfg.software || cfg.eggName || 'paper').toLowerCase();
  const memMb = Math.max(128, Number(cfg.ram) || 1024);
  const cpuPct = Math.max(10, Number(cfg.cpu) || 100);
  const port = Number(cfg.port) || 25565;
  const isMc = !(soft.includes('node') || soft.includes('python') || soft.includes('generic'));
  if (isMc) writeDefaultMinecraftFiles(dir, port);

  const docker = checkDockerAvailable();
  const prefRuntime = String(cfg.runtimeMode || (CFG.dockerPreferred ? 'auto' : 'native')).toLowerCase();
  const useDocker = (prefRuntime === 'docker' || prefRuntime === 'auto') && docker.ok;

  let cmd = '';
  let args = [];
  let containerName = '';

  if (useDocker) {
    const javaMajMatch = String(cfg.dockerImage || '').match(/java[_:-]?(\d{1,2})/i);
    const wantMaj = javaMajMatch ? Number(javaMajMatch[1]) : pickJavaMajorForMc(cfg.version);
    const img = String(cfg.dockerImage || (soft.includes('node') ? 'ghcr.io/pterodactyl/yolks:nodejs_22' : (soft.includes('python') ? 'ghcr.io/pterodactyl/yolks:python_3.12' : `ghcr.io/pterodactyl/yolks:java_${wantMaj}`))).trim();
    const startupCmd = renderStartupTemplate(cfg.startup, cfg.env, memMb, port);
    containerName = `vizion_${safeId(id)}`;
    try { spawnSync(docker.bin, ['rm', '-f', containerName], { timeout: 4000 }); } catch (_) {}

    cmd = docker.bin;
    args = [
      'run', '-i', '--rm',
      '--name', containerName,
      '-m', `${memMb}m`,
      '--cpus', String(Math.max(0.1, Number((cpuPct / 100).toFixed(2)))),
      '-p', `${port}:${port}/tcp`,
      '-p', `${port}:${port}/udp`,
      '-v', `${dir}:/home/container`,
      '-w', '/home/container',
      '-e', `SERVER_MEMORY=${memMb}`,
      '-e', `SERVER_PORT=${port}`,
      '-e', `TZ=UTC`
    ];
    for (const [k, v] of Object.entries(cfg.env || {})) {
      if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(k)) args.push('-e', `${k}=${String(v ?? '')}`);
    }
    args.push(img, 'sh', '-c', startupCmd);
    rt.runtime = 'docker';
    rt.containerName = containerName;
    emitLog(id, `[VizionNode] Starting Pterodactyl Docker container (${img}) on port ${port}...`);
  } else {
    if (prefRuntime === 'docker') {
      throw new Error('Docker runtime requested, but Docker Engine is not running on this node.');
    }
    if (soft.includes('node')) {
      cmd = 'node';
      args = [cfg.entryFile || 'index.js'];
    } else if (soft.includes('python')) {
      cmd = 'python3';
      args = ['-u', cfg.entryFile || 'main.py'];
    } else {
      const javaMajMatch = String(cfg.dockerImage || '').match(/java[_:-]?(\d{1,2})/i);
      const wantMaj = javaMajMatch ? Number(javaMajMatch[1]) : pickJavaMajorForMc(cfg.version);
      cmd = pickJavaBin(wantMaj);
      args = [`-Xms128M`, `-Xmx${memMb}M`, '-jar', cfg.jarFile || 'server.jar', 'nogui'];
      emitLog(id, `[VizionNode] Starting native Java JDK process (${cmd})...`);
    }
    rt.runtime = 'native';
    rt.containerName = '';
  }

  emitState(id, 'starting');
  const proc = spawn(cmd, args, { cwd: dir, stdio: ['pipe', 'pipe', 'pipe'] });
  rt.proc = proc;
  rt.startedAt = Date.now();

  const handleChunk = (chunk) => {
    for (const line of chunk.toString('utf8').split(/\r?\n/)) {
      if (!line) continue;
      emitLog(id, line);
      if (/Done \([\d.]+s\)!|For help, type "help"|online!/i.test(line)) emitState(id, 'running');
    }
  };
  proc.stdout.on('data', handleChunk);
  proc.stderr.on('data', handleChunk);
  proc.on('spawn', () => {
    setTimeout(() => { if (rt.proc === proc && rt.state === 'starting') emitState(id, 'running'); }, 4000);
  });
  proc.on('error', (err) => {
    emitLog(id, `[VizionNode] Launch error: ${err.message}`);
    rt.proc = null; rt.startedAt = 0; emitState(id, 'offline');
  });
  proc.on('close', (code) => {
    emitLog(id, `[VizionNode] Server exited (code ${code}).`);
    if (rt.proc === proc) {
      rt.proc = null; rt.startedAt = 0; rt.containerName = ''; emitState(id, 'offline');
    }
  });
  return { ok: true, runtime: rt.runtime };
}

function stopServerProc(id, signal = 'stop') {
  const rt = getRt(id);
  const docker = rt.containerName ? checkDockerAvailable() : { ok: false };
  if (signal === 'kill') {
    if (docker.ok && rt.containerName) {
      try { spawnSync(docker.bin, ['kill', rt.containerName], { timeout: 5000 }); } catch (_) {}
    }
    if (rt.proc) { try { rt.proc.kill('SIGKILL'); } catch (_) {} }
    rt.proc = null; rt.startedAt = 0; rt.containerName = '';
    emitState(id, 'offline');
    return { ok: true };
  }
  if (!rt.proc) { emitState(id, 'offline'); return { ok: true }; }
  emitState(id, 'stopping');
  try {
    if (rt.proc.stdin && rt.proc.stdin.writable) rt.proc.stdin.write('stop\n');
    else if (docker.ok && rt.containerName) spawnSync(docker.bin, ['stop', '-t', '10', rt.containerName], { timeout: 12000 });
    else rt.proc.kill('SIGTERM');
  } catch (_) {}
  setTimeout(() => {
    if (rt.proc && rt.state === 'stopping') {
      if (docker.ok && rt.containerName) {
        try { spawnSync(docker.bin, ['kill', rt.containerName], { timeout: 5000 }); } catch (_) {}
      }
      try { rt.proc.kill('SIGKILL'); } catch (_) {}
    }
  }, 10000);
  return { ok: true };
}

function getTelemetry() {
  const disk = getDiskStats();
  const totalRamMb = Math.round(os.totalmem() / 1048576);
  const freeRamMb = Math.round(os.freemem() / 1048576);
  const docker = checkDockerAvailable();
  const javas = detectJavaRuntimes();
  let runningCount = 0;
  for (const rt of RUNTIME.values()) {
    if (rt.state === 'running' || rt.state === 'starting') runningCount++;
  }
  return {
    agentVersion: AGENT_VERSION,
    hostname: os.hostname(),
    platform: `${os.platform()} ${os.release()}`,
    arch: os.arch(),
    isContainer: fs.existsSync('/.dockerenv') || fs.existsSync('/run/.containerenv'),
    hasDocker: docker.ok,
    dockerVersion: docker.version,
    hasSftp: Boolean(CFG.sftpEnabled || findBin('sshd')),
    sftpPort: Number(CFG.sftpPort) || 2022,
    hasDatabase: checkDbAvailable(),
    dbHost: String(CFG.dbHost || '127.0.0.1'),
    dbPort: Number(CFG.dbPort) || 3306,
    dbAdminUser: String(CFG.dbAdminUser || 'vizion_admin'),
    cpuCores: os.cpus().length,
    cpuLoad: Number((os.loadavg ? os.loadavg()[0] : 0).toFixed(2)),
    totalMemoryMb: totalRamMb,
    usedMemoryMb: Math.max(0, totalRamMb - freeRamMb),
    totalDiskMb: disk.totalMb,
    usedDiskMb: disk.usedMb,
    uptimeSec: Math.floor(os.uptime()),
    runningServers: runningCount,
    totalServers: Object.keys(loadMeta()).length,
    javaVersions: javas.map(j => `Java ${j.major}`),
    daemonPort: Number(CFG.daemonPort) || 8443
  };
}

function checkBearer(req) {
  const hdr = String(req.headers.authorization || '');
  if (!hdr.startsWith('Bearer ')) return false;
  const tok = hdr.slice(7).trim();
  const a = Buffer.from(tok, 'utf8');
  const b = Buffer.from(String(CFG.token || ''), 'utf8');
  if (a.length !== b.length || a.length === 0) return false;
  return crypto.timingSafeEqual(a, b);
}

function sendJson(res, status, obj) {
  res.writeHead(status, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(obj));
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = []; let len = 0;
    req.on('data', (c) => { len += c.length; if (len > 15 * 1024 * 1024) { reject(new Error('Body too large')); req.destroy(); return; } chunks.push(c); });
    req.on('end', () => { try { const t = Buffer.concat(chunks).toString('utf8'); resolve(t ? JSON.parse(t) : {}); } catch (e) { reject(e); } });
    req.on('error', reject);
  });
}

function readRawBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = []; let len = 0;
    req.on('data', (c) => { len += c.length; if (len > 120 * 1024 * 1024) { reject(new Error('Upload too large')); req.destroy(); return; } chunks.push(c); });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

const server = http.createServer(async (req, res) => {
  try {
    const u = new URL(req.url, `http://localhost:${CFG.daemonPort || 8443}`);
    const p = u.pathname;
    if (p === '/health') return sendJson(res, 200, { ok: true, agentVersion: AGENT_VERSION });
    if (!checkBearer(req)) return sendJson(res, 401, { ok: false, error: 'Unauthorized node token.' });

    if (p === '/api/status' && req.method === 'GET') {
      return sendJson(res, 200, { ok: true, telemetry: getTelemetry() });
    }
    if (p === '/api/servers' && req.method === 'GET') {
      return sendJson(res, 200, { ok: true, servers: Object.values(loadMeta()) });
    }
    if (p === '/api/servers/create' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const id = safeId(b.id || b.identifier);
      const meta = loadMeta();
      meta[id] = {
        id,
        name: String(b.name || id).slice(0, 64),
        software: String(b.software || b.eggName || 'paper'),
        eggName: String(b.eggName || b.software || 'Paper'),
        version: String(b.version || 'latest'),
        dockerImage: String(b.dockerImage || ''),
        jarFile: String(b.jarFile || 'server.jar'),
        port: Number(b.port) || 25565,
        ram: Math.max(128, Number(b.ram) || 1024),
        cpu: Math.max(10, Number(b.cpu) || 100),
        disk: Math.max(256, Number(b.disk) || 5120),
        env: (b.env && typeof b.env === 'object') ? b.env : {},
        startup: String(b.startup || ''),
        runtimeMode: String(b.runtimeMode || 'auto'),
        installScript: String(b.installScript || ''),
        installContainer: String(b.installContainer || ''),
        installEntrypoint: String(b.installEntrypoint || 'ash'),
        createdAt: new Date().toISOString()
      };
      saveMeta(meta);
      srvDir(id);
      if (b.sftpUsername && b.sftpPassword) {
        try { ensureSftpUserForServer(id, b.sftpUsername, b.sftpPassword); } catch (_) {}
      }
      provisionServerSoftware(id, meta[id]).then(() => {
        if (b.autoStart !== false) {
          try { startServerProc(id); } catch (_) {}
        }
      }).catch(() => {});
      return sendJson(res, 201, { ok: true, server: meta[id] });
    }

    const mSrv = p.match(/^\/api\/servers\/([a-zA-Z0-9_-]+)(?:\/(.*))?$/);
    if (!mSrv) return sendJson(res, 404, { ok: false, error: 'Route not found.' });
    const sid = safeId(mSrv[1]);
    const sub = mSrv[2] || '';

    if (!sub && req.method === 'DELETE') {
      stopServerProc(sid, 'kill');
      const meta = loadMeta();
      const sRec = meta[sid];
      if (sRec && Array.isArray(sRec.databases)) {
        for (const dbItem of sRec.databases) {
          try {
            const dName = safeSqlIdent(dbItem.name);
            const dUser = safeSqlIdent(dbItem.username);
            runMysql(`DROP DATABASE IF EXISTS \`${dName}\`; DROP USER IF EXISTS '${dUser}'@'%'; DROP USER IF EXISTS '${dUser}'@'localhost'; DROP USER IF EXISTS '${dUser}'@'127.0.0.1'; FLUSH PRIVILEGES;`);
          } catch (_) {}
        }
      }
      delete meta[sid];
      saveMeta(meta);
      try {
        const chrootFiles = path.resolve(SFTP_ROOT_DIR, safeId(sid), 'files');
        if (findBin('umount')) spawnSync(findBin('umount'), [chrootFiles], { timeout: 3000 });
        fs.rmSync(path.resolve(SFTP_ROOT_DIR, safeId(sid)), { recursive: true, force: true });
      } catch (_) {}
      try { fs.rmSync(srvDir(sid), { recursive: true, force: true }); } catch (_) {}
      RUNTIME.delete(sid);
      return sendJson(res, 200, { ok: true });
    }

    if (sub === 'resources' && req.method === 'GET') {
      const rt = getRt(sid);
      const memBytes = rt.proc && rt.proc.pid ? getProcMemoryBytes(rt.proc.pid) : 0;
      const diskBytes = getDirSizeBytes(srvDir(sid));
      return sendJson(res, 200, {
        ok: true,
        state: rt.state,
        runtime: rt.runtime,
        resources: {
          memory_bytes: memBytes,
          disk_bytes: diskBytes,
          cpu_absolute: rt.state === 'running' ? Number((os.loadavg()[0] * 10).toFixed(1)) : 0,
          network_rx_bytes: 0,
          network_tx_bytes: 0,
          uptime: rt.startedAt ? Math.max(0, Date.now() - rt.startedAt) : 0
        }
      });
    }

    if (sub === 'power' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const sig = String(b.signal || '').toLowerCase();
      if (sig === 'start') startServerProc(sid);
      else if (sig === 'restart') { stopServerProc(sid, 'stop'); setTimeout(() => { try { startServerProc(sid); } catch (_) {} }, 2500); }
      else if (sig === 'stop' || sig === 'kill') stopServerProc(sid, sig);
      else return sendJson(res, 400, { ok: false, error: 'Invalid power signal.' });
      return sendJson(res, 200, { ok: true });
    }

    if (sub === 'command' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const cmd = String(b.command || '').trim();
      const rt = getRt(sid);
      if (!rt.proc || !rt.proc.stdin || !rt.proc.stdin.writable) {
        return sendJson(res, 409, { ok: false, error: 'Server is offline. Start it before sending commands.' });
      }
      rt.proc.stdin.write(cmd + '\n');
      emitLog(sid, `> ${cmd}`);
      return sendJson(res, 200, { ok: true });
    }

    if (sub === 'console/stream' && req.method === 'GET') {
      const rt = getRt(sid);
      res.writeHead(200, {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-cache, no-transform',
        'Connection': 'keep-alive',
        'X-Accel-Buffering': 'no'
      });
      res.write(`data: ${JSON.stringify({ event: 'status', state: rt.state, runtime: rt.runtime })}\n\n`);
      for (const line of rt.logs.slice(-200)) res.write(`data: ${JSON.stringify({ event: 'console output', line })}\n\n`);
      rt.sseClients.add(res);
      const ka = setInterval(() => { try { res.write(': keepalive\n\n'); } catch (_) {} }, 15000);
      req.on('close', () => { clearInterval(ka); rt.sseClients.delete(res); });
      return;
    }

    if (sub === 'sftp/sync' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const r = ensureSftpUserForServer(sid, b.username, b.password);
      return sendJson(res, r.ok ? 200 : 400, r);
    }

    if (sub === 'databases' && req.method === 'GET') {
      const meta = loadMeta();
      const list = (meta[sid] && Array.isArray(meta[sid].databases)) ? meta[sid].databases : [];
      return sendJson(res, 200, { ok: true, databases: list });
    }
    if (sub === 'databases' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const cleanName = safeSqlIdent(b.database || b.name || 'db');
      const fullDbName = safeSqlIdent(`s${sid.slice(-6)}_${cleanName}`);
      const dbUser = safeSqlIdent(`u${sid.slice(-6)}_${crypto.randomBytes(2).toString('hex')}`);
      const dbPass = crypto.randomBytes(12).toString('base64url');
      const remoteHost = String(b.remote || '%').trim() === 'localhost' ? 'localhost' : '%';
      runMysql(
        `CREATE DATABASE IF NOT EXISTS \`${fullDbName}\`; ` +
        `CREATE USER IF NOT EXISTS '${dbUser}'@'${remoteHost}' IDENTIFIED BY '${dbPass}'; ` +
        `ALTER USER '${dbUser}'@'${remoteHost}' IDENTIFIED BY '${dbPass}'; ` +
        `GRANT ALL PRIVILEGES ON \`${fullDbName}\`.* TO '${dbUser}'@'${remoteHost}'; ` +
        `CREATE USER IF NOT EXISTS '${dbUser}'@'127.0.0.1' IDENTIFIED BY '${dbPass}'; ` +
        `GRANT ALL PRIVILEGES ON \`${fullDbName}\`.* TO '${dbUser}'@'127.0.0.1'; FLUSH PRIVILEGES;`
      );
      const meta = loadMeta();
      if (!meta[sid]) meta[sid] = { id: sid };
      if (!Array.isArray(meta[sid].databases)) meta[sid].databases = [];
      const rec = {
        id: 'db_' + crypto.randomBytes(4).toString('hex'),
        name: fullDbName,
        username: dbUser,
        password: dbPass,
        connections_from: remoteHost,
        host: { address: String(CFG.dbHost || '127.0.0.1'), port: Number(CFG.dbPort) || 3306 }
      };
      meta[sid].databases.push(rec);
      saveMeta(meta);
      return sendJson(res, 201, { ok: true, database: rec });
    }
    const mDb = sub.match(/^databases\/([a-zA-Z0-9_-]+)(?:\/(rotate))?$/);
    if (mDb) {
      const meta = loadMeta();
      const list = (meta[sid] && Array.isArray(meta[sid].databases)) ? meta[sid].databases : [];
      const target = list.find(d => d && d.id === mDb[1]);
      if (!target) return sendJson(res, 404, { ok: false, error: 'Database not found.' });
      if (mDb[2] === 'rotate' && req.method === 'POST') {
        const nextPass = crypto.randomBytes(12).toString('base64url');
        const uClean = safeSqlIdent(target.username);
        const hScope = target.connections_from === 'localhost' ? 'localhost' : '%';
        runMysql(`ALTER USER '${uClean}'@'${hScope}' IDENTIFIED BY '${nextPass}'; ALTER USER '${uClean}'@'127.0.0.1' IDENTIFIED BY '${nextPass}'; FLUSH PRIVILEGES;`);
        target.password = nextPass;
        saveMeta(meta);
        return sendJson(res, 200, { ok: true, database: target });
      }
      if (!mDb[2] && req.method === 'DELETE') {
        const dName = safeSqlIdent(target.name);
        const uClean = safeSqlIdent(target.username);
        runMysql(`DROP DATABASE IF EXISTS \`${dName}\`; DROP USER IF EXISTS '${uClean}'@'%'; DROP USER IF EXISTS '${uClean}'@'localhost'; DROP USER IF EXISTS '${uClean}'@'127.0.0.1'; FLUSH PRIVILEGES;`);
        meta[sid].databases = list.filter(d => d && d.id !== mDb[1]);
        saveMeta(meta);
        return sendJson(res, 200, { ok: true });
      }
    }

    if (sub === 'update' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const meta = loadMeta();
      if (!meta[sid]) return sendJson(res, 404, { ok: false, error: 'Server not found.' });
      ['ram', 'cpu', 'disk', 'name', 'dockerImage', 'version', 'startup', 'runtimeMode'].forEach(k => {
        if (b[k] !== undefined) meta[sid][k] = b[k];
      });
      if (b.env && typeof b.env === 'object') meta[sid].env = Object.assign({}, meta[sid].env || {}, b.env);
      saveMeta(meta);
      return sendJson(res, 200, { ok: true, server: meta[sid] });
    }

    if (sub === 'reinstall' && req.method === 'POST') {
      const meta = loadMeta();
      if (!meta[sid]) return sendJson(res, 404, { ok: false, error: 'Server not found.' });
      stopServerProc(sid, 'kill');
      await provisionServerSoftware(sid, meta[sid]);
      return sendJson(res, 200, { ok: true });
    }

    if (sub === 'files/list' && req.method === 'GET') {
      const full = safeRelPath(sid, u.searchParams.get('dir') || '/');
      if (!fs.existsSync(full)) return sendJson(res, 200, { ok: true, files: [] });
      const items = fs.readdirSync(full, { withFileTypes: true }).map(ent => {
        const fp = path.join(full, ent.name);
        let st = { size: 0, mtime: new Date() };
        try { st = fs.statSync(fp); } catch (_) {}
        return { name: ent.name, is_file: ent.isFile(), is_symlink: ent.isSymbolicLink(), size: ent.isFile() ? st.size : 0, mimetype: ent.isFile() ? 'application/octet-stream' : 'inode/directory', modified_at: st.mtime.toISOString(), mode: '-rw-r--r--' };
      }).sort((a, b) => (a.is_file === b.is_file) ? a.name.localeCompare(b.name) : (a.is_file ? 1 : -1));
      return sendJson(res, 200, { ok: true, files: items });
    }
    if (sub === 'files/read' && req.method === 'GET') {
      const full = safeRelPath(sid, u.searchParams.get('file') || '');
      if (!fs.existsSync(full)) return sendJson(res, 404, { ok: false, error: 'File not found.' });
      res.writeHead(200, { 'Content-Type': 'text/plain; charset=utf-8' });
      return res.end(fs.readFileSync(full, 'utf8'));
    }
    if (sub === 'files/write' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const full = safeRelPath(sid, b.file || '');
      fs.mkdirSync(path.dirname(full), { recursive: true });
      fs.writeFileSync(full, String(b.content ?? ''), 'utf8');
      return sendJson(res, 200, { ok: true });
    }
    if (sub === 'files/mkdir' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const target = safeRelPath(sid, path.join(String(b.dir || '/'), String(b.name || 'new_folder')));
      fs.mkdirSync(target, { recursive: true });
      return sendJson(res, 200, { ok: true });
    }
    if (sub === 'files/rename' && req.method === 'POST') {
      const b = await readJsonBody(req);
      fs.renameSync(safeRelPath(sid, path.join(String(b.dir || '/'), String(b.from || ''))), safeRelPath(sid, path.join(String(b.dir || '/'), String(b.to || ''))));
      return sendJson(res, 200, { ok: true });
    }
    if (sub === 'files/copy' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const src = safeRelPath(sid, b.location || '');
      fs.copyFileSync(src, src + '.copy');
      return sendJson(res, 200, { ok: true });
    }
    if (sub === 'files/delete' && req.method === 'POST') {
      const b = await readJsonBody(req);
      for (const name of (Array.isArray(b.files) ? b.files : [])) {
        const target = safeRelPath(sid, path.join(String(b.dir || '/'), String(name)));
        if (target !== srvDir(sid)) fs.rmSync(target, { recursive: true, force: true });
      }
      return sendJson(res, 200, { ok: true });
    }
    if (sub === 'files/download' && req.method === 'GET') {
      const full = safeRelPath(sid, u.searchParams.get('file') || '');
      if (!fs.existsSync(full)) return sendJson(res, 404, { ok: false, error: 'File not found.' });
      res.writeHead(200, { 'Content-Type': 'application/octet-stream', 'Content-Disposition': `attachment; filename="${path.basename(full).replace(/["\r\n]/g, '_')}"` });
      return fs.createReadStream(full).pipe(res);
    }
    if (sub === 'files/upload' && req.method === 'POST') {
      const fname = path.basename(String(u.searchParams.get('name') || 'upload.bin'));
      const buf = await readRawBody(req);
      const full = safeRelPath(sid, path.join(u.searchParams.get('dir') || '/', fname));
      fs.mkdirSync(path.dirname(full), { recursive: true });
      fs.writeFileSync(full, buf);
      return sendJson(res, 200, { ok: true, filename: fname });
    }

    if (sub === 'backups' && req.method === 'GET') {
      const bdir = path.join(BACKUPS_DIR, sid);
      if (!fs.existsSync(bdir)) return sendJson(res, 200, { ok: true, backups: [] });
      const list = fs.readdirSync(bdir).filter(f => f.endsWith('.tar.gz')).map(f => {
        const st = fs.statSync(path.join(bdir, f));
        return { uuid: f.replace(/\.tar\.gz$/, ''), name: f, bytes: st.size, created_at: st.mtime.toISOString(), is_successful: true };
      }).sort((a, b) => b.created_at.localeCompare(a.created_at));
      return sendJson(res, 200, { ok: true, backups: list });
    }
    if (sub === 'backups' && req.method === 'POST') {
      const b = await readJsonBody(req);
      const bdir = path.join(BACKUPS_DIR, sid);
      fs.mkdirSync(bdir, { recursive: true });
      const uuid = 'bk_' + Date.now();
      const outPath = path.join(bdir, uuid + '.tar.gz');
      execFileSync('tar', ['-czf', outPath, '-C', srvDir(sid), '.'], { timeout: 120000 });
      const st = fs.statSync(outPath);
      return sendJson(res, 200, { ok: true, backup: { uuid, name: b.name || uuid, bytes: st.size, created_at: new Date().toISOString(), is_successful: true } });
    }
    const mBk = sub.match(/^backups\/([a-zA-Z0-9_-]+)(?:\/(restore|download))?$/);
    if (mBk) {
      const bPath = path.join(BACKUPS_DIR, sid, mBk[1] + '.tar.gz');
      if (mBk[2] === 'restore' && req.method === 'POST') {
        if (!fs.existsSync(bPath)) return sendJson(res, 404, { ok: false, error: 'Backup not found.' });
        stopServerProc(sid, 'kill');
        execFileSync('tar', ['-xzf', bPath, '-C', srvDir(sid)], { timeout: 120000 });
        return sendJson(res, 200, { ok: true });
      }
      if (mBk[2] === 'download' && req.method === 'GET') {
        if (!fs.existsSync(bPath)) return sendJson(res, 404, { ok: false, error: 'Backup not found.' });
        res.writeHead(200, { 'Content-Type': 'application/gzip', 'Content-Disposition': `attachment; filename="${mBk[1]}.tar.gz"` });
        return fs.createReadStream(bPath).pipe(res);
      }
      if (!mBk[2] && req.method === 'DELETE') {
        try { fs.unlinkSync(bPath); } catch (_) {}
        return sendJson(res, 200, { ok: true });
      }
    }

    return sendJson(res, 404, { ok: false, error: 'Unknown endpoint.' });
  } catch (err) {
    return sendJson(res, 500, { ok: false, error: err && err.message ? err.message : 'Agent error' });
  }
});

async function sendHeartbeat() {
  const url = `${String(CFG.panelUrl || '').replace(/\/+$/, '')}/api/panel/agent/heartbeat`;
  try {
    const res = await fetch(url, {
      method: 'POST',
      headers: { 'Authorization': `Bearer ${CFG.token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        nodeId: CFG.nodeId,
        fqdn: CFG.fqdn || '',
        daemonPort: Number(CFG.daemonPort) || 8443,
        sftpPort: Number(CFG.sftpPort) || 2022,
        telemetry: getTelemetry()
      })
    });
    if (!res.ok) console.warn(`[VizionAgent] Heartbeat HTTP ${res.status}`);
  } catch (e) {
    console.warn(`[VizionAgent] Heartbeat failed: ${e.message}`);
  }
}

server.listen(Number(CFG.daemonPort) || 8443, '0.0.0.0', () => {
  console.log(`[VizionAgent v${AGENT_VERSION}] Online on 0.0.0.0:${Number(CFG.daemonPort) || 8443} (Node: ${CFG.nodeId})`);
  sendHeartbeat();
  setInterval(sendHeartbeat, 15000);
});
AGENT_EOF

# 10. Start Vizion Node Agent service
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  info "Registering systemd service: vizion-node.service..."
  cat << SVC_EOF > /etc/systemd/system/vizion-node.service
[Unit]
Description=Vizion Store Remote Node Daemon (v8.7 PRO)
After=network-online.target docker.service mariadb.service
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${APP_DIR}
ExecStart=$(command -v node) ${APP_DIR}/agent.js
Restart=always
RestartSec=5
StandardOutput=append:${LOG_FILE}
StandardError=append:${LOG_FILE}
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
SVC_EOF
  systemctl daemon-reload
  systemctl enable vizion-node.service >/dev/null 2>&1 || true
  systemctl restart vizion-node.service
  ok "systemd service vizion-node.service started!"
elif command -v pm2 >/dev/null 2>&1; then
  info "Starting via PM2 (container/non-systemd mode)..."
  pm2 delete vizion-node >/dev/null 2>&1 || true
  pm2 start "${APP_DIR}/agent.js" --name vizion-node
  pm2 save >/dev/null 2>&1 || true
  ok "PM2 process vizion-node started!"
else
  info "Starting in background via nohup..."
  pkill -f "${APP_DIR}/agent.js" 2>/dev/null || true
  nohup "$(command -v node)" "${APP_DIR}/agent.js" >>"${LOG_FILE}" 2>&1 &
  sleep 2
  ok "Background process started (log: ${LOG_FILE})!"
fi

sleep 2
echo ""
echo -e "${GRN}"
echo "=================================================================="
echo "   VIZION NODE INSTALLED! CHECK PANEL -> NODES (GREEN HEART)      "
echo "=================================================================="
echo -e "${RST}"
echo "  Node ID:        ${NODE_ID}"
echo "  Daemon Port:    ${DAEMON_PORT}"
echo "  Docker Engine:  $([ "$DOCKER_OK" = "1" ] && echo "READY (Pterodactyl containers)" || echo "NATIVE JDK FALLBACK")"
echo "  Java JDK:       21 & 25 $([ "$JAVA_ALL" = "1" ] && echo "+ 17 & 8" || echo "") (/opt/vizion-node/java)"
echo "  SFTP Server:    $([ "$SFTP_OK" = "1" ] && echo "ACTIVE on port ${SFTP_PORT} (SSH port 22 untouched)" || echo "SKIPPED / UNAVAILABLE")"
echo "  MariaDB/MySQL:  $([ "$DB_OK" = "1" ] && echo "ACTIVE on ${DB_HOST_CFG}:${DB_PORT} (user: ${DB_ADMIN_USER})" || echo "SKIPPED / UNAVAILABLE")"
echo "  Config File:    ${APP_DIR}/config.json (chmod 600)"
echo "  Log File:       ${LOG_FILE}"
echo ""
