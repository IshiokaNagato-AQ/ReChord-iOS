// ReChord backend — GNU GPL-3.0

import os from 'node:os';
import { loadConfig } from './config.js';
import { createServer } from './app.js';

const config = loadConfig();
const server = createServer({
  jwtSecret: config.jwtSecret,
  tokenTtlSeconds: config.tokenTtlSeconds,
  mediaTokenTtlSeconds: config.mediaTokenTtlSeconds,
  dbPath: config.dbPath,
  publicBaseUrl: config.publicBaseUrl,
});

function lanAddresses() {
  const addresses = [];
  for (const entries of Object.values(os.networkInterfaces())) {
    for (const entry of entries || []) {
      if (entry.family === 'IPv4' && !entry.internal) addresses.push(entry.address);
    }
  }
  return addresses;
}

server.listen(config.port, config.host, () => {
  const wildcard = config.host === '0.0.0.0' || config.host === '::';
  const address = wildcard ? '127.0.0.1' : config.host;
  console.log(`ReChord backend listening on http://${address}:${config.port} (plain HTTP, no HTTPS needed)`);
  if (wildcard) {
    const lan = lanAddresses();
    if (lan.length === 0) {
      console.log('No Wi-Fi/LAN address found. Connect to your home network to reach it from a phone.');
    }
    for (const ip of lan) {
      console.log(`On your home Wi-Fi: http://${ip}:${config.port}`);
    }
  }
  console.log(`Database: ${config.dbPath}`);
  if (config.jwtSecretEphemeral) {
    console.warn('JWT_SECRET is not set. Using a temporary secret; sessions reset on restart.');
  }
});
