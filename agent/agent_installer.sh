#!/bin/bash
# ================================================================
#  Trace 24*7 — Agent Installer
#  Zero-config: receives token from dashboard, no manual setup.
#
#  Usage (via dashboard install wizard):
#    curl -fsSL http://master:4000/install.sh | sudo bash
#
#  Manual:
#    sudo bash agent_installer.sh \
#      --server http://master:4000 \
#      --token <device_token> \
#      --name "My Server" \
#      --interval 60
# ================================================================
set -euo pipefail

TRACE_DIR="/opt/trace247-agent"
SERVICE_NAME="trace247-agent"
AGENT_SCRIPT="$TRACE_DIR/agent.sh"
CONFIG_FILE="$TRACE_DIR/config"
BUFFER_FILE="/tmp/trace247-buffer.json"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

banner() {
  echo -e "${CYAN}"
  echo "  ███╗   ██╗███████╗██╗  ██╗██╗   ██╗███████╗  v2"
  echo "  ████╗  ██║██╔════╝╚██╗██╔╝██║   ██║██╔════╝"
  echo "  ██╔██╗ ██║█████╗   ╚███╔╝ ██║   ██║███████╗"
  echo "  ██║╚██╗██║██╔══╝   ██╔██╗ ██║   ██║╚════██║"
  echo "  ██║ ╚████║███████╗██╔╝ ██╗╚██████╔╝███████║"
  echo "  ╚═╝  ╚═══╝╚══════╝╚═╝  ╚═╝ ╚═════╝ ╚══════╝"
  echo -e "${NC}  ${BOLD}Agent Installer v2.0 — Token-Based Zero-Config${NC}"
  echo "  ──────────────────────────────────────────────"
  echo ""
}

log()  { echo -e "  ${GREEN}✓${NC}  $1"; }
warn() { echo -e "  ${YELLOW}⚠${NC}  $1"; }
err()  { echo -e "  ${RED}✗${NC}  $1"; exit 1; }
info() { echo -e "  ${CYAN}→${NC}  $1"; }

# ── Defaults (placeholders filled by server /install.sh) ─────
SERVER_URL="__SERVER_URL__"
TOKEN="__TOKEN__"
DEVICE_NAME="__DEVICE_NAME__"
INTERVAL="__INTERVAL__"

# ── Parse CLI overrides ───────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case $1 in
    --server)   SERVER_URL="$2";   shift 2 ;;
    --token)    TOKEN="$2";        shift 2 ;;
    --name)     DEVICE_NAME="$2";  shift 2 ;;
    --interval) INTERVAL="$2";     shift 2 ;;
    --uninstall) UNINSTALL=true;   shift ;;
    *) shift ;;
  esac
done

# ── Uninstall ─────────────────────────────────────────────────
if [ "${UNINSTALL:-false}" = "true" ]; then
  banner
  info "Uninstalling Trace 24*7 agent..."
  systemctl stop  "${SERVICE_NAME}.timer"   2>/dev/null || true
  systemctl disable "${SERVICE_NAME}.timer" 2>/dev/null || true
  systemctl stop  "${SERVICE_NAME}.service" 2>/dev/null || true
  systemctl disable "${SERVICE_NAME}.service" 2>/dev/null || true
  rm -f "/etc/systemd/system/${SERVICE_NAME}.service"
  rm -f "/etc/systemd/system/${SERVICE_NAME}.timer"
  systemctl daemon-reload
  rm -rf "$TRACE_DIR"
  log "Agent uninstalled."
  exit 0
fi

banner

# ── Root check ────────────────────────────────────────────────
[ "$EUID" -ne 0 ] && err "Run as root: sudo bash agent_installer.sh"

# ── Interactive prompts if args missing ───────────────────────
if [ -z "$SERVER_URL" ] || [ "$SERVER_URL" = "__SERVER_URL__" ]; then
  echo -ne "  ${CYAN}?${NC}  Dashboard URL (e.g. http://192.168.1.100:4000): "
  read -r SERVER_URL
fi
[ -z "$SERVER_URL" ] && err "Server URL is required."

if [ -z "$TOKEN" ] || [ "$TOKEN" = "__TOKEN__" ]; then
  echo -ne "  ${CYAN}?${NC}  Device token (from dashboard): "
  read -r TOKEN
fi
[ -z "$TOKEN" ] && err "Token is required."

if [ -z "$DEVICE_NAME" ] || [ "$DEVICE_NAME" = "__DEVICE_NAME__" ]; then
  DEVICE_NAME=$(hostname)
fi
if [ -z "$INTERVAL" ] || [ "$INTERVAL" = "__INTERVAL__" ]; then
  INTERVAL=60
fi

echo ""
info "Server  : $SERVER_URL"
info "Device  : $DEVICE_NAME"
info "Interval: ${INTERVAL}s"
echo ""

# ── Install dependencies ──────────────────────────────────────
info "Checking dependencies..."
PKGS=()
command -v curl   &>/dev/null || PKGS+=(curl)
command -v mpstat &>/dev/null || PKGS+=(sysstat)
command -v jq     &>/dev/null || PKGS+=(jq)
if [ ${#PKGS[@]} -gt 0 ]; then
  info "Installing: ${PKGS[*]}"
  if command -v apt-get &>/dev/null; then
    apt-get update -qq && apt-get install -y -qq "${PKGS[@]}"
  elif command -v yum &>/dev/null; then
    yum install -y -q "${PKGS[@]}"
  else
    warn "Auto-install unavailable. Install manually: ${PKGS[*]}"
  fi
fi
log "Dependencies OK"

# ── Create directories ────────────────────────────────────────
mkdir -p "$TRACE_DIR" "$TRACE_DIR/logs"

# ── Write config (mode 600 — token is sensitive) ─────────────
cat > "$CONFIG_FILE" <<EOF
SERVER_URL=$SERVER_URL
TOKEN=$TOKEN
DEVICE_NAME=$DEVICE_NAME
INTERVAL=$INTERVAL
TRACE_DIR=$TRACE_DIR
EOF
chmod 600 "$CONFIG_FILE"
log "Config written (mode 600)"

# ── Write agent.sh ────────────────────────────────────────────
cat > "$AGENT_SCRIPT" <<'AGENT_EOF'
#!/bin/bash
# Trace 24*7 Agent — metric collector + pusher
set -euo pipefail

CONFIG="/opt/trace247-agent/config"
source "$CONFIG"

BUFFER_FILE="/tmp/trace247-buffer.json"
MAX_BUFFER=500
BACKOFF_DELAYS=(5 10 30 60)
LOG="$TRACE_DIR/agent.log"

# ── Logging ──────────────────────────────────────────────────
logmsg() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG" 2>/dev/null || echo "[$(date +%H:%M:%S)] $*"; }

# ── Register with master on first run ────────────────────────
SYSINFO_FILE="$TRACE_DIR/.trace247_sysinfo"
if [ ! -f "$SYSINFO_FILE" ]; then
  OS=$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2 || uname -s)
  CPU_MODEL=$(grep "model name" /proc/cpuinfo 2>/dev/null | head -1 | cut -d':' -f2 | xargs || echo "Unknown")
  CPU_CORES=$(nproc 2>/dev/null || echo 1)
  MEM_TOTAL_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
  GPU_MODELS='[]'
  if command -v nvidia-smi &>/dev/null && nvidia-smi &>/dev/null; then
    GPU_MODELS=$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null \
      | awk 'BEGIN{printf "["}NR>1{printf ","}{ gsub(/"/,""); printf "\"%s\"", $0}END{printf "]"}')
  fi

  REGISTER_PAYLOAD=$(cat <<JSON
{
  "os": "$OS",
  "cpu_model": "$CPU_MODEL",
  "cpu_cores": $CPU_CORES,
  "mem_total_mb": $MEM_TOTAL_MB,
  "gpu_models": $GPU_MODELS
}
JSON
)

  HTTP=$(curl -s -o /dev/null -w "%{http_code}" \
    -X POST "$SERVER_URL/api/agent/register" \
    -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" \
    -d "$REGISTER_PAYLOAD" \
    --connect-timeout 10 --max-time 15 2>/dev/null || echo "000")

  if [ "$HTTP" = "200" ]; then
    touch "$SYSINFO_FILE"
    logmsg "✓ Registered with master"
  else
    logmsg "⚠ Registration failed (HTTP $HTTP) — will retry next run"
  fi
fi

# ── Sync config from master ───────────────────────────────────
REMOTE_INTERVAL=$(curl -s \
  -H "Authorization: Bearer $TOKEN" \
  "$SERVER_URL/api/agent/config" \
  --connect-timeout 5 --max-time 10 2>/dev/null \
  | grep -o '"push_interval":[0-9]*' | grep -o '[0-9]*' || echo "")
if [ -n "$REMOTE_INTERVAL" ] && [ "$REMOTE_INTERVAL" -ne "$INTERVAL" ]; then
  sed -i "s/^INTERVAL=.*/INTERVAL=$REMOTE_INTERVAL/" "$CONFIG"
  INTERVAL=$REMOTE_INTERVAL
  logmsg "→ Interval updated to ${INTERVAL}s from master"
fi

# ── Collect metrics ───────────────────────────────────────────
TS=$(date -Iseconds)
DATE=$(date +%Y-%m-%d)

# CPU
CPU=$(mpstat 1 1 2>/dev/null | awk '/Average:/{printf "%.2f", 100-$NF}' || echo "0")

# Memory
MEM_USED=$(awk '/MemAvailable/{avail=$2}/MemTotal/{total=$2}END{printf "%d",(total-avail)/1024}' /proc/meminfo 2>/dev/null || echo 0)
MEM_TOTAL=$(awk '/MemTotal/{printf "%d",$2/1024}' /proc/meminfo 2>/dev/null || echo 1)
MEM_PCT=$(awk "BEGIN{printf \"%.1f\", ($MEM_USED/$MEM_TOTAL)*100}")

# Uptime
UPTIME_S=$(awk '{printf "%d",$1}' /proc/uptime 2>/dev/null || echo 0)

# Network delta via /proc/net/dev
NET_STAT_FILE="$TRACE_DIR/.trace247_net_prev"
NET_NOW_FILE=$(mktemp)
awk 'NR>2 && $1 !~ /^lo/{rx+=$2; tx+=$10}END{print rx, tx}' /proc/net/dev 2>/dev/null > "$NET_NOW_FILE"

NET_RX_MB="0"; NET_TX_MB="0"
if [ -f "$NET_STAT_FILE" ]; then
  read -r PREV_RX PREV_TX < "$NET_STAT_FILE"
  read -r NOW_RX  NOW_TX  < "$NET_NOW_FILE"
  DELTA_RX=$(( NOW_RX - PREV_RX ))
  DELTA_TX=$(( NOW_TX - PREV_TX ))
  [ $DELTA_RX -lt 0 ] && DELTA_RX=0
  [ $DELTA_TX -lt 0 ] && DELTA_TX=0
  NET_RX_MB=$(awk "BEGIN{printf \"%.3f\", $DELTA_RX/1048576/$INTERVAL}")
  NET_TX_MB=$(awk "BEGIN{printf \"%.3f\", $DELTA_TX/1048576/$INTERVAL}")
fi
cp "$NET_NOW_FILE" "$NET_STAT_FILE"
rm -f "$NET_NOW_FILE"

# Disk
DISK_JSON="["
FIRST=1
while read -r AVAIL TOTAL MOUNT; do
  [ -z "$TOTAL" ] || [ "$TOTAL" = "0" ] && continue
  USED=$(( TOTAL - AVAIL ))
  USED_GB=$(awk "BEGIN{printf \"%.2f\", $USED/1024/1024/1024}")
  TOTAL_GB=$(awk "BEGIN{printf \"%.2f\", $TOTAL/1024/1024/1024}")
  PCT=$(awk "BEGIN{printf \"%.1f\", $USED/$TOTAL*100}")
  [ $FIRST -eq 0 ] && DISK_JSON="${DISK_JSON},"
  DISK_JSON="${DISK_JSON}{\"mount\":\"$MOUNT\",\"used_gb\":$USED_GB,\"total_gb\":$TOTAL_GB,\"pct\":$PCT}"
  FIRST=0
done < <(df -B1 --output=avail,size,target 2>/dev/null | tail -n +2 | awk '$3 !~ /^(\/sys|\/proc|\/dev\/|\/run\/user)/')
DISK_JSON="${DISK_JSON}]"

# GPU
GPU_JSON="[]"
if command -v nvidia-smi &>/dev/null && nvidia-smi &>/dev/null 2>&1; then
  GPU_JSON=$(nvidia-smi \
    --query-gpu=index,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw \
    --format=csv,noheader,nounits 2>/dev/null | \
  awk -F',' 'BEGIN{printf "["} NR>1{printf ","} {
    gsub(/[[:space:]]/,"",$1); gsub(/[[:space:]]/,"",$2); gsub(/[[:space:]]/,"",$3);
    gsub(/[[:space:]]/,"",$4); gsub(/[[:space:]]/,"",$5); gsub(/[[:space:]]/,"",$6);
    used=$3+0; total=$4+0;
    pct = (total>0) ? used/total*100 : 0;
    printf "{\"index\":%s,\"util_pct\":%s,\"mem_used_mb\":%s,\"mem_total_mb\":%s,\"mem_pct\":%.1f,\"temp_c\":%s,\"power_w\":%s}",
      $1,$2,$3,$4,pct,$5,($6==""?"null":$6)
  } END{printf "]"}')
fi

# ── Build JSON payload ────────────────────────────────────────
PAYLOAD=$(cat <<JSON
{
  "ts": "$TS",
  "cpu_pct": $CPU,
  "mem_used_mb": $MEM_USED,
  "mem_total_mb": $MEM_TOTAL,
  "mem_pct": $MEM_PCT,
  "net": { "rx_mb": $NET_RX_MB, "tx_mb": $NET_TX_MB },
  "disk": $DISK_JSON,
  "gpus": $GPU_JSON,
  "uptime_s": $UPTIME_S
}
JSON
)

# ── Push buffered payloads first ──────────────────────────────
PUSH_BUFFER=""
if [ -f "$BUFFER_FILE" ]; then
  BUFFERED=$(cat "$BUFFER_FILE" 2>/dev/null || echo "")
  if [ -n "$BUFFERED" ] && [ "$BUFFERED" != "[]" ]; then
    logmsg "→ Replaying $(echo "$BUFFERED" | grep -o '"ts"' | wc -l) buffered payloads"
    HTTP=$(curl -s -o /dev/null -w "%{http_code}" \
      -X POST "$SERVER_URL/api/metrics" \
      -H "Authorization: Bearer $TOKEN" \
      -H "Content-Type: application/json" \
      -d "$BUFFERED" \
      --connect-timeout 5 --max-time 15 2>/dev/null || echo "000")
    [ "$HTTP" = "200" ] && rm -f "$BUFFER_FILE" && logmsg "✓ Buffer replayed"
  fi
fi

# ── Push current payload ──────────────────────────────────────
push_with_retry() {
  local attempt=0
  while [ $attempt -lt ${#BACKOFF_DELAYS[@]} ]; do
    HTTP=$(curl -s -o /dev/null -w "%{http_code}" \
      -X POST "$SERVER_URL/api/metrics" \
      -H "Authorization: Bearer $TOKEN" \
      -H "Content-Type: application/json" \
      -d "$PAYLOAD" \
      --connect-timeout 5 --max-time 15 2>/dev/null || echo "000")

    if [ "$HTTP" = "200" ]; then
      logmsg "✓ Pushed (CPU:${CPU}% MEM:${MEM_USED}MB/${MEM_TOTAL}MB)"
      return 0
    fi

    logmsg "✗ Push failed HTTP $HTTP — retry in ${BACKOFF_DELAYS[$attempt]}s"
    sleep "${BACKOFF_DELAYS[$attempt]}"
    (( attempt++ )) || true
  done
  return 1
}

if ! push_with_retry; then
  # Add to buffer (keep max MAX_BUFFER entries)
  if [ -f "$BUFFER_FILE" ]; then
    BUF_LEN=$(grep -o '"ts"' "$BUFFER_FILE" 2>/dev/null | wc -l || echo 0)
    if [ "$BUF_LEN" -ge "$MAX_BUFFER" ]; then
      logmsg "⚠ Buffer full ($MAX_BUFFER) — dropping oldest"
      # Keep last MAX_BUFFER-1 entries — simplistic approach via temp file
      echo "[$PAYLOAD]" > "$BUFFER_FILE"
    else
      # Append to array
      if [ -f "$BUFFER_FILE" ] && [ -s "$BUFFER_FILE" ]; then
        EXISTING=$(cat "$BUFFER_FILE")
        # Strip trailing ] and prepend new entry
        EXISTING_BODY="${EXISTING%]}"
        if [ "$EXISTING_BODY" = "[" ]; then
          echo "[$PAYLOAD]" > "$BUFFER_FILE"
        else
          echo "${EXISTING_BODY},$PAYLOAD]" > "$BUFFER_FILE"
        fi
      else
        echo "[$PAYLOAD]" > "$BUFFER_FILE"
      fi
    fi
  else
    echo "[$PAYLOAD]" > "$BUFFER_FILE"
  fi
  logmsg "⚠ Payload buffered for retry"
fi

# Rotate logs > 7 days
find "$TRACE_DIR/logs" -maxdepth 1 -name "*.log" -mtime +7 -delete 2>/dev/null || true
AGENT_EOF

chmod +x "$AGENT_SCRIPT"
log "Agent script written"

# ── Systemd service ───────────────────────────────────────────
cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=Trace 24*7 Monitoring Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$AGENT_SCRIPT
StandardOutput=append:$TRACE_DIR/logs/agent.log
StandardError=append:$TRACE_DIR/logs/agent.log
User=root

[Install]
WantedBy=multi-user.target
EOF

# ── Systemd timer ─────────────────────────────────────────────
cat > "/etc/systemd/system/${SERVICE_NAME}.timer" <<EOF
[Unit]
Description=Trace 24*7 Agent — push every ${INTERVAL}s
Requires=${SERVICE_NAME}.service

[Timer]
OnBootSec=10
OnUnitActiveSec=${INTERVAL}s
AccuracySec=1s

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now "${SERVICE_NAME}.timer"
log "Systemd timer enabled (every ${INTERVAL}s)"

# ── Crash buffer recovery on restart ─────────────────────────
# Handled inside agent.sh itself (reads BUFFER_FILE on every run)

# ── Test connection ───────────────────────────────────────────
echo ""
info "Testing connection..."
HTTP=$(curl -s -o /dev/null -w "%{http_code}" \
  "$SERVER_URL/api/ping" --connect-timeout 5 2>/dev/null || echo "000")
if [ "$HTTP" = "200" ]; then
  log "Dashboard reachable"
else
  warn "Dashboard not reachable (HTTP $HTTP) — agent will retry automatically"
fi

# ── First run ─────────────────────────────────────────────────
info "Running first metric push..."
bash "$AGENT_SCRIPT" && log "First push complete" || warn "First push failed — retries will happen automatically"

echo ""
echo -e "  ${GREEN}${BOLD}✓ Trace 24*7 Agent installed!${NC}"
echo ""
echo -e "  ${BOLD}Commands:${NC}"
echo "    Status   : systemctl status trace247-agent.timer"
echo "    Logs     : tail -f $TRACE_DIR/logs/agent.log"
echo "    Config   : cat $CONFIG_FILE"
echo "    Uninstall: sudo bash agent_installer.sh --uninstall"
echo ""
