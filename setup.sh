#!/bin/bash
# ================================================================
#  Trace 24*7 — Interactive Setup Installer
#  MIT License — Copyright (c) 2024 Sahil Shaikh
#  itzmesahilshaikh@gmail.com
#
#  Usage:
#    sudo bash setup.sh
#
#  What this does (step by step):
#    1. Checks system requirements
#    2. Installs Node.js 20 LTS (if not present)
#    3. Installs / starts MySQL (if not present)
#    4. Creates MySQL database + user
#    5. Asks you config questions (port, password, etc.)
#    6. Writes /opt/trace247/.env
#    7. Installs npm dependencies
#    8. Registers trace247 as a systemd service
#    9. Starts the service
#   10. Shows you the dashboard URL
# ================================================================
set -euo pipefail

# ── Colors ────────────────────────────────────────────────────
R='\033[0;31m'; G='\033[0;32m'; Y='\033[1;33m'
C='\033[0;36m'; B='\033[1;34m'; W='\033[1m'; N='\033[0m'
DIM='\033[2m'

INSTALL_DIR="/opt/trace247"
SERVICE_NAME="trace247"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
LOG_DIR="/var/log/trace247"
RUN_USER="trace247"

# ── Banner ────────────────────────────────────────────────────
clear
echo ""
echo -e "${B}╔══════════════════════════════════════════════════════╗${N}"
echo -e "${B}║${N}                                                      ${B}║${N}"
echo -e "${B}║${N}   ${W}Trace 24×7${N} — Monitoring Platform                    ${B}║${N}"
echo -e "${B}║${N}   ${DIM}Setup Wizard v2.0${N}                                   ${B}║${N}"
echo -e "${B}║${N}                                                      ${B}║${N}"
echo -e "${B}║${N}   ${DIM}MIT License © 2024 Sahil Shaikh${N}                     ${B}║${N}"
echo -e "${B}║${N}   ${DIM}itzmesahilshaikh@gmail.com${N}                          ${B}║${N}"
echo -e "${B}║${N}                                                      ${B}║${N}"
echo -e "${B}╚══════════════════════════════════════════════════════╝${N}"
echo ""

# ── Helpers ───────────────────────────────────────────────────
step()    { echo -e "\n${B}[$(date +%H:%M:%S)]${N} ${W}$1${N}"; }
ok()      { echo -e "  ${G}✔${N}  $1"; }
info()    { echo -e "  ${C}→${N}  $1"; }
warn()    { echo -e "  ${Y}⚠${N}  $1"; }
err()     { echo -e "  ${R}✖${N}  $1"; exit 1; }
divider() { echo -e "  ${DIM}──────────────────────────────────────────────${N}"; }

ask() {
  # ask "Question" "default"
  local prompt="$1" default="${2:-}"
  if [ -n "$default" ]; then
    echo -ne "  ${C}?${N}  ${prompt} ${DIM}[${default}]${N}: "
  else
    echo -ne "  ${C}?${N}  ${prompt}: "
  fi
  read -r REPLY
  echo "${REPLY:-$default}"
}

ask_secret() {
  echo -ne "  ${C}?${N}  $1: "
  read -rs REPLY
  echo ""
  echo "$REPLY"
}

confirm() {
  echo -ne "  ${C}?${N}  $1 ${DIM}[Y/n]${N}: "
  read -r REPLY
  [[ "${REPLY:-Y}" =~ ^[Yy]$ ]]
}

progress() {
  echo -ne "  ${C}›${N}  $1… "
}

done_msg() {
  echo -e "${G}done${N}"
}

# ── Root check ────────────────────────────────────────────────
if [ "$EUID" -ne 0 ]; then
  err "Please run as root:  sudo bash setup.sh"
fi

# ── OS detection ──────────────────────────────────────────────
OS=""
if [ -f /etc/os-release ]; then
  . /etc/os-release
  OS="${ID}"
fi

case "$OS" in
  ubuntu|debian) PKG_MGR="apt-get"; PKG_INSTALL="apt-get install -y -qq" ;;
  centos|rhel|fedora|rocky|almalinux) PKG_MGR="yum"; PKG_INSTALL="yum install -y -q" ;;
  *) warn "Unrecognised OS '${OS}'. Attempting apt-get." ; PKG_MGR="apt-get"; PKG_INSTALL="apt-get install -y -qq" ;;
esac

ok "Running on: $(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2 || uname -s)"
ok "Architecture: $(uname -m)"

divider

# ================================================================
#  STEP 1 — Gather configuration
# ================================================================
step "Step 1 of 5 — Configuration"
echo ""
echo -e "  ${DIM}Answer the questions below. Press Enter to accept defaults.${N}"
echo ""

DASHBOARD_PORT=$(ask "Dashboard port" "4000")
SELF_MONITOR_ANS=$(ask "Monitor this server itself? (yes/no)" "yes")
SELF_MONITOR="true"; [[ "$SELF_MONITOR_ANS" =~ ^[Nn] ]] && SELF_MONITOR="false"
KEEP_DAYS=$(ask "Keep metric history (days)" "60")

echo ""
echo -e "  ${W}MySQL / Database${N}"
MYSQL_HOST=$(ask "MySQL host" "127.0.0.1")
MYSQL_PORT=$(ask "MySQL port" "3306")
MYSQL_DB=$(ask "MySQL database name" "trace247")
MYSQL_USER=$(ask "MySQL username" "trace247")

echo -ne "  ${C}?${N}  MySQL password for user '${MYSQL_USER}': "
read -rs MYSQL_PASS; echo ""
if [ -z "$MYSQL_PASS" ]; then
  MYSQL_PASS=$(tr -dc 'A-Za-z0-9!#%&' </dev/urandom | head -c 20)
  warn "No password entered — generated: ${MYSQL_PASS}"
fi

echo ""
echo -e "  ${W}Dashboard Access${N}"
DASH_PASS_ANS=$(ask "Set a dashboard password? (yes/no)" "no")
DASH_PASS=""
if [[ "$DASH_PASS_ANS" =~ ^[Yy] ]]; then
  echo -ne "  ${C}?${N}  Dashboard password: "
  read -rs DASH_PASS; echo ""
fi

echo ""
echo -e "  ${DIM}Configuration summary:${N}"
echo -e "  ${DIM}  Dashboard port : ${DASHBOARD_PORT}${N}"
echo -e "  ${DIM}  MySQL host     : ${MYSQL_HOST}:${MYSQL_PORT}${N}"
echo -e "  ${DIM}  MySQL database : ${MYSQL_DB}${N}"
echo -e "  ${DIM}  MySQL user     : ${MYSQL_USER}${N}"
echo -e "  ${DIM}  Self-monitor   : ${SELF_MONITOR}${N}"
echo -e "  ${DIM}  Metric history : ${KEEP_DAYS} days${N}"
echo -e "  ${DIM}  Dashboard auth : $([ -n "$DASH_PASS" ] && echo 'password protected' || echo 'open (no password)')${N}"
echo ""

if ! confirm "Looks good? Continue installation?"; then
  echo ""; info "Aborted. Re-run setup.sh to try again."; exit 0
fi

# ================================================================
#  STEP 2 — Install Node.js
# ================================================================
step "Step 2 of 5 — Node.js"

if command -v node &>/dev/null; then
  NODE_VER=$(node -v)
  ok "Node.js already installed: ${NODE_VER}"
  # Check version is >= 18
  NODE_MAJOR=$(node -e "process.stdout.write(process.version.split('.')[0].replace('v',''))")
  if [ "$NODE_MAJOR" -lt 18 ]; then
    warn "Node.js ${NODE_VER} is too old (need 18+). Upgrading..."
    _install_node=true
  else
    _install_node=false
  fi
else
  info "Node.js not found — installing v20 LTS"
  _install_node=true
fi

if [ "$_install_node" = true ]; then
  progress "Downloading NodeSource setup script"
  curl -fsSL https://deb.nodesource.com/setup_20.x -o /tmp/nodesource_setup.sh 2>/dev/null \
    || curl -fsSL https://rpm.nodesource.com/setup_20.x -o /tmp/nodesource_setup.sh 2>/dev/null \
    || err "Could not download Node.js setup script. Check internet connectivity."
  done_msg

  progress "Running NodeSource installer"
  bash /tmp/nodesource_setup.sh &>/dev/null
  done_msg

  progress "Installing Node.js 20"
  $PKG_INSTALL nodejs &>/dev/null
  done_msg

  ok "Node.js installed: $(node -v)"
fi

# ================================================================
#  STEP 3 — Install & configure MySQL
# ================================================================
step "Step 3 of 5 — MySQL"

MYSQL_CMD=""
if command -v mysql &>/dev/null; then
  ok "MySQL client found: $(mysql --version | head -1)"
  MYSQL_CMD="mysql"
fi

# Check if MySQL server is running
if ! systemctl is-active --quiet mysql 2>/dev/null && \
   ! systemctl is-active --quiet mysqld 2>/dev/null && \
   ! systemctl is-active --quiet mariadb 2>/dev/null; then
  info "MySQL/MariaDB is not running — installing..."

  if [ "$PKG_MGR" = "apt-get" ]; then
    progress "Updating package index"
    apt-get update -qq &>/dev/null
    done_msg
    progress "Installing mysql-server"
    DEBIAN_FRONTEND=noninteractive $PKG_INSTALL mysql-server &>/dev/null
    done_msg
    progress "Starting MySQL service"
    systemctl enable mysql &>/dev/null
    systemctl start  mysql
    done_msg
  else
    progress "Installing mariadb-server"
    $PKG_INSTALL mariadb-server &>/dev/null
    done_msg
    progress "Starting MariaDB service"
    systemctl enable mariadb &>/dev/null
    systemctl start  mariadb
    done_msg
  fi

  ok "MySQL/MariaDB installed and running"
  MYSQL_CMD="mysql"
fi

# Determine how to connect to MySQL as root
_mysql_root() {
  # Try socket auth (Ubuntu default), then root with no password
  if mysql -u root --socket=/var/run/mysqld/mysqld.sock -e "SELECT 1" &>/dev/null 2>&1; then
    mysql -u root --socket=/var/run/mysqld/mysqld.sock "$@"
  elif mysql -u root -e "SELECT 1" &>/dev/null 2>&1; then
    mysql -u root "$@"
  else
    warn "Could not auto-connect to MySQL as root."
    echo -ne "  ${C}?${N}  MySQL root password (leave blank if none): "
    read -rs _ROOT_PASS; echo ""
    mysql -u root -p"${_ROOT_PASS}" "$@"
  fi
}

progress "Creating database '${MYSQL_DB}'"
_mysql_root -e "CREATE DATABASE IF NOT EXISTS \`${MYSQL_DB}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;" 2>/dev/null
done_msg

progress "Creating user '${MYSQL_USER}'"
_mysql_root -e "CREATE USER IF NOT EXISTS '${MYSQL_USER}'@'${MYSQL_HOST}' IDENTIFIED BY '${MYSQL_PASS}';" 2>/dev/null || true
_mysql_root -e "ALTER USER '${MYSQL_USER}'@'${MYSQL_HOST}' IDENTIFIED BY '${MYSQL_PASS}';" 2>/dev/null || true
_mysql_root -e "GRANT ALL PRIVILEGES ON \`${MYSQL_DB}\`.* TO '${MYSQL_USER}'@'${MYSQL_HOST}';" 2>/dev/null
_mysql_root -e "FLUSH PRIVILEGES;" 2>/dev/null
done_msg

# Verify connection works
progress "Verifying database connection"
if mysql -u "${MYSQL_USER}" -p"${MYSQL_PASS}" -h "${MYSQL_HOST}" -P "${MYSQL_PORT}" "${MYSQL_DB}" -e "SELECT 1;" &>/dev/null 2>&1; then
  done_msg
  ok "Database connection verified"
else
  echo ""
  err "Could not connect to MySQL as '${MYSQL_USER}'. Check MySQL is running and credentials are correct."
fi

# ================================================================
#  STEP 4 — Install application
# ================================================================
step "Step 4 of 5 — Installing Trace 24*7"

# Create system user (no login shell)
if ! id "$RUN_USER" &>/dev/null; then
  progress "Creating system user '${RUN_USER}'"
  useradd --system --no-create-home --shell /usr/sbin/nologin "$RUN_USER" &>/dev/null
  done_msg
fi

# Copy application files
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

progress "Copying files to ${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}"
# Copy server directory
cp -r "${SCRIPT_DIR}/server/"* "${INSTALL_DIR}/"
# Copy agent installer
mkdir -p "${INSTALL_DIR}/agent"
cp "${SCRIPT_DIR}/agent/agent_installer.sh" "${INSTALL_DIR}/agent/"
chmod +x "${INSTALL_DIR}/agent/agent_installer.sh"
done_msg

# Write .env file
progress "Writing configuration file"
cat > "${INSTALL_DIR}/.env" << ENVEOF
# Trace 24*7 — Configuration
# Generated by setup.sh on $(date)

PORT=${DASHBOARD_PORT}

MYSQL_HOST=${MYSQL_HOST}
MYSQL_PORT=${MYSQL_PORT}
MYSQL_USER=${MYSQL_USER}
MYSQL_PASSWORD=${MYSQL_PASS}
MYSQL_DATABASE=${MYSQL_DB}

SELF_MONITOR=${SELF_MONITOR}
SELF_NAME=Master (self)

KEEP_DAYS=${KEEP_DAYS}
ENVEOF

if [ -n "$DASH_PASS" ]; then
  echo "TRACE_PASSWORD=${DASH_PASS}" >> "${INSTALL_DIR}/.env"
fi

chmod 600 "${INSTALL_DIR}/.env"
done_msg

# Install npm dependencies
progress "Installing npm dependencies"
cd "${INSTALL_DIR}"
npm install --omit=dev --silent 2>/dev/null
done_msg

# Set ownership
chown -R "${RUN_USER}:${RUN_USER}" "${INSTALL_DIR}"

# Create log directory
mkdir -p "${LOG_DIR}"
chown "${RUN_USER}:${RUN_USER}" "${LOG_DIR}"

ok "Application installed at ${INSTALL_DIR}"

# ================================================================
#  STEP 5 — Register & start systemd service
# ================================================================
step "Step 5 of 5 — System Service"

progress "Writing systemd service"
cat > "${SERVICE_FILE}" << SVCEOF
[Unit]
Description=Trace 24*7 Monitoring Dashboard
Documentation=https://github.com/itzmesahilshaikh/trace247
After=network-online.target mysql.service mysqld.service mariadb.service
Wants=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
Type=simple
User=${RUN_USER}
Group=${RUN_USER}
WorkingDirectory=${INSTALL_DIR}
ExecStart=$(command -v node) ${INSTALL_DIR}/server.js
Restart=on-failure
RestartSec=5s

# Security hardening
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ReadWritePaths=${INSTALL_DIR} ${LOG_DIR}

# Environment
EnvironmentFile=${INSTALL_DIR}/.env

# Logging
StandardOutput=append:${LOG_DIR}/trace247.log
StandardError=append:${LOG_DIR}/trace247.log

[Install]
WantedBy=multi-user.target
SVCEOF
done_msg

progress "Enabling service (auto-start on boot)"
systemctl daemon-reload
systemctl enable "${SERVICE_NAME}" &>/dev/null
done_msg

progress "Starting service"
systemctl restart "${SERVICE_NAME}"
done_msg

# Wait up to 10s for it to be up
sleep 2
_started=false
for i in $(seq 1 10); do
  if systemctl is-active --quiet "${SERVICE_NAME}"; then
    _started=true; break
  fi
  sleep 1
done

if [ "$_started" = false ]; then
  echo ""
  warn "Service didn't start cleanly. Showing last 20 log lines:"
  divider
  tail -20 "${LOG_DIR}/trace247.log" 2>/dev/null || journalctl -u "${SERVICE_NAME}" -n 20 --no-pager
  divider
  warn "Fix the issue above, then run:  sudo systemctl start ${SERVICE_NAME}"
  exit 1
fi

ok "Service started and enabled"

# ================================================================
#  Done!
# ================================================================
echo ""
echo -e "${B}╔══════════════════════════════════════════════════════╗${N}"
echo -e "${B}║${N}                                                      ${B}║${N}"
echo -e "${B}║${N}   ${G}${W}✔  Trace 24×7 is installed and running!${N}           ${B}║${N}"
echo -e "${B}║${N}                                                      ${B}║${N}"

# Detect LAN IP
LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "YOUR_SERVER_IP")

echo -e "${B}║${N}   ${W}Dashboard URL:${N}                                       ${B}║${N}"
echo -e "${B}║${N}   ${C}http://${LAN_IP}:${DASHBOARD_PORT}${N}                            ${B}║${N}"
echo -e "${B}║${N}                                                      ${B}║${N}"
if [ -n "$DASH_PASS" ]; then
echo -e "${B}║${N}   ${W}Dashboard password:${N} (the one you set)                ${B}║${N}"
fi
echo -e "${B}║${N}                                                      ${B}║${N}"
echo -e "${B}╚══════════════════════════════════════════════════════╝${N}"
echo ""
echo -e "  ${W}Useful commands:${N}"
echo -e "  ${DIM}  Status  :${N}  sudo systemctl status ${SERVICE_NAME}"
echo -e "  ${DIM}  Logs    :${N}  sudo tail -f ${LOG_DIR}/trace247.log"
echo -e "  ${DIM}  Stop    :${N}  sudo systemctl stop ${SERVICE_NAME}"
echo -e "  ${DIM}  Start   :${N}  sudo systemctl start ${SERVICE_NAME}"
echo -e "  ${DIM}  Restart :${N}  sudo systemctl restart ${SERVICE_NAME}"
echo -e "  ${DIM}  Uninstall:${N} sudo bash ${SCRIPT_DIR}/uninstall.sh"
echo ""
echo -e "  ${DIM}Config file: ${INSTALL_DIR}/.env${N}"
echo -e "  ${DIM}Log file   : ${LOG_DIR}/trace247.log${N}"
echo ""
echo -e "  ${DIM}To add monitoring agents, open the dashboard → + Add Device${N}"
echo ""
