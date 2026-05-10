// ================================================================
//  Trace 24*7 — WebSocket Broadcaster  (MySQL edition)
//  MIT License — Copyright (c) 2024 Sahil Shaikh
//  itzmesahilshaikh@gmail.com
// ================================================================
'use strict';

const WebSocket = require('ws');
const db        = require('../db');

let wss = null;
const clients = new Map();   // ws -> { subscribedDevices: Set, isAlive: bool }

function init(httpServer) {
  wss = new WebSocket.Server({ server: httpServer });

  wss.on('connection', async (ws) => {
    clients.set(ws, { subscribedDevices: new Set(), isAlive: true });

    // Send current device list on connect
    try {
      const devices = (await db.getAllDevices()).map(d => ({
        id: d.id, name: d.name, status: d.status, pinned: !!d.pinned,
        is_self: !!d.is_self, last_seen_at: d.last_seen_at, push_interval_s: d.push_interval_s,
      }));
      safeSend(ws, { type: 'init', devices });
    } catch (e) { /* non-fatal */ }

    ws.on('pong', () => { const m = clients.get(ws); if (m) m.isAlive = true; });
    ws.on('message', raw => { try { handleClientMsg(ws, JSON.parse(raw)); } catch (e) {} });
    ws.on('close',  () => clients.delete(ws));
    ws.on('error',  () => clients.delete(ws));
  });

  // Heartbeat every 30s
  setInterval(() => {
    for (const [ws, meta] of clients) {
      if (!meta.isAlive) { ws.terminate(); clients.delete(ws); continue; }
      meta.isAlive = false;
      ws.ping();
    }
  }, 30000);

  // Online/offline checker every 15s
  setInterval(checkOnlineStatus, 15000);

  console.log('[WS] WebSocket server ready');
}

function handleClientMsg(ws, msg) {
  const meta = clients.get(ws);
  if (!meta) return;
  if (msg.type === 'subscribe'     && Number.isInteger(msg.device_id)) meta.subscribedDevices.add(msg.device_id);
  if (msg.type === 'unsubscribe')  meta.subscribedDevices.delete(msg.device_id);
  if (msg.type === 'subscribe_all') { meta.subscribedDevices.clear(); meta.subscribedDevices.add('*'); }
}

function safeSend(ws, data) {
  try { if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(data)); }
  catch (e) { clients.delete(ws); }
}

function broadcast(msg) {
  const deviceId = msg.device_id;
  const isFleet  = !deviceId || ['device_created','device_removed','device_updated','device_online','device_offline'].includes(msg.type);

  for (const [ws, meta] of clients) {
    if (isFleet || meta.subscribedDevices.has(deviceId) || meta.subscribedDevices.has('*')) {
      safeSend(ws, msg);
    }
  }
}

async function checkOnlineStatus() {
  try {
    const devices = await db.getAllDevices();
    const now     = Date.now();
    for (const dev of devices) {
      const threshold = (dev.push_interval_s || 60) * 3 * 1000;
      const lastSeen  = dev.last_seen_at ? new Date(dev.last_seen_at).getTime() : 0;
      if (dev.status === 'online' && (now - lastSeen) >= threshold) {
        await db.markDeviceStatus(dev.id, 'offline');
        broadcast({ type: 'device_offline', device_id: dev.id, name: dev.name });
      }
    }
  } catch (e) { /* non-fatal */ }
}

module.exports = broadcast;
module.exports.init = init;
