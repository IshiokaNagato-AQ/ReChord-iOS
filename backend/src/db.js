// ReChord backend — GNU GPL-3.0

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';

export function openDatabase(dbPath) {
  if (dbPath !== ':memory:') {
    fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  }
  const db = new DatabaseSync(dbPath);
  db.exec(`
    CREATE TABLE IF NOT EXISTS users (
      id TEXT PRIMARY KEY,
      email TEXT NOT NULL UNIQUE,
      password_hash TEXT NOT NULL,
      display_name TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );
  `);

  const insertUser = db.prepare(
    'INSERT INTO users (id, email, password_hash, display_name, created_at) VALUES (?, ?, ?, ?, ?)'
  );
  const selectByEmail = db.prepare('SELECT * FROM users WHERE email = ?');
  const selectById = db.prepare('SELECT * FROM users WHERE id = ?');

  return {
    raw: db,
    close() {
      db.close();
    },
    createUser({ email, passwordHash, displayName }) {
      const id = crypto.randomUUID();
      insertUser.run(id, email, passwordHash, displayName, Date.now());
      return { id, email, display_name: displayName, created_at: Date.now() };
    },
    findUserByEmail(email) {
      return selectByEmail.get(email) || null;
    },
    findUserById(id) {
      return selectById.get(id) || null;
    },
  };
}

export function publicUser(row) {
  return {
    id: row.id,
    email: row.email,
    displayName: row.display_name,
  };
}
