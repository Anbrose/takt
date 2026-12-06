import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { eq, sql } from 'drizzle-orm';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { buildApp } from '../src/app.ts';
import { projects, searchCache, taskWatches, tasks, watchItems, watchUsage } from '../src/db/schema.ts';
import { seedTrip } from '../src/db/seed.ts';
import { inRun, startTestRun } from './helpers.ts';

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

describe('watch routes', () => {
  const NOW = new Date('2026-12-01T00:00:00.000Z');
  const DAY = 86_400_000;
  let app: ReturnType<typeof buildApp>;
  let ids: Map<string, string>;
  /** The template's id, with the run's root: watches live on run tasks. */
  let project: { id: string; rootTaskId: string };
  let runId: string;
  /** Fixture key → template task id. */
  let tplIds: Map<string, string>;
  const id = (key: string) => ids.get(key)!;

  const make = (maxActive = 20) =>
    buildApp({
      db: handle.db,
      now: () => NOW,
      resolveOwner: (req) => (req.headers['x-test-owner'] as string) ?? 'local',
      watchLimits: { maxActive, monthlySearches: 1000, monthlyLlmCalls: 500 },
    });

  beforeEach(async () => {
    await handle.db.delete(projects);
    const seeded = await seedTrip(handle.db, 'local');
    app = make();
    const { run, runIds } = await startTestRun(app, handle.db, seeded.project.id, NOW);
    ids = inRun(seeded.ids, runIds);
    tplIds = seeded.ids;
    project = { id: seeded.project.id, rootTaskId: run.rootTaskId };
    runId = run.id;
  });
  afterEach(async () => {
    await app.close();
  });

  async function call(method: string, url: string, payload?: unknown, owner?: string) {
    const res = await app.inject({
      method: method as 'GET',
      url,
      ...(payload === undefined ? {} : { payload: payload as object }),
      headers: owner ? { 'x-test-owner': owner } : {},
    });
    return { status: res.statusCode, body: res.json() };
  }
  const startAt = (taskId: string, at: Date | null) =>
    call('PATCH', `/tasks/${taskId}`, { startsAt: at ? at.toISOString() : null });
  const watchOf = async (taskId: string) => (await call('GET', `/tasks/${taskId}/watch`)).body;

  it('suggests preset keywords without a watch', async () => {
    const osaka = await watchOf(id('osaka'));
    expect(osaka.watch).toBeNull();
    expect(osaka.presetKeywords).toEqual([
      '大阪府 · 关西',
      '中央区 · 大阪城公园',
      '此花区 · 樱岛',
      '中央区 · 难波',
      '港区 · 天保山',
      '北区 · 梅田',
      '浪速区 · 新世界',
      '天气',
    ]);
    const bare = await call('POST', `/tasks/${project.rootTaskId}/children`, { name: '空' });
    expect((await watchOf(bare.body.id)).presetKeywords).toEqual([]);
  });

  it('lists every watch with its project and level path', async () => {
    expect(await call('GET', '/watches')).toEqual({ status: 200, body: { items: [] } });
    const usj = id('usj');
    const osaka = id('osaka');
    await startAt(usj, new Date(NOW.getTime() + 3 * DAY));
    await startAt(osaka, new Date(NOW.getTime() + 2 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1d', keywords: ['a'] });
    await call('PUT', `/tasks/${osaka}/watch`, { lead: '1d', keywords: ['b'] });
    // An ended watch: its start moved into the past after it was set up.
    await startAt(usj, new Date(NOW.getTime() - DAY));
    const { status, body } = await call('GET', '/watches');
    expect(status).toBe(200);
    expect(body.items.map((i: { task: { id: string } }) => i.task.id)).toEqual([osaka, usj]);
    const crumbs = async (taskId: string) =>
      (await call('GET', `/tasks/${taskId}/children`)).body.breadcrumb.slice(1, -1).map((c: { name: string }) => c.name);
    expect(body.items[0]).toMatchObject({
      projectId: project.id,
      projectName: '日本旅行',
      runId,
      path: await crumbs(osaka),
      ended: false,
      task: { id: osaka, watch: { newCount: 0, paused: false } },
    });
    expect(body.items[1]).toMatchObject({ path: await crumbs(usj), ended: true });
    // A finished run's watches are ended.
    await call('PATCH', `/runs/${runId}`, { finished: true });
    expect((await call('GET', '/watches')).body.items.map((i: { ended: boolean }) => i.ended)).toEqual([true, true]);
    // Another owner sees none of them.
    expect((await call('GET', '/watches', undefined, 'someone')).body.items).toEqual([]);
  });

  it('validates PUT', async () => {
    const usj = id('usj');
    const put = (taskId: string, body: unknown) => call('PUT', `/tasks/${taskId}/watch`, body);
    expect(await put(usj, { lead: '1d', keywords: ['a'] })).toMatchObject({
      status: 409,
      body: { error: 'no_starts_at' },
    });
    expect((await put(project.rootTaskId, { lead: '1d', keywords: [] })).body.error).toBe('root_task');
    // A start in the past is as good as none.
    await startAt(usj, new Date(NOW.getTime() - 60_000));
    expect(await put(usj, { lead: '1d', keywords: ['a'] })).toMatchObject({
      status: 409,
      body: { error: 'no_starts_at' },
    });
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    const eleven = Array.from({ length: 11 }, (_, i) => `k${i}`);
    expect((await put(usj, { lead: '1d', keywords: eleven })).status).toBe(400);
    const ok = await put(usj, { lead: '1d', keywords: [' 大阪 ', '大阪'] });
    expect(ok.status).toBe(200);
    expect(ok.body.watch.keywords).toEqual(['大阪']);
    const [row] = await handle.db.select().from(taskWatches).where(eq(taskWatches.taskId, usj));
    expect(row!.keywords).toEqual(['大阪']);
  });

  it('follows startsAt and completion', async () => {
    const usj = id('usj');
    const starts = new Date(NOW.getTime() + 2 * DAY);
    await startAt(usj, starts);
    const on = await call('PUT', `/tasks/${usj}/watch`, { lead: '1d', keywords: ['大阪'] });
    expect(on.body.watch).toMatchObject({
      lead: '1d',
      // The 1d window has not opened yet.
      active: false,
      paused: false,
      nextCheckAt: new Date(starts.getTime() - DAY).toISOString(),
      lastCheckedAt: null,
      weather: null,
      items: [],
    });

    await startAt(usj, null);
    expect((await watchOf(usj)).watch).toMatchObject({
      active: false,
      nextCheckAt: null,
      lead: '1d',
      keywords: ['大阪'],
    });
    await startAt(usj, starts);
    expect((await watchOf(usj)).watch).toMatchObject({ active: false, nextCheckAt: expect.any(String) });
    // Inside the window: active.
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1m', keywords: ['大阪'] });
    expect((await watchOf(usj)).watch).toMatchObject({ active: true });

    await call('POST', `/tasks/${usj}/complete`);
    expect((await watchOf(usj)).watch).toMatchObject({ active: false, nextCheckAt: null });
    await call('DELETE', `/tasks/${usj}/complete`);
    expect((await watchOf(usj)).watch).toMatchObject({ active: true });
  });

  it('checks right away when a watch starts inside its window, and saves never postpone a check', async () => {
    const usj = id('usj');
    const starts = new Date(NOW.getTime() + 3 * DAY);
    await startAt(usj, starts);
    const next = async () => (await watchOf(usj)).watch.nextCheckAt;
    const put = (lead: string, keywords: string[]) => call('PUT', `/tasks/${usj}/watch`, { lead, keywords });

    // New watch inside the window: due now.
    await put('1m', ['大阪']);
    expect(await next()).toBe(NOW.toISOString());

    // After a check (lastCheckedAt set), an unchanged save keeps the earlier of existing and computed.
    const soon = new Date(NOW.getTime() + 60_000);
    await handle.db
      .update(taskWatches)
      .set({ lastCheckedAt: NOW, nextCheckAt: soon })
      .where(eq(taskWatches.taskId, usj));
    await put('1m', ['大阪']);
    expect(await next()).toBe(soon.toISOString());
    const later = new Date(NOW.getTime() + 2 * DAY);
    await handle.db.update(taskWatches).set({ nextCheckAt: later }).where(eq(taskWatches.taskId, usj));
    await put('1m', ['大阪']);
    expect(await next()).toBe(new Date(NOW.getTime() + 6 * 3_600_000).toISOString());

    // Changed keywords inside the window: due now.
    await handle.db.update(taskWatches).set({ nextCheckAt: soon }).where(eq(taskWatches.taskId, usj));
    await put('1m', ['大阪', 'USJ']);
    expect(await next()).toBe(NOW.toISOString());

    // Never checked yet: due now even when unchanged.
    await handle.db
      .update(taskWatches)
      .set({ lastCheckedAt: null, nextCheckAt: soon })
      .where(eq(taskWatches.taskId, usj));
    await put('1m', ['大阪', 'USJ']);
    expect(await next()).toBe(NOW.toISOString());

    // Window not open (1h lead, 3 days out): the window's opening.
    await put('1h', ['大阪', 'USJ']);
    expect(await next()).toBe(new Date(starts.getTime() - 3_600_000).toISOString());
  });

  it('a task edit keeps an earlier scheduled check', async () => {
    const usj = id('usj');
    await startAt(usj, new Date(NOW.getTime() + 3 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1m', keywords: ['大阪'] });
    // Due now; moving the start later must not push the pending check back.
    expect((await watchOf(usj)).watch.nextCheckAt).toBe(NOW.toISOString());
    await startAt(usj, new Date(NOW.getTime() + 5 * DAY));
    expect((await watchOf(usj)).watch.nextCheckAt).toBe(NOW.toISOString());
    // A start moved earlier pulls a later check in.
    const late = new Date(NOW.getTime() + 4 * DAY);
    await handle.db.update(taskWatches).set({ nextCheckAt: late }).where(eq(taskWatches.taskId, usj));
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    expect((await watchOf(usj)).watch.nextCheckAt).toBe(new Date(NOW.getTime() + 6 * 3_600_000).toISOString());
    // Clearing the start stops the watch.
    await startAt(usj, null);
    expect((await watchOf(usj)).watch.nextCheckAt).toBeNull();
  });

  it('re-derives completion when the tree changes', async () => {
    const usj = id('usj');
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1m', keywords: [] });
    await call('POST', `/tasks/${usj}/complete`);
    expect((await watchOf(usj)).watch.nextCheckAt).toBeNull();
    const child = await call('POST', `/tasks/${usj}/children`, { name: '排队' });
    expect((await watchOf(usj)).watch).toMatchObject({ active: true, nextCheckAt: expect.any(String) });
    await call('POST', `/tasks/${child.body.id}/complete`);
    expect((await watchOf(usj)).watch.nextCheckAt).toBeNull();
    const other = await call('POST', `/tasks/${usj}/children`, { name: '拍照' });
    expect((await watchOf(usj)).watch.nextCheckAt).not.toBeNull();
    await call('DELETE', `/tasks/${other.body.id}`);
    expect((await watchOf(usj)).watch.nextCheckAt).toBeNull();
  });

  it('caps enabled watches', async () => {
    await app.close();
    app = make(1);
    const starts = new Date(NOW.getTime() + 2 * DAY);
    for (const k of ['usj', 'castle']) await startAt(id(k), starts);
    expect((await call('PUT', `/tasks/${id('usj')}/watch`, { lead: '1d', keywords: [] })).status).toBe(200);
    expect((await call('PUT', `/tasks/${id('usj')}/watch`, { lead: '1h', keywords: [] })).status).toBe(200);
    expect(await call('PUT', `/tasks/${id('castle')}/watch`, { lead: '1d', keywords: [] })).toMatchObject({
      status: 409,
      body: { error: 'watch_limit' },
    });
    // Inactive watches (no future start, or done) do not use up the cap.
    await startAt(id('usj'), new Date(NOW.getTime() - DAY));
    expect((await call('PUT', `/tasks/${id('castle')}/watch`, { lead: '1d', keywords: [] })).status).toBe(200);
    await startAt(id('dotonbori'), new Date(NOW.getTime() - DAY));
    expect((await call('PUT', `/tasks/${id('dotonbori')}/watch`, { lead: '1d', keywords: [] })).body.error).toBe(
      'no_starts_at',
    );
    await startAt(id('kaiyukan'), starts);
    expect((await call('PUT', `/tasks/${id('kaiyukan')}/watch`, { lead: '1d', keywords: [] })).status).toBe(409);
    await call('POST', `/tasks/${id('castle')}/complete`);
    expect((await call('PUT', `/tasks/${id('kaiyukan')}/watch`, { lead: '1d', keywords: [] })).status).toBe(200);
  });

  it('hides watches from other owners', async () => {
    const usj = id('usj');
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1d', keywords: [] });
    const url = `/tasks/${usj}/watch`;
    expect((await call('GET', url, undefined, 'eve')).status).toBe(404);
    expect((await call('PUT', url, { lead: '1h', keywords: [] }, 'eve')).status).toBe(404);
    expect((await call('DELETE', url, undefined, 'eve')).status).toBe(404);
    expect((await call('POST', `${url}/seen`, undefined, 'eve')).status).toBe(404);
    expect((await watchOf(usj)).watch.lead).toBe('1d');
  });

  it('badges new items until seen; deleting the task drops the watch', async () => {
    const usj = id('usj');
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1d', keywords: ['大阪'] });
    await handle.db
      .update(taskWatches)
      .set({ lastViewedAt: new Date(NOW.getTime() - DAY) })
      .where(eq(taskWatches.taskId, usj));
    const item = (n: number) => ({
      taskId: usj,
      keyword: '大阪',
      summary: `s${n}`,
      url: `https://x.test/${n}`,
      source: 'x.test',
      foundAt: new Date(NOW.getTime() - n * 1000),
    });
    await handle.db.insert(watchItems).values([item(1), item(2)]);

    const usjRow = async () =>
      (await call('GET', `/tasks/${id('osaka')}/children`)).body.children.find((c: { id: string }) => c.id === usj);
    const osakaRow = async () =>
      (await call('GET', `/tasks/${project.rootTaskId}/children`)).body.children.find(
        (c: { id: string }) => c.id === id('osaka'),
      );
    expect((await usjRow()).watch).toEqual({ newCount: 2, paused: false });
    expect((await usjRow()).watchBelow).toBe(false);
    expect((await osakaRow()).watch).toBeNull();
    expect((await osakaRow()).watchBelow).toBe(true);
    expect((await call('GET', '/projects')).body.projects[0].watchNews).toBe(true);
    expect((await call('GET', `/projects/${project.id}`)).body.watchNews).toBe(true);
    const tree = (await call('GET', `/runs/${runId}/tree`)).body.tasks;
    expect(tree.find((t: { id: string }) => t.id === usj).watch.newCount).toBe(2);
    expect((await watchOf(usj)).watch.items.map((i: { summary: string; isNew: boolean }) => [i.summary, i.isNew])).toEqual([
      ['s1', true],
      ['s2', true],
    ]);

    const seen = await call('POST', `/tasks/${usj}/watch/seen`);
    expect(seen.status).toBe(200);
    expect(seen.body.watch.items.every((i: { isNew: boolean }) => !i.isNew)).toBe(true);
    expect((await usjRow()).watch).toEqual({ newCount: 0, paused: false });
    expect((await osakaRow()).watchBelow).toBe(false);
    expect((await call('GET', '/projects')).body.projects[0].watchNews).toBe(false);

    // Completing the watched step stops it; reopening it resumes.
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1m', keywords: ['大阪'] });
    expect((await watchOf(usj)).watch.active).toBe(true);
    await call('POST', `/tasks/${usj}/complete`);
    expect((await watchOf(usj)).watch).toMatchObject({ active: false, nextCheckAt: null });
    await call('DELETE', `/tasks/${usj}/complete`);
    expect((await watchOf(usj)).watch).toMatchObject({ active: true, nextCheckAt: expect.any(String) });

    // A copied run step cannot be deleted through the API; the cascade still holds.
    await handle.db.delete(tasks).where(eq(tasks.id, usj));
    expect(await handle.db.select().from(taskWatches)).toHaveLength(0);
    expect(await handle.db.select().from(watchItems)).toHaveLength(0);
  });

  it('template task cannot be watched', async () => {
    const res = await call('PUT', `/tasks/${tplIds.get('usj')}/watch`, { lead: '1d', keywords: [] });
    expect(res).toMatchObject({ status: 409, body: { error: 'template_only_in_run' } });
    expect(await handle.db.select().from(taskWatches)).toHaveLength(0);
  });

  it('skipping a watched step stops it', async () => {
    const usj = id('usj');
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1m', keywords: ['大阪'] });
    expect((await watchOf(usj)).watch).toMatchObject({ active: true, nextCheckAt: NOW.toISOString() });

    expect((await call('POST', `/tasks/${usj}/skip`)).status).toBe(200);
    expect((await watchOf(usj)).watch).toMatchObject({ active: false, nextCheckAt: null });
    await call('DELETE', `/tasks/${usj}/skip`);
    expect((await watchOf(usj)).watch).toMatchObject({ active: true, nextCheckAt: expect.any(String) });

    // Skipping the stage above skips the step too.
    await call('POST', `/tasks/${id('osaka')}/skip`);
    expect((await watchOf(usj)).watch).toMatchObject({ active: false, nextCheckAt: null });
    await call('DELETE', `/tasks/${id('osaka')}/skip`);
    expect((await watchOf(usj)).watch).toMatchObject({ active: true, nextCheckAt: expect.any(String) });

    // A skipped step's watch does not use up the cap.
    await app.close();
    app = make(1);
    await call('POST', `/tasks/${usj}/skip`);
    await startAt(id('castle'), new Date(NOW.getTime() + 2 * DAY));
    expect((await call('PUT', `/tasks/${id('castle')}/watch`, { lead: '1d', keywords: [] })).status).toBe(200);
  });

  it('retime recomputes next check', async () => {
    const usj = id('usj');
    const starts = new Date(NOW.getTime() + 3 * DAY);
    await startAt(usj, starts);
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1h', keywords: ['大阪'] });
    expect((await watchOf(usj)).watch.nextCheckAt).toBe(new Date(starts.getTime() - 3_600_000).toISOString());

    // The run starts a day later: the fixed step moves with it, and so does its check.
    const res = await call('PATCH', `/runs/${runId}`, { startsAt: new Date(NOW.getTime() + DAY).toISOString() });
    expect(res.status).toBe(200);
    const moved = new Date(starts.getTime() + DAY);
    const [row] = await handle.db.select().from(tasks).where(eq(tasks.id, usj));
    expect(row!.startsAt).toEqual(moved);
    expect((await watchOf(usj)).watch.nextCheckAt).toBe(new Date(moved.getTime() - 3_600_000).toISOString());
  });

  it('lights only the run with unseen news, and only while it is active', async () => {
    const usj = id('usj');
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1m', keywords: ['大阪'] });
    await handle.db
      .update(taskWatches)
      .set({ lastViewedAt: new Date(NOW.getTime() - DAY) })
      .where(eq(taskWatches.taskId, usj));
    await handle.db.insert(watchItems).values({
      taskId: usj,
      keyword: '大阪',
      summary: 's',
      url: 'https://x.test/1',
      source: 'x.test',
      foundAt: NOW,
    });
    const sibling = (await startTestRun(app, handle.db, project.id, NOW)).run.id;

    const news = async () => {
      const list = (await call('GET', `/projects/${project.id}/runs`)).body;
      const all = [...list.active, ...list.finished] as { id: string; watchNews: boolean }[];
      return Object.fromEntries(all.map((r) => [r.id === runId ? 'run' : 'sibling', r.watchNews]));
    };
    expect(await news()).toEqual({ run: true, sibling: false });
    expect((await call('GET', `/runs/${runId}`)).body.run.watchNews).toBe(true);
    expect((await call('GET', `/runs/${sibling}`)).body.run.watchNews).toBe(false);
    expect((await call('GET', `/projects/${project.id}`)).body.watchNews).toBe(true);

    // Finished: no dot anywhere, items still readable, nothing scheduled.
    expect((await call('PATCH', `/runs/${runId}`, { finished: true })).status).toBe(200);
    expect(await news()).toEqual({ run: false, sibling: false });
    expect((await call('GET', `/runs/${runId}`)).body.run.watchNews).toBe(false);
    expect((await call('GET', `/projects/${project.id}`)).body.watchNews).toBe(false);
    expect((await call('GET', '/projects')).body.projects[0].watchNews).toBe(false);
    const view = (await watchOf(usj)).watch;
    expect(view).toMatchObject({ active: false, nextCheckAt: null });
    expect(view.items.map((i: { summary: string; isNew: boolean }) => [i.summary, i.isNew])).toEqual([['s', true]]);

    // Reopened: the dot and the schedule come back.
    await call('PATCH', `/runs/${runId}`, { finished: false });
    expect(await news()).toEqual({ run: true, sibling: false });
    expect((await watchOf(usj)).watch).toMatchObject({ active: true, nextCheckAt: expect.any(String) });
  });

  it('a finished run\'s watches do not use up the cap', async () => {
    await app.close();
    app = make(1);
    const starts = new Date(NOW.getTime() + 2 * DAY);
    await startAt(id('usj'), starts);
    expect((await call('PUT', `/tasks/${id('usj')}/watch`, { lead: '1d', keywords: [] })).status).toBe(200);
    const other = await startTestRun(app, handle.db, project.id, NOW);
    const usj2 = other.runIds.get(tplIds.get('usj')!)!;
    await startAt(usj2, starts);
    expect((await call('PUT', `/tasks/${usj2}/watch`, { lead: '1d', keywords: [] })).body.error).toBe('watch_limit');
    await call('PATCH', `/runs/${runId}`, { finished: true });
    expect((await call('PUT', `/tasks/${usj2}/watch`, { lead: '1d', keywords: [] })).status).toBe(200);
  });

  it('reports paused when the monthly budget is spent; DELETE stops watching', async () => {
    const usj = id('usj');
    await startAt(usj, new Date(NOW.getTime() + 2 * DAY));
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1d', keywords: ['大阪'] });
    await handle.db.insert(watchUsage).values({ ownerId: 'local', month: '2026-12', searches: 1000 });
    expect((await watchOf(usj)).watch.paused).toBe(true);
    const usjBadge = async () =>
      (await call('GET', `/tasks/${id('osaka')}/children`)).body.children.find((c: { id: string }) => c.id === usj)
        .watch;
    // The 1d window is not open yet: the row shows no pause.
    expect(await usjBadge()).toEqual({ newCount: 0, paused: false });
    await call('PUT', `/tasks/${usj}/watch`, { lead: '1m', keywords: ['大阪'] });
    expect(await usjBadge()).toEqual({ newCount: 0, paused: true });
    const off = await call('DELETE', `/tasks/${usj}/watch`);
    expect(off.body.watch).toBeNull();
    expect(off.body.presetKeywords).toEqual(['此花区 · 樱岛', '天气']);
    expect(await handle.db.select().from(taskWatches)).toHaveLength(0);
  });
});

describe('internal watch tick', () => {
  const make = (token: string | null = 'secret') =>
    buildApp({ db: handle.db, now: () => new Date('2026-12-01T00:00:00.000Z'), watchTickToken: token });
  const tick = (app: ReturnType<typeof buildApp>, headers: Record<string, string> = {}) =>
    app.inject({ method: 'POST', url: '/internal/watch/tick', headers });

  it('rejects a missing or wrong token', async () => {
    const app = make();
    expect((await tick(app)).statusCode).toBe(401);
    expect((await tick(app, { 'x-watch-token': 'wrong' })).statusCode).toBe(401);
    expect((await tick(app, { 'x-watch-token': 'secret-and-more' })).statusCode).toBe(401);
  });

  it('runs a tick with the right token', async () => {
    const res = await tick(make(), { 'x-watch-token': 'secret' });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ checked: 0, skipped: 0 });
  });

  it('is disabled (404) when no token is configured', async () => {
    const res = await tick(make(null), { 'x-watch-token': 'secret' });
    expect(res.statusCode).toBe(404);
  });

  it('returns busy without ticking when the advisory lock is held', async () => {
    const real = handle.db.execute.bind(handle.db);
    const spy = vi.spyOn(handle.db, 'execute').mockImplementation(((q: never) => {
      return real(q);
    }) as never);
    spy.mockImplementationOnce((async () => ({ rows: [{ locked: false }] })) as never);
    const app = make();
    const res = await tick(app, { 'x-watch-token': 'secret' });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ checked: 0, skipped: 0, busy: true });
    spy.mockRestore();
  });

  it('does not unlock or tick when busy, and ticks again once free', async () => {
    const calls: string[] = [];
    const app = buildApp({
      db: handle.db,
      watchTickToken: 'secret',
      tickLock: async (fn) => {
        calls.push('lock');
        return calls.length === 1 ? null : fn();
      },
    });
    expect((await tick(app, { 'x-watch-token': 'secret' })).json()).toEqual({ checked: 0, skipped: 0, busy: true });
    expect((await tick(app, { 'x-watch-token': 'secret' })).json()).toEqual({ checked: 0, skipped: 0 });
  });

  it('takes a real advisory lock and releases it afterwards', async () => {
    const res = await tick(make(), { 'x-watch-token': 'secret' });
    expect(res.statusCode).toBe(200);
    const r = (await handle.db.execute(sql`select count(*)::int as n from pg_locks where locktype = 'advisory'`)) as {
      rows: unknown[];
    };
    expect(r.rows[0]).toEqual({ n: 0 });
  });
});
