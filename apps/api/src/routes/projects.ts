import { and, desc, eq, isNull } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { projects, tasks } from '../db/schema.ts';
import { route, type ResolveOwner } from '../http.ts';
import type { Loaded } from '../services/tree.ts';
import { projectsWithNews, treeBadges, type WatchCtx } from '../services/watch-view.ts';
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

function treeTask(l: Loaded, badges: Awaited<ReturnType<typeof treeBadges>>) {
  return { ...summaryOf(l, badges), parentId: l.row.parentId, position: l.row.position };
}

export function projectRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner, ctx: WatchCtx) {
  const hasNews = async (owner: string, projectId: string) => (await projectsWithNews(db, owner)).has(projectId);

  route(app, owner, routes.listProjects, async ({ owner }) => {
    const rows = await db
      .select({ p: projects, rootTaskId: tasks.id })
      .from(projects)
      .innerJoin(tasks, and(eq(tasks.projectId, projects.id), isNull(tasks.parentId), isNull(tasks.runId)))
      .where(eq(projects.ownerId, owner))
      .orderBy(desc(projects.createdAt), desc(projects.id));
    const news = await projectsWithNews(db, owner);
    return { projects: rows.map((r) => projectOut(r.p, r.rootTaskId, news.has(r.p.id))) };
  });

  route(app, owner, routes.createProject, async ({ owner, body }) =>
    createProject(db, owner, body.name, body),
  );

  route(app, owner, routes.getProject, async ({ owner, params }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    return projectOut(p, rootTaskId, await hasNews(owner, p.id));
  });

  route(app, owner, routes.getProjectTree, async ({ owner, params }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    const tree = await loadTree(db, { projectId: p.id, runId: null });
    const badges = await treeBadges(db, tree, ctx);
    // Parent-first: breadth-first from the root, siblings by position (children are already ordered).
    const out: ReturnType<typeof treeTask>[] = [];
    for (let queue = [tree.root]; queue.length; ) {
      const next = [];
      for (const l of queue) {
        out.push(treeTask(l, badges));
        next.push(...l.node.children.map((c) => tree.byId.get(c.id)!));
      }
      queue = next;
    }
    return { project: projectOut(p, rootTaskId, await hasNews(owner, p.id)), tasks: out };
  });

  route(app, owner, routes.updateProject, async ({ owner, params, body }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    const updated = await db.transaction(async (tx) => {
      const set = {
        ...(body.name !== undefined ? { name: body.name } : {}),
        ...(body.currency !== undefined ? { currency: body.currency } : {}),
        ...(body.timeZone !== undefined ? { timeZone: body.timeZone } : {}),
      };
      const [row] = await tx.update(projects).set(set).where(eq(projects.id, p.id)).returning();
      if (body.name !== undefined) {
        // The hidden root task mirrors the project name (it shows as the run-mode path).
        await tx
          .update(tasks)
          .set({ name: body.name, short: body.name })
          .where(and(eq(tasks.projectId, p.id), isNull(tasks.parentId), isNull(tasks.runId)));
      }
      return row!;
    });
    return projectOut(updated, rootTaskId, await hasNews(owner, p.id));
  });

  route(app, owner, routes.deleteProject, async ({ owner, params }) => {
    const { p } = await assertProject(db, owner, params.projectId);
    // tasks and prerequisites go with it (ON DELETE CASCADE).
    await db.delete(projects).where(eq(projects.id, p.id));
    return { id: p.id };
  });
}
