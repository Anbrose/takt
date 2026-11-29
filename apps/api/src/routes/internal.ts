import { timingSafeEqual } from 'node:crypto';
import { sql } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import type { Db } from '../db/client.ts';
import { HttpError } from '../http.ts';
import { runTick, type WatchAppCtx } from '../services/watch-tick.ts';

/** Fixed key for the "one tick at a time" advisory lock. */
export const TICK_LOCK_KEY = 7_403_001;

function sameToken(given: unknown, expected: string): boolean {
  if (typeof given !== 'string') return false;
  const a = Buffer.from(given);
  const b = Buffer.from(expected);
  return a.length === b.length && timingSafeEqual(a, b);
}

export type TickLock = <T>(fn: () => Promise<T>) => Promise<T | null>;

/** Session advisory lock on the app's own db; fine for PGlite (one session) and tests. */
export function sessionTickLock(db: Db): TickLock {
  return async (fn) => {
    const got = (await db.execute(sql`select pg_try_advisory_lock(${TICK_LOCK_KEY}) as locked`)) as {
      rows: { locked?: boolean }[];
    };
    if (!got.rows[0]?.locked) return null;
    try {
      return await fn();
    } finally {
      await db.execute(sql`select pg_advisory_unlock(${TICK_LOCK_KEY})`);
    }
  };
}

/** Not part of the public contract. Cloud Scheduler calls it with a shared secret; ticks never overlap. */
export function internalRoutes(
  app: FastifyInstance,
  db: Db,
  watch: WatchAppCtx,
  token: string | undefined,
  lock: TickLock = sessionTickLock(db),
) {
  app.post('/internal/watch/tick', async (req) => {
    if (!token) throw new HttpError(404, 'not_found');
    if (!sameToken(req.headers['x-watch-token'], token)) throw new HttpError(401, 'unauthorized');
    const done = await lock(() =>
      runTick({
        db,
        limits: watch.limits,
        now: watch.now(),
        searcher: watch.searcher,
        summarizer: watch.summarizer,
        weather: watch.weather,
      }),
    );
    return done ?? { checked: 0, skipped: 0, busy: true };
  });
}
