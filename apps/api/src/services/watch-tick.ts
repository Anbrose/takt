import { and, asc, eq, gt, gte, inArray, isNull, lte, sql } from 'drizzle-orm';
import type { Db } from '../db/client.ts';
import { projects, runs, searchCache, taskWatches, tasks, watchItems, watchUsage } from '../db/schema.ts';
import type { SearchHit, Searcher } from '../watch/search.ts';
import type { Summarizer } from '../watch/summarizer.ts';
import type { Weather } from '../watch/weather.ts';
import { cacheKey, countryOfTimeZone, isDone, monthOf, nextCheckAt, weatherInRange } from './watch-rules.ts';
import { isPaused, type WatchCtx, type WatchLimits } from './watch-view.ts';
import { loadTree, type ProjectTree } from './tree.ts';

const WEATHER = '天气';
const CACHE_MS = 3_600_000;

/** The paid / external providers a tick calls. */
export interface WatchProviderSet {
  searcher: Searcher;
  summarizer: Summarizer;
  weather: Weather;
}

/** What the app hands to watch routes: the clock, the caps and the providers. */
export type WatchAppCtx = WatchCtx & WatchProviderSet;

export interface TickDeps extends WatchProviderSet {
  db: Db;
  limits: WatchLimits;
  now: Date;
  /** Tasks actually checked per tick (default 20). */
  maxTasks?: number;
  /** Wall-clock budget: no new task is started after this many ms (default 45 000, under the 60 s scheduler deadline). */
  deadlineMs?: number;
  /** Provider failures; defaults to console.error. */
  log?: (msg: string, err: unknown) => void;
}

type Usage = { searches: number; llmCalls: number };

async function usageOf(db: Db, owner: string, month: string): Promise<Usage> {
  const [u] = await db
    .select({ searches: watchUsage.searches, llmCalls: watchUsage.llmCalls })
    .from(watchUsage)
    .where(and(eq(watchUsage.ownerId, owner), eq(watchUsage.month, month)));
  return u ?? { searches: 0, llmCalls: 0 };
}

async function bump(db: Db, owner: string, month: string, field: 'searches' | 'llmCalls') {
  const col = field === 'searches' ? watchUsage.searches : watchUsage.llmCalls;
  await db
    .insert(watchUsage)
    .values({ ownerId: owner, month, [field]: 1 })
    .onConflictDoUpdate({
      target: [watchUsage.ownerId, watchUsage.month],
      set: { [field]: sql`${col} + 1` },
    });
}

/** Brave dates carry no offset: read them as UTC. Unparseable → null. */
function parseDate(s: string | null): Date | null {
  if (!s) return null;
  const iso = /(Z|[+-]\d{2}:?\d{2})$/i.test(s) ? s : `${s}Z`;
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? null : d;
}

function normalUrl(u: string): string | null {
  try {
    return new URL(u).href;
  } catch {
    return null;
  }
}

/** `YYYY-MM-DD HH:mm` in `timeZone`. */
function localTime(d: Date, timeZone: string): string {
  const parts = Object.fromEntries(
    new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    })
      .formatToParts(d)
      .map((p) => [p.type, p.value]),
  );
  return `${parts.year}-${parts.month}-${parts.day} ${parts.hour}:${parts.minute}`;
}

/**
 * One scheduler pass: checks due, upcoming watched steps that are neither completed nor skipped, in
 * active runs only (oldest due first).
 * Cost order: shared 1 h search cache before any search, monthly caps before every paid call,
 * and the LLM only when there are URLs this task has not stored yet.
 */
export async function runTick(deps: TickDeps): Promise<{ checked: number; skipped: number }> {
  const { db, limits, now } = deps;
  const maxTasks = deps.maxTasks ?? 20;
  const deadline = performance.now() + (deps.deadlineMs ?? 45_000);
  const log = deps.log ?? ((msg: string, err: unknown) => console.error(msg, err));
  const month = monthOf(now);

  const due = await db
    .select({
      taskId: taskWatches.taskId,
      lead: taskWatches.lead,
      keywords: taskWatches.keywords,
      lastCheckedAt: taskWatches.lastCheckedAt,
      name: tasks.name,
      place: tasks.place,
      lat: tasks.lat,
      lng: tasks.lng,
      startsAt: tasks.startsAt,
      projectId: tasks.projectId,
      runId: tasks.runId,
      owner: projects.ownerId,
      timeZone: projects.timeZone,
    })
    .from(taskWatches)
    .innerJoin(tasks, eq(tasks.id, taskWatches.taskId))
    .innerJoin(runs, eq(runs.id, tasks.runId))
    .innerJoin(projects, eq(projects.id, tasks.projectId))
    .where(and(lte(taskWatches.nextCheckAt, now), gt(tasks.startsAt, now), isNull(runs.finishedAt)))
    .orderBy(asc(taskWatches.nextCheckAt), asc(taskWatches.taskId));

  const trees = new Map<string, ProjectTree>();
  let checked = 0;
  let skipped = 0;
  for (const row of due) {
    if (checked >= maxTasks || performance.now() >= deadline) break;
    const w = { ...row, startsAt: row.startsAt! };
    try {
      const treeId = `${w.projectId}/${w.runId}`;
      let tree = trees.get(treeId);
      if (!tree) trees.set(treeId, (tree = await loadTree(db, { projectId: w.projectId, runId: w.runId })));
      // Completion and skip are derived from the tree, so they cannot be filtered in SQL.
      const l = tree.byId.get(w.taskId);
      if (!l || isDone(l)) continue;
      if (await isPaused(db, w.owner, now, limits)) {
        skipped++;
        continue;
      }
      await checkTask(deps, w, month, log);
    } catch (err) {
      // Any failure (DB included) stays inside this task; it still advances below so it cannot hot-loop.
      log(`watch: check failed for task ${w.taskId}`, err);
    }
    try {
      await db
        .update(taskWatches)
        .set({ lastCheckedAt: now, nextCheckAt: nextCheckAt(now, w.startsAt, w.lead, false) })
        .where(eq(taskWatches.taskId, w.taskId));
    } catch (err) {
      log(`watch: advancing task ${w.taskId} failed`, err);
    }
    checked++;
  }
  return { checked, skipped };
}

type DueWatch = {
  taskId: string;
  lead: (typeof taskWatches.$inferSelect)['lead'];
  keywords: string[];
  lastCheckedAt: Date | null;
  name: string;
  place: string;
  lat: number | null;
  lng: number | null;
  startsAt: Date;
  owner: string;
  timeZone: string;
};

/** Weather, then news, for one due task. Provider errors are logged here; anything else throws. */
async function checkTask(
  { db, searcher, summarizer, weather, limits, now }: TickDeps,
  w: DueWatch,
  month: string,
  log: (msg: string, err: unknown) => void,
): Promise<void> {
  const { startsAt, lat, lng } = w;

  // Weather: free, so no cap; only alerts become items.
  if (w.keywords.includes(WEATHER) && lat !== null && lng !== null && weatherInRange(now, startsAt)) {
    try {
      const f = await weather.forecast(lat, lng, startsAt, countryOfTimeZone(w.timeZone));
      if (f) {
        await db
          .update(taskWatches)
          .set({
            weather: {
              asOf: now.toISOString(),
              at: f.at,
              temperatureC: f.temperatureC,
              precipitationChance: f.precipitationChance,
              conditionCode: f.conditionCode,
              attributionUrl: f.attributionUrl,
            },
          })
          .where(eq(taskWatches.taskId, w.taskId));
        const alerts = f.alerts.flatMap((a) => {
          const url = normalUrl(a.detailsUrl);
          return url
            ? [
                {
                  taskId: w.taskId,
                  keyword: WEATHER,
                  summary: a.summary,
                  url,
                  source: a.source,
                  publishedAt: parseDate(a.issuedAt),
                  foundAt: now,
                },
              ]
            : [];
        });
        if (alerts.length > 0) await db.insert(watchItems).values(alerts).onConflictDoNothing();
      }
    } catch (err) {
      log(`watch: weather failed for task ${w.taskId}`, err);
    }
  }

  // News: cache first, then the monthly search cap.
  const merged = new Map<string, SearchHit & { keyword: string }>();
  let searchCapped = false;
  for (const keyword of w.keywords) {
    if (keyword === WEATHER) continue;
    const key = cacheKey(keyword);
    let hits: SearchHit[] | null = null;
    const [cached] = await db
      .select({ results: searchCache.results })
      .from(searchCache)
      .where(and(eq(searchCache.key, key), gte(searchCache.fetchedAt, new Date(now.getTime() - CACHE_MS))));
    if (cached) hits = cached.results;
    else if (!searchCapped) {
      if ((await usageOf(db, w.owner, month)).searches >= limits.monthlySearches) searchCapped = true;
      else {
        try {
          hits = await searcher.search(keyword, w.lastCheckedAt ? 'pd' : 'pw');
        } catch (err) {
          log(`watch: search failed for "${keyword}"`, err);
        }
        if (hits) {
          // Cache first so a paid result is reused; count it even if caching fails.
          try {
            await db
              .insert(searchCache)
              .values({ key, results: hits, fetchedAt: now })
              .onConflictDoUpdate({ target: searchCache.key, set: { results: hits, fetchedAt: now } });
          } finally {
            await bump(db, w.owner, month, 'searches');
          }
        }
      }
    }
    for (const h of hits ?? []) {
      const url = normalUrl(h.url);
      if (url && !merged.has(url)) merged.set(url, { ...h, url, keyword });
    }
  }

  if (merged.size > 0) {
    const known = await db
      .select({ url: watchItems.url })
      .from(watchItems)
      .where(and(eq(watchItems.taskId, w.taskId), inArray(watchItems.url, [...merged.keys()])));
    for (const k of known) merged.delete(k.url);
  }
  const fresh = [...merged.values()];
  if (fresh.length === 0 || (await usageOf(db, w.owner, month)).llmCalls >= limits.monthlyLlmCalls) return;
  let out: { index: number; summary: string }[];
  try {
    out = await summarizer.summarize({
      task: { name: w.name, place: w.place, startsAtLocal: localTime(startsAt, w.timeZone) },
      hits: fresh,
    });
  } catch (err) {
    log(`watch: summarize failed for task ${w.taskId}`, err);
    return;
  }
  // Count the paid call even if storing its items fails.
  try {
    const summaries = new Map<number, string>();
    for (const { index, summary } of out) {
      if (Number.isInteger(index) && index >= 0 && index < fresh.length && !summaries.has(index))
        summaries.set(index, summary.trim());
    }
    // Hits the summariser dropped (or summarised to nothing) are stored hidden so they are never re-sent.
    const rows = fresh.map((h, index) => {
      const summary = summaries.get(index) ?? '';
      return {
        taskId: w.taskId,
        keyword: h.keyword,
        summary,
        url: h.url,
        source: h.source,
        publishedAt: parseDate(h.publishedAt),
        foundAt: now,
        hidden: summary === '',
      };
    });
    if (rows.length > 0) await db.insert(watchItems).values(rows).onConflictDoNothing();
  } finally {
    await bump(db, w.owner, month, 'llmCalls');
  }
}
