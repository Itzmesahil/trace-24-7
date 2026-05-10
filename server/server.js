// ================================================================
//  Trace 24*7 — Master Server  (MySQL edition)
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

// Load .env file from install directory
require('dotenv').config({ path: require('path').join(__dirname, '.env') });

const cors         = require('cors');
const cookieParser = require('cookie-parser');
const http         = require('http');
const path         = require('path');
const fs           = require('fs');

const db           = require('./src/db');
const broadcaster  = require('./src/ws/broadcaster');
const deviceRoutes = require('./src/routes/devices');
const metricRoutes = require('./src/routes/metrics');
const selfMonitor  = require('./src/modules/selfMonitor');
const { dashboardAuth, handleLogin } = require('./src/middleware/auth');

const PORT = process.env.PORT || 4000;

const app    = express();
const server = http.createServer(app);

// ── Middleware ────────────────────────────────────────────────
app.use(cors({ origin: true, credentials: true }));
app.use(express.json({ limit: '2mb' }));
app.use(cookieParser());

// ── Auth ──────────────────────────────────────────────────────
app.post('/api/auth/login',  handleLogin);
app.post('/api/auth/logout', (req, res) => {
  res.clearCookie('trace247_session');
  res.json({ ok: true });
});

// Dashboard auth guard (API routes only — not agent routes)
app.use('/api/devices', dashboardAuth);

// ── API Routes ────────────────────────────────────────────────
app.get('/api/ping', (req, res) =>
  res.json({ status: 'ok', uptime: Math.floor(process.uptime()), version: '2.0.0' })
);
app.use('/api/devices', deviceRoutes);
app.use('/api/metrics',  metricRoutes);
app.use('/api/agent',    metricRoutes);  // /api/agent/register, /api/agent/config

// ── Installer script ──────────────────────────────────────────
app.get('/install.sh', (req, res) => {
  const proto = req.headers['x-forwarded-proto'] || 'http';
  const host  = req.headers.host;
  const url   = `${proto}://${host}`;

  const template = fs.readFileSync(path.join(__dirname, '../agent/agent_installer.sh'), 'utf8');
  const script   = template
    .replace('__SERVER_URL__',  url)
    .replace('__TOKEN__',       req.query.token    || '')
    .replace('__DEVICE_NAME__', req.query.name     || '')
    .replace('__INTERVAL__',    req.query.interval || '60');

  res.setHeader('Content-Type', 'text/plain');
  res.send(script);
});

// ── Static dashboard ──────────────────────────────────────────
app.use(express.static(path.join(__dirname, 'public')));
app.get('*', (req, res) =>
  res.sendFile(path.join(__dirname, 'public', 'index.html'))
);

// ── Graceful shutdown ─────────────────────────────────────────
async function shutdown(signal) {
  console.log(`\n[server] ${signal} received — shutting down`);
  await db.flushWrites();
  await db.close();
  process.exit(0);
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT',  () => shutdown('SIGINT'));

// ── Boot sequence ─────────────────────────────────────────────
async function start() {
  // 1. Run MySQL migrations
  await db.runMigrations();

  // 2. Start WebSocket server
  broadcaster.init(server);

  // 3. Retention job every 6 hours
  const KEEP_DAYS = parseInt(process.env.KEEP_DAYS) || 60;
  setInterval(() => db.runRetention(KEEP_DAYS), 6 * 3600 * 1000);

  // 4. Self-monitoring
  if (process.env.SELF_MONITOR !== 'false') {
    await selfMonitor.init();
  }

  // 5. Listen
  server.listen(PORT, '0.0.0.0', () => {
    console.log('');
    console.log('  ┌──────────────────────────────────────────────┐');
    console.log('  │  Trace 24*7 — Master Dashboard Server          │');
    console.log(`  │  http://0.0.0.0:${PORT}                          │`);
    console.log(`  │  DB: ${(process.env.MYSQL_DATABASE || 'trace247').padEnd(39)}│`);
    console.log(`  │  Self-monitor: ${process.env.SELF_MONITOR !== 'false' ? 'ENABLED ' : 'DISABLED'}                    │`);
    console.log('  └──────────────────────────────────────────────┘');
    console.log('');
    console.log(`  Agent install: curl -fsSL http://YOUR_IP:${PORT}/install.sh | sudo bash`);
    console.log('');
  });
}

start().catch(err => {
  console.error('[server] Fatal startup error:', err.message);
  process.exit(1);
});
