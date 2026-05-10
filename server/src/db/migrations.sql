-- ================================================================
--  Trace 24*7 — MySQL Migration
--  MIT License — Copyright (c) 2024 Sahil Shaikh
--  itzmesahilshaikh@gmail.com
-- ================================================================

SET NAMES utf8mb4;
SET time_zone = '+00:00';

-- ── Devices ───────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS devices (
  id               INT UNSIGNED    NOT NULL AUTO_INCREMENT,
  name             VARCHAR(64)     NOT NULL,
  token_hash       VARCHAR(255)    NOT NULL,
  status           ENUM('online','offline') NOT NULL DEFAULT 'offline',
  push_interval_s  INT UNSIGNED    NOT NULL DEFAULT 60,
  tags             JSON            NOT NULL,
  pinned           TINYINT(1)      NOT NULL DEFAULT 0,
  is_self          TINYINT(1)      NOT NULL DEFAULT 0,
  last_seen_at     DATETIME(3)     NULL,
  created_at       DATETIME(3)     NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  UNIQUE KEY uq_devices_name (name)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ── Device system info ────────────────────────────────────────
CREATE TABLE IF NOT EXISTS device_sysinfo (
  id           INT UNSIGNED  NOT NULL AUTO_INCREMENT,
  device_id    INT UNSIGNED  NOT NULL,
  os           VARCHAR(255)  NULL,
  cpu_model    VARCHAR(255)  NULL,
  cpu_cores    SMALLINT UNSIGNED NULL,
  mem_total_mb INT UNSIGNED  NULL,
  gpu_count    SMALLINT UNSIGNED NOT NULL DEFAULT 0,
  gpu_models   JSON          NOT NULL,
  recorded_at  DATETIME(3)   NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  KEY idx_sysinfo_device (device_id),
  CONSTRAINT fk_sysinfo_device FOREIGN KEY (device_id) REFERENCES devices (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ── Core metrics time-series ──────────────────────────────────
CREATE TABLE IF NOT EXISTS metrics (
  id           BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  device_id    INT UNSIGNED    NOT NULL,
  ts           DATETIME(3)     NOT NULL,
  cpu_pct      FLOAT           NULL,
  mem_used_mb  INT UNSIGNED    NULL,
  mem_total_mb INT UNSIGNED    NULL,
  mem_pct      FLOAT           NULL,
  net_rx_mb    FLOAT           NOT NULL DEFAULT 0,
  net_tx_mb    FLOAT           NOT NULL DEFAULT 0,
  uptime_s     INT UNSIGNED    NULL,
  PRIMARY KEY (id),
  KEY idx_metrics_device_ts (device_id, ts),
  KEY idx_metrics_ts (ts),
  CONSTRAINT fk_metrics_device FOREIGN KEY (device_id) REFERENCES devices (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ── Per-mount disk metrics ────────────────────────────────────
CREATE TABLE IF NOT EXISTS disk_metrics (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  device_id   INT UNSIGNED    NOT NULL,
  ts          DATETIME(3)     NOT NULL,
  mount_point VARCHAR(255)    NOT NULL,
  used_gb     FLOAT           NOT NULL,
  total_gb    FLOAT           NOT NULL,
  pct         FLOAT           NOT NULL,
  PRIMARY KEY (id),
  KEY idx_disk_device_ts (device_id, ts),
  CONSTRAINT fk_disk_device FOREIGN KEY (device_id) REFERENCES devices (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ── Per-GPU metrics ───────────────────────────────────────────
CREATE TABLE IF NOT EXISTS gpu_metrics (
  id           BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
  device_id    INT UNSIGNED     NOT NULL,
  ts           DATETIME(3)      NOT NULL,
  gpu_index    TINYINT UNSIGNED NOT NULL,
  util_pct     FLOAT            NULL,
  mem_used_mb  INT UNSIGNED     NULL,
  mem_total_mb INT UNSIGNED     NULL,
  mem_pct      FLOAT            NULL,
  temp_c       SMALLINT         NULL,
  power_w      FLOAT            NULL,
  PRIMARY KEY (id),
  KEY idx_gpu_device_ts (device_id, ts),
  CONSTRAINT fk_gpu_device FOREIGN KEY (device_id) REFERENCES devices (id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ── Audit log ─────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS audit_log (
  id         INT UNSIGNED NOT NULL AUTO_INCREMENT,
  action     VARCHAR(64)  NOT NULL,
  device_id  INT UNSIGNED NULL,
  detail     TEXT         NULL,
  created_at DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  PRIMARY KEY (id),
  KEY idx_audit_device (device_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ── Dashboard sessions ────────────────────────────────────────
CREATE TABLE IF NOT EXISTS sessions (
  id         INT UNSIGNED NOT NULL AUTO_INCREMENT,
  token_hash VARCHAR(64)  NOT NULL,
  created_at DATETIME(3)  NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  expires_at DATETIME(3)  NOT NULL,
  PRIMARY KEY (id),
  UNIQUE KEY uq_session_token (token_hash),
  KEY idx_session_expires (expires_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
