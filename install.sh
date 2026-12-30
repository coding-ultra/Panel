#!/usr/bin/env bash
# ==============================================================================
#  VIZION STORE — VPS DASHBOARD INSTALLER & MANAGER (9.Elite Ultimate)
#  ------------------------------------------------------------------------------
#  Dedicated Linux VPS (systemd) Only — Auto-downloads from dash-guide.vizion.cyou
#
#  Usage:
#    Interactive menu:  sudo bash install.sh
#    Direct commands:   sudo bash install.sh [install|start|stop|restart|status|logs|env|ssl|uninstall]
#    Uninstall modes:   sudo bash install.sh uninstall [--dash|--db|--node|--all] [-y]
#
#  Global shortcut created after install:
#    vizion-dash [start|stop|restart|status|logs|env|ssl|uninstall]
# ==============================================================================
set -euo pipefail

SERVICE_NAME="vizion-dash"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
SHORTCUT_BIN="/usr/local/bin/${SERVICE_NAME}"
NGINX_SITE="/etc/nginx/sites-available/${SERVICE_NAME}.conf"
NGINX_LINK="/etc/nginx/sites-enabled/${SERVICE_NAME}.conf"
MANIFEST_DEFAULT="https://dash-guide.vizion.cyou/version.json"
INSTALL_LOG="/var/log/vizion-dash-install.log"
STATE_FILE="/etc/vizion-dash.path"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)"
if [ -f "$STATE_FILE" ]; then
  APP_DIR="$(cat "$STATE_FILE" 2>/dev/null | tr -d '\r\n' || echo "/opt/vizion-dash")"
elif [ -f "${SCRIPT_DIR}/app.js" ] && [ -f "${SCRIPT_DIR}/package.json" ]; then
  APP_DIR="$SCRIPT_DIR"
else
  APP_DIR="/opt/vizion-dash"
fi
ENV_FILE="${APP_DIR}/.env"

# Colors
if [ -t 1 ]; then
  RED='\033[0;31m'; GRN='\033[0;32m'; YLW='\033[1;33m'
  CYN='\033[0;36m'; BLU='\033[0;34m'; MAG='\033[0;35m'
  DIM='\033[2m'; BLD='\033[1m'; RST='\033[0m'
else
  RED=''; GRN=''; YLW=''; CYN=''; BLU=''; MAG=''; DIM=''; BLD=''; RST=''
fi

info()  { echo -e "  ${CYN}▸${RST} $*"; }
ok()    { echo -e "  ${GRN}✔${RST} $*"; }
warn()  { echo -e "  ${YLW}▲${RST} $*"; }
err()   { echo -e "  ${RED}✖${RST} $*" >&2; }

banner() {
  echo -e "${MAG}${BLD}"
  cat << 'EOF'
  ╔══════════════════════════════════════════════════════════════╗
  ║       VIZION STORE — DASHBOARD VPS INSTALLER & MANAGER       ║
  ║       9.Elite Ultimate  •  Powered by Vizion Store                   ║
  ╚══════════════════════════════════════════════════════════════╝
EOF
  echo -e "${RST}"
}

# ==============================================================================
# ANIMATED SPINNER & PROGRESS BAR RUNNER (HIDES NOISY RAW COMMAND LOGS)
# ==============================================================================
mkdir -p "$(dirname "$INSTALL_LOG")" 2>/dev/null || true

draw_progress_bar() {
  local CUR="$1"
  local TOT="$2"
  local LABEL="${3:-}"
  local PCT=$(( CUR * 100 / TOT ))
  local FILLED=$(( PCT * 24 / 100 ))
  local EMPTY=$(( 24 - FILLED ))
  local BAR=""
  local i
  for ((i=0; i<FILLED; i++)); do BAR="${BAR}█"; done
  for ((i=0; i<EMPTY; i++)); do BAR="${BAR}░"; done
  echo -e "\n  ${MAG}${BLD}[${CUR}/${TOT}]${RST} ${CYN}[${BAR}]${RST} ${BLD}${PCT}%${RST} ${DIM}— ${LABEL}${RST}"
}

run_anim() {
  local LABEL="$1"
  shift
  : >> "$INSTALL_LOG" 2>/dev/null || INSTALL_LOG="/tmp/vizion-dash-install.log"
  echo "=== [$(date -u '+%Y-%m-%d %H:%M:%S')] $LABEL ===" >> "$INSTALL_LOG"

  local FRAMES=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
  local START_TS=$SECONDS

  ( "$@" ) >> "$INSTALL_LOG" 2>&1 &
  local PID=$!
  local idx=0

  if [ -t 1 ]; then
    tput civis 2>/dev/null || true
    while kill -0 "$PID" 2>/dev/null; do
      local ELAP=$(( SECONDS - START_TS ))
      printf "\r  ${CYN}%s${RST} %s ${DIM}(%ds)${RST}   " "${FRAMES[$idx]}" "$LABEL" "$ELAP"
      idx=$(( (idx + 1) % 10 ))
      sleep 0.1
    done
    tput cnorm 2>/dev/null || true
  fi

  local RC=0
  wait "$PID" || RC=$?
  local ELAP=$(( SECONDS - START_TS ))

  if [ "$RC" -eq 0 ]; then
    printf "\r  ${GRN}✔${RST} %s ${DIM}(%ds)${RST}          \n" "$LABEL" "$ELAP"
    return 0
  else
    printf "\r  ${RED}✖${RST} %s ${RED}(failed, code %d)${RST}          \n" "$LABEL" "$RC" >&2
    echo -e "  ${DIM}Last log lines (${INSTALL_LOG}):${RST}" >&2
    tail -n 12 "$INSTALL_LOG" 2>/dev/null | sed 's/^/    /' >&2 || true
    return "$RC"
  fi
}

cleanup_cursor() {
  tput cnorm 2>/dev/null || true
}
trap cleanup_cursor EXIT

# ==============================================================================
# 1. STRICT VPS-ONLY ENVIRONMENT GUARD
# ==============================================================================
check_vps_environment() {
  local OS_RAW=""
  OS_RAW="$(uname -s 2>/dev/null || echo 'Unknown')"

  case "$OS_RAW" in
    MINGW*|MSYS*|CYGWIN*|Windows_NT*)
      warn "Windows environment detected (${OS_RAW}). This installer is strictly for Linux VPS only. No changes made."
      exit 0
      ;;
  esac
  if [ -n "${WINDIR:-}" ] || [ "${OS:-}" = "Windows_NT" ]; then
    warn "Windows environment detected. This installer is strictly for Linux VPS only. No changes made."
    exit 0
  fi
  if [ "$OS_RAW" != "Linux" ]; then
    warn "Unsupported OS (${OS_RAW}). This installer is strictly for Linux VPS only. No changes made."
    exit 0
  fi
  if [ -f /proc/version ] && grep -qiE "microsoft|wsl" /proc/version 2>/dev/null; then
    warn "WSL detected. This installer is for dedicated Linux VPS servers with systemd only. No changes made."
    exit 0
  fi
  if [ -n "${P_SERVER_UUID:-}" ] || [ -n "${P_SERVER_LOCATION:-}" ] || [ "$PWD" = "/home/container" ] || [[ "$PWD" == /home/container/* ]]; then
    warn "Hosting panel container detected. This VPS installer is for dedicated Linux VPS only. No changes made."
    exit 0
  fi
  if ! command -v systemctl >/dev/null 2>&1 || [ ! -d /run/systemd/system ]; then
    warn "systemd (systemctl) is not active on this machine. Dedicated Linux VPS with systemd required. No changes made."
    exit 0
  fi
}

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    err "Root permission required. Please run with: sudo bash $0 $*"
    exit 1
  fi
}

# Safe interactive read helper — works BOTH directly (`sudo bash install.sh`) AND piped (`curl ... | sudo bash`)!
ask_tty() {
  local FLAG="$1"
  local PROMPT="$2"
  local VAR_NAME="$3"
  local INPUT_VAL=""
  if [ -t 0 ]; then
    if ! read "$FLAG" "$PROMPT" INPUT_VAL; then
      return 1
    fi
  elif (: < /dev/tty) 2>/dev/null; then
    if ! read "$FLAG" "$PROMPT" INPUT_VAL < /dev/tty; then
      return 1
    fi
  else
    err "No interactive terminal (/dev/tty) available. Download and run directly: curl -fsSL <URL> -o /tmp/install.sh && sudo bash /tmp/install.sh"
    return 1
  fi
  printf -v "$VAR_NAME" '%s' "$INPUT_VAL"
  return 0
}


# ==============================================================================
# 2. SAFE .ENV HELPERS
# ==============================================================================
env_get() {
  local KEY="$1"
  local DEFAULT_VAL="${2:-}"
  if [ ! -f "$ENV_FILE" ]; then
    printf '%s' "$DEFAULT_VAL"
    return 0
  fi
  local LINE=""
  LINE="$(grep -E "^[[:space:]]*${KEY}=" "$ENV_FILE" 2>/dev/null | tail -n 1 || true)"
  if [ -z "$LINE" ]; then
    printf '%s' "$DEFAULT_VAL"
    return 0
  fi
  local VAL="${LINE#*=}"
  VAL="${VAL#"${VAL%%[![:space:]]*}"}"
  VAL="${VAL%"${VAL##*[![:space:]]}"}"
  if [[ "$VAL" =~ ^\'(.*)\'$ ]]; then
    VAL="${BASH_REMATCH[1]}"
  elif [[ "$VAL" =~ ^\"(.*)\"$ ]]; then
    VAL="${BASH_REMATCH[1]}"
    VAL="${VAL//\\\"/\"}"
    VAL="${VAL//\\\\/\\}"
  fi
  if [ -z "$VAL" ] && [ -n "$DEFAULT_VAL" ]; then
    printf '%s' "$DEFAULT_VAL"
  else
    printf '%s' "$VAL"
  fi
}

dotenv_format() {
  local KEY="$1"
  local VAL="$2"
  if [ -z "$VAL" ]; then
    printf '%s=\n' "$KEY"
  elif [[ "$VAL" =~ ^[A-Za-z0-9_.:/@+=-]+$ ]]; then
    printf '%s=%s\n' "$KEY" "$VAL"
  elif [[ "$VAL" != *"'"* ]]; then
    printf "%s='%s'\n" "$KEY" "$VAL"
  else
    local ESC="${VAL//\\/\\\\}"
    ESC="${ESC//\"/\\\"}"
    printf '%s="%s"\n' "$KEY" "$ESC"
  fi
}

gen_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 48
  else
    od -An -N48 -tx1 /dev/urandom | tr -d ' \n'
  fi
}

detect_public_ip() {
  local IP=""
  if command -v curl >/dev/null 2>&1; then
    IP="$(curl -4fsS --connect-timeout 3 https://api.ipify.org 2>/dev/null || true)"
  fi
  if [ -z "$IP" ]; then
    IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  fi
  printf '%s' "${IP:-127.0.0.1}"
}

extract_domain_from_url() {
  local U="$1"
  U="${U#http://}"; U="${U#https://}"; U="${U%%/*}"; U="${U%%:*}"
  printf '%s' "$U"
}

is_ip_or_local() {
  local H="$1"
  [ -z "$H" ] && return 0
  [ "$H" = "localhost" ] && return 0
  [[ "$H" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && return 0
  [[ "$H" == *:* ]] && return 0
  return 1
}

# Global config vars
CFG_PORT="" CFG_APP_URL="" CFG_SESSION_SECRET=""
CFG_ADMIN_USER="" CFG_ADMIN_EMAIL="" CFG_ADMIN_PASS=""
CFG_CF_ENABLED="false" CFG_CF_TOKEN="" CFG_CF_PROTO="http2"
CFG_OWN_DB_ENABLE="false" CFG_OWN_DB_HOST="127.0.0.1" CFG_OWN_DB_PORT="3306" CFG_OWN_DB_USER="" CFG_OWN_DB_PASS=""
CFG_MANIFEST_URL=""
CFG_ZIP_URL=""

prompt_env_values() {
  echo -e "\n  ${CYN}${BLD}── Dashboard .env Configuration ──────────────────────────────${RST}"
  echo -e "  ${DIM}Press Enter to keep the default/existing value shown in [brackets].${RST}\n"

  local DEF_PORT DEF_IP DEF_URL DEF_SEC DEF_AUSER DEF_AEMAIL DEF_APASS DEF_CF_EN DEF_CF_TOK DEF_CF_PROTO DEF_DB_HOST DEF_DB_PORT DEF_DB_USER DEF_DB_PASS DEF_MAN
  DEF_PORT="$(env_get PORT 3000)"
  DEF_IP="$(detect_public_ip)"
  DEF_URL="$(env_get APP_URL "http://${DEF_IP}:${DEF_PORT}")"
  DEF_SEC="$(env_get SESSION_SECRET "")"
  DEF_AUSER="$(env_get ADMIN_USERNAME admin)"
  DEF_AEMAIL="$(env_get ADMIN_EMAIL admin@example.com)"
  DEF_APASS="$(env_get ADMIN_PASSWORD "")"
  DEF_CF_EN="$(env_get CLOUDFLARE_TUNNEL_ENABLED false)"
  DEF_CF_TOK="$(env_get CLOUDFLARE_TUNNEL_TOKEN "")"
  DEF_CF_PROTO="$(env_get CLOUDFLARE_TUNNEL_PROTOCOL http2)"
  DEF_DB_HOST="$(env_get OWN_DB_HOST 127.0.0.1)"
  DEF_DB_PORT="$(env_get OWN_DB_PORT 3306)"
  DEF_DB_USER="$(env_get OWN_DB_USER "")"
  DEF_DB_PASS="$(env_get OWN_DB_PASS "")"
  DEF_MAN="$(env_get DASH_UPDATE_MANIFEST_URL "")"

  while true; do
    ask_tty -rp "  1. Server Port [${DEF_PORT}]: " IN_PORT
    CFG_PORT="${IN_PORT:-$DEF_PORT}"
    if [[ "$CFG_PORT" =~ ^[0-9]+$ ]] && [ "$CFG_PORT" -ge 1 ] && [ "$CFG_PORT" -le 65535 ]; then break; fi
    warn "Invalid port (1-65535)."
  done

  if [ "$DEF_URL" = "http://${DEF_IP}:${DEF_PORT}" ] && [ "$CFG_PORT" != "$DEF_PORT" ]; then
    DEF_URL="http://${DEF_IP}:${CFG_PORT}"
  fi

  while true; do
    ask_tty -rp "  2. Public Dashboard URL [${DEF_URL}]: " IN_URL
    CFG_APP_URL="${IN_URL:-$DEF_URL}"
    CFG_APP_URL="${CFG_APP_URL%/}"
    if [[ "$CFG_APP_URL" =~ ^https?://[^[:space:]]+$ ]]; then break; fi
    warn "URL must start with http:// or https://"
  done

  local SEC_WEAK="0"
  case "${DEF_SEC,,}" in
    ""|"change-this-to-a-long-random-secret-key"|"monochrome-fallback-secret-change-me"|"secret"|"changeme"|"123456") SEC_WEAK="1" ;;
  esac
  if [ "$SEC_WEAK" = "1" ] || [ "${#DEF_SEC}" -lt 24 ]; then
    ask_tty -rp "  3. Session Secret [Enter = auto-generate strong key]: " IN_SEC
    if [ -z "$IN_SEC" ] || [ "${#IN_SEC}" -lt 24 ]; then
      CFG_SESSION_SECRET="$(gen_secret)"
      ok "Auto-generated 96-char SESSION_SECRET."
    else
      CFG_SESSION_SECRET="$IN_SEC"
    fi
  else
    ask_tty -rp "  3. Session Secret [keep existing / 'regen' to rotate]: " IN_SEC
    if [ -z "$IN_SEC" ]; then CFG_SESSION_SECRET="$DEF_SEC"
    elif [ "${IN_SEC,,}" = "regen" ]; then CFG_SESSION_SECRET="$(gen_secret)"; ok "Rotated SESSION_SECRET."
    else CFG_SESSION_SECRET="$IN_SEC"; fi
  fi

  while true; do
    ask_tty -rp "  4. Admin Username [${DEF_AUSER}]: " IN_AUSER
    CFG_ADMIN_USER="${IN_AUSER:-$DEF_AUSER}"
    [ -n "$CFG_ADMIN_USER" ] && break
    warn "Admin username cannot be empty."
  done

  while true; do
    ask_tty -rp "  5. Admin Email [${DEF_AEMAIL}]: " IN_AEMAIL
    CFG_ADMIN_EMAIL="${IN_AEMAIL:-$DEF_AEMAIL}"
    [[ "$CFG_ADMIN_EMAIL" == *"@"*.* ]] && break
    warn "Enter a valid email address."
  done

  while true; do
    if [ -n "$DEF_APASS" ] && [ "$DEF_APASS" != "ChangeMe123!" ]; then
      ask_tty -rsp "  6. Admin Password (hidden) [Enter to keep existing]: " IN_APASS
      echo ""
      if [ -z "$IN_APASS" ]; then CFG_ADMIN_PASS="$DEF_APASS"; break; fi
    else
      ask_tty -rsp "  6. Admin Password (hidden, min 8 chars): " IN_APASS
      echo ""
      if [ -z "$IN_APASS" ]; then warn "Password cannot be empty."; continue; fi
    fi
    ask_tty -rsp "     Confirm Admin Password: " IN_APASS2
    echo ""
    if [ "$IN_APASS" != "$IN_APASS2" ]; then warn "Passwords did not match."; continue; fi
    CFG_ADMIN_PASS="$IN_APASS"
    break
  done

  local CF_DEF_ANS="N"
  [ "${DEF_CF_EN,,}" = "true" ] && CF_DEF_ANS="Y"
  ask_tty -rp "  7. Enable built-in Cloudflare Zero Trust Tunnel? [${CF_DEF_ANS}]: " IN_CF
  IN_CF="${IN_CF:-$CF_DEF_ANS}"
  if [[ "${IN_CF,,}" == "y" || "${IN_CF,,}" == "yes" ]]; then
    CFG_CF_ENABLED="true"
    while true; do
      if [ -n "$DEF_CF_TOK" ]; then
        ask_tty -rsp "     Cloudflare Tunnel Token [Enter to keep existing]: " IN_CF_TOK; echo ""
        CFG_CF_TOKEN="${IN_CF_TOK:-$DEF_CF_TOK}"
      else
        ask_tty -rsp "     Cloudflare Tunnel Token: " IN_CF_TOK; echo ""
        CFG_CF_TOKEN="$IN_CF_TOK"
      fi
      [ -n "$CFG_CF_TOKEN" ] && break
      warn "Token required when Cloudflare Tunnel is enabled."
    done
    ask_tty -rp "     Tunnel Protocol (http2/quic) [${DEF_CF_PROTO}]: " IN_CF_PROTO
    IN_CF_PROTO="${IN_CF_PROTO:-$DEF_CF_PROTO}"
    if [ "$IN_CF_PROTO" = "quic" ]; then CFG_CF_PROTO="quic"; else CFG_CF_PROTO="http2"; fi
  else
    CFG_CF_ENABLED="false"; CFG_CF_TOKEN=""; CFG_CF_PROTO="http2"
  fi

  local DB_DEF_ANS="N"
  [ -n "$DEF_DB_USER" ] && DB_DEF_ANS="Y"
  ask_tty -rp "  8. Configure optional MySQL/MariaDB .env credentials? [${DB_DEF_ANS}]: " IN_DB_YN
  IN_DB_YN="${IN_DB_YN:-$DB_DEF_ANS}"
  if [[ "${IN_DB_YN,,}" == "y" || "${IN_DB_YN,,}" == "yes" ]]; then
    CFG_OWN_DB_ENABLE="true"
    ask_tty -rp "     OWN_DB_HOST [${DEF_DB_HOST}]: " IN_DBH; CFG_OWN_DB_HOST="${IN_DBH:-$DEF_DB_HOST}"
    ask_tty -rp "     OWN_DB_PORT [${DEF_DB_PORT}]: " IN_DBP; CFG_OWN_DB_PORT="${IN_DBP:-$DEF_DB_PORT}"
    ask_tty -rp "     OWN_DB_USER [${DEF_DB_USER}]: " IN_DBU; CFG_OWN_DB_USER="${IN_DBU:-$DEF_DB_USER}"
    ask_tty -rsp "     OWN_DB_PASS (hidden) [Enter to keep]: " IN_DBPW; echo ""
    CFG_OWN_DB_PASS="${IN_DBPW:-$DEF_DB_PASS}"
  else
    CFG_OWN_DB_ENABLE="false"; CFG_OWN_DB_USER=""; CFG_OWN_DB_PASS=""
  fi

  CFG_MANIFEST_URL="$DEF_MAN"
}

write_env_file() {
  mkdir -p "$APP_DIR"
  local TMP_ENV="${ENV_FILE}.tmp.$$"
  umask 077
  {
    echo "# Generated by Vizion Store VPS Installer (install.sh)"
    echo "# Updated: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    dotenv_format PORT "$CFG_PORT"
    dotenv_format APP_URL "$CFG_APP_URL"
    dotenv_format SESSION_SECRET "$CFG_SESSION_SECRET"
    echo ""
    dotenv_format ADMIN_USERNAME "$CFG_ADMIN_USER"
    dotenv_format ADMIN_EMAIL "$CFG_ADMIN_EMAIL"
    dotenv_format ADMIN_PASSWORD "$CFG_ADMIN_PASS"
    echo ""
    dotenv_format CLOUDFLARE_TUNNEL_ENABLED "$CFG_CF_ENABLED"
    dotenv_format CLOUDFLARE_TUNNEL_TOKEN "$CFG_CF_TOKEN"
    dotenv_format CLOUDFLARE_TUNNEL_PROTOCOL "$CFG_CF_PROTO"
    if [ "$CFG_OWN_DB_ENABLE" = "true" ] && [ -n "$CFG_OWN_DB_USER" ]; then
      echo ""
      dotenv_format OWN_DB_HOST "$CFG_OWN_DB_HOST"
      dotenv_format OWN_DB_PORT "$CFG_OWN_DB_PORT"
      dotenv_format OWN_DB_USER "$CFG_OWN_DB_USER"
      dotenv_format OWN_DB_PASS "$CFG_OWN_DB_PASS"
    fi
    if [ -n "$CFG_MANIFEST_URL" ]; then
      echo ""
      dotenv_format DASH_UPDATE_MANIFEST_URL "$CFG_MANIFEST_URL"
    fi
  } > "$TMP_ENV"
  chmod 600 "$TMP_ENV"
  mv "$TMP_ENV" "$ENV_FILE"
}

# ==============================================================================
# 3. DOWNLOAD DASHBOARD ZIP FROM WEBSITE + EXTRACT SAFELY
# ==============================================================================
resolve_website_zip_url() {
  local MAN_URL="${CFG_MANIFEST_URL:-$MANIFEST_DEFAULT}"
  local RAW_JSON=""
  RAW_JSON="$(curl -fsSL --connect-timeout 8 -H "User-Agent: VizionInstaller/8.7" "${MAN_URL}?t=$(date +%s)" 2>/dev/null || true)"
  if [ -z "$RAW_JSON" ]; then
    printf ''
    return 0
  fi
  if command -v jq >/dev/null 2>&1; then
    local DL=""
    DL="$(printf '%s' "$RAW_JSON" | jq -r '.fullDownloadUrl // .downloadUrl // .zipUrl // .url // empty' 2>/dev/null || true)"
    if [ -n "$DL" ]; then
      if [[ "$DL" =~ ^https?:// ]]; then
        printf '%s' "$DL"
      else
        local BASE="${MAN_URL%/*}"
        printf '%s/%s' "$BASE" "${DL#/}"
      fi
      return 0
    fi
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$MAN_URL" "$RAW_JSON" << 'PYEOF' 2>/dev/null || true
import sys, json, urllib.parse
base, raw = sys.argv[1], sys.argv[2]
d = json.loads(raw)
u = d.get("fullDownloadUrl") or d.get("downloadUrl") or d.get("zipUrl") or d.get("url") or ""
if u:
    print(urllib.parse.urljoin(base, u))
PYEOF
    return 0
  fi
  printf ''
}

download_and_extract_dashboard() {
  local ZIP_URL="$1"
  local TMP_ZIP="/tmp/vizion-dash-pkg-$$.zip"
  local TMP_EXT="/tmp/vizion-dash-ext-$$"
  rm -rf "$TMP_ZIP" "$TMP_EXT"
  mkdir -p "$TMP_EXT" "$APP_DIR"

  curl -fSL --retry 2 --connect-timeout 20 -H "User-Agent: VizionInstaller/8.7" -o "$TMP_ZIP" "$ZIP_URL"
  unzip -oq "$TMP_ZIP" -d "$TMP_EXT"
  rm -f "$TMP_ZIP"

  # Support single top-level wrapper folder inside ZIP
  local SRC_ROOT="$TMP_EXT"
  if [ ! -f "${SRC_ROOT}/app.js" ]; then
    local FOUND_APP=""
    FOUND_APP="$(find "$TMP_EXT" -maxdepth 2 -name "app.js" -type f | head -n 1 || true)"
    if [ -n "$FOUND_APP" ]; then
      SRC_ROOT="$(dirname "$FOUND_APP")"
    fi
  fi
  if [ ! -f "${SRC_ROOT}/app.js" ]; then
    rm -rf "$TMP_EXT"
    echo "Downloaded archive does not contain app.js!" >&2
    return 1
  fi

  # Copy all updated files while strictly preserving existing .env, data/, extensions/, public/uploads/
  mkdir -p "${APP_DIR}/data" "${APP_DIR}/extensions" "${APP_DIR}/public/uploads"
  (
    cd "$SRC_ROOT"
    for item in * .[!.]* ..?*; do
      [ -e "$item" ] || continue
      case "$item" in
        .env|data|extensions|node_modules) continue ;;
        public)
          mkdir -p "${APP_DIR}/public"
          for psub in public/*; do
            [ -e "$psub" ] || continue
            [ "$psub" = "public/uploads" ] && continue
            rm -rf "${APP_DIR}/${psub}"
            cp -a "$psub" "${APP_DIR}/public/"
          done
          ;;
        *)
          rm -rf "${APP_DIR}/${item}"
          cp -a "$item" "${APP_DIR}/"
          ;;
      esac
    done
  )
  rm -rf "$TMP_EXT"
}

# ==============================================================================
# 4. SYSTEM PACKAGES, NODE 22, SYSTEMD & NGINX + SSL
# ==============================================================================
_install_sys_pkgs() {
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq || true
    apt-get install -y -qq curl wget unzip tar jq ca-certificates gnupg openssl procps lsof
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q curl wget unzip tar jq ca-certificates openssl procps-ng lsof
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q curl wget unzip tar jq ca-certificates openssl procps-ng lsof
  fi
}

_install_node22() {
  if command -v node >/dev/null 2>&1; then
    local MAJ=""
    MAJ="$(node -v | sed 's/^v//' | cut -d. -f1)"
    if [ "${MAJ:-0}" -ge 18 ]; then return 0; fi
  fi
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
    apt-get install -y -qq nodejs
  elif command -v dnf >/dev/null 2>&1; then
    curl -fsSL https://rpm.nodesource.com/setup_22.x | bash -
    dnf install -y -q nodejs
  elif command -v yum >/dev/null 2>&1; then
    curl -fsSL https://rpm.nodesource.com/setup_22.x | bash -
    yum install -y -q nodejs
  else
    return 1
  fi
}

_write_systemd_unit() {
  local NODE_BIN=""
  NODE_BIN="$(command -v node)"
  printf '%s\n' "$APP_DIR" > "$STATE_FILE"

  # Save a copy of this manager script inside APP_DIR so `vizion-dash` shortcut works anywhere
  if [ -f "${BASH_SOURCE[0]:-}" ] && [ "$(realpath "${BASH_SOURCE[0]}" 2>/dev/null || echo '')" != "$(realpath "${APP_DIR}/.vizion-manager.sh" 2>/dev/null || echo '')" ]; then
    cp -f "${BASH_SOURCE[0]}" "${APP_DIR}/.vizion-manager.sh" 2>/dev/null || true
    chmod +x "${APP_DIR}/.vizion-manager.sh" 2>/dev/null || true
  fi

  cat << EOF > "$SERVICE_FILE"
[Unit]
Description=Vizion Store Dashboard (9.Elite Ultimate)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${APP_DIR}
Environment=NODE_ENV=production
ExecStart=${NODE_BIN} ${APP_DIR}/app.js
Restart=always
RestartSec=1
StartLimitIntervalSec=0
KillMode=mixed
TimeoutStopSec=8
StandardOutput=journal
StandardError=journal
SyslogIdentifier=${SERVICE_NAME}
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable "${SERVICE_NAME}.service" >/dev/null 2>&1

  local MGR_PATH="${APP_DIR}/.vizion-manager.sh"
  [ ! -f "$MGR_PATH" ] && MGR_PATH="${SCRIPT_DIR}/install.sh"
  printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$MGR_PATH" > "$SHORTCUT_BIN"
  chmod +x "$SHORTCUT_BIN"
}

wait_for_health() {
  local PORT_VAL="$1"
  local URL="http://127.0.0.1:${PORT_VAL}/api/health"
  local i=0
  while [ "$i" -lt 20 ]; do
    if curl -fsS --connect-timeout 2 "$URL" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
    i=$((i + 1))
  done
  return 1
}

setup_nginx_and_ssl() {
  local URL_VAL PORT_VAL EMAIL_VAL DOMAIN_VAL
  URL_VAL="$(env_get APP_URL "")"
  PORT_VAL="$(env_get PORT 3000)"
  EMAIL_VAL="$(env_get ADMIN_EMAIL admin@example.com)"
  DOMAIN_VAL="$(extract_domain_from_url "$URL_VAL")"

  if is_ip_or_local "$DOMAIN_VAL"; then
    ask_tty -rp "  Enter domain name pointing to this VPS (e.g. dash.yourdomain.com): " DOMAIN_VAL
  else
    ask_tty -rp "  Domain name for Nginx + SSL [${DOMAIN_VAL}]: " IN_DOM
    DOMAIN_VAL="${IN_DOM:-$DOMAIN_VAL}"
  fi
  if is_ip_or_local "$DOMAIN_VAL"; then
    warn "Valid domain required for Let's Encrypt SSL. Skipping."
    return 0
  fi

  if ! command -v apt-get >/dev/null 2>&1; then
    warn "Auto Nginx/Certbot supports Ubuntu/Debian (apt). Configure reverse proxy manually -> 127.0.0.1:${PORT_VAL}."
    return 0
  fi

  run_anim "Installing Nginx & Certbot..." bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nginx certbot python3-certbot-nginx"

  mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled
  cat << EOF > "$NGINX_SITE"
server {
    listen 80;
    listen [::]:80;
    server_name ${DOMAIN_VAL};

    client_max_body_size 120M;

    location / {
        proxy_pass http://127.0.0.1:${PORT_VAL};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
    }
}
EOF
  ln -sf "$NGINX_SITE" "$NGINX_LINK"
  run_anim "Testing & reloading Nginx..." bash -c "nginx -t && systemctl enable nginx && (systemctl reload nginx || systemctl restart nginx)"

  ask_tty -rp "  Issue free Let's Encrypt HTTPS certificate now? [Y/n]: " DO_CERT
  if [[ -z "$DO_CERT" || "${DO_CERT,,}" == "y" || "${DO_CERT,,}" == "yes" ]]; then
    run_anim "Issuing HTTPS SSL certificate for ${DOMAIN_VAL}..." certbot --nginx -d "$DOMAIN_VAL" --non-interactive --agree-tos -m "$EMAIL_VAL" --redirect || warn "Certbot failed — verify DNS A record & open ports 80/443."
  fi

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
    ufw allow 'Nginx Full' >/dev/null 2>&1 || true
    ok "Opened Nginx Full (80/443) in UFW."
  fi
}

# ==============================================================================
# 5. COMMANDS: install / start / stop / restart / status / logs / env / ssl
# ==============================================================================
cmd_install() {
  require_root install
  banner

  ask_tty -rp "  Install Directory [${APP_DIR}]: " IN_DIR
  if [ -n "$IN_DIR" ]; then
    APP_DIR="${IN_DIR%/}"
    ENV_FILE="${APP_DIR}/.env"
  fi

  # Auto-discover latest Dashboard download URL from website manifest!
  local AUTO_ZIP_URL=""
  if command -v curl >/dev/null 2>&1; then
    AUTO_ZIP_URL="$(resolve_website_zip_url || true)"
  fi

  echo ""
  if [ -n "$AUTO_ZIP_URL" ]; then
    ok "Website package found: ${AUTO_ZIP_URL}"
    ask_tty -rp "  Dashboard ZIP URL [Enter = website default / 'local' = skip download]: " IN_ZIP
    CFG_ZIP_URL="${IN_ZIP:-$AUTO_ZIP_URL}"
  elif [ -f "${APP_DIR}/app.js" ]; then
    info "Existing app.js detected in ${APP_DIR}."
    ask_tty -rp "  Dashboard ZIP URL [Enter = use existing files / paste URL]: " IN_ZIP
    CFG_ZIP_URL="${IN_ZIP:-local}"
  else
    ask_tty -rp "  Dashboard ZIP Download URL (from dash-guide.vizion.cyou): " IN_ZIP
    CFG_ZIP_URL="$IN_ZIP"
  fi

  if [ "$CFG_ZIP_URL" != "local" ] && [ -z "$CFG_ZIP_URL" ]; then
    err "A valid Dashboard ZIP download URL is required."
    exit 1
  fi

  prompt_env_values

  echo ""
  ask_tty -rp "  Start VPS installation now? [Y/n]: " CONFIRM
  if [[ -n "$CONFIRM" && "${CONFIRM,,}" != "y" && "${CONFIRM,,}" != "yes" ]]; then
    info "Installation cancelled."
    exit 0
  fi

  local TOTAL_STEPS=6
  draw_progress_bar 1 $TOTAL_STEPS "Installing System Utilities"
  run_anim "Installing curl, unzip, tar, jq, openssl..." _install_sys_pkgs

  draw_progress_bar 2 $TOTAL_STEPS "Setting Up Node.js 22 LTS"
  run_anim "Checking / installing Node.js 22 LTS..." _install_node22

  draw_progress_bar 3 $TOTAL_STEPS "Downloading Dashboard Package"
  if [ "$CFG_ZIP_URL" != "local" ]; then
    run_anim "Downloading & extracting dashboard from website..." download_and_extract_dashboard "$CFG_ZIP_URL"
  else
    ok "Using existing dashboard files in ${APP_DIR}."
  fi

  draw_progress_bar 4 $TOTAL_STEPS "Saving .env & Installing Dependencies"
  run_anim "Writing secure .env (chmod 600)..." write_env_file
  mkdir -p "${APP_DIR}/data" "${APP_DIR}/extensions" "${APP_DIR}/public/uploads"
  run_anim "Installing npm packages (production)..." bash -c "cd '$APP_DIR' && npm install --omit=dev --no-audit --no-fund"

  draw_progress_bar 5 $TOTAL_STEPS "Configuring systemd Auto-Start Service"
  run_anim "Creating ${SERVICE_NAME}.service & global shortcut..." _write_systemd_unit
  run_anim "Starting ${SERVICE_NAME}.service..." systemctl restart "${SERVICE_NAME}.service"

  draw_progress_bar 6 $TOTAL_STEPS "Verifying Live Dashboard Health"
  if run_anim "Waiting for http://127.0.0.1:${CFG_PORT}/api/health..." wait_for_health "$CFG_PORT"; then
    ok "Dashboard is LIVE and healthy!"
  else
    warn "Service started, health check still warming up. Run: vizion-dash logs"
  fi

  local DOM=""
  DOM="$(extract_domain_from_url "$CFG_APP_URL")"
  if [ "$CFG_CF_ENABLED" != "true" ] && ! is_ip_or_local "$DOM"; then
    echo ""
    ask_tty -rp "  Configure Nginx reverse proxy + Free SSL for ${DOM}? [y/N]: " DO_NGINX
    [[ "${DO_NGINX,,}" == "y" || "${DO_NGINX,,}" == "yes" ]] && setup_nginx_and_ssl
  elif [ "$CFG_CF_ENABLED" != "true" ] && command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
    ask_tty -rp "  UFW firewall is active. Open TCP port ${CFG_PORT}? [Y/n]: " DO_UFW
    if [[ -z "$DO_UFW" || "${DO_UFW,,}" == "y" || "${DO_UFW,,}" == "yes" ]]; then
      ufw allow "${CFG_PORT}/tcp" >/dev/null 2>&1 || true
      ok "Opened TCP port ${CFG_PORT} in UFW."
    fi
  fi

  echo ""
  echo -e "${GRN}${BLD}"
  echo "  ╔══════════════════════════════════════════════════════════════╗"
  echo "  ║    VIZION DASHBOARD INSTALLED & RUNNING!                     ║"
  echo "  ╚══════════════════════════════════════════════════════════════╝"
  echo -e "${RST}"
  echo "  Dashboard URL:   ${CFG_APP_URL}"
  echo "  Local Port:      http://127.0.0.1:${CFG_PORT}"
  echo "  Admin Login:     ${CFG_ADMIN_USER} (${CFG_ADMIN_EMAIL})"
  echo "  Install Folder:  ${APP_DIR}"
  echo ""
  echo "  Quick Commands (run from anywhere):"
  echo "    vizion-dash start | stop | restart | status | logs | env | ssl | uninstall"
  echo ""
}

cmd_start() {
  require_root start
  [ -f "$SERVICE_FILE" ] || { err "Service not installed. Run: sudo bash install.sh install"; exit 1; }
  run_anim "Starting ${SERVICE_NAME}.service..." systemctl start "${SERVICE_NAME}.service"
  run_anim "Checking dashboard health..." wait_for_health "$(env_get PORT 3000)" || true
}

cmd_stop() {
  require_root stop
  [ -f "$SERVICE_FILE" ] || { warn "Service not installed."; exit 0; }
  run_anim "Stopping ${SERVICE_NAME}.service..." systemctl stop "${SERVICE_NAME}.service"
}

cmd_restart() {
  require_root restart
  [ -f "$SERVICE_FILE" ] || { err "Service not installed. Run: sudo bash install.sh install"; exit 1; }
  run_anim "Restarting ${SERVICE_NAME}.service..." bash -c "systemctl daemon-reload && systemctl restart '${SERVICE_NAME}.service'"
  run_anim "Checking dashboard health..." wait_for_health "$(env_get PORT 3000)" || true
}

cmd_status() {
  banner
  local INST="NO" ACTIVE="inactive" ENABLED="disabled" PORT_VAL URL_VAL
  PORT_VAL="$(env_get PORT 3000)"
  URL_VAL="$(env_get APP_URL "http://127.0.0.1:${PORT_VAL}")"
  [ -f "$SERVICE_FILE" ] && INST="YES"
  ACTIVE="$(systemctl is-active "${SERVICE_NAME}.service" 2>/dev/null || echo 'inactive')"
  ENABLED="$(systemctl is-enabled "${SERVICE_NAME}.service" 2>/dev/null || echo 'disabled')"

  echo "  Installed:      ${INST} (${APP_DIR})"
  echo "  Service State:  ${ACTIVE}  |  Auto-Start on Reboot: ${ENABLED}"
  echo "  Port / URL:     ${PORT_VAL}  |  ${URL_VAL}"

  if command -v curl >/dev/null 2>&1; then
    local HRES=""
    HRES="$(curl -fsS --connect-timeout 2 "http://127.0.0.1:${PORT_VAL}/api/health" 2>/dev/null || true)"
    if [ -n "$HRES" ]; then
      echo -e "  Health Check:   ${GRN}ONLINE${RST} (${HRES})"
    else
      echo -e "  Health Check:   ${RED}OFFLINE${RST}"
    fi
  fi
  echo ""
  echo "  System Resources:"
  free -h 2>/dev/null | sed 's/^/    /' || true
  df -h / 2>/dev/null | tail -n 1 | sed 's/^/    Disk: /' || true
  if [ "$INST" = "YES" ]; then
    echo -e "\n  ${CYN}── Recent Logs ────────────────────────────────────────────────${RST}"
    journalctl -u "${SERVICE_NAME}.service" -n 10 --no-pager 2>/dev/null | sed 's/^/  /' || true
  fi
  echo ""
}

cmd_logs() {
  command -v journalctl >/dev/null 2>&1 || { err "journalctl unavailable."; exit 1; }
  info "Following live logs for ${SERVICE_NAME}.service (Ctrl+C to exit)..."
  exec journalctl -u "${SERVICE_NAME}.service" -n 80 -f
}

cmd_env() {
  require_root env
  banner
  prompt_env_values
  run_anim "Saving updated .env..." write_env_file
  if [ -f "$SERVICE_FILE" ]; then
    ask_tty -rp "  Restart dashboard now to apply .env? [Y/n]: " DO_RST
    if [[ -z "$DO_RST" || "${DO_RST,,}" == "y" || "${DO_RST,,}" == "yes" ]]; then
      cmd_restart
    fi
  fi
}

cmd_ssl() {
  require_root ssl
  banner
  setup_nginx_and_ssl
}

# ==============================================================================
# 6. 4-OPTION MODULAR UNINSTALLER (DASH / DATABASE / NODE / ALL)
# ==============================================================================
_remove_dash_only() {
  systemctl stop "${SERVICE_NAME}.service" 2>/dev/null || true
  systemctl disable "${SERVICE_NAME}.service" 2>/dev/null || true
  rm -f "$SERVICE_FILE" "$SHORTCUT_BIN" "$STATE_FILE"
  systemctl daemon-reload 2>/dev/null || true
  if command -v pm2 >/dev/null 2>&1; then
    pm2 delete vizion-dash 2>/dev/null || true
    pm2 save 2>/dev/null || true
  fi
  pkill -f "${APP_DIR}/app.js" 2>/dev/null || true
  if [ -f "$NGINX_SITE" ] || [ -L "$NGINX_LINK" ]; then
    rm -f "$NGINX_LINK" "$NGINX_SITE"
    if command -v nginx >/dev/null 2>&1 && nginx -t >/dev/null 2>&1; then
      systemctl reload nginx 2>/dev/null || true
    fi
  fi
  if [ -n "$APP_DIR" ] && [ "$APP_DIR" != "/" ] && [ "$APP_DIR" != "/root" ] && [ "$APP_DIR" != "/home" ]; then
    cd /
    rm -rf "$APP_DIR"
  else
    rm -rf "${APP_DIR}/data" "${APP_DIR}/extensions" "${APP_DIR}/node_modules" "${APP_DIR}/routes" "${APP_DIR}/lib" "${APP_DIR}/views" "${APP_DIR}/public" "${APP_DIR}/middleware" "${APP_DIR}/scripts" "${APP_DIR}/.env" "${APP_DIR}/app.js" "${APP_DIR}/package.json" "${APP_DIR}/package-lock.json" "${APP_DIR}/.vizion-manager.sh"
  fi
}

_remove_database_only() {
  local MYSQL_CLI=""
  MYSQL_CLI="$(command -v mariadb || command -v mysql || true)"
  if [ -n "$MYSQL_CLI" ]; then
    if command -v node >/dev/null 2>&1; then
      local SQL_DROP=""
      SQL_DROP="$(node -e "
        const fs = require('fs');
        const out = [];
        const addDb = (d) => {
          if (!d) return;
          const dn = String(d.name || '').replace(/[^a-zA-Z0-9_]/g, '');
          const du = String(d.username || '').replace(/[^a-zA-Z0-9_]/g, '');
          if (dn) out.push('DROP DATABASE IF EXISTS \`' + dn + '\`;');
          if (du) {
            out.push(\"DROP USER IF EXISTS '\" + du + \"'@'%';\");
            out.push(\"DROP USER IF EXISTS '\" + du + \"'@'localhost';\");
            out.push(\"DROP USER IF EXISTS '\" + du + \"'@'127.0.0.1';\");
          }
        };
        try {
          if (fs.existsSync(process.argv[1])) {
            const j = JSON.parse(fs.readFileSync(process.argv[1], 'utf8')) || {};
            (j.ownDatabases || []).forEach(addDb);
          }
        } catch (_) {}
        try {
          const nMeta = '/var/lib/vizion-node/servers.json';
          if (fs.existsSync(nMeta)) {
            const m = JSON.parse(fs.readFileSync(nMeta, 'utf8')) || {};
            Object.values(m).forEach(s => (s && Array.isArray(s.databases)) && s.databases.forEach(addDb));
          }
        } catch (_) {}
        console.log(out.join(' '));
      " "${APP_DIR}/data/database.json" 2>/dev/null || true)"
      if [ -n "$SQL_DROP" ]; then
        "$MYSQL_CLI" -u root -e "${SQL_DROP} FLUSH PRIVILEGES;" >/dev/null 2>&1 || true
      fi
    fi
    "$MYSQL_CLI" -u root -e "
      DROP USER IF EXISTS 'vizion_admin'@'localhost';
      DROP USER IF EXISTS 'vizion_admin'@'127.0.0.1';
      DROP USER IF EXISTS 'vizion_admin'@'%';
      FLUSH PRIVILEGES;
    " >/dev/null 2>&1 || true
    rm -f /etc/mysql/mariadb.conf.d/99-vizion-node.cnf
    systemctl reload mariadb 2>/dev/null || systemctl reload mysql 2>/dev/null || true
  fi
  # Clear Panel JSON database file if present
  rm -f "${APP_DIR}/data/database.json" "${APP_DIR}/data/sessions.json" 2>/dev/null || true
}

_remove_node_only() {
  for svc in vizion-node.service vizion-sftp.service; do
    systemctl stop "$svc" 2>/dev/null || true
    systemctl disable "$svc" 2>/dev/null || true
    rm -f "/etc/systemd/system/${svc}"
  done
  systemctl daemon-reload 2>/dev/null || true
  if command -v pm2 >/dev/null 2>&1; then
    pm2 delete vizion-node 2>/dev/null || true
    pm2 save 2>/dev/null || true
  fi
  pkill -f "/opt/vizion-node/agent.js" 2>/dev/null || true
  pkill -f "sshd.*/opt/vizion-node/sshd_config" 2>/dev/null || true

  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    local V_CONTAINERS=""
    V_CONTAINERS="$(docker ps -aq --filter "name=^vizion_" 2>/dev/null || true)"
    [ -n "$V_CONTAINERS" ] && docker rm -f $V_CONTAINERS >/dev/null 2>&1 || true
  fi

  local NODE_DATA="/var/lib/vizion-node"
  if [ -f "/opt/vizion-node/config.json" ] && command -v node >/dev/null 2>&1; then
    local ND=""
    ND="$(node -e "try{const c=require('/opt/vizion-node/config.json');if(c&&c.dataDir)console.log(c.dataDir);}catch(_){}" 2>/dev/null || true)"
    [ -n "$ND" ] && [ "$ND" != "/" ] && NODE_DATA="$ND"
  fi
  if [ -d "${NODE_DATA}/sftp" ]; then
    for mnt in "${NODE_DATA}/sftp"/*/files; do
      [ -e "$mnt" ] || continue
      umount -l "$mnt" 2>/dev/null || umount "$mnt" 2>/dev/null || true
    done
  fi
  if getent group vizion-sftp >/dev/null 2>&1; then
    local SFTP_USERS=""
    SFTP_USERS="$(getent group vizion-sftp | awk -F: '{print $4}' | tr ',' ' ')"
    for u in $SFTP_USERS; do [ -n "$u" ] && userdel "$u" 2>/dev/null || true; done
    groupdel vizion-sftp 2>/dev/null || true
  fi
  rm -rf /opt/vizion-node "$NODE_DATA" /var/log/vizion-node.log /var/log/vizion-cloudflared.log /usr/local/bin/vizion-node /run/vizion-sftp.pid
}

cmd_uninstall() {
  require_root uninstall
  local MODE=""
  local AUTO_YES="0"
  for a in "$@"; do
    case "$a" in
      --dash) MODE="dash" ;;
      --db)   MODE="db" ;;
      --node) MODE="node" ;;
      --all|--purge) MODE="all" ;;
      --yes|-y) AUTO_YES="1" ;;
    esac
  done

  banner
  if [ -z "$MODE" ]; then
    echo -e "  ${RED}${BLD}── Select Uninstall Option ────────────────────────────────────${RST}"
    echo "    1) Dash Remove      — Remove Dashboard service, Nginx & app files only"
    echo "    2) Database Remove  — Remove Panel & Node databases + vizion_admin DB user"
    echo "    3) Node Remove      — Remove Remote Node, SFTP, containers & /var/lib/vizion-node"
    echo "    4) All Remove       — COMPLETELY REMOVE EVERYTHING (Dash + DB + Node)"
    echo "    0) Cancel"
    echo "  ──────────────────────────────────────────────────────────────"
    ask_tty -rp "  Choose uninstall mode [0-4]: " U_SEL
    echo ""
    case "$U_SEL" in
      1) MODE="dash" ;;
      2) MODE="db" ;;
      3) MODE="node" ;;
      4) MODE="all" ;;
      *) info "Uninstall cancelled."; return 0 ;;
    esac
  fi

  if [ "$AUTO_YES" != "1" ]; then
    warn "Selected uninstall mode: ${MODE^^}. This action cannot be undone!"
    ask_tty -rp "  Type DELETE to confirm: " CONF
    if [ "$CONF" != "DELETE" ]; then
      info "Uninstall cancelled. Nothing was removed."
      return 0
    fi
  fi

  case "$MODE" in
    dash)
      draw_progress_bar 1 1 "Removing Dashboard"
      run_anim "Stopping service, Nginx & deleting Dashboard files..." _remove_dash_only
      ok "Dashboard completely removed!"
      ;;
    db)
      draw_progress_bar 1 1 "Removing Databases"
      run_anim "Dropping managed MariaDB/MySQL & Panel databases..." _remove_database_only
      ok "Managed databases completely removed!"
      ;;
    node)
      draw_progress_bar 1 1 "Removing Remote Node"
      run_anim "Stopping Node/SFTP, containers & deleting node files..." _remove_node_only
      ok "Remote Node completely removed!"
      ;;
    all)
      draw_progress_bar 1 3 "Removing Databases"
      run_anim "Dropping managed MariaDB/MySQL & Panel databases..." _remove_database_only
      draw_progress_bar 2 3 "Removing Remote Node"
      run_anim "Stopping Node/SFTP, containers & deleting node files..." _remove_node_only
      draw_progress_bar 3 3 "Removing Dashboard"
      run_anim "Stopping Dashboard service, Nginx & deleting all files..." _remove_dash_only
      rm -f "$INSTALL_LOG"
      echo ""
      echo -e "${GRN}${BLD}  ╔══════════════════════════════════════════════════════════════╗${RST}"
      echo -e "${GRN}${BLD}  ║   ALL COMPONENTS (DASH + DB + NODE) COMPLETELY REMOVED!      ║${RST}"
      echo -e "${GRN}${BLD}  ╚══════════════════════════════════════════════════════════════╝${RST}"
      exit 0
      ;;
  esac
}

# ==============================================================================
# 7. INTERACTIVE MENU & ENTRYPOINT
# ==============================================================================
show_menu() {
  while true; do
    [ -t 0 ] && [ -t 1 ] && clear 2>/dev/null || true
    banner
    local ST_STATE="NOT INSTALLED" ST_BOOT="disabled" ST_PORT
    ST_PORT="$(env_get PORT 3000)"
    if [ -f "$SERVICE_FILE" ]; then
      ST_STATE="$(systemctl is-active "${SERVICE_NAME}.service" 2>/dev/null || echo 'inactive')"
      ST_BOOT="$(systemctl is-enabled "${SERVICE_NAME}.service" 2>/dev/null || echo 'disabled')"
    fi
    echo -e "  Status: ${BLD}${ST_STATE^^}${RST}  |  Boot Auto-Start: ${BLD}${ST_BOOT}${RST}  |  Port: ${BLD}${ST_PORT}${RST}"
    echo -e "  Folder: ${DIM}${APP_DIR}${RST}"
    echo "  ──────────────────────────────────────────────────────────────"
    echo "    1) Install / Update Dashboard (Download from Website + .env)"
    echo "    2) Start Dashboard"
    echo "    3) Stop Dashboard"
    echo "    4) Restart Dashboard"
    echo "    5) Status & Health Check"
    echo "    6) View Live Logs"
    echo "    7) Edit .env Configuration & Restart"
    echo "    8) Setup Nginx Reverse Proxy + Free SSL"
    echo "    9) Uninstall (Dash / Database / Node / All)"
    echo "    0) Exit"
    echo "  ──────────────────────────────────────────────────────────────"
    ask_tty -rp "  Select an option [0-9]: " CHOICE || { echo ""; info "Exiting menu."; exit 0; }
    echo ""
    case "$CHOICE" in
      1) cmd_install ;;
      2) cmd_start ;;
      3) cmd_stop ;;
      4) cmd_restart ;;
      5) cmd_status ;;
      6) cmd_logs ;;
      7) cmd_env ;;
      8) cmd_ssl ;;
      9) cmd_uninstall ;;
      0|q|Q|exit) exit 0 ;;
      *) warn "Invalid selection." ;;
    esac
    echo ""
    ask_tty -rp "  Press Enter to return to menu..." _pause || true
  done
}

ACTION="${1:-menu}"
shift || true

if [ "$ACTION" = "--help" ] || [ "$ACTION" = "-h" ] || [ "$ACTION" = "help" ]; then
  banner
  echo "  Usage: sudo bash install.sh [command]"
  echo ""
  echo "  Commands:"
  echo "    (no args)    Interactive management menu"
  echo "    install      Download from website, fill .env, install Node 22 & systemd"
  echo "    start        Start Dashboard"
  echo "    stop         Stop Dashboard"
  echo "    restart      Restart Dashboard"
  echo "    status       Live status, RAM/Disk & /api/health"
  echo "    logs         Follow live logs"
  echo "    env          Reconfigure .env & restart"
  echo "    ssl          Nginx reverse proxy + Let's Encrypt SSL"
  echo "    uninstall    4-option uninstaller (--dash | --db | --node | --all)"
  echo ""
  exit 0
fi

check_vps_environment

case "$ACTION" in
  menu)      show_menu ;;
  install)   cmd_install "$@" ;;
  start)     cmd_start "$@" ;;
  stop)      cmd_stop "$@" ;;
  restart)   cmd_restart "$@" ;;
  status)    cmd_status "$@" ;;
  logs)      cmd_logs "$@" ;;
  env)       cmd_env "$@" ;;
  ssl)       cmd_ssl "$@" ;;
  uninstall) cmd_uninstall "$@" ;;
  *) err "Unknown command: ${ACTION}"; exit 1 ;;
esac
