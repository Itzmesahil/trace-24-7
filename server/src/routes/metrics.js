// ================================================================
//  Trace 24*7 — Metrics Ingestion Routes  (MySQL edition)
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

const express       = require('express');
const router        = express.Router();
const db            = require('../db');
const { agentAuth } = require('../middleware/auth');
const { rateLimit } = require('../middleware/rateLimiter');
const broadcast     = require('../ws/broadcaster');

const pushLimiter = rateLimit({ windowMs: 10000, max: 10, keyFn: req => `dev:${req.deviceId}` });

// ── POST /api/agent/register ──────────────────────────────────
router.post('/register', agentAuth, async (req, res) => {
  try {
    const { os, cpu_model, cpu_cores, mem_total_mb, gpu_count = 0, gpu_models = [] } = req.body || {};
    const deviceId = req.deviceId;

    await db.upsertSysinfo({
      device_id: deviceId,
      os: os || null, cpu_model: cpu_model || null,
      cpu_cores: cpu_cores || null, mem_total_mb: mem_total_mb || null,
      gpu_count, gpu_models: JSON.stringify(gpu_models),
    });

    await db.markDeviceStatus(deviceId, 'online');
    const dev = await db.getDeviceById(deviceId);
    broadcast({ type: 'device_online', device_id: deviceId, name: dev?.name });

    res.json({ ok: true, device_id: deviceId, push_interval: dev?.push_interval_s, master_version: '2.0.0' });
  } catch (e) {
    console.error('[agent/register]', e.message);
    res.status(500).json({ error: e.message });
  }
});

// ── GET /api/agent/config ─────────────────────────────────────
router.get('/config', agentAuth, async (req, res) => {
  const dev = await db.getDeviceById(req.deviceId);
  if (!dev) return res.status(404).json({ error: 'Device not found' });
  res.json({ push_interval: dev.push_interval_s, collect_disk: true, collect_net: true, collect_gpu: true });
});

// ── POST /api/metrics ─────────────────────────────────────────
router.post('/', agentAuth, pushLimiter, async (req, res) => {
  try {
    const deviceId = req.deviceId;
    const payloads = Array.isArray(req.body) ? req.body : [req.body];

    for (const body of payloads) {
      ingestPayload(deviceId, body);
    }

    await db.markDeviceStatus(deviceId, 'online');

    const latest = payloads[payloads.length - 1];
    const dev    = await db.getDeviceById(deviceId);
    broadcast({ type: 'metric', device_id: deviceId, name: dev?.name, payload: latest });

    res.json({ ok: true, ingested: payloads.length });
  } catch (e) {
    console.error('[metrics] POST error:', e.message);
    res.status(500).json({ error: e.message });
  }
});

// ── GET /api/ping ─────────────────────────────────────────────
router.get('/ping', (req, res) =>
  res.json({ status: 'ok', uptime: Math.floor(process.uptime()), version: '2.0.0' })
);

// ── Internal ingest (also used by selfMonitor) ────────────────
function ingestPayload(deviceId, body) {
  const ts = body.ts || body.timestamp || new Date().toISOString();

  db.writeMetric({
    device_id:    deviceId, ts,
    cpu_pct:      body.cpu_pct      ?? body.cpu      ?? null,
    mem_used_mb:  body.mem_used_mb  ?? body.mem_used  ?? null,
    mem_total_mb: body.mem_total_mb ?? body.mem_total ?? null,
    mem_pct:      body.mem_pct      ?? null,
    net_rx_mb:    body.net?.rx_mb   ?? 0,
    net_tx_mb:    body.net?.tx_mb   ?? 0,
    uptime_s:     body.uptime_s     ?? null,
  });

  if (body.disk?.length)  db.writeDiskMetrics(deviceId, ts, body.disk);
  if (body.gpus?.length)  db.writeGpuMetrics(deviceId, ts, body.gpus.map(g => ({
    index:        g.index        ?? g.gpu_index   ?? 0,
    util_pct:     g.util_pct     ?? g.util        ?? null,
    mem_used_mb:  g.mem_used_mb  ?? g.mem_used    ?? null,
    mem_total_mb: g.mem_total_mb ?? g.mem_total   ?? null,
    mem_pct:      g.mem_pct      ?? null,
    temp_c:       g.temp_c       ?? null,
    power_w:      g.power_w      ?? null,
  })));

  if (body.sysinfo) {
    db.upsertSysinfo({
      device_id:    deviceId,
      os:           body.sysinfo.os           || null,
      cpu_model:    body.sysinfo.cpu_model    || null,
      cpu_cores:    body.sysinfo.cpu_cores    || null,
      mem_total_mb: body.sysinfo.mem_total_mb || (body.sysinfo.mem_gb ? Math.round(body.sysinfo.mem_gb * 1024) : null),
      gpu_count:    body.sysinfo.gpu_count    ?? (body.gpus?.length || 0),
      gpu_models:   JSON.stringify(body.sysinfo.gpu_models || []),
    });
  }
}

module.exports = router;
module.exports.ingestPayload = ingestPayload;
