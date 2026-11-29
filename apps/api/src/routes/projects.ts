import { and, desc, eq, isNull } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { projects, tasks } from '../db/schema.ts';
import { route, type ResolveOwner } from '../http.ts';
import type { Loaded } from '../services/tree.ts';
import { assertProject, loadTree, projectOut, summaryOf } from '../services/tree.ts';

export async function createProject(
  db: Db,
  owner: string,
  name: string,
  settings: { currency?: string | undefined; timeZone?: string | undefined } = {},
) {
  return db.transaction(async (tx) => {
    const [p] = await tx
      .insert(projects)
      .values({
        ownerId: owner,
        name,
        ...(settings.currency ? { currency: settings.currency } : {}),
        ...(settings.timeZone ? { timeZone: settings.timeZone } : {}),
      })
      .returning();
    const [root] = await tx
      .insert(tasks)
      .values({ projectId: p!.id, parentId: null, position: 0, name, short: name })
      .returning({ id: tasks.id });
    return projectOut(p!, root!.id);
  });
}

function treeTask(l: Loaded) {
  return { ...summaryOf(l), parentId: l.row.parentId, position: l.row.position };
}

export function projectRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner) {
  route(app, owner, routes.listProjects, async ({ owner }) => {
    const rows = await db
      .select({ p: projects, rootTaskId: tasks.id })
      .from(projects)
      .innerJoin(tasks, and(eq(tasks.projectId, projects.id), isNull(tasks.parentId)))
      .where(eq(projects.ownerId, owner))
      .orderBy(desc(projects.createdAt), desc(projects.id));
    return { projects: rows.map((r) => projectOut(r.p, r.rootTaskId)) };
  });

  route(app, owner, routes.createProject, async ({ owner, body }) =>
    createProject(db, owner, body.name, body),
  );

  route(app, owner, routes.getProject, async ({ owner, params }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    return projectOut(p, rootTaskId);
  });

  route(app, owner, routes.getProjectTree, async ({ owner, params }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    const tree = await loadTree(db, p.id);
    // Parent-first: breadth-first from the root, siblings by position (children are already ordered).
    const out: ReturnType<typeof treeTask>[] = [];
    for (let queue = [tree.root]; queue.length; ) {
      const next = [];
      for (const l of queue) {
        out.push(treeTask(l));
        next.push(...l.node.children.map((c) => tree.byId.get(c.id)!));
      }
      queue = next;
    }
    return { project: projectOut(p, rootTaskId), tasks: out };
  });

  route(app, owner, routes.updateProject, async ({ owner, params, body }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    return db.transaction(async (tx) => {
      const set = {
        ...(body.name !== undefined ? { name: body.name } : {}),
        ...(body.currency !== undefined ? { currency: body.currency } : {}),
        ...(body.timeZone !== undefined ? { timeZone: body.timeZone } : {}),
      };
      const [updated] = await tx.update(projects).set(set).where(eq(projects.id, p.id)).returning();
      if (body.name !== undefined) {
        // The hidden root task mirrors the project name (it shows as the run-mode path).
        await tx
          .update(tasks)
          .set({ name: body.name, short: body.name })
          .where(and(eq(tasks.projectId, p.id), isNull(tasks.parentId)));
      }
      return projectOut(updated!, rootTaskId);
    });
  });

  route(app, owner, routes.deleteProject, async ({ owner, params }) => {
    const { p } = await assertProject(db, owner, params.projectId);
    // tasks and prerequisites go with it (ON DELETE CASCADE).
    await db.delete(projects).where(eq(projects.id, p.id));
    return { id: p.id };
  });
}
