import { and, desc, eq, isNull } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { projects, tasks } from '../db/schema.ts';
import { route, type ResolveOwner } from '../http.ts';
import { activeRunCounts } from '../services/runs.ts';
import { assertProject, loadTree, projectOut, summaryOf, type Loaded, type ProjectRow, type ProjectTree } from '../services/tree.ts';
import { projectsWithNews, treeBadges, type WatchCtx } from '../services/watch-view.ts';
import { projectFilesPrefix, type AudioStore } from '../storage/audio-store.ts';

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

function treeTask(l: Loaded, badges: Awaited<ReturnType<typeof treeBadges>>, byId: Map<string, Loaded>) {
  return { ...summaryOf(l, badges, byId), parentId: l.row.parentId, position: l.row.position };
}

/** Every task of a tree, parent-first: breadth-first from the root, siblings by position. */
export function treeTasks(tree: ProjectTree, badges: Awaited<ReturnType<typeof treeBadges>>) {
  const out: ReturnType<typeof treeTask>[] = [];
  for (let queue = [tree.root]; queue.length; ) {
    const next = [];
    for (const l of queue) {
      out.push(treeTask(l, badges, tree.byId));
      next.push(...l.node.children.map((c) => tree.byId.get(c.id)!));
    }
    queue = next;
  }
  return out;
}

/** The contract's Project with its watch news and active run count. */
export async function projectView(db: Db, owner: string, p: ProjectRow, rootTaskId: string) {
  const [news, active] = await Promise.all([projectsWithNews(db, owner), activeRunCounts(db, owner)]);
  return projectOut(p, rootTaskId, news.has(p.id), active.get(p.id) ?? 0);
}

export function projectRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner, ctx: WatchCtx, store: AudioStore) {

  route(app, owner, routes.listProjects, async ({ owner }) => {
    const rows = await db
      .select({ p: projects, rootTaskId: tasks.id })
      .from(projects)
      .innerJoin(tasks, and(eq(tasks.projectId, projects.id), isNull(tasks.parentId), isNull(tasks.runId)))
      .where(eq(projects.ownerId, owner))
      .orderBy(desc(projects.createdAt), desc(projects.id));
    const [news, active] = await Promise.all([projectsWithNews(db, owner), activeRunCounts(db, owner)]);
    return {
      projects: rows.map((r) => projectOut(r.p, r.rootTaskId, news.has(r.p.id), active.get(r.p.id) ?? 0)),
    };
  });

  route(app, owner, routes.createProject, async ({ owner, body }) =>
    createProject(db, owner, body.name, body),
  );

  route(app, owner, routes.getProject, async ({ owner, params }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    return projectView(db, owner, p, rootTaskId);
  });

  route(app, owner, routes.getProjectTree, async ({ owner, params }) => {
    const { p, rootTaskId } = await assertProject(db, owner, params.projectId);
    const tree = await loadTree(db, { projectId: p.id, runId: null });
    return {
      project: await projectView(db, owner, p, rootTaskId),
      runId: null,
      tasks: treeTasks(tree, await treeBadges(db, tree, ctx)),
    };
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
        // The hidden template root mirrors the project name; run roots keep the name they started with.
        await tx
          .update(tasks)
          .set({ name: body.name, short: body.name })
          .where(and(eq(tasks.projectId, p.id), isNull(tasks.parentId), isNull(tasks.runId)));
      }
      return row!;
    });
    return projectView(db, owner, updated, rootTaskId);
  });

  route(app, owner, routes.deleteProject, async ({ owner, params }) => {
    const { p } = await assertProject(db, owner, params.projectId);
    // Photos first: if it fails the project stays, so a retry deletes them again.
    await store.deletePrefix(projectFilesPrefix(owner, p.id));
    // runs, tasks, files and prerequisites go with it (ON DELETE CASCADE).
    await db.delete(projects).where(eq(projects.id, p.id));
    return { id: p.id };
  });
}
