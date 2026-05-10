// ================================================================
//  Trace 24*7 — Database Module (MySQL)
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

const mysql = require('mysql2/promise');
const fs    = require('fs');
const path  = require('path');

const SQL_PATH = path.join(__dirname, 'migrations.sql');

// ── Connection pool ───────────────────────────────────────────
const pool = mysql.createPool({
  host:               process.env.MYSQL_HOST     || '127.0.0.1',
  port:     parseInt(process.env.MYSQL_PORT      || '3306'),
  user:               process.env.MYSQL_USER     || 'trace247',
  password:           process.env.MYSQL_PASSWORD || '',
  database:           process.env.MYSQL_DATABASE || 'trace247',
  waitForConnections: true,
  connectionLimit:    10,
  queueLimit:         0,
  timezone:           '+00:00',
  dateStrings:        false,
  supportBigNumbers:  true,
  bigNumberStrings:   false,
  charset:            'utf8mb4',
});

// Expose raw pool for ad-hoc queries in other modules (e.g. auth sessions)
const db = pool;

// ── Helpers ───────────────────────────────────────────────────
async function q(sql, params = []) {
  const [rows] = await pool.execute(sql, params);
  return rows;
}

async function qOne(sql, params = []) {
  const rows = await q(sql, params);
  return rows[0] || null;
}

// ── Run migrations on startup ──────────────────────────────────
async function runMigrations() {
  const raw = fs.readFileSync(SQL_PATH, 'utf8');
  // Split on semicolons, skip blank lines and comments
  const statements = raw
    .split(';')
    .map(s => s.trim())
    .filter(s => s.length > 0 && !s.startsWith('--') && !s.startsWith('SET'));

  // Run SET statements first (charset / timezone)
  const setStmts = raw
    .split('\n')
    .filter(l => l.trim().toUpperCase().startsWith('SET '));

  const conn = await pool.getConnection();
  try {
    for (const s of setStmts) {
      await conn.query(s);
    }
    for (const s of statements) {
      await conn.query(s + ';');
    }
    console.log('[DB] MySQL migrations applied');
  } finally {
    conn.release();
  }
}

// ── Batch write queue for metrics ─────────────────────────────
// Accumulate rows for 500 ms, then bulk-insert in one query.
const metricQueue    = [];
const diskQueue      = [];
const gpuQueue       = [];
let   batchTimer     = null;

async function flushWrites() {
  const mBatch = metricQueue.splice(0);
  const dBatch = diskQueue.splice(0);
  const gBatch = gpuQueue.splice(0);

  try {
    if (mBatch.length) {
      const vals = mBatch.map(() => '(?,?,?,?,?,?,?,?,?)').join(',');
      const flat = mBatch.flatMap(r => [
        r.device_id, r.ts, r.cpu_pct ?? null, r.mem_used_mb ?? null,
        r.mem_total_mb ?? null, r.mem_pct ?? null,
        r.net_rx_mb ?? 0, r.net_tx_mb ?? 0, r.uptime_s ?? null,
      ]);
      await pool.execute(
        `INSERT INTO metrics (device_id,ts,cpu_pct,mem_used_mb,mem_total_mb,mem_pct,net_rx_mb,net_tx_mb,uptime_s) VALUES ${vals}`,
        flat
      );
    }

    if (dBatch.length) {
      const vals = dBatch.map(() => '(?,?,?,?,?,?)').join(',');
      const flat = dBatch.flatMap(r => [r.device_id, r.ts, r.mount_point, r.used_gb, r.total_gb, r.pct]);
      await pool.execute(
        `INSERT INTO disk_metrics (device_id,ts,mount_point,used_gb,total_gb,pct) VALUES ${vals}`,
        flat
      );
    }

    if (gBatch.length) {
      const vals = gBatch.map(() => '(?,?,?,?,?,?,?,?,?,?)').join(',');
      const flat = gBatch.flatMap(r => [
        r.device_id, r.ts, r.gpu_index,
        r.util_pct ?? null, r.mem_used_mb ?? null, r.mem_total_mb ?? null,
        r.mem_pct ?? null, r.temp_c ?? null, r.power_w ?? null,
      ]);
      await pool.execute(
        `INSERT INTO gpu_metrics (device_id,ts,gpu_index,util_pct,mem_used_mb,mem_total_mb,mem_pct,temp_c,power_w) VALUES ${vals}`,
        flat
      );
    }
  } catch (e) {
    console.error('[DB] Batch flush error:', e.message);
  }
}

function scheduleBatch() {
  if (!batchTimer) {
    batchTimer = setTimeout(async () => {
      batchTimer = null;
      await flushWrites();
    }, 500);
  }
}

// ── Devices ───────────────────────────────────────────────────
async function createDevice({ name, token_hash, push_interval_s = 60, tags = [] }) {
  const [result] = await pool.execute(
    `INSERT INTO devices (name, token_hash, push_interval_s, tags) VALUES (?, ?, ?, ?)`,
    [name, token_hash, push_interval_s, JSON.stringify(tags)]
  );
  const id = result.insertId;
  await audit('device_created', id, `name=${name}`);
  return id;
}

async function getDeviceByName(name) {
  return qOne(`SELECT * FROM devices WHERE name = ?`, [name]);
}

async function getDeviceById(id) {
  return qOne(`SELECT * FROM devices WHERE id = ?`, [id]);
}

async function getAllDevices() {
  return q(`SELECT * FROM devices ORDER BY pinned DESC, name ASC`);
}

async function updateDevice(id, { name, push_interval_s, tags, pinned }) {
  await pool.execute(
    `UPDATE devices SET name=?, push_interval_s=?, tags=?, pinned=? WHERE id=?`,
    [name, push_interval_s, JSON.stringify(tags || []), pinned ? 1 : 0, id]
  );
}

async function updateTokenHash(id, token_hash) {
  await pool.execute(`UPDATE devices SET token_hash=? WHERE id=?`, [token_hash, id]);
  await audit('token_rotated', id, null);
}

async function deleteDevice(id) {
  const dev = await getDeviceById(id);
  await pool.execute(`DELETE FROM devices WHERE id=?`, [id]);
  if (dev) await audit('device_deleted', null, `name=${dev.name}`);
}

async function markDeviceStatus(id, status) {
  await pool.execute(
    `UPDATE devices SET status=?, last_seen_at=? WHERE id=?`,
    [status, new Date(), id]
  );
}

async function markSelf(id) {
  await pool.execute(`UPDATE devices SET is_self=1 WHERE id=?`, [id]);
}

// ── Sysinfo ───────────────────────────────────────────────────
async function upsertSysinfo({ device_id, os, cpu_model, cpu_cores, mem_total_mb, gpu_count, gpu_models }) {
  // Insert only if no row exists yet for this device (first registration)
  await pool.execute(`
    INSERT INTO device_sysinfo (device_id, os, cpu_model, cpu_cores, mem_total_mb, gpu_count, gpu_models)
    SELECT ?, ?, ?, ?, ?, ?, ?
    WHERE NOT EXISTS (SELECT 1 FROM device_sysinfo WHERE device_id = ?)
  `, [device_id, os, cpu_model, cpu_cores, mem_total_mb, gpu_count, gpu_models, device_id]);
}

// ── Metrics (batched writes) ──────────────────────────────────
function writeMetric(data) {
  metricQueue.push(data);
  scheduleBatch();
}

function writeDiskMetrics(deviceId, ts, disks) {
  for (const d of (disks || [])) {
    diskQueue.push({ device_id: deviceId, ts, mount_point: d.mount || d.mount_point, used_gb: d.used_gb, total_gb: d.total_gb, pct: d.pct });
  }
  scheduleBatch();
}

function writeGpuMetrics(deviceId, ts, gpus) {
  for (const g of (gpus || [])) {
    gpuQueue.push({
      device_id: deviceId, ts, gpu_index: g.index ?? g.gpu_index ?? 0,
      util_pct: g.util_pct ?? null, mem_used_mb: g.mem_used_mb ?? null,
      mem_total_mb: g.mem_total_mb ?? null, mem_pct: g.mem_pct ?? null,
      temp_c: g.temp_c ?? null, power_w: g.power_w ?? null,
    });
  }
  scheduleBatch();
}

// ── Queries ───────────────────────────────────────────────────
async function getLatestMetric(deviceId) {
  return qOne(
    `SELECT m.*, d.name AS device_name
     FROM metrics m JOIN devices d ON d.id = m.device_id
     WHERE m.device_id = ? ORDER BY m.ts DESC LIMIT 1`,
    [deviceId]
  );
}

async function getLatestDisk(deviceId) {
  return q(
    `SELECT * FROM disk_metrics
     WHERE device_id = ? AND ts = (SELECT MAX(ts) FROM disk_metrics WHERE device_id = ?)`,
    [deviceId, deviceId]
  );
}

async function getLatestGpu(deviceId) {
  return q(
    `SELECT * FROM gpu_metrics
     WHERE device_id = ? AND ts = (SELECT MAX(ts) FROM gpu_metrics WHERE device_id = ?)`,
    [deviceId, deviceId]
  );
}

async function getMetricHistory(deviceId, from, to, resolution = '1m') {
  const bucketSeconds = resolutionToSeconds(resolution);
  // MySQL time-bucket grouping via UNIX_TIMESTAMP
  return q(`
    SELECT
      FROM_UNIXTIME(FLOOR(UNIX_TIMESTAMP(ts) / ?) * ?) AS bucket,
      ROUND(AVG(cpu_pct), 2)          AS cpu_pct,
      ROUND(AVG(mem_used_mb))         AS mem_used_mb,
      ROUND(AVG(mem_total_mb))        AS mem_total_mb,
      ROUND(AVG(mem_pct), 2)          AS mem_pct,
      ROUND(AVG(net_rx_mb), 3)        AS net_rx_mb,
      ROUND(AVG(net_tx_mb), 3)        AS net_tx_mb
    FROM metrics
    WHERE device_id = ? AND ts BETWEEN ? AND ?
    GROUP BY bucket
    ORDER BY bucket ASC
  `, [bucketSeconds, bucketSeconds, deviceId, from, to]);
}

async function getDiskHistory(deviceId, mount, from, to) {
  return q(
    `SELECT ts, used_gb, total_gb, pct FROM disk_metrics
     WHERE device_id=? AND mount_point=? AND ts BETWEEN ? AND ? ORDER BY ts ASC`,
    [deviceId, mount, from, to]
  );
}

// ── Retention ─────────────────────────────────────────────────
async function runRetention(keepDays = 60) {
  const cutoff = new Date(Date.now() - keepDays * 86400000);
  const [r1] = await pool.execute(`DELETE FROM metrics      WHERE ts < ?`, [cutoff]);
  const [r2] = await pool.execute(`DELETE FROM disk_metrics WHERE ts < ?`, [cutoff]);
  const [r3] = await pool.execute(`DELETE FROM gpu_metrics  WHERE ts < ?`, [cutoff]);
  const total = r1.affectedRows + r2.affectedRows + r3.affectedRows;
  console.log(`[DB] Retention: deleted ${total} rows older than ${keepDays} days`);

  // Weekly OPTIMIZE TABLE (rebuilds fragmented InnoDB pages)
  if (new Date().getDay() === 0) {
    await pool.query(`OPTIMIZE TABLE metrics, disk_metrics, gpu_metrics`);
    console.log('[DB] Weekly OPTIMIZE TABLE done');
  }
}

// ── Audit ─────────────────────────────────────────────────────
async function audit(action, device_id, detail) {
  try {
    await pool.execute(
      `INSERT INTO audit_log (action, device_id, detail) VALUES (?, ?, ?)`,
      [action, device_id || null, detail || null]
    );
  } catch (e) { /* non-fatal */ }
}

function resolutionToSeconds(r) {
  const map = { '10s': 10, '1m': 60, '5m': 300, '1h': 3600, '6h': 21600, '1d': 86400 };
  return map[r] || 60;
}

// ── Graceful shutdown ─────────────────────────────────────────
async function close() {
  await flushWrites();
  await pool.end();
}

module.exports = {
  db,          // raw pool for ad-hoc queries
  runMigrations,
  createDevice, getDeviceByName, getDeviceById, getAllDevices,
  updateDevice, updateTokenHash, deleteDevice, markDeviceStatus, markSelf,
  upsertSysinfo,
  writeMetric, writeDiskMetrics, writeGpuMetrics,
  getLatestMetric, getLatestDisk, getLatestGpu,
  getMetricHistory, getDiskHistory,
  runRetention, flushWrites, close, audit,
};
