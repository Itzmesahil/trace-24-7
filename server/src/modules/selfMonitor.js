// ================================================================
//  Trace 24*7 — SelfMonitor  (MySQL edition)
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

const os      = require('os');
const fs      = require('fs');
const db      = require('../db');
const { generateToken, hashToken } = require('../middleware/auth');
const { ingestPayload }            = require('../routes/metrics');
const broadcast                    = require('../ws/broadcaster');

const SELF_NAME = process.env.SELF_NAME || 'Master (self)';

let selfDeviceId = null;
let prevNetStats = null;
let prevNetTime  = null;

async function init() {
  try {
    let dev = await db.getDeviceByName(SELF_NAME);
    if (!dev) {
      const token     = generateToken();
      const tokenHash = await hashToken(token);
      const id = await db.createDevice({ name: SELF_NAME, token_hash: tokenHash, push_interval_s: 30, tags: ['self'] });
      await db.markSelf(id);
      dev = await db.getDeviceById(id);
      console.log(`[SelfMonitor] Created device id=${id}`);
    }
    selfDeviceId = dev.id;

    const cpus = os.cpus();
    await db.upsertSysinfo({
      device_id:    selfDeviceId,
      os:           `${os.type()} ${os.release()}`,
      cpu_model:    cpus[0]?.model || 'Unknown',
      cpu_cores:    cpus.length,
      mem_total_mb: Math.round(os.totalmem() / 1048576),
      gpu_count:    0,
      gpu_models:   '[]',
    });

    await db.markDeviceStatus(selfDeviceId, 'online');

    const intervalMs = (dev.push_interval_s || 30) * 1000;
    setInterval(collect, intervalMs);
    setTimeout(collect, 2000);

    console.log(`[SelfMonitor] Running — interval ${dev.push_interval_s}s`);
  } catch (e) {
    console.error('[SelfMonitor] Init failed:', e.message);
  }
}

function getCpuPercent() {
  return new Promise(resolve => {
    const s = os.cpus().map(c => ({ idle: c.times.idle, total: Object.values(c.times).reduce((a,b)=>a+b,0) }));
    setTimeout(() => {
      const e = os.cpus().map(c => ({ idle: c.times.idle, total: Object.values(c.times).reduce((a,b)=>a+b,0) }));
      const avg = s.map((si, i) => {
        const dt = e[i].total - si.total;
        return dt > 0 ? (1 - (e[i].idle - si.idle) / dt) * 100 : 0;
      }).reduce((a,b)=>a+b,0) / s.length;
      resolve(parseFloat(avg.toFixed(2)));
    }, 300);
  });
}

function getNetStats() {
  let rx = 0, tx = 0;
  try {
    const proc = fs.readFileSync('/proc/net/dev', 'utf8');
    for (const line of proc.split('\n').slice(2)) {
      const p = line.trim().split(/\s+/);
      if (!p[0] || p[0] === 'lo:') continue;
      rx += parseInt(p[1])  || 0;
      tx += parseInt(p[9])  || 0;
    }
  } catch (e) {}
  return { rx, tx, ts: Date.now() };
}

async function getDiskStats() {
  const disks = [];
  try {
    const { execSync } = require('child_process');
    const out = execSync("df -BG --output=target,used,size 2>/dev/null | tail -n +2", { timeout: 3000 }).toString();
    for (const line of out.split('\n')) {
      const p = line.trim().split(/\s+/);
      if (p.length < 3) continue;
      const mount    = p[0];
      const used_gb  = parseFloat(p[1]);
      const total_gb = parseFloat(p[2]);
      if (!total_gb || mount.startsWith('/sys') || mount.startsWith('/proc') || mount.startsWith('/dev/')) continue;
      disks.push({ mount, used_gb, total_gb, pct: parseFloat((used_gb / total_gb * 100).toFixed(1)) });
    }
  } catch (e) {}
  return disks;
}

async function collect() {
  try {
    const cpuPct     = await getCpuPercent();
    const memTotal   = os.totalmem();
    const memUsedMb  = Math.round((memTotal - os.freemem()) / 1048576);
    const memTotalMb = Math.round(memTotal / 1048576);
    const memPct     = parseFloat((memUsedMb / memTotalMb * 100).toFixed(1));
    const uptimeS    = Math.floor(os.uptime());

    const netNow = getNetStats();
    let rxMb = 0, txMb = 0;
    if (prevNetStats) {
      const dtS = (netNow.ts - prevNetTime) / 1000;
      rxMb = Math.max(0, parseFloat(((netNow.rx - prevNetStats.rx) / 1048576 / dtS).toFixed(3)));
      txMb = Math.max(0, parseFloat(((netNow.tx - prevNetStats.tx) / 1048576 / dtS).toFixed(3)));
    }
    prevNetStats = netNow;
    prevNetTime  = netNow.ts;

    const disk    = await getDiskStats();
    const payload = {
      ts: new Date().toISOString(), cpu_pct: cpuPct,
      mem_used_mb: memUsedMb, mem_total_mb: memTotalMb, mem_pct: memPct,
      net: { rx_mb: rxMb, tx_mb: txMb },
      disk, gpus: [], uptime_s: uptimeS,
    };

    ingestPayload(selfDeviceId, payload);
    await db.markDeviceStatus(selfDeviceId, 'online');
    broadcast({ type: 'metric', device_id: selfDeviceId, name: SELF_NAME, payload });
  } catch (e) {
    console.error('[SelfMonitor] Collect error:', e.message);
  }
}

module.exports = { init };
