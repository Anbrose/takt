import { eq } from 'drizzle-orm';
import type { buildApp } from '../src/app.ts';
import type { Db } from '../src/db/client.ts';
import { tasks } from '../src/db/schema.ts';

/**
 * Starts a run of `projectId` through the API and returns it with `runIds`: template task id → the
 * id of its copy in the run (the template root maps to the run root).
 */
export async function startTestRun(
  app: ReturnType<typeof buildApp>,
  db: Db,
  projectId: string,
  startsAt: Date | string,
  owner?: string,
) {
  const res = await app.inject({
    method: 'POST',
    url: `/projects/${projectId}/runs`,
    payload: { startsAt: typeof startsAt === 'string' ? startsAt : startsAt.toISOString() },
    headers: owner ? { 'x-test-owner': owner } : {},
  });
  if (res.statusCode !== 201) throw new Error(`start run: ${res.statusCode} ${res.body}`);
  const run = res.json().run as { id: string; rootTaskId: string };
  const rows = await db
    .select({ id: tasks.id, sourceTaskId: tasks.sourceTaskId })
    .from(tasks)
    .where(eq(tasks.runId, run.id));
  const runIds = new Map(rows.map((r) => [r.sourceTaskId!, r.id]));
  return { run, runIds };
}

/** Rewrites a fixture-key → template-id map to point at the run's copies. */
export const inRun = (ids: Map<string, string>, runIds: Map<string, string>) =>
  new Map([...ids].map(([k, v]) => [k, runIds.get(v)!]));
