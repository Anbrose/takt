import { and, eq, gt, ne, sql } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { projects, taskWatches, tasks, watchItems } from '../db/schema.ts';
import { HttpError, route, type ResolveOwner } from '../http.ts';
import { breadcrumb, loadTask, loadTree, summaryOf } from '../services/tree.ts';
import { isWindowOpen, keepEarlier, nextCheckAt } from '../services/watch-rules.ts';
import type { WatchAppCtx } from '../services/watch-tick.ts';
import { badgesFor, watchView } from '../services/watch-view.ts';

/** The owner's other watches that are active now: future startsAt and not (derived) completed. */
async function activeOthers(db: Db, owner: string, taskId: string, now: Date): Promise<number> {
  const rows = await db
    .select({ taskId: taskWatches.taskId, lead: taskWatches.lead, projectId: tasks.projectId })
    .from(taskWatches)
    .innerJoin(tasks, eq(tasks.id, taskWatches.taskId))
    .innerJoin(projects, eq(projects.id, tasks.projectId))
    .where(and(eq(projects.ownerId, owner), ne(taskWatches.taskId, taskId), gt(tasks.startsAt, now)));
  let n = 0;
  for (const projectId of new Set(rows.map((r) => r.projectId))) {
    const tree = await loadTree(db, projectId);
    for (const r of rows) {
      const l = r.projectId === projectId ? tree.byId.get(r.taskId) : undefined;
      if (l && nextCheckAt(now, l.row.startsAt, r.lead, l.node.completed) !== null) n++;
    }
  }
  return n;
}

/**
 * next_check_at after a PUT. Inside the window, a new or never-checked watch, or one whose lead or
 * keywords changed, is due now; otherwise a save never postpones a check already scheduled (keepEarlier).
 */
function putNextCheck(
  now: Date,
  startsAt: Date,
  lead: (typeof taskWatches.$inferSelect)['lead'],
  keywords: string[],
  completed: boolean,
  existing: typeof taskWatches.$inferSelect | undefined,
): Date | null {
  if (nextCheckAt(now, startsAt, lead, completed) === null) return null;
  const changed =
    !existing ||
    existing.lastCheckedAt === null ||
    existing.lead !== lead ||
    existing.keywords.join('\u0000') !== keywords.join('\u0000');
  if (changed && isWindowOpen(now, startsAt, lead)) return now;
  return keepEarlier(now, startsAt, lead, completed, existing?.nextCheckAt ?? null);
}

export function watchRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner, { now, limits }: WatchAppCtx) {
  const view = (owner: string, taskId: string) => watchView(db, owner, taskId, now(), limits);

  route(app, owner, routes.listWatches, async ({ owner }) => {
    const t = now();
    const rows = await db
      .select({ taskId: taskWatches.taskId, projectId: projects.id, projectName: projects.name, timeZone: projects.timeZone })
      .from(taskWatches)
      .innerJoin(tasks, eq(tasks.id, taskWatches.taskId))
      .innerJoin(projects, eq(projects.id, tasks.projectId))
      .where(eq(projects.ownerId, owner));
    const badges = await badgesFor(db, rows.map((r) => r.taskId), t, limits);
    const items = [];
    for (const projectId of new Set(rows.map((r) => r.projectId))) {
      const tree = await loadTree(db, projectId);
      for (const r of rows) {
        const l = r.projectId === projectId ? tree.byId.get(r.taskId) : undefined;
        if (!l) continue;
        const startsAt = l.row.startsAt;
        items.push({
          projectId,
          projectName: r.projectName,
          timeZone: r.timeZone,
          path: breadcrumb(l).slice(1, -1).map((c) => c.name),
          task: summaryOf(l, badges),
          ended: !startsAt || startsAt <= t,
          at: startsAt?.getTime() ?? 0,
        });
      }
    }
    // Upcoming soonest first, then ended latest first.
    items.sort((a, b) => (a.ended !== b.ended ? (a.ended ? 1 : -1) : a.ended ? b.at - a.at : a.at - b.at));
    return { items: items.map(({ at: _at, ...rest }) => rest) };
  });

  route(app, owner, routes.getWatch, async ({ owner, params }) => view(owner, params.taskId));

  route(app, owner, routes.putWatch, async ({ owner, params, body }) => {
    const { task } = await loadTask(db, owner, params.taskId);
    if (task.parent === null) throw new HttpError(409, 'root_task', 'The project root cannot be watched');
    const t = now();
    // A start in the past gives nothing to watch: same signal as no start.
    if (!task.row.startsAt || task.row.startsAt <= t)
      throw new HttpError(409, 'no_starts_at', 'Set a future start time before watching');
    const keywords = [...new Set(body.keywords)];
    const [existing] = await db.select().from(taskWatches).where(eq(taskWatches.taskId, task.row.id));
    const next = putNextCheck(t, task.row.startsAt, body.lead, keywords, task.node.completed, existing);
    await db.transaction(async (tx) => {
      // Serialize enables per owner so two concurrent PUTs cannot both slip under the cap.
      await tx.execute(sql`select pg_advisory_xact_lock(hashtext(${'watch:' + owner}))`);
      // Only active watches count (an inactive one costs nothing), and only an active one is capped.
      if (next !== null && (await activeOthers(tx, owner, task.row.id, t)) >= limits.maxActive)
        throw new HttpError(409, 'watch_limit', `At most ${limits.maxActive} active watches at once`);
      await tx
        .insert(taskWatches)
        .values({ taskId: task.row.id, lead: body.lead, keywords, nextCheckAt: next })
        .onConflictDoUpdate({
          target: taskWatches.taskId,
          set: { lead: body.lead, keywords, nextCheckAt: next },
        });
    });
    return view(owner, params.taskId);
  });

  route(app, owner, routes.deleteWatch, async ({ owner, params }) => {
    const { task } = await loadTask(db, owner, params.taskId);
    await db.transaction(async (tx) => {
      await tx.delete(watchItems).where(eq(watchItems.taskId, task.row.id));
      await tx.delete(taskWatches).where(eq(taskWatches.taskId, task.row.id));
    });
    return view(owner, params.taskId);
  });

  route(app, owner, routes.seenWatch, async ({ owner, params }) => {
    const { task } = await loadTask(db, owner, params.taskId);
    await db.update(taskWatches).set({ lastViewedAt: now() }).where(eq(taskWatches.taskId, task.row.id));
    return view(owner, params.taskId);
  });
}
