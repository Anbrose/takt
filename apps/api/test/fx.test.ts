import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.ts';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { createFx } from '../src/services/fx.ts';

let handle: DbHandle;
let clock: Date;
let calls: string[];
let fail: boolean;
let day: string;

const fetcher = async (base: string) => {
  calls.push(base);
  if (fail) throw new Error('down');
  return { date: day, rates: { JPY: 23.757, USD: 0.14 } };
};

beforeEach(async () => {
  handle = await openDb();
  clock = new Date('2026-11-20T08:00:00Z');
  calls = [];
  fail = false;
  day = '2026-11-20';
});
afterEach(() => handle.close());

const make = () => createFx(handle.db, fetcher, () => clock);

describe('fx', () => {
  it('fetches then serves from cache', async () => {
    const fx = make();
    const a = await fx.rates('CNY');
    clock = new Date('2026-11-20T15:00:00Z');
    const b = await fx.rates('CNY');
    expect(calls).toHaveLength(1);
    expect(b).toEqual(a);
    expect(a.rates.CNY).toBe(1);
    expect(a.rates.JPY).toBe(23.757);
    expect(a.date).toBe('2026-11-20');
  });

  it('refetches after 12 h', async () => {
    const fx = make();
    await fx.rates('CNY');
    clock = new Date('2026-11-21T08:00:01Z');
    day = '2026-11-21';
    const b = await fx.rates('CNY');
    expect(calls).toHaveLength(2);
    expect(b.date).toBe('2026-11-21');
  });

  it('falls back to cache', async () => {
    const fx = make();
    await fx.rates('CNY');
    clock = new Date('2026-11-22T08:00:00Z');
    fail = true;
    const b = await fx.rates('CNY');
    expect(calls).toHaveLength(2);
    expect(b.date).toBe('2026-11-20');
    expect(b.rates.JPY).toBe(23.757);
  });

  it('503 without cache', async () => {
    fail = true;
    await expect(make().rates('CNY')).rejects.toMatchObject({ status: 503, code: 'fx_unavailable' });
  });

  it('outbound request carries only the code', async () => {
    await make().rates('CNY');
    expect(calls).toEqual(['CNY']);
  });
});

describe('GET /fx', () => {
  it('serves rates, rejects a bad base, 503 when unavailable', async () => {
    const app = buildApp({ db: handle.db, fx: make() });
    const ok = await app.inject({ method: 'GET', url: '/fx?base=CNY' });
    expect(ok.statusCode).toBe(200);
    expect(ok.json().rates.CNY).toBe(1);
    expect((await app.inject({ method: 'GET', url: '/fx?base=cny' })).statusCode).toBe(400);
    expect((await app.inject({ method: 'GET', url: '/fx' })).statusCode).toBe(400);
    expect(calls).toEqual(['CNY']);

    fail = true;
    const down = buildApp({ db: handle.db, fx: createFx(handle.db, fetcher, () => new Date('2030-01-01')) });
    // cached row is stale for the 2030 clock but exists, so USD (uncached) is the 503 case
    const r = await down.inject({ method: 'GET', url: '/fx?base=USD' });
    expect(r.statusCode).toBe(503);
    expect(r.json().error).toBe('fx_unavailable');
    await app.close();
    await down.close();
  });
});
