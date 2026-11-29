import { and, eq, ne, sql } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { projects, taskWatches, tasks, watchItems } from '../db/schema.ts';
import { HttpError, route, type ResolveOwner } from '../http.ts';
import { loadTask } from '../services/tree.ts';
import { nextCheckAt } from '../services/watch-rules.ts';
import { watchView, type WatchCtx } from '../services/watch-view.ts';

export function watchRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner, { now, limits }: WatchCtx) {
  const view = (owner: string, taskId: string) => watchView(db, owner, taskId, now(), limits);

  route(app, owner, routes.getWatch, async ({ owner, params }) => view(owner, params.taskId));

  route(app, owner, routes.putWatch, async ({ owner, params, body }) => {
    const { task } = await loadTask(db, owner, params.taskId);
    if (task.parent === null) throw new HttpError(409, 'root_task', 'The project root cannot be watched');
    if (!task.row.startsAt) throw new HttpError(409, 'no_starts_at', 'Set a start time before watching');
    const keywords = [...new Set(body.keywords)];
    const next = nextCheckAt(now(), task.row.startsAt, body.lead, task.node.completed);
    await db.transaction(async (tx) => {
      // Serialize enables per owner so two concurrent PUTs cannot both slip under the cap.
      await tx.execute(sql`select pg_advisory_xact_lock(hashtext(${'watch:' + owner}))`);
      const [{ others } = { others: 0 }] = await tx
        .select({ others: sql<number>`count(*)::int` })
        .from(taskWatches)
        .innerJoin(tasks, eq(tasks.id, taskWatches.taskId))
        .innerJoin(projects, eq(projects.id, tasks.projectId))
        .where(and(eq(projects.ownerId, owner), ne(taskWatches.taskId, task.row.id)));
      if (Number(others) >= limits.maxActive)
        throw new HttpError(409, 'watch_limit', `At most ${limits.maxActive} watches at once`);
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
