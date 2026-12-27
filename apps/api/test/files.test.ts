import { eq } from 'drizzle-orm';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.ts';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { fileSteps, projectFiles, projects } from '../src/db/schema.ts';
import { fileObject, MemoryAudioStore } from '../src/storage/audio-store.ts';
import { startTestRun } from './helpers.ts';

const F1 = '11111111-1111-4111-8111-111111111111';
const F2 = '22222222-2222-4222-8222-222222222222';
const GONE = '99999999-9999-4999-8999-999999999999';

let handle: DbHandle;
let app: ReturnType<typeof buildApp>;
let store: MemoryAudioStore;
/** 日本: 大阪 › (大阪城, 道顿堀), 浅草寺. */
let project: string;
let t: { osaka: string; castle: string; dotonbori: string; asakusa: string };

// One database for the file (opening one takes most of a second); every test starts without projects.
beforeAll(async () => {
  handle = await openDb();
});
afterAll(async () => {
  await handle.close();
});

async function call(method: string, url: string, payload?: unknown, owner?: string) {
  const res = await app.inject({
    method: method as 'GET',
    url,
    ...(payload === undefined ? {} : { payload: payload as object }),
    headers: owner ? { 'x-test-owner': owner } : {},
  });
  return { status: res.statusCode, body: res.json() };
}

const add = async (parent: string, name: string) =>
  (await call('POST', `/tasks/${parent}/children`, { name })).body.id as string;

beforeEach(async () => {
  await handle.db.delete(projects);
  store = new MemoryAudioStore();
  app = buildApp({
    db: handle.db,
    audioStore: store,
    resolveOwner: (req) => (req.headers['x-test-owner'] as string) ?? 'local',
  });
  const p = (await call('POST', '/projects', { name: '日本' })).body;
  project = p.id;
  const osaka = await add(p.rootTaskId, '大阪');
  t = {
    osaka,
    castle: await add(osaka, '大阪城'),
    dotonbori: await add(osaka, '道顿堀'),
    asakusa: await add(p.rootTaskId, '浅草寺'),
  };
});

const create = (id: string, to = project, owner?: string) =>
  call('POST', `/projects/${to}/files`, { id, width: 1200, height: 1600 }, owner);
const list = async () => (await call('GET', `/projects/${project}/files`)).body.files;
/** Creates `id` and stores its photo. */
async function uploaded(id: string) {
  await create(id);
  await call('POST', `/files/${id}/upload`);
  store.put(fileObject('local', project, id), 1000);
  return call('POST', `/files/${id}/complete`);
}

describe('files', () => {
  it('creates idempotently and lists newest first', async () => {
    const a = await create(F1);
    expect(a.status).toBe(200);
    expect(a.body).toMatchObject({
      id: F1,
      projectId: project,
      width: 1200,
      height: 1600,
      uploaded: false,
      steps: [],
    });
    expect((await create(F1)).body).toEqual(a.body);
    await create(F2);
    expect((await list()).map((f: { id: string }) => f.id)).toEqual([F2, F1]);
  });

  it('refuses an id used by another project, and bad sizes', async () => {
    await create(F1);
    const other = (await call('POST', '/projects', { name: '京都' })).body.id;
    expect(await create(F1, other)).toMatchObject({ status: 409, body: { error: 'file_id_taken' } });
    const bad = await call('POST', `/projects/${project}/files`, { id: F2, width: 0, height: 10 });
    expect(bad.status).toBe(400);
  });

  it('uploads, confirms and hands out a read URL; repeats are harmless', async () => {
    await create(F1);
    const ticket = await call('POST', `/files/${F1}/upload`);
    expect(ticket.status).toBe(200);
    expect(ticket.body.uploadUrl).toContain(fileObject('local', project, F1));
    expect(await call('POST', `/files/${F1}/complete`)).toMatchObject({ status: 409, body: { error: 'file_missing' } });
    expect(await call('GET', `/files/${F1}/url`)).toMatchObject({ status: 409, body: { error: 'file_missing' } });
    store.put(fileObject('local', project, F1), 1000);
    const done = await call('POST', `/files/${F1}/complete`);
    expect(done).toMatchObject({ status: 200, body: { uploaded: true } });
    expect(await call('POST', `/files/${F1}/complete`)).toEqual(done);
    const url = await call('GET', `/files/${F1}/url`);
    expect(url.body.url).toContain(fileObject('local', project, F1));
  });

  it('keeps every route to the owner', async () => {
    await uploaded(F1);
    const { run, runIds } = await startTestRun(app, handle.db, project, '2026-12-20T00:00:00Z');
    const as = (method: string, url: string, body?: unknown) => call(method, url, body, 'someone');
    expect((await as('GET', `/projects/${project}/files`)).status).toBe(404);
    expect((await create(F2, project, 'someone')).status).toBe(404);
    expect((await as('POST', `/files/${F1}/upload`)).status).toBe(404);
    expect((await as('POST', `/files/${F1}/complete`)).status).toBe(404);
    expect((await as('GET', `/files/${F1}/url`)).status).toBe(404);
    const step = `/files/${F1}/steps/${run.id}`;
    expect((await as('PUT', step, { taskId: runIds.get(t.castle) })).status).toBe(404);
    expect((await as('DELETE', step)).status).toBe(404);
    expect((await as('DELETE', `/files/${F1}`)).status).toBe(404);
    expect(await list()).toHaveLength(1);
  });

  it('deletes the photo with the file; a failed storage delete keeps the row', async () => {
    await uploaded(F1);
    const del = store.deletePrefix.bind(store);
    store.deletePrefix = async () => {
      throw new Error('gcs down');
    };
    expect((await call('DELETE', `/files/${F1}`)).status).toBe(500);
    expect(await list()).toHaveLength(1);
    store.deletePrefix = del;
    expect(await call('DELETE', `/files/${F1}`)).toEqual({ status: 200, body: { id: F1 } });
    expect(await store.stat(fileObject('local', project, F1))).toBeNull();
    expect(await list()).toEqual([]);
    expect((await call('DELETE', `/files/${F1}`)).status).toBe(404);
  });

  it('deleting the project deletes its photos only', async () => {
    await uploaded(F1);
    const other = fileObject('local', GONE, F2);
    store.put(other, 5);
    expect((await call('DELETE', `/projects/${project}`)).status).toBe(200);
    expect(await store.stat(fileObject('local', project, F1))).toBeNull();
    expect(await store.stat(other)).not.toBeNull();
    expect(await handle.db.select().from(projectFiles)).toEqual([]);
  });
});

describe('files on steps', () => {
  it('attaches, moves and detaches, one step per run', async () => {
    await create(F1);
    const a = await startTestRun(app, handle.db, project, '2026-12-20T00:00:00Z');
    const b = await startTestRun(app, handle.db, project, '2027-03-14T00:00:00Z');
    const castle = a.runIds.get(t.castle)!;
    const put = (run: string, taskId: string) => call('PUT', `/files/${F1}/steps/${run}`, { taskId });

    const first = await put(a.run.id, castle);
    expect(first.status).toBe(200);
    expect(first.body.steps).toEqual([{ runId: a.run.id, taskId: castle, taskName: '大阪城' }]);
    expect(await put(a.run.id, castle)).toEqual(first);

    const moved = await put(a.run.id, a.runIds.get(t.asakusa)!);
    expect(moved.body.steps.map((s: { taskName: string }) => s.taskName)).toEqual(['浅草寺']);
    expect((await put(b.run.id, b.runIds.get(t.dotonbori)!)).body.steps).toHaveLength(2);

    const off = await call('DELETE', `/files/${F1}/steps/${a.run.id}`);
    expect(off.body.steps.map((s: { runId: string }) => s.runId)).toEqual([b.run.id]);
    expect(await call('DELETE', `/files/${F1}/steps/${a.run.id}`)).toEqual(off);
    expect(await list()).toEqual([off.body]);
  });

  it('lists steps by the age of their run', async () => {
    await create(F1);
    const made: string[] = [];
    for (let i = 0; i < 4; i++) {
      const { run, runIds } = await startTestRun(app, handle.db, project, '2026-12-20T00:00:00Z');
      made.push(run.id);
      await call('PUT', `/files/${F1}/steps/${run.id}`, { taskId: runIds.get(t.castle) });
    }
    expect((await list())[0].steps.map((s: { runId: string }) => s.runId)).toEqual(made);
  });

  it('refuses steps of another tree, the root, stages and unknown runs', async () => {
    await create(F1);
    const a = await startTestRun(app, handle.db, project, '2026-12-20T00:00:00Z');
    const b = await startTestRun(app, handle.db, project, '2027-03-14T00:00:00Z');
    const put = (run: string, taskId: string) => call('PUT', `/files/${F1}/steps/${run}`, { taskId });
    const err = (status: number, error: string) => ({ status, body: { error } });
    expect(await put(a.run.id, t.castle)).toMatchObject(err(400, 'cross_tree'));
    expect(await put(a.run.id, b.runIds.get(t.castle)!)).toMatchObject(err(400, 'cross_tree'));
    expect(await put(a.run.id, a.run.rootTaskId)).toMatchObject(err(409, 'root_task'));
    expect(await put(a.run.id, a.runIds.get(t.osaka)!)).toMatchObject(err(409, 'not_a_leaf'));
    expect(await put(GONE, a.runIds.get(t.castle)!)).toMatchObject(err(404, 'not_found'));

    // A run of another project.
    const p2 = (await call('POST', '/projects', { name: '京都' })).body;
    const s2 = await add(p2.rootTaskId, '清水寺');
    const c = await startTestRun(app, handle.db, p2.id, '2026-12-20T00:00:00Z');
    expect(await put(c.run.id, c.runIds.get(s2)!)).toMatchObject(err(400, 'cross_tree'));
  });

  it('leaves a finished run alone', async () => {
    await create(F1);
    const { run, runIds } = await startTestRun(app, handle.db, project, '2026-12-20T00:00:00Z');
    const url = `/files/${F1}/steps/${run.id}`;
    await call('PUT', url, { taskId: runIds.get(t.castle) });
    await call('PATCH', `/runs/${run.id}`, { finished: true });
    expect(await call('PUT', url, { taskId: runIds.get(t.asakusa) })).toMatchObject({
      status: 409,
      body: { error: 'run_finished' },
    });
    expect(await call('DELETE', url)).toMatchObject({ status: 409, body: { error: 'run_finished' } });
    expect((await list())[0].steps).toHaveLength(1);
  });

  it('keeps the photo when its step or run is deleted', async () => {
    await create(F1);
    const { run } = await startTestRun(app, handle.db, project, '2026-12-20T00:00:00Z');
    const extra = await add(run.rootTaskId, '温泉');
    const url = `/files/${F1}/steps/${run.id}`;
    expect((await call('PUT', url, { taskId: extra })).status).toBe(200);
    expect((await call('DELETE', `/tasks/${extra}`)).status).toBe(200);
    expect((await list())[0].steps).toEqual([]);

    const again = await add(run.rootTaskId, '温泉');
    await call('PUT', url, { taskId: again });
    expect((await call('DELETE', `/runs/${run.id}`)).status).toBe(200);
    expect((await list())[0].steps).toEqual([]);
    expect(await handle.db.select().from(fileSteps).where(eq(fileSteps.fileId, F1))).toEqual([]);
  });
});
