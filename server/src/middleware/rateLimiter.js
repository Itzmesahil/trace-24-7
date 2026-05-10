// ================================================================
//  Trace 24*7 — Rate Limiter
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

const windows = new Map();

function rateLimit({ windowMs = 60000, max = 100, keyFn } = {}) {
  return (req, res, next) => {
    const key = keyFn ? keyFn(req) : (req.ip || 'unknown');
    const now  = Date.now();
    const win  = windows.get(key) || { count: 0, reset: now + windowMs };

    if (now > win.reset) { win.count = 0; win.reset = now + windowMs; }
    win.count++;
    windows.set(key, win);

    res.setHeader('X-RateLimit-Limit',     max);
    res.setHeader('X-RateLimit-Remaining', Math.max(0, max - win.count));
    res.setHeader('X-RateLimit-Reset',     Math.ceil(win.reset / 1000));

    if (win.count > max) {
      return res.status(429).json({ error: 'Too many requests', retryAfter: Math.ceil((win.reset - now) / 1000) });
    }
    next();
  };
}

// Purge stale entries every 10 minutes
setInterval(() => {
  const now = Date.now();
  for (const [k, v] of windows) { if (now > v.reset + 60000) windows.delete(k); }
}, 600000);

module.exports = { rateLimit };
