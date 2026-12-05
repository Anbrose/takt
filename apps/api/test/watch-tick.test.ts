import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { eq } from 'drizzle-orm';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { buildApp } from '../src/app.ts';
import { runs, taskWatches, tasks, watchItems, watchUsage } from '../src/db/schema.ts';
import { seedTrip } from '../src/db/seed.ts';
import { runTick } from '../src/services/watch-tick.ts';
import { nextCheckAt } from '../src/services/watch-rules.ts';
import type { WatchLimits } from '../src/services/watch-view.ts';
import { FakeSearcher, type SearchHit } from '../src/watch/search.ts';
import { FakeSummarizer } from '../src/watch/summarizer.ts';
import { FakeWeather, type Forecast } from '../src/watch/weather.ts';
import { inRun, startTestRun } from './helpers.ts';

const NOW = new Date('2026-11-29T12:00:00.000Z');
const MIN = 60_000;
const DAY = 86_400_000;
const LIMITS: WatchLimits = { maxActive: 20, monthlySearches: 1000, monthlyLlmCalls: 500 };

const hit = (n: number | string, over: Partial<SearchHit> = {}): SearchHit => ({
  url: `https://news.test/${n}`,
  title: `t${n}`,
  snippet: `s${n}`,
  source: 'news.test',
  publishedAt: '2026-11-29T10:00:00',
  ...over,
});

let handle: DbHandle;
let app: ReturnType<typeof buildApp>;
let ids: Map<string, string>;
let clock: Date;
let runRoot: string;
let runId: string;
let projectId: string;
const id = (key: string) => ids.get(key)!;

beforeEach(async () => {
  handle = await openDb();
  const seeded = await seedTrip(handle.db, 'local');
  clock = NOW;
  app = buildApp({
    db: handle.db,
    now: () => clock,
    watchLimits: LIMITS,
    searcher: new FakeSearcher(),
    summarizer: new FakeSummarizer(),
    weather: new FakeWeather(),
  });
  // Watches live on run tasks: every fixture key points at the run's copy.
  const { run, runIds } = await startTestRun(app, handle.db, seeded.project.id, NOW);
  ids = inRun(seeded.ids, runIds);
  runRoot = run.rootTaskId;
  runId = run.id;
  projectId = seeded.project.id;
});
afterEach(async () => {
  await app.close();
  await handle.close();
});

async function call(method: string, url: string, payload?: unknown) {
  const res = await app.inject({
    method: method as 'GET',
    url,
    ...(payload === undefined ? {} : { payload: payload as object }),
  });
  return { status: res.statusCode, body: res.json() };
}

/** Watches the task (lead 1m) starting `startsIn` from NOW and makes it due at `dueAt`. */
async function watch(key: string, keywords: string[], startsIn = 3 * DAY, dueAt = NOW) {
  const starts = new Date(NOW.getTime() + startsIn);
  expect((await call('PATCH', `/tasks/${id(key)}`, { startsAt: starts.toISOString() })).status).toBe(200);
  expect((await call('PUT', `/tasks/${id(key)}/watch`, { lead: '1m', keywords })).status).toBe(200);
  await due(key, dueAt);
  return starts;
}
const due = (key: string, at: Date = NOW) =>
  handle.db.update(taskWatches).set({ nextCheckAt: at }).where(eq(taskWatches.taskId, id(key)));
const watchRow = async (key: string) =>
  (await handle.db.select().from(taskWatches).where(eq(taskWatches.taskId, id(key))))[0]!;
const itemsOf = (key: string) => handle.db.select().from(watchItems).where(eq(watchItems.taskId, id(key)));
/** Marks every item found at NOW as unseen. */
const unseen = (key: string) =>
  handle.db
    .update(taskWatches)
    .set({ lastViewedAt: new Date(NOW.getTime() - DAY) })
    .where(eq(taskWatches.taskId, id(key)));
const usjRow = async () =>
  (await call('GET', `/tasks/${id('osaka')}/children`)).body.children.find((c: { id: string }) => c.id === id('usj'));
const usage = async () => (await handle.db.select().from(watchUsage))[0];

function providers(hits: SearchHit[] | Error = [hit(1), hit(2)], result?: { index: number; summary: string }[]) {
  return {
    searcher: new FakeSearcher(hits),
    summarizer: new FakeSummarizer(result ?? null),
    weather: new FakeWeather(),
  };
}
const tick = (p: ReturnType<typeof providers>, over: { now?: Date; maxTasks?: number; limits?: WatchLimits } = {}) =>
  runTick({ db: handle.db, ...p, limits: LIMITS, now: NOW, ...over });

describe('runTick', () => {
  it('searches, summarises once, stores items and advances the watch', async () => {
    const starts = await watch('usj', ['大阪']);
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 1, skipped: 0 });

    expect(p.searcher.calls).toEqual([{ query: '大阪', freshness: 'pw' }]);
    expect(p.summarizer.calls).toHaveLength(1);
    expect(p.summarizer.calls[0]!.task).toEqual({
      name: expect.any(String),
      place: '此花区 · 樱岛',
      startsAtLocal: '2026-12-02 20:00',
    });
    expect(p.summarizer.calls[0]!.hits.map((h) => h.keyword)).toEqual(['大阪', '大阪']);
    const items = await itemsOf('usj');
    expect(items).toHaveLength(2);
    expect(items.find((i) => i.url === 'https://news.test/1')).toMatchObject({
      keyword: '大阪',
      summary: 't1',
      source: 'news.test',
      publishedAt: new Date('2026-11-29T10:00:00Z'),
      foundAt: NOW,
    });
    const row = await watchRow('usj');
    expect(row.lastCheckedAt).toEqual(NOW);
    expect(row.nextCheckAt).toEqual(nextCheckAt(NOW, starts, '1m', false));
    expect(await usage()).toMatchObject({ ownerId: 'local', month: '2026-11', searches: 1, llmCalls: 1 });
    expect(p.weather.calls).toHaveLength(0);
  });

  it('reuses the cache within an hour and skips the LLM when nothing is new', async () => {
    await watch('usj', ['大阪']);
    const p = providers();
    await tick(p);
    const later = new Date(NOW.getTime() + 30 * MIN);
    await due('usj', later);
    expect(await tick(p, { now: later })).toEqual({ checked: 1, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(1);
    expect(p.summarizer.calls).toHaveLength(1);
    expect(await itemsOf('usj')).toHaveLength(2);
    expect(await usage()).toMatchObject({ searches: 1, llmCalls: 1 });

    // After an hour the cache is stale; the watch has been checked, so past-day freshness.
    const hourLater = new Date(NOW.getTime() + 61 * MIN);
    await due('usj', hourLater);
    await tick(p, { now: hourLater });
    expect(p.searcher.calls).toEqual([
      { query: '大阪', freshness: 'pw' },
      { query: '大阪', freshness: 'pd' },
    ]);
    expect(p.summarizer.calls).toHaveLength(1);
  });

  it('shares one search between tasks with the same keyword', async () => {
    await watch('usj', ['大阪']);
    await watch('castle', [' 大阪']);
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 2, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(1);
    expect(await itemsOf('usj')).toHaveLength(2);
    expect(await itemsOf('castle')).toHaveLength(2);
  });

  it('stores only valid indexes the summariser returned', async () => {
    await watch('usj', ['大阪']);
    const p = providers([hit(1), hit(2)], [
      { index: 5, summary: 'out of range' },
      { index: 1, summary: '第二条' },
    ]);
    await tick(p);
    const items = await itemsOf('usj');
    expect(items.filter((i) => !i.hidden).map((i) => [i.url, i.summary])).toEqual([['https://news.test/2', '第二条']]);
  });

  it('keeps dropped and empty summaries as hidden rows so they are never re-sent or shown', async () => {
    await watch('usj', ['大阪']);
    const p = providers([hit(1), hit(2), hit(3)], [
      { index: 1, summary: '第二条' },
      { index: 2, summary: '  ' },
    ]);
    await tick(p);
    const rows = await itemsOf('usj');
    expect(rows.map((i) => [i.url, i.summary, i.hidden]).sort()).toEqual([
      ['https://news.test/1', '', true],
      ['https://news.test/2', '第二条', false],
      ['https://news.test/3', '', true],
    ]);

    // Cache expired, same hits: nothing is new, so no LLM call.
    const later = new Date(NOW.getTime() + 61 * MIN);
    await due('usj', later);
    await tick(p, { now: later });
    expect(p.searcher.calls).toHaveLength(2);
    expect(p.summarizer.calls).toHaveLength(1);
    expect(await usage()).toMatchObject({ searches: 2, llmCalls: 1 });

    // Hidden rows are left out of the view, the badge, watchBelow and watchNews.
    await unseen('usj');
    const view = (await call('GET', `/tasks/${id('usj')}/watch`)).body;
    expect(view.watch.items.map((i: { url: string }) => i.url)).toEqual(['https://news.test/2']);
    expect((await usjRow()).watch).toMatchObject({ newCount: 1 });
  });

  it('hidden-only items raise no badge, watchBelow or watchNews', async () => {
    await watch('usj', ['大阪']);
    await tick(providers([hit(1)], []));
    expect((await itemsOf('usj')).map((i) => i.hidden)).toEqual([true]);
    await unseen('usj');
    expect((await usjRow()).watch).toMatchObject({ newCount: 0 });
    const project = (await call('GET', '/projects')).body.projects[0];
    expect(project.watchNews).toBe(false);
    const osaka = (await call('GET', `/tasks/${runRoot}/children`)).body.children.find(
      (c: { id: string }) => c.id === id('osaka'),
    );
    expect(osaka.watchBelow).toBe(false);
    expect((await call('GET', `/tasks/${id('usj')}/watch`)).body.watch.items).toEqual([]);
  });

  it('stops taking new tasks once the tick deadline has passed', async () => {
    await watch('usj', ['大阪'], 3 * DAY, new Date(NOW.getTime() - MIN));
    await watch('castle', ['城']);
    const slow = new FakeSearcher([hit(1)]);
    const search = slow.search.bind(slow);
    slow.search = async (q, f) => {
      await new Promise((r) => setTimeout(r, 40));
      return search(q, f);
    };
    const p = { ...providers(), searcher: slow };
    expect(await runTick({ db: handle.db, ...p, limits: LIMITS, now: NOW, deadlineMs: 20 })).toEqual({
      checked: 1,
      skipped: 0,
    });
    expect(slow.calls.map((c) => c.query)).toEqual(['大阪']);
    expect((await watchRow('castle')).nextCheckAt).toEqual(NOW);
  });

  it('dedupes urls across keywords and drops malformed ones', async () => {
    await watch('usj', ['大阪', 'USJ']);
    const p = providers([hit(1), hit('x', { url: 'not a url' }), hit(1, { publishedAt: 'garbage' })]);
    await tick(p);
    expect(p.searcher.calls.map((c) => c.query)).toEqual(['大阪', 'USJ']);
    expect(p.summarizer.calls[0]!.hits.map((h) => h.url)).toEqual(['https://news.test/1']);
    const items = await itemsOf('usj');
    expect(items).toHaveLength(1);
    expect(items[0]!.keyword).toBe('大阪');
  });

  it('pauses at the search cap and resumes next month', async () => {
    await watch('usj', ['大阪']);
    await handle.db.insert(watchUsage).values({ ownerId: 'local', month: '2026-11', searches: 1000 });
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 0, skipped: 1 });
    expect(p.searcher.calls).toHaveLength(0);
    expect(p.summarizer.calls).toHaveLength(0);
    expect((await watchRow('usj')).nextCheckAt).toEqual(NOW);
    expect((await call('GET', `/tasks/${id('usj')}/watch`)).body.watch.paused).toBe(true);

    const december = new Date('2026-12-01T00:00:00Z');
    clock = december;
    expect((await call('GET', `/tasks/${id('usj')}/watch`)).body.watch.paused).toBe(false);
    expect(await tick(p, { now: december })).toEqual({ checked: 1, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(1);
    expect(await itemsOf('usj')).toHaveLength(2);
  });

  it('stops searching mid-task when the cap is reached', async () => {
    await watch('usj', ['大阪', 'USJ']);
    await handle.db.insert(watchUsage).values({ ownerId: 'local', month: '2026-11', searches: 999 });
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 1, skipped: 0 });
    expect(p.searcher.calls.map((c) => c.query)).toEqual(['大阪']);
    expect(p.summarizer.calls).toHaveLength(1);
    expect(await usage()).toMatchObject({ searches: 1000, llmCalls: 1 });
  });

  it('skips a task when the LLM cap is spent', async () => {
    await watch('usj', ['大阪']);
    await handle.db.insert(watchUsage).values({ ownerId: 'local', month: '2026-11', llmCalls: 500 });
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 0, skipped: 1 });
    expect(p.searcher.calls).toHaveLength(0);
    expect(p.summarizer.calls).toHaveLength(0);
  });

  it('survives a failing searcher', async () => {
    const s1 = await watch('usj', ['大阪']);
    const s2 = await watch('castle', ['城'], 4 * DAY);
    const p = providers(new Error('boom'));
    const logged: string[] = [];
    expect(await runTick({ db: handle.db, ...p, limits: LIMITS, now: NOW, log: (m) => logged.push(m) })).toEqual({
      checked: 2,
      skipped: 0,
    });
    expect(p.searcher.calls).toHaveLength(2);
    expect(p.summarizer.calls).toHaveLength(0);
    expect(logged.length).toBeGreaterThan(0);
    expect(await itemsOf('usj')).toHaveLength(0);
    expect((await watchRow('usj')).nextCheckAt).toEqual(nextCheckAt(NOW, s1, '1m', false));
    expect((await watchRow('castle')).nextCheckAt).toEqual(nextCheckAt(NOW, s2, '1m', false));
    expect((await usage())?.searches ?? 0).toBe(0);
  });

  it('survives a failing summariser without counting it', async () => {
    await watch('usj', ['大阪']);
    const p = { ...providers(), summarizer: new FakeSummarizer(new Error('llm down')) };
    expect(await runTick({ db: handle.db, ...p, limits: LIMITS, now: NOW, log: () => {} })).toEqual({
      checked: 1,
      skipped: 0,
    });
    expect(await itemsOf('usj')).toHaveLength(0);
    expect(await usage()).toMatchObject({ searches: 1, llmCalls: 0 });
  });

  it('isolates a DB failure to its task and still advances it', async () => {
    // Postgres rejects NUL in jsonb, so caching this search fails after the (paid) call succeeded.
    const bad = await watch('usj', ['坏'], 3 * DAY, new Date(NOW.getTime() - MIN));
    const good = await watch('castle', ['城'], 4 * DAY);
    const searcher = {
      calls: [] as string[],
      async search(query: string) {
        this.calls.push(query);
        return query === '坏' ? [hit('bad', { title: 'nul\u0000' })] : [hit(1)];
      },
    };
    const p = { ...providers(), searcher };
    const logged: string[] = [];
    expect(await runTick({ db: handle.db, ...p, limits: LIMITS, now: NOW, log: (m) => logged.push(m) })).toEqual({
      checked: 2,
      skipped: 0,
    });
    expect(logged).toEqual([`watch: check failed for task ${id('usj')}`]);
    expect(searcher.calls).toEqual(['坏', '城']);
    expect((await watchRow('usj')).nextCheckAt).toEqual(nextCheckAt(NOW, bad, '1m', false));
    expect((await watchRow('usj')).lastCheckedAt).toEqual(NOW);
    expect((await watchRow('castle')).nextCheckAt).toEqual(nextCheckAt(NOW, good, '1m', false));
    expect(await itemsOf('castle')).toHaveLength(1);
    // The paid search that could not be cached is still counted.
    expect(await usage()).toMatchObject({ searches: 2, llmCalls: 1 });
  });

  it('counts a summary call whose items cannot be stored', async () => {
    const starts = await watch('usj', ['大阪']);
    const p = providers([hit(1)], [{ index: 0, summary: 'nul\u0000' }]);
    expect(await runTick({ db: handle.db, ...p, limits: LIMITS, now: NOW, log: () => {} })).toEqual({
      checked: 1,
      skipped: 0,
    });
    expect(await itemsOf('usj')).toHaveLength(0);
    expect(await usage()).toMatchObject({ searches: 1, llmCalls: 1 });
    expect((await watchRow('usj')).nextCheckAt).toEqual(nextCheckAt(NOW, starts, '1m', false));
  });

  it('collects weather and alerts in range, never searching 天气', async () => {
    const forecast: Forecast = {
      at: '2026-12-02T12:00:00Z',
      temperatureC: 8.5,
      precipitationChance: 0.3,
      conditionCode: 'Rain',
      attributionUrl: 'https://weather.test/attribution',
      alerts: [
        {
          id: 'a1',
          summary: '大雨警报',
          detailsUrl: 'https://weather.test/alerts/a1',
          source: 'JMA',
          issuedAt: '2026-11-29T09:00:00Z',
        },
      ],
    };
    const starts = await watch('usj', ['天气']);
    const p = { ...providers(), weather: new FakeWeather(forecast) };
    expect(await tick(p)).toEqual({ checked: 1, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(0);
    expect(p.summarizer.calls).toHaveLength(0);
    expect(p.weather.calls).toEqual([{ lat: 34.6654, lng: 135.4323, at: starts, countryCode: 'CN' }]);
    expect((await watchRow('usj')).weather).toEqual({
      asOf: NOW.toISOString(),
      at: '2026-12-02T12:00:00Z',
      temperatureC: 8.5,
      precipitationChance: 0.3,
      conditionCode: 'Rain',
      attributionUrl: 'https://weather.test/attribution',
    });
    const items = await itemsOf('usj');
    expect(items).toHaveLength(1);
    expect(items[0]).toMatchObject({
      keyword: '天气',
      summary: '大雨警报',
      url: 'https://weather.test/alerts/a1',
      source: 'JMA',
      publishedAt: new Date('2026-11-29T09:00:00Z'),
      foundAt: NOW,
    });
    // Same alert again: no duplicate.
    await due('usj');
    await tick(p);
    expect(await itemsOf('usj')).toHaveLength(1);

    const far = { ...providers(), weather: new FakeWeather(forecast) };
    await watch('castle', ['天气'], 20 * DAY);
    await tick(far);
    expect(far.weather.calls).toHaveLength(0);
  });

  it('does not select tasks that started or are completed', async () => {
    await watch('usj', ['大阪']);
    await handle.db
      .update(tasks)
      .set({ startsAt: new Date(NOW.getTime() - MIN) })
      .where(eq(tasks.id, id('usj')));
    await watch('castle', ['大阪']);
    await call('POST', `/tasks/${id('castle')}/complete`);
    await due('castle');
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 0, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(0);
  });

  it('does not select skipped steps', async () => {
    await watch('usj', ['大阪']);
    await call('POST', `/tasks/${id('usj')}/skip`);
    await watch('castle', ['大阪']);
    await call('POST', `/tasks/${id('osaka')}/skip`);
    await due('usj');
    await due('castle');
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 0, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(0);
  });

  it('finished run is not checked', async () => {
    await watch('usj', ['大阪']);
    expect((await call('PATCH', `/runs/${runId}`, { finished: true })).status).toBe(200);
    // Even with a check left over, a finished run is never scanned.
    await due('usj');
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 0, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(0);
    expect((await watchRow('usj')).lastCheckedAt).toBeNull();

    await call('PATCH', `/runs/${runId}`, { finished: false });
    await due('usj');
    expect(await tick(providers())).toEqual({ checked: 1, skipped: 0 });
  });

  it('project delete leaves no orphans', async () => {
    await watch('usj', ['大阪']);
    await tick(providers());
    expect(await itemsOf('usj')).toHaveLength(2);
    expect((await call('DELETE', `/projects/${projectId}`)).status).toBe(200);
    expect(await handle.db.select().from(runs)).toHaveLength(0);
    expect(await handle.db.select().from(tasks)).toHaveLength(0);
    expect(await handle.db.select().from(taskWatches)).toHaveLength(0);
    expect(await handle.db.select().from(watchItems)).toHaveLength(0);
    const p = providers();
    expect(await tick(p)).toEqual({ checked: 0, skipped: 0 });
    expect(p.searcher.calls).toHaveLength(0);
  });

  it('checks at most maxTasks', async () => {
    await watch('usj', ['大阪'], 3 * DAY, new Date(NOW.getTime() - MIN));
    await watch('castle', ['城']);
    const p = providers();
    expect(await tick(p, { maxTasks: 1 })).toEqual({ checked: 1, skipped: 0 });
    expect(p.searcher.calls.map((c) => c.query)).toEqual(['大阪']);
    expect((await watchRow('castle')).nextCheckAt).toEqual(NOW);
  });
});
