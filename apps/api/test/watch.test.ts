import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { eq } from 'drizzle-orm';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { searchCache, taskWatches, tasks, watchItems, watchUsage } from '../src/db/schema.ts';
import { seedTrip } from '../src/db/seed.ts';

let handle: DbHandle;
let taskId: string;

beforeEach(async () => {
  handle = await openDb();
  const seeded = await seedTrip(handle.db, 'local');
  taskId = [...seeded.ids.values()][0]!;
});
afterEach(async () => {
  await handle.close();
});

describe('watch schema', () => {
  it('stores a watch, dedupes items by url and cascades with the task', async () => {
    const { db } = handle;
    await db.insert(taskWatches).values({ taskId, lead: '1d', keywords: ['a', 'b'] });
    const row = (await db.select().from(taskWatches))[0]!;
    expect(row.keywords).toEqual(['a', 'b']);
    expect(row.lastViewedAt).toBeInstanceOf(Date);

    const item = { taskId, keyword: 'a', summary: 's', url: 'https://x.test/1', source: 'x', foundAt: new Date() };
    await db.insert(watchItems).values(item);
    await expect(db.insert(watchItems).values(item)).rejects.toThrow();

    await db.delete(tasks).where(eq(tasks.id, taskId));
    expect(await db.select().from(taskWatches)).toHaveLength(0);
    expect(await db.select().from(watchItems)).toHaveLength(0);

    await db.insert(watchUsage).values({ ownerId: 'local', month: '2026-11' });
    expect((await db.select().from(watchUsage))[0]).toMatchObject({ searches: 0, llmCalls: 0 });
    await db.insert(searchCache).values({ key: 'k', results: [], fetchedAt: new Date() });
    expect(await db.select().from(searchCache)).toHaveLength(1);
  });

  it('rejects an unknown lead', async () => {
    await expect(handle.db.insert(taskWatches).values({ taskId, lead: '2h' as never, keywords: [] })).rejects.toThrow();
  });
});
