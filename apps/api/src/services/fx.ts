import { desc, eq } from 'drizzle-orm';
import type { Db } from '../db/client.ts';
import { fxRates } from '../db/schema.ts';
import { HttpError } from '../http.ts';

export interface Rates {
  base: string;
  date: string;
  rates: Record<string, number>;
}
export type FxFetcher = (base: string) => Promise<{ date: string; rates: Record<string, number> }>;
export interface Fx {
  rates(base: string): Promise<Rates>;
}

const FRESH_MS = 12 * 60 * 60 * 1000;

/** Frankfurter-style source: GET `${url}?base=XXX`. Only the currency code leaves the server. */
export function httpFetcher(url: string): FxFetcher {
  return async (base) => {
    const res = await fetch(`${url}?base=${encodeURIComponent(base)}`, { signal: AbortSignal.timeout(8000) });
    if (!res.ok) throw new Error(`fx source responded ${res.status}`);
    const body = (await res.json()) as { date?: string; rates?: Record<string, number> };
    if (typeof body.date !== 'string' || !body.rates) throw new Error('fx source: unexpected shape');
    return { date: body.date, rates: body.rates };
  };
}

export function createFx(db: Db, fetcher: FxFetcher, now: () => Date): Fx {
  const view = (r: { base: string; date: string; rates: Record<string, number> }): Rates => ({
    base: r.base,
    date: r.date,
    rates: { ...r.rates, [r.base]: 1 },
  });

  return {
    async rates(base) {
      const [cached] = await db
        .select()
        .from(fxRates)
        .where(eq(fxRates.base, base))
        .orderBy(desc(fxRates.fetchedAt))
        .limit(1);
      if (cached && now().getTime() - cached.fetchedAt.getTime() < FRESH_MS) return view(cached);
      try {
        const got = await fetcher(base);
        const row = { base, date: got.date, rates: got.rates, fetchedAt: now() };
        await db
          .insert(fxRates)
          .values(row)
          .onConflictDoUpdate({ target: [fxRates.base, fxRates.date], set: { rates: row.rates, fetchedAt: row.fetchedAt } });
        return view(row);
      } catch {
        if (cached) return view(cached);
        throw new HttpError(503, 'fx_unavailable', 'Exchange rates are unavailable');
      }
    },
  };
}
