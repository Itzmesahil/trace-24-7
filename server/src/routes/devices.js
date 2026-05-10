// ================================================================
//  Trace 24*7 — Device Management Routes  (MySQL edition)
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

const express  = require('express');
const router   = express.Router();
const db       = require('../db');
const { generateToken, hashToken } = require('../middleware/auth');
const { rateLimit } = require('../middleware/rateLimiter');
const broadcast = require('../ws/broadcaster');

// ── Format a device row for API responses ─────────────────────
async function formatDevice(dev) {
  const [sysinfo, latest, disks, gpus] = await Promise.all([
    db.db.execute(
      `SELECT * FROM device_sysinfo WHERE device_id = ? ORDER BY recorded_at DESC LIMIT 1`,
      [dev.id]
    ).then(([rows]) => rows[0] || null),
    db.getLatestMetric(dev.id),
    db.getLatestDisk(dev.id),
    db.getLatestGpu(dev.id),
  ]);

  const onlineThresholdMs = (dev.push_interval_s || 60) * 3 * 1000;
  const lastSeen = dev.last_seen_at ? new Date(dev.last_seen_at).getTime() : 0;
  const online   = (Date.now() - lastSeen) < onlineThresholdMs;

  return {
    id:              dev.id,
    name:            dev.name,
    status:          online ? 'online' : 'offline',
    push_interval_s: dev.push_interval_s,
    tags:            typeof dev.tags === 'string' ? JSON.parse(dev.tags) : (dev.tags || []),
    pinned:          !!dev.pinned,
    is_self:         !!dev.is_self,
    last_seen_at:    dev.last_seen_at,
    created_at:      dev.created_at,
    sysinfo:         sysinfo || null,
    latest_metric:   latest  || null,
    latest_disks:    disks   || [],
    latest_gpus:     gpus    || [],
  };
}

// ── GET /api/devices ──────────────────────────────────────────
router.get('/', async (req, res) => {
  try {
    const devices = await db.getAllDevices();
    const formatted = await Promise.all(devices.map(formatDevice));
    res.json(formatted);
  } catch (e) {
    res.status(500).json({ error: e.message });
  }
});

// ── GET /api/devices/:id ──────────────────────────────────────
router.get('/:id', async (req, res) => {
  try {
    const dev = await db.getDeviceById(parseInt(req.params.id));
    if (!dev) return res.status(404).json({ error: 'Device not found' });
    res.json(await formatDevice(dev));
  } catch (e) {
    res.status(500).json({ error: e.message });
  }
});

// ── POST /api/devices ─────────────────────────────────────────
router.post('/', rateLimit({ windowMs: 60000, max: 30 }), async (req, res) => {
  try {
    const { name, push_interval_s = 60, tags = [] } = req.body || {};

    if (!name || typeof name !== 'string' || !name.trim())
      return res.status(400).json({ error: 'Device name is required' });
    if (name.length > 64)
      return res.status(400).json({ error: 'Name too long (max 64 chars)' });
    if (push_interval_s < 5 || push_interval_s > 3600)
      return res.status(400).json({ error: 'push_interval_s must be 5–3600' });

    const existing = await db.getDeviceByName(name.trim());
    if (existing) return res.status(409).json({ error: 'Device name already exists' });

    const plainToken = generateToken();
    const tokenHash  = await hashToken(plainToken);

    const id  = await db.createDevice({ name: name.trim(), token_hash: tokenHash, push_interval_s, tags: Array.isArray(tags) ? tags : [] });
    const dev = await db.getDeviceById(id);
    const payload = await formatDevice(dev);

    broadcast({ type: 'device_created', device: payload });

    res.status(201).json({
      ...payload,
      api_token:   plainToken,
      install_cmd: buildInstallCmd(req, plainToken, dev),
    });
  } catch (e) {
    console.error('[devices] POST error:', e.message);
    res.status(500).json({ error: e.message });
  }
});

// ── PUT /api/devices/:id ──────────────────────────────────────
router.put('/:id', async (req, res) => {
  try {
    const id  = parseInt(req.params.id);
    const dev = await db.getDeviceById(id);
    if (!dev) return res.status(404).json({ error: 'Device not found' });

    const { name, push_interval_s, tags, pinned } = req.body || {};
    const newName     = (name || dev.name).trim();
    const newInterval = push_interval_s !== undefined ? parseInt(push_interval_s) : dev.push_interval_s;
    const newTags     = Array.isArray(tags) ? tags : (typeof dev.tags === 'string' ? JSON.parse(dev.tags) : dev.tags || []);
    const newPinned   = pinned !== undefined ? !!pinned : !!dev.pinned;

    if (newInterval < 5 || newInterval > 3600)
      return res.status(400).json({ error: 'push_interval_s must be 5–3600' });

    if (newName !== dev.name) {
      const clash = await db.getDeviceByName(newName);
      if (clash) return res.status(409).json({ error: 'Name already taken' });
    }

    await db.updateDevice(id, { name: newName, push_interval_s: newInterval, tags: newTags, pinned: newPinned });
    const updated = await db.getDeviceById(id);
    const result  = await formatDevice(updated);
    broadcast({ type: 'device_updated', device: result });
    res.json(result);
  } catch (e) {
    res.status(500).json({ error: e.message });
  }
});

// ── DELETE /api/devices/:id ───────────────────────────────────
router.delete('/:id', async (req, res) => {
  try {
    const id  = parseInt(req.params.id);
    const dev = await db.getDeviceById(id);
    if (!dev) return res.status(404).json({ error: 'Device not found' });
    if (dev.is_self) return res.status(403).json({ error: 'Cannot delete self-monitor device' });

    await db.deleteDevice(id);
    broadcast({ type: 'device_removed', device_id: id, name: dev.name });
    res.json({ ok: true });
  } catch (e) {
    res.status(500).json({ error: e.message });
  }
});

// ── POST /api/devices/:id/rotate-token ───────────────────────
router.post('/:id/rotate-token', async (req, res) => {
  try {
    const id  = parseInt(req.params.id);
    const dev = await db.getDeviceById(id);
    if (!dev) return res.status(404).json({ error: 'Device not found' });
    if (dev.is_self) return res.status(403).json({ error: 'Cannot rotate self-monitor token' });

    const plainToken = generateToken();
    const tokenHash  = await hashToken(plainToken);
    await db.updateTokenHash(id, tokenHash);

    res.json({
      ok: true,
      api_token:   plainToken,
      install_cmd: buildInstallCmd(req, plainToken, dev),
    });
  } catch (e) {
    res.status(500).json({ error: e.message });
  }
});

// ── GET /api/devices/:id/metrics ─────────────────────────────
router.get('/:id/metrics', async (req, res) => {
  try {
    const id  = parseInt(req.params.id);
    const dev = await db.getDeviceById(id);
    if (!dev) return res.status(404).json({ error: 'Device not found' });

    const now  = new Date();
    const from = req.query.from || new Date(now - 3600000).toISOString();
    const to   = req.query.to   || now.toISOString();
    const resolution = req.query.resolution || '1m';

    const [metrics, disks] = await Promise.all([
      db.getMetricHistory(id, from, to, resolution),
      db.db.execute(
        `SELECT mount_point, used_gb, total_gb, pct, ts
         FROM disk_metrics WHERE device_id=? AND ts BETWEEN ? AND ? ORDER BY ts ASC`,
        [id, from, to]
      ).then(([rows]) => rows),
    ]);

    res.json({ metrics, disks, device: await formatDevice(dev) });
  } catch (e) {
    res.status(500).json({ error: e.message });
  }
});

// ── Helper: one-liner install command ────────────────────────
function buildInstallCmd(req, token, dev) {
  const proto = req.headers['x-forwarded-proto'] || 'http';
  const host  = req.headers.host;
  const base  = `${proto}://${host}`;
  return `curl -fsSL "${base}/install.sh?token=${token}&name=${encodeURIComponent(dev.name)}&interval=${dev.push_interval_s}" | sudo bash`;
}

module.exports = router;
