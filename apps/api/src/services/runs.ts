import { and, asc, eq, isNotNull, isNull, sql } from 'drizzle-orm';
import type { z } from 'zod';
import type { Run } from '@takt/contract';
import { flattenLeaves, runView, type OwnedPrerequisite, type RunStep, type TaskNode } from '@takt/core';
import type { Db } from '../db/client.ts';
import { prerequisites, projects, runs, tasks } from '../db/schema.ts';
import { HttpError, notFound } from '../http.ts';
import { assertProject, loadTree, type Loaded, type ProjectTree, type TreeKey } from './tree.ts';
import { refreshTreeWatches, runsWithNews } from './watch-view.ts';

export type RunRow = typeof runs.$inferSelect;

/** `M/D` of `at` in `timeZone`, no leading zeros. */
function monthDay(at: Date, timeZone: string) {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone,
    month: 'numeric',
    day: 'numeric',
  }).formatToParts(at);
  const get = (t: string) => parts.find((p) => p.type === t)!.value;
  return `${get('month')}/${get('day')}`;
}

/**
 * 开始: copies the project's template tree (tasks parent-first, prerequisites not done) into a
 * new run whose root starts at `startsAt`. 409 `empty_project` when the template has no step.
 */
export async function startRun(
  db: Db,
  owner: string,
  projectId: string,
  { startsAt, name }: { startsAt: Date; name?: string | undefined },
): Promise<RunRow> {
  const { p } = await assertProject(db, owner, projectId);
  return db.transaction(async (tx) => {
    const tpl = await loadTree(tx, { projectId, runId: null });
    // A root with any child has a leaf.
    if (tpl.root.node.children.length === 0)
      throw new HttpError(409, 'empty_project', 'Add a step before starting the project');
    const [run] = await tx
      .insert(runs)
      .values({ projectId, name: name ?? `${p.name} ${monthDay(startsAt, p.timeZone)}` })
      .returning();
    const newId = new Map<string, string>();
    const rows: (typeof tasks.$inferInsert)[] = [];
    const pres: (typeof prerequisites.$inferInsert)[] = [];
    // Breadth-first from the root: every parent is inserted before its children.
    for (let level: Loaded[] = [tpl.root]; level.length;) {
      const next: Loaded[] = [];
      for (const l of level) {
        const r = l.row;
        const id = crypto.randomUUID();
        newId.set(r.id, id);
        rows.push({
          id,
          projectId,
          runId: run!.id,
          sourceTaskId: r.id,
          parentId: r.parentId === null ? null : newId.get(r.parentId)!,
          position: r.position,
          name: r.name,
          short: r.short,
          place: r.place,
          address: r.address,
          lat: r.lat,
          lng: r.lng,
          durationMinutes: r.durationMinutes,
          costAmount: r.costAmount,
          costCurrency: r.costCurrency,
          startsAt: r.parentId === null ? startsAt : null,
        });
        l.node.prerequisites.forEach((pre, i) =>
          pres.push({ taskId: id, position: i, action: pre.action, urgency: pre.urgency }),
        );
        next.push(...l.node.children.map((c) => tpl.byId.get(c.id)!));
      }
      level = next;
    }
    await tx.insert(tasks).values(rows);
    if (pres.length) await tx.insert(prerequisites).values(pres);
    return run!;
  });
}

const leavesOf = (tree: ProjectTree) => flattenLeaves(tree.root.node.children);

/** The contract's Run for a run row and its loaded tree. */
export function runOut(row: RunRow, tree: ProjectTree, watchNews = false): z.input<typeof Run> {
  const leaves = leavesOf(tree);
  return {
    id: row.id,
    projectId: row.projectId,
    name: row.name,
    rootTaskId: tree.root.row.id,
    startsAt: (tree.root.row.startsAt ?? row.createdAt).toISOString(),
    finishedAt: row.finishedAt?.toISOString() ?? null,
    createdAt: row.createdAt.toISOString(),
    done: leaves.filter((s) => s.task.completed || s.task.skipped).length,
    total: leaves.length,
    watchNews,
  };
}

const crumb = (t: TaskNode) => ({ id: t.id, name: t.name });

function step(s: RunStep) {
  const t = s.task;
  return {
    task: {
      id: t.id,
      name: t.name,
      place: t.place,
      address: t.address,
      lat: t.lat,
      lng: t.lng,
      prerequisites: t.prerequisites,
    },
    path: s.ancestors.map(crumb),
  };
}

const owned = (p: OwnedPrerequisite) => ({
  taskId: p.taskId,
  taskName: p.taskName,
  prerequisite: p.prerequisite,
});

/** 进行中 view of a run tree. */
export function runState(tree: ProjectTree) {
  const v = runView(tree.root.node.children);
  return {
    projectId: tree.projectId,
    runId: tree.runId!,
    total: v.total,
    index: v.index,
    finished: v.finished,
    current: v.current ? step(v.current) : null,
    next: v.next
      ? {
          step: step(v.next.step),
          km: v.next.km,
          stage: v.next.stage
            ? {
                from: v.next.stage.from ? crumb(v.next.stage.from) : null,
                to: v.next.stage.to ? crumb(v.next.stage.to) : null,
              }
            : null,
          prerequisites: v.next.prerequisites.map(owned),
        }
      : null,
    later: v.later.map(step),
    previousTaskId: v.previous?.task.id ?? null,
  };
}

/** A run the owner may access, or 404. */
export async function assertRun(db: Db, owner: string, runId: string): Promise<RunRow> {
  const [hit] = await db
    .select({ r: runs })
    .from(runs)
    .innerJoin(projects, eq(projects.id, runs.projectId))
    .where(and(eq(runs.id, runId), eq(projects.ownerId, owner)));
  if (!hit) throw notFound('Run');
  return hit.r;
}

export const runKey = (r: RunRow): TreeKey => ({ projectId: r.projectId, runId: r.id });

/** Run summaries of `rows` (one tree load each; runs are few). */
export async function runsOut(db: Db, owner: string, rows: RunRow[]) {
  const news = rows.length ? await runsWithNews(db, owner) : new Set<string>();
  return Promise.all(rows.map(async (r) => runOut(r, await loadTree(db, runKey(r)), news.has(r.id))));
}

export async function runDetail(db: Db, owner: string, runId: string) {
  const row = await assertRun(db, owner, runId);
  const tree = await loadTree(db, runKey(row));
  return { run: runOut(row, tree, (await runsWithNews(db, owner)).has(row.id)), state: runState(tree) };
}

/** Active runs (finished_at null) per project id of `owner`. */
export async function activeRunCounts(db: Db, owner: string): Promise<Map<string, number>> {
  const rows = await db
    .select({ projectId: runs.projectId, n: sql<number>`count(*)::int` })
    .from(runs)
    .innerJoin(projects, eq(projects.id, runs.projectId))
    .where(and(eq(projects.ownerId, owner), isNull(runs.finishedAt)))
    .groupBy(runs.projectId);
  return new Map(rows.map((r) => [r.projectId, Number(r.n)]));
}

/**
 * Serialises writes to one run: every transaction that changes a run's progress or steps takes
 * this row lock first, so two quick ticks on its last two leaves can't both miss "all done".
 */
export async function lockRun(tx: Db, runId: string) {
  await tx.select({ id: runs.id }).from(runs).where(eq(runs.id, runId)).for('update');
}

/**
 * After a completion change: a run whose every leaf is completed or skipped is finished. Undoing a
 * step (`undone`) reopens a finished run; completing one never reopens a run finished by hand.
 */
export async function syncFinished(tx: Db, key: TreeKey, undone: boolean) {
  const finished = runView((await loadTree(tx, key)).root.node.children).finished;
  if (finished) {
    await tx
      .update(runs)
      .set({ finishedAt: sql`coalesce(${runs.finishedAt}, now())` })
      .where(eq(runs.id, key.runId!));
  } else if (undone) {
    await tx.update(runs).set({ finishedAt: null }).where(eq(runs.id, key.runId!));
  }
}

/**
 * Write guard for the tree `key`. `state` = a run-only write (completion, skip, start time,
 * prerequisite tick, watch): 409 `template_only_in_run` on a template. `edit` = any change to a
 * run's content: 409 `run_finished` on a finished run.
 */
export async function assertWritable(db: Db, key: TreeKey, op: 'edit' | 'state') {
  if (key.runId === null) {
    if (op === 'state')
      throw new HttpError(
        409,
        'template_only_in_run',
        'Only tasks of a run carry times, progress and watches',
      );
    return;
  }
  if (op === 'edit') {
    const [r] = await db
      .select({ id: runs.id })
      .from(runs)
      .where(and(eq(runs.id, key.runId), isNotNull(runs.finishedAt)));
    if (r) throw new HttpError(409, 'run_finished', 'This run is finished; reopen it to change it');
  }
}

/** 改名 / 改开始时间 / 结束 / 重新打开. */
export async function updateRun(
  db: Db,
  owner: string,
  runId: string,
  body: { name?: string | undefined; startsAt?: Date | undefined; finished?: boolean | undefined },
  now: Date,
) {
  const row = await assertRun(db, owner, runId);
  await db.transaction(async (tx) => {
    await lockRun(tx, runId);
    if (body.startsAt !== undefined) {
      const [cur] = await tx.select({ finishedAt: runs.finishedAt }).from(runs).where(eq(runs.id, runId));
      // Judged after this body's own 结束 / 重新打开.
      if (body.finished ?? (cur !== undefined && cur.finishedAt !== null))
        throw new HttpError(409, 'run_finished', 'This run is finished; reopen it to change it');
    }
    if (body.name !== undefined) await tx.update(runs).set({ name: body.name }).where(eq(runs.id, runId));
    if (body.finished !== undefined) {
      await tx
        .update(runs)
        .set({ finishedAt: body.finished ? sql`coalesce(${runs.finishedAt}, now())` : null })
        .where(eq(runs.id, runId));
    }
    if (body.startsAt !== undefined) {
      const [root] = await tx
        .select({ startsAt: tasks.startsAt })
        .from(tasks)
        .where(and(eq(tasks.runId, runId), isNull(tasks.parentId)))
        .for('update');
      const old = root?.startsAt ?? row.createdAt;
      const deltaMs = body.startsAt.getTime() - old.getTime();
      // Every fixed time moves with the start (the root's included), keeping their spacing.
      await tx
        .update(tasks)
        .set({ startsAt: sql`${tasks.startsAt} + ${deltaMs}::float8 * interval '1 millisecond'` })
        .where(and(eq(tasks.runId, runId), isNotNull(tasks.startsAt)));
    }
  });
  // A retime moves every check; finishing stops them and reopening reschedules.
  if (body.startsAt !== undefined || body.finished !== undefined)
    await refreshTreeWatches(db, runKey(row), now);
}

/** Runs of a project, oldest first (callers split and sort). */
export const runsOf = (db: Db, projectId: string) =>
  db.select().from(runs).where(eq(runs.projectId, projectId)).orderBy(asc(runs.createdAt));
