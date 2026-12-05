import { eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { runs, tasks } from '../db/schema.ts';
import { HttpError, route, type ResolveOwner } from '../http.ts';
import {
  assertRun,
  assertWritable,
  lockRun,
  runDetail,
  runKey,
  runsOf,
  runsOut,
  startRun,
  syncFinished,
  updateRun,
} from '../services/runs.ts';
import { assertProject, loadTask, loadTree } from '../services/tree.ts';
import { refreshTreeWatches, treeBadges, type WatchCtx } from '../services/watch-view.ts';
import { projectView, treeTasks } from './projects.ts';

export function runRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner, ctx: WatchCtx) {
  route(app, owner, routes.listRuns, async ({ owner, params }) => {
    await assertProject(db, owner, params.projectId);
    const all = await runsOut(db, owner, await runsOf(db, params.projectId));
    const active = all
      .filter((r) => r.finishedAt === null)
      .sort((a, b) => a.startsAt.localeCompare(b.startsAt));
    const finished = all
      .filter((r) => r.finishedAt !== null)
      .sort((a, b) => b.finishedAt!.localeCompare(a.finishedAt!));
    return { active, finished };
  });

  route(app, owner, routes.startRun, async ({ owner, params, body }) => {
    const row = await startRun(db, owner, params.projectId, {
      startsAt: new Date(body.startsAt),
      name: body.name,
    });
    const [run] = await runsOut(db, owner, [row]);
    return { run: run! };
  });

  route(app, owner, routes.getRun, async ({ owner, params }) => runDetail(db, owner, params.runId));

  route(app, owner, routes.updateRun, async ({ owner, params, body }) => {
    await updateRun(
      db,
      owner,
      params.runId,
      { ...body, startsAt: body.startsAt === undefined ? undefined : new Date(body.startsAt) },
      ctx.now(),
    );
    return runDetail(db, owner, params.runId);
  });

  route(app, owner, routes.deleteRun, async ({ owner, params }) => {
    const row = await assertRun(db, owner, params.runId);
    // The run's tasks, prerequisites and watches go with it (ON DELETE CASCADE).
    await db.delete(runs).where(eq(runs.id, row.id));
    return { id: row.id };
  });

  route(app, owner, routes.getRunTree, async ({ owner, params }) => {
    const row = await assertRun(db, owner, params.runId);
    const { p, rootTaskId } = await assertProject(db, owner, row.projectId);
    const tree = await loadTree(db, runKey(row));
    return {
      project: await projectView(db, owner, p, rootTaskId),
      runId: row.id,
      tasks: treeTasks(tree, await treeBadges(db, tree, ctx)),
    };
  });

  /** Completion / skip of a run task; `undone` = the change takes progress back. */
  const setState = async (
    owner: string,
    taskId: string,
    change: { completed: boolean } | { skipped: boolean },
  ) => {
    const { tree, task } = await loadTask(db, owner, taskId);
    const key = { projectId: tree.projectId, runId: tree.runId };
    // Template trees are refused before any lock (they have no run row).
    if (key.runId === null) await assertWritable(db, key, 'state');
    if (task.parent === null) throw new HttpError(409, 'root_task', 'The run root is not a step');
    const undone = 'completed' in change ? !change.completed : !change.skipped;
    await db.transaction(async (tx) => {
      await lockRun(tx, key.runId!);
      if ('completed' in change) {
        if (task.node.children.length > 0)
          throw new HttpError(409, 'not_a_leaf', 'Only leaf tasks are run steps');
        await tx
          .update(tasks)
          .set({ completedAt: change.completed ? (task.row.completedAt ?? new Date()) : null })
          .where(eq(tasks.id, taskId));
      } else {
        await tx
          .update(tasks)
          .set({ skippedAt: change.skipped ? (task.row.skippedAt ?? new Date()) : null })
          .where(eq(tasks.id, taskId));
      }
      await syncFinished(tx, key, undone);
    });
    // Completion is derived upwards, so ancestors' watches can change too.
    await refreshTreeWatches(db, key, ctx.now());
    return runDetail(db, owner, key.runId!);
  };

  route(app, owner, routes.completeTask, ({ owner, params }) =>
    setState(owner, params.taskId, { completed: true }),
  );
  route(app, owner, routes.reopenTask, ({ owner, params }) =>
    setState(owner, params.taskId, { completed: false }),
  );
  route(app, owner, routes.skipTask, ({ owner, params }) =>
    setState(owner, params.taskId, { skipped: true }),
  );
  route(app, owner, routes.unskipTask, ({ owner, params }) =>
    setState(owner, params.taskId, { skipped: false }),
  );
}
