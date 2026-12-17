// ReChord backend — GNU GPL-3.0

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

server.listen(config.port, config.host, () => {
  console.log(`ReChord backend listening on http://${config.host}:${config.port}`);
  console.log(`Database: ${config.dbPath}`);
  if (config.jwtSecretEphemeral) {
    console.warn('JWT_SECRET is not set. Using a temporary secret; sessions reset on restart.');
  }
});
