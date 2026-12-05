import { eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { tasks } from '../db/schema.ts';
import { HttpError, route, type ResolveOwner } from '../http.ts';
import { assertWritable } from '../services/runs.ts';
import { loadTask, summaryOf } from '../services/tree.ts';
import { refreshNextCheck, treeBadges, type WatchCtx } from '../services/watch-view.ts';

export function taskRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner, ctx: WatchCtx) {
  route(app, owner, routes.updateTask, async ({ owner, params, body }) => {
    const { tree, task } = await loadTask(db, owner, params.taskId);
    const key = { projectId: tree.projectId, runId: tree.runId };
    await assertWritable(db, key, 'edit');
    if (body.startsAt != null) await assertWritable(db, key, 'state');
    if (task.parent === null) {
      throw new HttpError(409, 'root_task', 'The project root cannot be edited; rename the project instead');
    }
    if (body.durationMinutes != null && task.node.children.length > 0) {
      throw new HttpError(409, 'derived_duration', 'A task with children takes its duration from them');
    }
    const set: Partial<typeof tasks.$inferInsert> = {};
    if (body.name !== undefined) set.name = body.name;
    if (body.short !== undefined) set.short = body.short;
    if (body.place !== undefined) set.place = body.place;
    if (body.address !== undefined) set.address = body.address;
    if (body.lat !== undefined) {
      set.lat = body.lat;
      set.lng = body.lng ?? null;
    }
    if (body.durationMinutes !== undefined) set.durationMinutes = body.durationMinutes;
    if (body.cost !== undefined) {
      set.costAmount = body.cost?.amount ?? null;
      set.costCurrency = body.cost?.currency ?? null;
    }
    if (body.startsAt !== undefined) set.startsAt = body.startsAt ? new Date(body.startsAt) : null;
    if (Object.keys(set).length > 0) await db.update(tasks).set(set).where(eq(tasks.id, task.row.id));
    if (body.startsAt !== undefined) await refreshNextCheck(db, task.row.id, ctx.now());
    const { tree: afterTree, task: after } = await loadTask(db, owner, params.taskId);
    return summaryOf(after, await treeBadges(db, afterTree, ctx), afterTree.byId);
  });
}
