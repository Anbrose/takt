import { and, desc, eq, gt, inArray, isNull, sql } from 'drizzle-orm';
import type { z } from 'zod';
import type { WatchBadge, WatchView } from '@takt/contract';
import { config } from '../config.ts';
import type { Db } from '../db/client.ts';
import { projects, runs, taskWatches, tasks, watchItems, watchUsage } from '../db/schema.ts';
import { isDone, isWindowOpen, keepEarlier, monthOf, nextCheckAt, presetKeywords } from './watch-rules.ts';
import { inTree, loadTask, loadTree, type ProjectTree, type TreeKey } from './tree.ts';

export interface WatchLimits {
  /** Watches enabled at once per owner. */
  maxActive: number;
  monthlySearches: number;
  monthlyLlmCalls: number;
}

export const defaultWatchLimits = (): WatchLimits => ({
  maxActive: config.watchMaxActive,
  monthlySearches: config.watchMonthlySearches,
  monthlyLlmCalls: config.watchMonthlyLlmCalls,
});

type Badge = z.infer<typeof WatchBadge>;

/** Either monthly watch budget (searches, LLM calls) is spent for `owner`. */
export async function isPaused(
  db: Db,
  owner: string,
  now: Date,
  limits: WatchLimits = defaultWatchLimits(),
): Promise<boolean> {
  const [u] = await db
    .select()
    .from(watchUsage)
    .where(and(eq(watchUsage.ownerId, owner), eq(watchUsage.month, monthOf(now))));
  return !!u && (u.searches >= limits.monthlySearches || u.llmCalls >= limits.monthlyLlmCalls);
}

/** The run of `key` is finished (a template tree never is). */
async function isFinished(db: Db, key: TreeKey): Promise<boolean> {
  if (key.runId === null) return false;
  const [r] = await db.select({ finishedAt: runs.finishedAt }).from(runs).where(eq(runs.id, key.runId));
  return !!r?.finishedAt;
}

/**
 * Writes the watch's `next_check_at` from the task's current startsAt / completion / skip and its
 * run's finish. No-op without a watch.
 */
export async function refreshNextCheck(db: Db, taskId: string, now: Date): Promise<void> {
  const [hit] = await db
    .select({ projectId: tasks.projectId, runId: tasks.runId })
    .from(taskWatches)
    .innerJoin(tasks, eq(tasks.id, taskWatches.taskId))
    .where(eq(taskWatches.taskId, taskId));
  if (hit) await refreshTree(db, await loadTree(db, hit), now, [taskId]);
}

/** refreshNextCheck for every watched task of one tree (completion is derived, so one change can move many). */
export async function refreshTreeWatches(db: Db, key: TreeKey, now: Date): Promise<void> {
  const watched = await db
    .select({ taskId: taskWatches.taskId })
    .from(taskWatches)
    .innerJoin(tasks, eq(tasks.id, taskWatches.taskId))
    .where(inTree(key));
  if (watched.length === 0) return;
  await refreshTree(
    db,
    await loadTree(db, key),
    now,
    watched.map((w) => w.taskId),
  );
}

async function refreshTree(db: Db, tree: ProjectTree, now: Date, taskIds: string[]) {
  const rows = await db.select().from(taskWatches).where(inArray(taskWatches.taskId, taskIds));
  // A finished run checks nothing; reopening it reschedules from scratch.
  const finished = await isFinished(db, tree);
  for (const w of rows) {
    const l = tree.byId.get(w.taskId);
    if (!l) continue;
    const next = keepEarlier(now, l.row.startsAt, w.lead, finished || isDone(l), w.nextCheckAt);
    if ((next?.getTime() ?? null) !== (w.nextCheckAt?.getTime() ?? null)) {
      await db.update(taskWatches).set({ nextCheckAt: next }).where(eq(taskWatches.taskId, w.taskId));
    }
  }
}

/** Badges of the watched tasks among `taskIds` (unwatched ids are absent). */
export async function badgesFor(
  db: Db,
  taskIds: string[],
  now: Date = new Date(),
  limits: WatchLimits = defaultWatchLimits(),
): Promise<Map<string, Badge>> {
  const out = new Map<string, Badge>();
  if (taskIds.length === 0) return out;
  const rows = await db
    .select({
      taskId: taskWatches.taskId,
      owner: projects.ownerId,
      lead: taskWatches.lead,
      nextCheckAt: taskWatches.nextCheckAt,
      startsAt: tasks.startsAt,
      newCount: sql<number>`(select count(*)::int from ${watchItems} where ${watchItems.taskId} = ${taskWatches.taskId} and not ${watchItems.hidden} and ${watchItems.foundAt} > ${taskWatches.lastViewedAt})`,
    })
    .from(taskWatches)
    .innerJoin(tasks, eq(tasks.id, taskWatches.taskId))
    .innerJoin(projects, eq(projects.id, tasks.projectId))
    .where(inArray(taskWatches.taskId, taskIds));
  const paused = new Map<string, boolean>();
  for (const r of rows) {
    if (!paused.has(r.owner)) paused.set(r.owner, await isPaused(db, r.owner, now, limits));
    // Paused only matters (and shows) while the watch is active: window open and a check scheduled.
    const active =
      r.startsAt !== null &&
      r.startsAt > now &&
      isWindowOpen(now, r.startsAt, r.lead) &&
      r.nextCheckAt !== null;
    out.set(r.taskId, { newCount: Number(r.newCount), paused: active && paused.get(r.owner)! });
  }
  return out;
}

/** Unseen, visible watch items of the owner's active runs (a finished run's items stay readable, unlit). */
const unseenNews = (db: Db, owner: string) =>
  db
    .selectDistinct({ projectId: tasks.projectId, runId: runs.id })
    .from(watchItems)
    .innerJoin(taskWatches, eq(taskWatches.taskId, watchItems.taskId))
    .innerJoin(tasks, eq(tasks.id, watchItems.taskId))
    .innerJoin(runs, eq(runs.id, tasks.runId))
    .innerJoin(projects, eq(projects.id, tasks.projectId))
    .where(
      and(
        eq(projects.ownerId, owner),
        isNull(runs.finishedAt),
        eq(watchItems.hidden, false),
        gt(watchItems.foundAt, taskWatches.lastViewedAt),
      ),
    );

/** Ids of the owner's projects with unseen watch news in an active run. */
export async function projectsWithNews(db: Db, owner: string): Promise<Set<string>> {
  return new Set((await unseenNews(db, owner)).map((r) => r.projectId));
}

/** Ids of the owner's active runs with unseen watch news. */
export async function runsWithNews(db: Db, owner: string): Promise<Set<string>> {
  return new Set((await unseenNews(db, owner)).map((r) => r.runId));
}

/** The WatchView of a task the owner may access (404 otherwise). */
export async function watchView(
  db: Db,
  owner: string,
  taskId: string,
  now: Date,
  limits: WatchLimits = defaultWatchLimits(),
): Promise<z.input<typeof WatchView>> {
  const { tree, task } = await loadTask(db, owner, taskId);
  const presets = presetKeywords(task);
  const [w] = await db.select().from(taskWatches).where(eq(taskWatches.taskId, taskId));
  if (!w) return { watch: null, presetKeywords: presets };
  const items = await db
    .select()
    .from(watchItems)
    .where(and(eq(watchItems.taskId, taskId), eq(watchItems.hidden, false)))
    .orderBy(desc(watchItems.foundAt), desc(watchItems.id));
  return {
    watch: {
      lead: w.lead,
      keywords: w.keywords,
      active:
        nextCheckAt(now, task.row.startsAt, w.lead, isDone(task) || (await isFinished(db, tree))) !== null &&
        isWindowOpen(now, task.row.startsAt!, w.lead) &&
        w.nextCheckAt !== null,
      paused: await isPaused(db, owner, now, limits),
      nextCheckAt: w.nextCheckAt?.toISOString() ?? null,
      lastCheckedAt: w.lastCheckedAt?.toISOString() ?? null,
      weather: w.weather ?? null,
      items: items.map((i) => ({
        id: i.id,
        keyword: i.keyword,
        summary: i.summary,
        url: i.url,
        source: i.source,
        publishedAt: i.publishedAt?.toISOString() ?? null,
        foundAt: i.foundAt.toISOString(),
        isNew: i.foundAt > w.lastViewedAt,
      })),
    },
    presetKeywords: presets,
  };
}

/** What badge-reading routes need: the clock and the caps. */
export interface WatchCtx {
  now: () => Date;
  limits: WatchLimits;
}

export const defaultWatchCtx = (): WatchCtx => ({ now: () => new Date(), limits: defaultWatchLimits() });

/** Badges for every task of a loaded tree (one query per tree). */
export const treeBadges = (db: Db, tree: ProjectTree, ctx: WatchCtx = defaultWatchCtx()) =>
  badgesFor(db, [...tree.byId.keys()], ctx.now(), ctx.limits);
