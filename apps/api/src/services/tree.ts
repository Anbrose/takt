import { and, asc, eq, isNull, sql } from 'drizzle-orm';
import type { z } from 'zod';
import type { WatchBadge } from '@takt/contract';
import type { TaskNode } from '@takt/core';
import type { Db } from '../db/client.ts';
import { prerequisites, projects, tasks } from '../db/schema.ts';
import { notFound } from '../http.ts';

export type TaskRow = typeof tasks.$inferSelect;

export interface Loaded {
  row: TaskRow;
  node: TaskNode;
  parent: Loaded | null;
}

/** A run task that is, or holds, a step copied from the project (such a task can be skipped, not deleted). */
export function isCopied(l: Loaded, byId: Map<string, Loaded>): boolean {
  return l.row.sourceTaskId !== null || l.node.children.some((c) => isCopied(byId.get(c.id)!, byId));
}

/** Identifies one task tree: a project's template (`runId` null) or one of its runs. */
export interface TreeKey {
  projectId: string;
  runId: string | null;
}

export interface ProjectTree {
  projectId: string;
  runId: string | null;
  root: Loaded;
  byId: Map<string, Loaded>;
}

/** Tasks of the tree `key` names (`run_id is not distinct from` matches null to null). */
export const inTree = (key: TreeKey) =>
  and(eq(tasks.projectId, key.projectId), sql`${tasks.runId} is not distinct from ${key.runId}`);

/** Loads a whole task tree (trees are small: a trip is tens of tasks). */
export async function loadTree(db: Db, key: TreeKey): Promise<ProjectTree> {
  const rows = await db
    .select()
    .from(tasks)
    .where(inTree(key))
    .orderBy(asc(tasks.parentId), asc(tasks.position));
  const pres = await db
    .select({ p: prerequisites })
    .from(prerequisites)
    .innerJoin(tasks, eq(tasks.id, prerequisites.taskId))
    .where(inTree(key))
    .orderBy(asc(prerequisites.taskId), asc(prerequisites.position));

  const byId = new Map<string, Loaded>();
  for (const row of rows) {
    byId.set(row.id, {
      row,
      parent: null,
      node: {
        id: row.id,
        name: row.name,
        short: row.short,
        place: row.place,
        address: row.address,
        lat: row.lat,
        lng: row.lng,
        completed: row.completedAt !== null,
        skipped: row.skippedAt !== null,
        prerequisites: [],
        children: [],
      },
    });
  }
  for (const { p } of pres) {
    byId.get(p.taskId)?.node.prerequisites.push({
      id: p.id,
      action: p.action,
      urgency: p.urgency,
      done: p.doneAt !== null,
    });
  }
  let root: Loaded | null = null;
  const sorted = [...byId.values()].sort((a, b) => a.row.position - b.row.position);
  for (const l of sorted) {
    if (l.row.parentId === null) root = l;
    else {
      const parent = byId.get(l.row.parentId);
      if (!parent) continue;
      l.parent = parent;
      parent.node.children.push(l.node);
    }
  }
  if (!root) throw notFound('Project');
  // Skipping a task skips everything below it. A parent is done when every child is done or
  // skipped; leaves keep their own flag.
  const derive = (l: Loaded, skippedAbove: boolean) => {
    l.node.skipped ||= skippedAbove;
    if (l.node.children.length === 0) return;
    for (const c of l.node.children) derive(byId.get(c.id)!, l.node.skipped);
    l.node.completed = l.node.children.every((c) => c.completed || c.skipped);
  };
  derive(root, false);
  return { projectId: key.projectId, runId: key.runId, root, byId };
}

/** '300.00' -> '300', '12.50' -> '12.5'. */
export function normalizeAmount(amount: string): string {
  return amount.includes('.') ? amount.replace(/0+$/, '').replace(/\.$/, '') : amount;
}

export function costOf(row: Pick<TaskRow, 'costAmount' | 'costCurrency'>) {
  return row.costAmount === null || row.costCurrency === null
    ? null
    : { amount: normalizeAmount(row.costAmount), currency: row.costCurrency };
}

/** Some strict descendant of `n` has unseen watch news. */
function newsBelow(n: TaskNode, badges: Map<string, z.infer<typeof WatchBadge>>): boolean {
  return n.children.some((c) => (badges.get(c.id)?.newCount ?? 0) > 0 || newsBelow(c, badges));
}

/**
 * The contract's TaskSummary of a loaded task; `badges` covers the task's subtree (see badgesFor). `byId` (the
 * loaded tree) lets a run task say whether it was added during the run.
 */
export function summaryOf(
  l: Loaded,
  badges: Map<string, z.infer<typeof WatchBadge>> = new Map(),
  byId?: Map<string, Loaded>,
) {
  const n = l.node;
  return {
    id: n.id,
    name: n.name,
    short: n.short,
    place: n.place,
    address: n.address,
    lat: n.lat,
    lng: n.lng,
    completed: n.completed,
    skipped: n.skipped,
    prerequisites: n.prerequisites,
    childCount: n.children.length,
    durationMinutes: l.row.durationMinutes,
    cost: costOf(l.row),
    startsAt: l.row.startsAt?.toISOString() ?? null,
    watch: badges.get(n.id) ?? null,
    watchBelow: badges.size > 0 && newsBelow(n, badges),
    added: byId !== undefined && l.row.runId !== null && l.row.parentId !== null && !isCopied(l, byId),
  };
}

export type ProjectRow = typeof projects.$inferSelect;

export function projectOut(p: ProjectRow, rootTaskId: string, watchNews = false, activeRuns = 0) {
  return {
    id: p.id,
    name: p.name,
    rootTaskId,
    currency: p.currency,
    timeZone: p.timeZone,
    createdAt: p.createdAt.toISOString(),
    watchNews,
    activeRuns,
  };
}

/** The tree of a task the owner may access, or 404. */
export async function treeOfTask(db: Db, owner: string, taskId: string): Promise<TreeKey> {
  const [hit] = await db
    .select({ projectId: tasks.projectId, runId: tasks.runId })
    .from(tasks)
    .innerJoin(projects, eq(projects.id, tasks.projectId))
    .where(and(eq(tasks.id, taskId), eq(projects.ownerId, owner)));
  if (!hit) throw notFound('Task');
  return hit;
}

/** Project id of a task the owner may access, or 404. */
export async function projectOfTask(db: Db, owner: string, taskId: string): Promise<string> {
  return (await treeOfTask(db, owner, taskId)).projectId;
}

export async function assertProject(db: Db, owner: string, projectId: string) {
  const [hit] = await db
    .select({ p: projects, rootTaskId: tasks.id })
    .from(projects)
    .innerJoin(tasks, and(eq(tasks.projectId, projects.id), isNull(tasks.parentId), isNull(tasks.runId)))
    .where(and(eq(projects.id, projectId), eq(projects.ownerId, owner)));
  if (!hit) throw notFound('Project');
  return hit;
}

/** Loads the tree that contains `taskId` and returns that task, checking ownership. */
export async function loadTask(db: Db, owner: string, taskId: string) {
  const tree = await loadTree(db, await treeOfTask(db, owner, taskId));
  const task = tree.byId.get(taskId);
  if (!task) throw notFound('Task');
  return { tree, task };
}

/** Root first, ending with the task itself. */
export function breadcrumb(l: Loaded) {
  const out: { id: string; name: string }[] = [];
  for (let cur: Loaded | null = l; cur; cur = cur.parent)
    out.unshift({ id: cur.node.id, name: cur.node.name });
  return out;
}
