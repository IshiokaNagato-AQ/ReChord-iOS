// ReChord backend — GNU GPL-3.0

import crypto from 'node:crypto';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));

export function loadConfig(env = process.env) {
  const jwtSecret = env.JWT_SECRET && env.JWT_SECRET.length >= 16
    ? env.JWT_SECRET
    : crypto.randomBytes(32).toString('hex');
  return {
    host: env.HOST || '127.0.0.1',
    port: Number(env.PORT || 8787),
    jwtSecret,
    jwtSecretEphemeral: !(env.JWT_SECRET && env.JWT_SECRET.length >= 16),
    tokenTtlSeconds: Number(env.TOKEN_TTL_SECONDS || 60 * 60 * 24 * 30),
    mediaTokenTtlSeconds: Number(env.MEDIA_TOKEN_TTL_SECONDS || 60 * 60 * 6),
    dbPath: env.DB_PATH || path.join(here, '..', 'data', 'rechord.db'),
    publicBaseUrl: (env.PUBLIC_BASE_URL || '').replace(/\/+$/, ''),
  };
}
