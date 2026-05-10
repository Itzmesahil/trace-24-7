// ================================================================
//  Trace 24*7 — Auth Middleware  (MySQL edition)
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

const crypto    = require('crypto');
const bcrypt    = require('bcryptjs');
const db        = require('../db');

const SALT_ROUNDS = 10;

// ── Token generation ──────────────────────────────────────────
function generateToken() {
  return crypto.randomBytes(32).toString('hex');
}

async function hashToken(token) {
  return bcrypt.hash(token, SALT_ROUNDS);
}

async function verifyToken(token, hash) {
  return bcrypt.compare(token, hash);
}

// ── Token cache: avoid bcrypt on every push ───────────────────
// Map<plainToken, { device_id, exp }>  — 5-minute TTL
const tokenCache = new Map();
const CACHE_TTL  = 5 * 60 * 1000;

function cacheHit(token) {
  const entry = tokenCache.get(token);
  if (!entry) return null;
  if (Date.now() > entry.exp) { tokenCache.delete(token); return null; }
  return entry.device_id;
}

function cacheSet(token, device_id) {
  tokenCache.set(token, { device_id, exp: Date.now() + CACHE_TTL });
  if (tokenCache.size > 1000) {
    const now = Date.now();
    for (const [k, v] of tokenCache) { if (now > v.exp) tokenCache.delete(k); }
  }
}

// ── Agent Bearer token middleware ─────────────────────────────
async function agentAuth(req, res, next) {
  const authHeader = req.headers['authorization'] || '';
  const token = authHeader.startsWith('Bearer ') ? authHeader.slice(7).trim() : null;
  if (!token) return res.status(401).json({ error: 'Missing Bearer token' });

  const cached = cacheHit(token);
  if (cached) { req.deviceId = cached; return next(); }

  const devices = await db.getAllDevices();
  for (const dev of devices) {
    try {
      if (await verifyToken(token, dev.token_hash)) {
        cacheSet(token, dev.id);
        req.deviceId = dev.id;
        req.device   = dev;
        return next();
      }
    } catch (e) { /* skip invalid hash */ }
  }

  return res.status(401).json({ error: 'Invalid token' });
}

// ── Dashboard session middleware ──────────────────────────────
async function dashboardAuth(req, res, next) {
  const pass = process.env.TRACE_PASSWORD;
  if (!pass) return next();

  const sessionToken = req.cookies?.trace247_session || req.headers['x-trace247-session'];
  if (sessionToken) {
    const hash = crypto.createHash('sha256').update(sessionToken).digest('hex');
    const [rows] = await db.db.execute(
      `SELECT id FROM sessions WHERE token_hash=? AND expires_at > NOW()`,
      [hash]
    );
    if (rows.length) return next();
  }

  if (req.path.startsWith('/api/')) return res.status(401).json({ error: 'Not authenticated' });
  return res.redirect('/login.html');
}

// ── Login endpoint handler ────────────────────────────────────
async function handleLogin(req, res) {
  const { password } = req.body || {};
  const expected = process.env.TRACE_PASSWORD;
  if (!expected || password !== expected)
    return res.status(401).json({ error: 'Invalid password' });

  const token     = crypto.randomBytes(32).toString('hex');
  const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
  const expiresAt = new Date(Date.now() + 7 * 86400000);

  await db.db.execute(
    `INSERT INTO sessions (token_hash, expires_at) VALUES (?, ?)`,
    [tokenHash, expiresAt]
  );

  res.cookie('trace247_session', token, { httpOnly: true, sameSite: 'lax', maxAge: 7 * 86400000 });
  res.json({ ok: true, token });
}

module.exports = { generateToken, hashToken, verifyToken, agentAuth, dashboardAuth, handleLogin };
