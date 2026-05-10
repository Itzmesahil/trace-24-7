#!/bin/bash
# ================================================================
#  Trace 24*7 — Uninstaller
#  MIT License — Copyright (c) 2024 Sahil Shaikh
# ================================================================
set -euo pipefail

R='\033[0;31m'; G='\033[0;32m'; Y='\033[1;33m'
B='\033[1;34m'; W='\033[1m'; N='\033[0m'; DIM='\033[2m'

echo ""
echo -e "${B}Trace 24×7 — Uninstaller${N}"
echo ""

if [ "$EUID" -ne 0 ]; then
  echo -e "${R}Run as root: sudo bash uninstall.sh${N}"; exit 1
fi

echo -e "  ${Y}⚠  This will:${N}"
echo -e "  ${DIM}   • Stop and remove the trace247 service${N}"
echo -e "  ${DIM}   • Delete /opt/trace247 (application files)${N}"
echo -e "  ${DIM}   • Delete /var/log/trace247 (logs)${N}"
echo -e "  ${DIM}   • Remove the trace247 system user${N}"
echo -e "  ${DIM}   • The MySQL database is NOT deleted (run manually if needed)${N}"
echo ""
echo -ne "  ${Y}?${N}  Are you sure? Type 'yes' to confirm: "
read -r CONFIRM
if [ "$CONFIRM" != "yes" ]; then
  echo "  Aborted."; exit 0
fi

echo ""

_ok()   { echo -e "  ${G}✔${N}  $1"; }
_step() { echo -ne "  →  $1… "; }
_done() { echo -e "${G}done${N}"; }

_step "Stopping service"
systemctl stop  trace247 2>/dev/null || true
_done

_step "Disabling service"
systemctl disable trace247 2>/dev/null || true
_done

_step "Removing service file"
rm -f /etc/systemd/system/trace247.service
systemctl daemon-reload
_done

_step "Removing application files"
rm -rf /opt/trace247
_done

_step "Removing logs"
rm -rf /var/log/trace247
_done

_step "Removing system user"
userdel trace247 2>/dev/null || true
_done

echo ""
echo -e "  ${G}✔  Trace 24×7 has been uninstalled.${N}"
echo ""
echo -e "  ${DIM}MySQL database was kept. To remove manually:${N}"
echo -e "  ${DIM}  mysql -u root -p -e \"DROP DATABASE trace247;\"${N}"
echo -e "  ${DIM}  mysql -u root -p -e \"DROP USER 'trace247'@'localhost';\"${N}"
echo ""
