import { and, asc, desc, eq, inArray } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { routes } from '@takt/contract';
import type { Db } from '../db/client.ts';
import { fileSteps, projectFiles, projects, runs, tasks } from '../db/schema.ts';
import { HttpError, notFound, route, type ResolveOwner } from '../http.ts';
import { assertRun, assertWritable, lockRun, runKey } from '../services/runs.ts';
import { assertProject } from '../services/tree.ts';
import { fileObject, type AudioStore } from '../storage/audio-store.ts';

type FileRow = typeof projectFiles.$inferSelect;

const READ_URL_TTL_SECONDS = 3600;

/** The contract's ProjectFile for each row, in the same order. */
async function filesOut(db: Db, rows: FileRow[]) {
  const steps = rows.length
    ? await db
        .select({
          fileId: fileSteps.fileId,
          runId: fileSteps.runId,
          taskId: fileSteps.taskId,
          taskName: tasks.name,
        })
        .from(fileSteps)
        .innerJoin(tasks, eq(tasks.id, fileSteps.taskId))
        .innerJoin(runs, eq(runs.id, fileSteps.runId))
        .where(
          inArray(
            fileSteps.fileId,
            rows.map((r) => r.id),
          ),
        )
        .orderBy(asc(runs.createdAt), asc(runs.id))
    : [];
  return rows.map((r) => ({
    id: r.id,
    projectId: r.projectId,
    width: r.width,
    height: r.height,
    uploaded: r.uploadedAt !== null,
    createdAt: r.createdAt.toISOString(),
    steps: steps
      .filter((s) => s.fileId === r.id)
      .map(({ runId, taskId, taskName }) => ({ runId, taskId, taskName })),
  }));
}

export function fileRoutes(app: FastifyInstance, db: Db, owner: ResolveOwner, store: AudioStore) {
  /** A file the owner may access, or 404. */
  const load = async (owner: string, fileId: string): Promise<FileRow> => {
    const [hit] = await db
      .select({ f: projectFiles })
      .from(projectFiles)
      .innerJoin(projects, eq(projects.id, projectFiles.projectId))
      .where(and(eq(projectFiles.id, fileId), eq(projects.ownerId, owner)));
    if (!hit) throw notFound('File');
    return hit.f;
  };
  const one = async (row: FileRow) => (await filesOut(db, [row]))[0]!;

  route(app, owner, routes.listFiles, async ({ owner, params }) => {
    await assertProject(db, owner, params.projectId);
    const rows = await db
      .select()
      .from(projectFiles)
      .where(eq(projectFiles.projectId, params.projectId))
      .orderBy(desc(projectFiles.createdAt), desc(projectFiles.id));
    return { files: await filesOut(db, rows) };
  });

  route(app, owner, routes.createFile, async ({ owner, params, body }) => {
    await assertProject(db, owner, params.projectId);
    await db
      .insert(projectFiles)
      .values({ id: body.id, projectId: params.projectId, width: body.width, height: body.height })
      .onConflictDoNothing({ target: projectFiles.id });
    const [row] = await db.select().from(projectFiles).where(eq(projectFiles.id, body.id));
    if (row?.projectId !== params.projectId)
      throw new HttpError(409, 'file_id_taken', 'File id is already in use');
    return one(row);
  });

  route(app, owner, routes.uploadFile, async ({ owner, params }) => {
    const row = await load(owner, params.fileId);
    const ticket = await store.createUpload(fileObject(owner, row.projectId, row.id), 'image/jpeg');
    return { uploadUrl: ticket.uploadUrl, expiresAt: ticket.expiresAt.toISOString() };
  });

  route(app, owner, routes.completeFile, async ({ owner, params }) => {
    const row = await load(owner, params.fileId);
    if (row.uploadedAt) return one(row);
    if (!(await store.stat(fileObject(owner, row.projectId, row.id))))
      throw new HttpError(409, 'file_missing', 'The photo has not been uploaded');
    const [updated] = await db
      .update(projectFiles)
      .set({ uploadedAt: new Date() })
      .where(eq(projectFiles.id, row.id))
      .returning();
    if (!updated) throw notFound('File');
    return one(updated);
  });

  route(app, owner, routes.fileUrl, async ({ owner, params }) => {
    const row = await load(owner, params.fileId);
    if (!row.uploadedAt) throw new HttpError(409, 'file_missing', 'The photo has not been uploaded');
    const read = await store.readUrl(fileObject(owner, row.projectId, row.id), READ_URL_TTL_SECONDS);
    return { url: read.url, expiresAt: read.expiresAt.toISOString() };
  });

  /** The run both may use, or an error: same owner, same project. */
  const runFor = async (owner: string, file: FileRow, runId: string) => {
    const run = await assertRun(db, owner, runId);
    if (run.projectId !== file.projectId)
      throw new HttpError(400, 'cross_tree', 'The run belongs to another project');
    return run;
  };

  route(app, owner, routes.attachFile, async ({ owner, params, body }) => {
    const file = await load(owner, params.fileId);
    const run = await runFor(owner, file, params.runId);
    await db.transaction(async (tx) => {
      await lockRun(tx, run.id);
      await assertWritable(tx, runKey(run), 'edit');
      const [task] = await tx
        .select({ parentId: tasks.parentId })
        .from(tasks)
        .where(and(eq(tasks.id, body.taskId), eq(tasks.runId, run.id)));
      if (!task) throw new HttpError(400, 'cross_tree', 'The step is not in this run');
      if (task.parentId === null) throw new HttpError(409, 'root_task', 'The run root is not a step');
      const [child] = await tx
        .select({ id: tasks.id })
        .from(tasks)
        .where(eq(tasks.parentId, body.taskId))
        .limit(1);
      if (child) throw new HttpError(409, 'not_a_leaf', 'Files go on steps, not on stages');
      await tx
        .insert(fileSteps)
        .values({ fileId: file.id, runId: run.id, taskId: body.taskId })
        .onConflictDoUpdate({ target: [fileSteps.fileId, fileSteps.runId], set: { taskId: body.taskId } });
    });
    return one(file);
  });

  route(app, owner, routes.detachFile, async ({ owner, params }) => {
    const file = await load(owner, params.fileId);
    const run = await runFor(owner, file, params.runId);
    await db.transaction(async (tx) => {
      await lockRun(tx, run.id);
      await assertWritable(tx, runKey(run), 'edit');
      await tx.delete(fileSteps).where(and(eq(fileSteps.fileId, file.id), eq(fileSteps.runId, run.id)));
    });
    return one(file);
  });

  route(app, owner, routes.deleteFile, async ({ owner, params }) => {
    const row = await load(owner, params.fileId);
    // Photo first: if it fails the row stays, so a retry finds the file and deletes the photo again.
    await store.deletePrefix(fileObject(owner, row.projectId, row.id));
    await db.delete(projectFiles).where(eq(projectFiles.id, row.id));
    return { id: row.id };
  });
}
