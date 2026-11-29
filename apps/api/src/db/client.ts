import { mkdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import type { PgDatabase, PgQueryResultHKT } from 'drizzle-orm/pg-core';
import * as schema from './schema.ts';

export type Db = PgDatabase<PgQueryResultHKT, typeof schema>;

export interface DbHandle {
  db: Db;
  close(): Promise<void>;
  /**
   * Run `fn` while holding a session advisory lock on a dedicated connection;
   * null when another session holds it. Pool-safe (lock and unlock share one
   * connection). Absent for PGlite, which has a single session.
   */
  tryLock?<T>(key: number, fn: () => Promise<T>): Promise<T | null>;
}

const migrationsFolder = fileURLToPath(new URL('./migrations', import.meta.url));

/**
 * DATABASE_URL set → node-postgres (real Postgres, e.g. Neon or docker-compose).
 * Otherwise → embedded PGlite: `dataDir` on disk, or in-memory when omitted (tests).
 * Migrations run on open.
 */
export async function openDb(opts: { url?: string; dataDir?: string } = {}): Promise<DbHandle> {
  if (opts.url) {
    const { Pool } = await import('pg');
    const { drizzle } = await import('drizzle-orm/node-postgres');
    const { migrate } = await import('drizzle-orm/node-postgres/migrator');
    const pool = new Pool({ connectionString: opts.url });
    const db = drizzle(pool, { schema });
    await migrate(db, { migrationsFolder });
    const tryLock = async <T>(key: number, fn: () => Promise<T>): Promise<T | null> => {
      const conn = await pool.connect();
      try {
        const r = await conn.query('select pg_try_advisory_lock($1) as locked', [key]);
        if (!r.rows[0]?.locked) return null;
        try {
          return await fn();
        } finally {
          await conn.query('select pg_advisory_unlock($1)', [key]);
        }
      } finally {
        conn.release();
      }
    };
    return { db: db as unknown as Db, close: () => pool.end(), tryLock };
  }
  const { PGlite } = await import('@electric-sql/pglite');
  const { drizzle } = await import('drizzle-orm/pglite');
  const { migrate } = await import('drizzle-orm/pglite/migrator');
  if (opts.dataDir) mkdirSync(opts.dataDir, { recursive: true });
  const client = opts.dataDir ? new PGlite(opts.dataDir) : new PGlite();
  const db = drizzle(client, { schema });
  await migrate(db, { migrationsFolder });
  return { db: db as unknown as Db, close: () => client.close() };
}
