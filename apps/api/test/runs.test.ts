import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { sql } from 'drizzle-orm';
import { buildApp } from '../src/app.ts';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { runs, tasks } from '../src/db/schema.ts';
import { seedTrip } from '../src/db/seed.ts';

let handle: DbHandle;
let projectId: string;

beforeEach(async () => {
  handle = await openDb();
  projectId = (await seedTrip(handle.db, 'local')).project.id;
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

describe('trees', () => {
  it('template tree ignores run rows', async () => {
    const app = buildApp({ db: handle.db, resolveOwner: () => 'local' });
    try {
      const tree = async () =>
        (await app.inject({ method: 'GET', url: `/projects/${projectId}/tree` })).json();
      const before = await tree();
      for (const name of ['run A', 'run B']) {
        const [run] = await handle.db.insert(runs).values({ projectId, name }).returning();
        const [runRoot] = await handle.db
          .insert(tasks)
          .values({ projectId, runId: run!.id, parentId: null, position: 0, name, short: name })
          .returning();
        await handle.db
          .insert(tasks)
          .values({
            projectId,
            runId: run!.id,
            parentId: runRoot!.id,
            position: 0,
            name: '一步',
            short: '一步',
          });
      }
      const after = await tree();
      expect(after.tasks).toHaveLength(before.tasks.length);
      expect(after).toEqual(before);
    } finally {
      await app.close();
    }
  });
});
