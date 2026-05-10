#!/bin/bash
# ================================================================
#  Trace 24*7 — Service Manager
#  MIT License — Copyright (c) 2024 Sahil Shaikh
#
#  Usage:
#    sudo bash trace247.sh status
#    sudo bash trace247.sh start
#    sudo bash trace247.sh stop
#    sudo bash trace247.sh restart
#    sudo bash trace247.sh logs
#    sudo bash trace247.sh update
# ================================================================

B='\033[1;34m'; G='\033[0;32m'; R='\033[0;31m'; Y='\033[1;33m'
W='\033[1m'; N='\033[0m'; DIM='\033[2m'; C='\033[0;36m'

SVC="trace247"
LOG="/var/log/trace247/trace247.log"
INSTALL_DIR="/opt/trace247"

header() {
  echo ""
  echo -e "${B}Trace 24×7${N} — Service Manager"
  echo ""
}

cmd="${1:-status}"

case "$cmd" in
  status)
    header
    IS_ACTIVE=$(systemctl is-active "$SVC" 2>/dev/null || echo "inactive")
    IS_ENABLED=$(systemctl is-enabled "$SVC" 2>/dev/null || echo "disabled")

    if [ "$IS_ACTIVE" = "active" ]; then
      echo -e "  ${G}●${N}  Service: ${G}${W}Running${N}"
    else
      echo -e "  ${R}●${N}  Service: ${R}${W}${IS_ACTIVE^}${N}"
    fi
    echo -e "  ${DIM}   Auto-start on boot: ${IS_ENABLED}${N}"

    # Port
    PORT=$(grep "^PORT=" "$INSTALL_DIR/.env" 2>/dev/null | cut -d= -f2 || echo "4000")
    LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || echo "")
    echo -e "  ${DIM}   Dashboard URL: http://${LAN_IP}:${PORT}${N}"

    echo ""
    echo -e "  ${DIM}Recent log (last 10 lines):${N}"
    echo -e "  ${DIM}──────────────────────────${N}"
    tail -10 "$LOG" 2>/dev/null | sed 's/^/  /' || journalctl -u "$SVC" -n 10 --no-pager 2>/dev/null | sed 's/^/  /'
    echo ""
    ;;

  start)
    header
    echo -ne "  →  Starting Trace 24×7… "
    systemctl start "$SVC" && echo -e "${G}done${N}" || echo -e "${R}failed${N}"
    sleep 1
    systemctl is-active --quiet "$SVC" && echo -e "  ${G}✔  Running${N}" || echo -e "  ${R}✖  Failed — check logs: sudo bash trace247.sh logs${N}"
    echo ""
    ;;

  stop)
    header
    echo -ne "  →  Stopping Trace 24×7… "
    systemctl stop "$SVC" && echo -e "${G}done${N}" || echo -e "${R}failed${N}"
    echo ""
    ;;

  restart)
    header
    echo -ne "  →  Restarting Trace 24×7… "
    systemctl restart "$SVC" && echo -e "${G}done${N}" || echo -e "${R}failed${N}"
    sleep 1
    systemctl is-active --quiet "$SVC" && echo -e "  ${G}✔  Running${N}" || echo -e "  ${R}✖  Failed — check logs: sudo bash trace247.sh logs${N}"
    echo ""
    ;;

  logs)
    header
    echo -e "  ${DIM}Showing live logs (Ctrl+C to exit)…${N}"
    echo ""
    tail -f "$LOG" 2>/dev/null || journalctl -u "$SVC" -f --no-pager
    ;;

  update)
    header
    if [ "$EUID" -ne 0 ]; then echo -e "  ${R}Run as root: sudo bash trace247.sh update${N}"; exit 1; fi
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    echo -ne "  →  Copying updated files… "
    cp -r "${SCRIPT_DIR}/server/"* "${INSTALL_DIR}/"
    chown -R trace247:trace247 "${INSTALL_DIR}"
    echo -e "${G}done${N}"
    echo -ne "  →  Installing dependencies… "
    cd "${INSTALL_DIR}" && npm install --omit=dev --silent 2>/dev/null
    echo -e "${G}done${N}"
    echo -ne "  →  Restarting service… "
    systemctl restart "$SVC" && echo -e "${G}done${N}" || echo -e "${R}failed${N}"
    sleep 1
    systemctl is-active --quiet "$SVC" && echo -e "  ${G}✔  Updated and running${N}" || echo -e "  ${R}✖  Failed — check: sudo bash trace247.sh logs${N}"
    echo ""
    ;;

  *)
    header
    echo -e "  ${W}Usage:${N} sudo bash trace247.sh <command>"
    echo ""
    echo -e "  ${C}status${N}   — Show service status and last logs"
    echo -e "  ${C}start${N}    — Start the service"
    echo -e "  ${C}stop${N}     — Stop the service"
    echo -e "  ${C}restart${N}  — Restart the service"
    echo -e "  ${C}logs${N}     — Stream live logs"
    echo -e "  ${C}update${N}   — Copy new files and restart"
    echo ""
    ;;
esac
