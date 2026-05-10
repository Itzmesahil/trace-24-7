# Trace 24×7 — Monitoring Platform

**MIT License · Sahil Shaikh · itzmesahilshaikh@gmail.com**

Real-time server monitoring dashboard. Master–agent architecture. MySQL storage. Runs as a system service.

---

## Install (One Command)

Copy the `trace247` folder to your server, then:

```bash
sudo bash setup.sh
```

The wizard handles everything:
- Installs Node.js 20 (if missing)
- Installs MySQL (if missing)
- Creates the database and user
- Asks you a few questions (port, password, etc.)
- Installs the app to `/opt/trace247`
- Registers it as a **systemd service** (auto-starts on boot)
- Opens the dashboard URL at the end

That's it. No manual config needed.

---

## Requirements

| | |
|---|---|
| OS | Ubuntu 20.04+ / Debian 11+ / CentOS 8+ |
| RAM | 512 MB minimum |
| Disk | 2 GB minimum |
| Network | Port 4000 open (or change during setup) |

Node.js and MySQL are installed automatically if not present.

---

## Managing the Service

Use the included helper script:

```bash
sudo bash trace247.sh status    # show status + recent logs
sudo bash trace247.sh start     # start
sudo bash trace247.sh stop      # stop
sudo bash trace247.sh restart   # restart
sudo bash trace247.sh logs      # stream live logs
sudo bash trace247.sh update    # deploy updated files + restart
```

Or use systemctl directly:

```bash
sudo systemctl status  trace247
sudo systemctl restart trace247
sudo systemctl stop    trace247
sudo journalctl -u trace247 -f
```

---

## Files

```
trace247/
├── setup.sh              ← Run this to install
├── uninstall.sh          ← Run this to remove
├── trace247.sh           ← Service manager helper
├── .env.example          ← Config reference
├── server/               ← Application source
│   ├── server.js
│   ├── package.json
│   ├── public/index.html ← Dashboard UI
│   └── src/
│       ├── db/           ← MySQL connection + migrations
│       ├── middleware/   ← Auth, rate limiting
│       ├── modules/      ← Self-monitoring
│       ├── routes/       ← API endpoints
│       └── ws/           ← WebSocket server
└── agent/
    └── agent_installer.sh ← Deploy on monitored servers
```

After install, the app lives at `/opt/trace247/`. Config is at `/opt/trace247/.env`.

---

## Adding Servers to Monitor

1. Open the dashboard in your browser
2. Click **+ Add Device**
3. Fill in the device name and click **Create Device**
4. Copy the one-liner install command
5. Run it on the server you want to monitor:

```bash
curl -fsSL "http://YOUR_MASTER_IP:4000/install.sh?token=...&name=..." | sudo bash
```

The agent installs as a systemd timer and pushes metrics every 60 seconds (configurable).

---

## Config File

Located at `/opt/trace247/.env` after install. Edit and restart to apply changes.

```env
PORT=4000

MYSQL_HOST=127.0.0.1
MYSQL_PORT=3306
MYSQL_USER=trace247
MYSQL_PASSWORD=your_password
MYSQL_DATABASE=trace247

SELF_MONITOR=true
KEEP_DAYS=60

# Optional: protect dashboard with a password
# TRACE_PASSWORD=your_dashboard_password
```

---

## Uninstall

```bash
sudo bash uninstall.sh
```

This removes the service, app files, and system user. The MySQL database is kept (remove manually if needed).

---

## Troubleshooting

**Service won't start**
```bash
sudo bash trace247.sh logs
# or
sudo journalctl -u trace247 -n 50 --no-pager
```

**Can't connect to MySQL**
```bash
mysql -u trace247 -p trace247
# if it fails, re-run setup.sh — it will recreate the user
```

**Dashboard shows blank / no data**
- Check the service is running: `sudo systemctl status trace247`
- Check port 4000 is open: `sudo ufw allow 4000` (Ubuntu)
- Check browser console for errors (F12)

**Port already in use**
- Edit `/opt/trace247/.env` → change `PORT=4000` to another port
- Then: `sudo systemctl restart trace247`

**Agent not showing up**
- Check agent logs: `tail -f /opt/trace247-agent/logs/agent.log`
- Make sure the master server URL is reachable from the agent machine
