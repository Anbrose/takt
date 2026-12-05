import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { sql } from 'drizzle-orm';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { seedTrip } from '../src/db/seed.ts';

let handle: DbHandle;

beforeEach(async () => {
  handle = await openDb();
  await seedTrip(handle.db, 'local');
});
afterEach(async () => {
  await handle.close();
});

const count = async (query: string) => {
  const res = (await handle.db.execute(sql.raw(query))) as { rows: { n: string | number }[] };
  return Number(res.rows[0]!.n);
};

describe('migration', () => {
  it('a seeded project still has exactly one template root and no runs', async () => {
    expect(await count('select count(*) as n from runs')).toBe(0);
    expect(await count('select count(*) as n from tasks where parent_id is null')).toBe(1);
  });
});
