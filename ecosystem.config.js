// ================================================================
//  Trace 24*7 — PM2 Ecosystem Config
//  Start with: pm2 start ecosystem.config.js
//  Save state: pm2 save && pm2 startup
// ================================================================
module.exports = {
  apps: [
    {
      name: 'trace247',
      script: './server.js',
      cwd: __dirname + '/server',
      instances: 1,
      autorestart: true,
      watch: false,
      max_memory_restart: '512M',
      restart_delay: 3000,
      env: {
        NODE_ENV: 'production',
        PORT: 4000,
        DB_PATH: './data/trace247.db',
        KEEP_DAYS: 60,
        SELF_MONITOR: 'true',
      },
      // Load .env if present
      env_file: '.env',
      error_file: './logs/trace247-error.log',
      out_file:   './logs/trace247-out.log',
      log_date_format: 'YYYY-MM-DD HH:mm:ss',
    }
  ]
};
