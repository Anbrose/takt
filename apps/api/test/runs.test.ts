import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { eq, isNotNull, sql } from 'drizzle-orm';
import { buildApp } from '../src/app.ts';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { runs, tasks } from '../src/db/schema.ts';
import { seedTrip } from '../src/db/seed.ts';
import { loadTree } from '../src/services/tree.ts';
import { inRun, startTestRun } from './helpers.ts';

let handle: DbHandle;
let projectId: string;
let templateIds: Map<string, string>;
let templateRoot: string;
/** Every SQL statement since the last reset, in order. */
let queries: string[] = [];

beforeEach(async () => {
  handle = await openDb({ logger: { logQuery: (q) => queries.push(q) } });
  const seeded = await seedTrip(handle.db, 'local');
  projectId = seeded.project.id;
  templateRoot = seeded.project.rootTaskId;
  templateIds = seeded.ids;
});
afterEach(async () => {
  await handle.close();
});

const count = async (query: string) => {
  const res = (await handle.db.execute(sql.raw(query))) as { rows: { n: string | number }[] };
  return Number(res.rows[0]!.n);
};

describe('migration', () => {
  it('a seeded project still has exactly one template root and no runs', async () => {
    expect(await count('select count(*) as n from runs')).toBe(0);
    expect(await count('select count(*) as n from tasks where parent_id is null')).toBe(1);
  });
});

describe('trees', () => {
  it('template tree ignores run rows', async () => {
    const app = buildApp({ db: handle.db, resolveOwner: () => 'local' });
    try {
      const tree = async () =>
        (await app.inject({ method: 'GET', url: `/projects/${projectId}/tree` })).json();
      const before = await tree();
      for (const name of ['run A', 'run B']) {
        const [run] = await handle.db.insert(runs).values({ projectId, name }).returning();
        const [runRoot] = await handle.db
          .insert(tasks)
          .values({ projectId, runId: run!.id, parentId: null, position: 0, name, short: name })
          .returning();
        await handle.db.insert(tasks).values({
          projectId,
          runId: run!.id,
          parentId: runRoot!.id,
          position: 0,
          name: '一步',
          short: '一步',
        });
      }
      const after = await tree();
      expect(after.tasks).toHaveLength(before.tasks.length);
      expect(after.tasks).toEqual(before.tasks);
      expect(after.runId).toBeNull();
    } finally {
      await app.close();
    }
  });
});

const START = '2026-12-10T01:00:00.000Z';
const HOUR = 3_600_000;
const DAY = 24 * HOUR;

describe('runs', () => {
  let app: ReturnType<typeof buildApp>;
  beforeEach(() => {
    app = buildApp({
      db: handle.db,
      resolveOwner: (req) => (req.headers['x-test-owner'] as string) ?? 'local',
    });
  });
  afterEach(async () => {
    await app.close();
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
  const start = async (startsAt = START) => {
    const { run, runIds } = await startTestRun(app, handle.db, projectId, startsAt);
    const ids = inRun(templateIds, runIds);
    return { run, runIds, id: (key: string) => ids.get(key)! };
  };
  type TreeTask = { id: string; name: string; parentId: string | null; position: number; skipped: boolean };
  const runTree = async (runId: string) => (await call('GET', `/runs/${runId}/tree`)).body;
  const templateTree = async () => (await call('GET', `/projects/${projectId}/tree`)).body;
  const shape = (t: { tasks: TreeTask[] }) => t.tasks.map((x) => x.name);
  const current = (r: { body: { state: { current: { task: { name: string } } | null } } }) =>
    r.body.state.current?.task.name ?? null;
  const leaves = async (runId: string) => {
    const t: TreeTask[] = (await runTree(runId)).tasks;
    const parents = new Set(t.map((x) => x.parentId));
    // Depth-first order matches the run order.
    const kids = (pid: string): TreeTask[] =>
      t.filter((x) => x.parentId === pid).sort((a, b) => a.position - b.position);
    const out: string[] = [];
    const walk = (pid: string) => {
      for (const k of kids(pid)) {
        if (parents.has(k.id)) walk(k.id);
        else out.push(k.id);
      }
    };
    walk(t.find((x) => x.parentId === null)!.id);
    return out;
  };

  it('start copies the tree', async () => {
    const res = await call('POST', `/projects/${projectId}/runs`, { startsAt: START });
    expect(res.status).toBe(201);
    const run = res.body.run;
    expect(run).toMatchObject({
      projectId,
      name: '日本旅行 12/10',
      startsAt: START,
      finishedAt: null,
      done: 0,
      total: 16,
      watchNews: false,
    });
    const tpl = await templateTree();
    const tree = await runTree(run.id);
    expect(tree.runId).toBe(run.id);
    expect(tree.project.id).toBe(projectId);
    expect(shape(tree)).toEqual(shape(tpl));
    expect(tree.tasks.map((t: TreeTask) => t.position)).toEqual(tpl.tasks.map((t: TreeTask) => t.position));
    const tplIds = new Set(tpl.tasks.map((t: TreeTask) => t.id));
    expect(tree.tasks.some((t: TreeTask) => tplIds.has(t.id))).toBe(false);
    expect(tree.tasks[0]).toMatchObject({ id: run.rootTaskId, parentId: null, startsAt: START });
    const rows = await handle.db.select().from(tasks).where(eq(tasks.runId, run.id));
    const byId = new Map(rows.map((r) => [r.id, r]));
    tree.tasks.forEach((t: TreeTask, i: number) => {
      expect(byId.get(t.id)!.sourceTaskId).toBe(tpl.tasks[i].id);
    });
    // Prerequisites come along, not done.
    const castle = tree.tasks.find((t: { name: string }) => t.name === '大阪城天守阁');
    expect(castle.prerequisites.length).toBeGreaterThan(0);
    expect(castle.prerequisites.every((p: { done: boolean }) => !p.done)).toBe(true);

    const named = await call('POST', `/projects/${projectId}/runs`, { startsAt: START, name: ' 二刷 ' });
    expect(named.body.run.name).toBe('二刷');
    expect((await call('POST', `/projects/${projectId}/runs`, { startsAt: START }, 'eve')).status).toBe(404);
  });

  it('empty project cannot start', async () => {
    const p = await call('POST', '/projects', { name: '空' });
    const r = await call('POST', `/projects/${p.body.id}/runs`, { startsAt: START });
    expect(r).toMatchObject({ status: 409, body: { error: 'empty_project' } });
  });

  it('runs are independent', async () => {
    const a = await start();
    const b = await start();
    const bBefore = await runTree(b.run.id);
    const tplBefore = await templateTree();

    const top = await call('GET', `/tasks/${a.run.rootTaskId}/children`);
    expect(top.body.runId).toBe(a.run.id);
    const order = top.body.children.map((c: { id: string }) => c.id).reverse();
    expect(
      (
        await call('PUT', `/tasks/${a.run.rootTaskId}/children/order`, {
          ids: order,
          version: top.body.version,
        })
      ).status,
    ).toBe(200);
    expect((await call('POST', `/tasks/${a.id('usj')}/skip`)).status).toBe(200);
    expect((await call('PATCH', `/tasks/${a.id('castle')}`, { name: '大阪城' })).status).toBe(200);
    const pre = (await call('GET', `/tasks/${a.id('osaka')}/children`)).body.children[0].prerequisites[0].id;
    expect((await call('PATCH', `/prerequisites/${pre}`, { done: true })).body.done).toBe(true);
    expect((await call('POST', `/tasks/${a.id('osaka')}/children`, { name: '超市' })).status).toBe(201);

    const aTree = await runTree(a.run.id);
    expect(shape(aTree)).toContain('大阪城');
    expect(shape(aTree)).toContain('超市');
    expect(await runTree(b.run.id)).toEqual(bBefore);
    expect(await templateTree()).toEqual(tplBefore);
  });

  it('template rejects run-only writes', async () => {
    const castle = templateIds.get('castle')!;
    const patch = await call('PATCH', `/tasks/${castle}`, { startsAt: START });
    expect(patch).toMatchObject({ status: 409, body: { error: 'template_only_in_run' } });
    const create = await call('POST', `/tasks/${templateIds.get('osaka')}/children`, {
      name: 'x',
      startsAt: START,
    });
    expect(create).toMatchObject({ status: 409, body: { error: 'template_only_in_run' } });
    for (const [method, url] of [
      ['POST', `/tasks/${castle}/complete`],
      ['DELETE', `/tasks/${castle}/complete`],
      ['POST', `/tasks/${castle}/skip`],
      ['DELETE', `/tasks/${castle}/skip`],
    ] as const) {
      expect(await call(method, url)).toMatchObject({ status: 409, body: { error: 'template_only_in_run' } });
    }
    const pre = (await call('GET', `/tasks/${templateIds.get('osaka')}/children`)).body.children[0]
      .prerequisites[0];
    expect(await call('PATCH', `/prerequisites/${pre.id}`, { done: true })).toMatchObject({
      status: 409,
      body: { error: 'template_only_in_run' },
    });
    await handle.db
      .update(tasks)
      .set({ startsAt: new Date(Date.now() + DAY) })
      .where(eq(tasks.id, castle));
    expect(await call('PUT', `/tasks/${castle}/watch`, { lead: '1d', keywords: [] })).toMatchObject({
      status: 409,
      body: { error: 'template_only_in_run' },
    });
    // Ordinary template edits still work.
    expect((await call('PATCH', `/tasks/${castle}`, { name: '城' })).status).toBe(200);
  });

  it('complete / skip drive the current step', async () => {
    const { run, id } = await start();
    let r = await call('GET', `/runs/${run.id}`);
    expect(r.body.state).toMatchObject({ projectId, runId: run.id, index: 0, finished: false });
    expect(current(r)).toBe('大阪城天守阁');
    r = await call('POST', `/tasks/${id('castle')}/complete`);
    expect(current(r)).toBe('日本环球影城');
    expect(r.body.run.done).toBe(1);
    r = await call('POST', `/tasks/${id('usj')}/skip`);
    expect(current(r)).toBe('道顿堀');
    expect(r.body.run.done).toBe(2);
    r = await call('DELETE', `/tasks/${id('usj')}/skip`);
    expect(current(r)).toBe('日本环球影城');
    expect((await call('POST', `/tasks/${id('osaka')}/complete`)).body.error).toBe('not_a_leaf');
    expect((await call('POST', `/tasks/${run.rootTaskId}/skip`)).body.error).toBe('root_task');
  });

  it('skip derivation: a stage skips everything below; done-or-skipped children complete a parent', async () => {
    const { run, id } = await start();
    await call('POST', `/tasks/${id('osaka')}/skip`);
    const osaka = await call('GET', `/tasks/${id('osaka')}/children`);
    expect(osaka.body.children.every((c: { skipped: boolean }) => c.skipped)).toBe(true);
    let top = (await call('GET', `/tasks/${run.rootTaskId}/children`)).body.children;
    expect(top[0]).toMatchObject({ skipped: true, completed: true });

    // Every child skipped one by one: the (not skipped) parent is completed.
    const tokyo = (await call('GET', `/tasks/${id('tokyo')}/children`)).body.children as { id: string }[];
    for (const c of tokyo) await call('POST', `/tasks/${c.id}/skip`);
    top = (await call('GET', `/tasks/${run.rootTaskId}/children`)).body.children;
    expect(top[1]).toMatchObject({ skipped: false, completed: true });

    // Mixed completed / skipped children: completed.
    const hokkaido = (await call('GET', `/tasks/${id('hokkaido')}/children`)).body.children as {
      id: string;
    }[];
    for (const [i, c] of hokkaido.entries())
      await call('POST', `/tasks/${c.id}/${i % 2 ? 'skip' : 'complete'}`);
    const tree = await loadTree(handle.db, { projectId, runId: run.id });
    expect(tree.byId.get(id('hokkaido'))!.node).toMatchObject({ skipped: false, completed: true });
  });

  it('auto-finish and reopen', async () => {
    const { run } = await start();
    const all = await leaves(run.id);
    let r!: Awaited<ReturnType<typeof call>>;
    for (const [i, l] of all.entries())
      r = await call('POST', `/tasks/${l}/${i % 3 === 1 ? 'skip' : 'complete'}`);
    expect(r.body.run.finishedAt).not.toBeNull();
    expect(r.body.state.finished).toBe(true);
    const last = all[all.length - 1]!;
    r = await call('DELETE', `/tasks/${last}/complete`);
    expect(r.body.run.finishedAt).toBeNull();
    expect(r.body.state.current.task.id).toBe(last);

    // Finishing by skipping the last stage behaves the same.
    const stage = r.body.state.current.path[0].id;
    r = await call('POST', `/tasks/${stage}/skip`);
    expect(r.body.run.finishedAt).not.toBeNull();
    r = await call('DELETE', `/tasks/${stage}/skip`);
    expect(r.body.run.finishedAt).toBeNull();
    expect(r.body.state.current.task.id).toBe(last);
  });

  it('finished run is read-only', async () => {
    const { run, id } = await start();
    const f = await call('PATCH', `/runs/${run.id}`, { finished: true });
    expect(f.body.run.finishedAt).not.toBeNull();
    const err = { status: 409, body: { error: 'run_finished' } };
    expect(await call('POST', `/tasks/${id('osaka')}/children`, { name: 'x' })).toMatchObject(err);
    expect(await call('PATCH', `/tasks/${id('castle')}`, { name: 'x' })).toMatchObject(err);
    const lvl = (await call('GET', `/tasks/${id('osaka')}/children`)).body;
    expect(
      await call('PUT', `/tasks/${id('osaka')}/children/order`, {
        ids: lvl.children.map((c: { id: string }) => c.id),
        version: lvl.version,
      }),
    ).toMatchObject(err);
    expect(await call('POST', `/tasks/${id('castle')}/move`, { parentTaskId: id('tokyo') })).toMatchObject(
      err,
    );
    expect(
      await call('PATCH', `/prerequisites/${lvl.children[0].prerequisites[0].id}`, { done: true }),
    ).toMatchObject(err);
    expect(await call('PUT', `/tasks/${id('castle')}/watch`, { lead: '1d', keywords: [] })).toMatchObject(
      err,
    );
    // Completing keeps a manually finished run finished; reopening reopens it.
    let r = await call('POST', `/tasks/${id('castle')}/complete`);
    expect(r.status).toBe(200);
    expect(r.body.run.finishedAt).not.toBeNull();
    r = await call('DELETE', `/tasks/${id('castle')}/complete`);
    expect(r.status).toBe(200);
    expect(r.body.run.finishedAt).toBeNull();
    expect((await call('POST', `/tasks/${id('osaka')}/children`, { name: 'x' })).status).toBe(201);
    await call('PATCH', `/runs/${run.id}`, { finished: true });
    expect((await call('PATCH', `/runs/${run.id}`, { finished: false })).body.run.finishedAt).toBeNull();
    // Importing note steps into a finished run is an edit too.
    await call('PATCH', `/runs/${run.id}`, { finished: true });
    const noteId = crypto.randomUUID();
    await call('POST', '/notes', { id: noteId, locale: 'zh-CN' });
    const draft = {
      version: 0,
      chains: [
        {
          id: crypto.randomUUID(),
          name: '链',
          steps: [{ id: crypto.randomUUID(), name: '买票', place: null, quote: { startMs: 0, endMs: 1 } }],
        },
      ],
    };
    const saved = await call('PUT', `/notes/${noteId}/extraction`, draft);
    expect(saved.status).toBe(200);
    const chain = saved.body.extraction.chains[0];
    const imp = await call('POST', `/notes/${noteId}/import`, {
      parentTaskId: id('osaka'),
      picks: [{ chainId: chain.id, stepIds: [chain.steps[0].id] }],
    });
    expect(imp).toMatchObject(err);
  });

  it('delete only added steps', async () => {
    const { id } = await start();
    expect(await call('DELETE', `/tasks/${id('castle')}`)).toMatchObject({
      status: 409,
      body: { error: 'template_step' },
    });
    const added = await call('POST', `/tasks/${id('osaka')}/children`, { name: '超市' });
    expect(added.body.added).toBe(true);
    // An added stage holding a copied step cannot be deleted either.
    const stage = await call('POST', `/tasks/${id('osaka')}/children`, { name: '组' });
    await call('POST', `/tasks/${id('usj')}/move`, { parentTaskId: stage.body.id });
    // Rows say which steps can be deleted.
    const rows = (await call('GET', `/tasks/${id('osaka')}/children`)).body.children as { id: string; added: boolean }[];
    const addedOf = (taskId: string) => rows.find((c) => c.id === taskId)?.added;
    expect([addedOf(added.body.id), addedOf(stage.body.id), addedOf(id('castle'))]).toEqual([true, false, false]);
    expect((await call('DELETE', `/tasks/${stage.body.id}`)).body.error).toBe('template_step');
    const del = await call('DELETE', `/tasks/${added.body.id}`);
    expect(del.status).toBe(200);
    expect(del.body.children.map((c: { name: string }) => c.name)).not.toContain('超市');
    // Template tasks can still be deleted from the project.
    expect((await call('DELETE', `/tasks/${templateIds.get('castle')}`)).status).toBe(200);
  });

  it('deleting the last open (added) step finishes the run', async () => {
    const { run } = await start();
    const added = await call('POST', `/tasks/${run.rootTaskId}/children`, { name: '收尾' });
    for (const l of await leaves(run.id)) if (l !== added.body.id) await call('POST', `/tasks/${l}/complete`);
    expect((await call('GET', `/runs/${run.id}`)).body.run.finishedAt).toBeNull();
    expect((await call('DELETE', `/tasks/${added.body.id}`)).status).toBe(200);
    const r = await call('GET', `/runs/${run.id}`);
    expect(r.body.run.finishedAt).not.toBeNull();
    expect(r.body.state.finished).toBe(true);
  });

  it('retime shifts fixed times', async () => {
    const { run, id } = await start();
    const fixed = new Date(Date.parse(START) + 3 * HOUR).toISOString();
    expect((await call('PATCH', `/tasks/${id('usj')}`, { startsAt: fixed })).status).toBe(200);
    const later = new Date(Date.parse(START) + DAY).toISOString();
    const r = await call('PATCH', `/runs/${run.id}`, { startsAt: later, name: '改期' });
    expect(r.body.run).toMatchObject({ startsAt: later, name: '改期' });
    const usj = (await call('GET', `/tasks/${id('osaka')}/children`)).body.children.find(
      (c: { id: string }) => c.id === id('usj'),
    );
    expect(usj.startsAt).toBe(new Date(Date.parse(START) + DAY + 3 * HOUR).toISOString());
    const castle = (await call('GET', `/tasks/${id('osaka')}/children`)).body.children[0];
    expect(castle.startsAt).toBeNull();
    expect((await call('PATCH', `/runs/${run.id}`, {})).status).toBe(400);
  });

  it('retime refuses a finished run', async () => {
    const { run } = await start();
    const later = new Date(Date.parse(START) + DAY).toISOString();
    await call('PATCH', `/runs/${run.id}`, { finished: true });
    expect(await call('PATCH', `/runs/${run.id}`, { startsAt: later })).toMatchObject({
      status: 409,
      body: { error: 'run_finished' },
    });
    // Judged after the body's own finish / reopen; a refused body changes nothing.
    const reopened = await call('PATCH', `/runs/${run.id}`, { finished: false, startsAt: later });
    expect(reopened.body.run).toMatchObject({ startsAt: later, finishedAt: null });
    expect(await call('PATCH', `/runs/${run.id}`, { finished: true, startsAt: START, name: '改' })).toMatchObject({
      status: 409,
      body: { error: 'run_finished' },
    });
    expect((await call('GET', `/runs/${run.id}`)).body.run).toMatchObject({
      startsAt: later,
      finishedAt: null,
      name: reopened.body.run.name,
    });
  });

  // PGlite has one session, so two racing transactions can't be staged here; instead every run
  // write must lock the run row before it touches a task (see lockRun).
  it('run writes lock the run row before touching its tasks', async () => {
    const { run, id } = await start();
    const added = (await call('POST', `/tasks/${id('osaka')}/children`, { name: '加' })).body.id as string;
    const lockFirst = async (method: string, url: string, payload?: unknown) => {
      queries = [];
      const res = await call(method, url, payload);
      expect(res.status, `${method} ${url}`).toBeLessThan(300);
      const lock = queries.findIndex((q) => /from "runs" where "runs"\."id" = \$1 for update/.test(q));
      const write = queries.findIndex((q) => /^(update|insert into|delete from) "tasks"/.test(q));
      expect(lock, `${method} ${url} locks`).toBeGreaterThanOrEqual(0);
      expect(lock, `${method} ${url} locks first`).toBeLessThan(write);
    };
    await lockFirst('POST', `/tasks/${id('castle')}/complete`);
    await lockFirst('DELETE', `/tasks/${id('castle')}/complete`);
    await lockFirst('POST', `/tasks/${id('castle')}/skip`);
    await lockFirst('DELETE', `/tasks/${id('castle')}/skip`);
    await lockFirst('POST', `/tasks/${id('osaka')}/children`, { name: '再加' });
    await lockFirst('DELETE', `/tasks/${added}`);
    await lockFirst('PATCH', `/runs/${run.id}`, { startsAt: START });
  });

  it('list splits active and finished', async () => {
    const a = await start('2026-12-12T00:00:00.000Z');
    const b = await start('2026-12-11T00:00:00.000Z');
    const c = await start('2026-12-13T00:00:00.000Z');
    const d = await start('2026-12-14T00:00:00.000Z');
    await call('PATCH', `/runs/${c.run.id}`, { finished: true });
    await new Promise((r) => setTimeout(r, 5));
    await call('PATCH', `/runs/${d.run.id}`, { finished: true });
    const l = await call('GET', `/projects/${projectId}/runs`);
    expect(l.status).toBe(200);
    expect(l.body.active.map((r: { id: string }) => r.id)).toEqual([b.run.id, a.run.id]);
    expect(l.body.finished.map((r: { id: string }) => r.id)).toEqual([d.run.id, c.run.id]);
    expect((await call('GET', `/projects/${projectId}/runs`, undefined, 'eve')).status).toBe(404);
  });

  it('delete run leaves the template untouched', async () => {
    const tpl = await templateTree();
    const { run } = await start();
    expect(await call('DELETE', `/runs/${run.id}`, undefined, 'eve')).toMatchObject({ status: 404 });
    expect(await call('DELETE', `/runs/${run.id}`)).toMatchObject({ status: 200, body: { id: run.id } });
    expect((await call('GET', `/runs/${run.id}`)).status).toBe(404);
    expect(await handle.db.select().from(tasks).where(isNotNull(tasks.runId))).toHaveLength(0);
    expect(await templateTree()).toEqual(tpl);
  });

  it('project delete cascades runs', async () => {
    await start();
    await call('DELETE', `/projects/${projectId}`);
    expect(await count('select count(*) as n from runs')).toBe(0);
    expect(await count('select count(*) as n from tasks')).toBe(0);
  });

  it('activeRuns on projects; a project with runs is listed once and renames leave runs alone', async () => {
    const a = await start();
    await start();
    await call('PATCH', `/runs/${a.run.id}`, { finished: true });
    const list = await call('GET', '/projects');
    expect(list.body.projects).toHaveLength(1);
    expect(list.body.projects[0]).toMatchObject({ id: projectId, rootTaskId: templateRoot, activeRuns: 1 });
    expect((await call('GET', `/projects/${projectId}`)).body.activeRuns).toBe(1);
    expect((await call('PATCH', `/projects/${projectId}`, { name: '新名' })).body.name).toBe('新名');
    const root = (await call('GET', `/tasks/${a.run.rootTaskId}/children`)).body.task;
    expect(root.name).toBe('日本旅行');
    expect((await call('GET', `/tasks/${templateRoot}/children`)).body.task.name).toBe('新名');
  });

  it('the template tree holds no run tasks', async () => {
    await start();
    const runTaskIds = new Set(
      (await handle.db.select({ id: tasks.id }).from(tasks).where(isNotNull(tasks.runId))).map((r) => r.id),
    );
    expect(runTaskIds.size).toBe(1 + 3 + 16);
    const tpl = await loadTree(handle.db, { projectId, runId: null });
    expect([...tpl.byId.keys()].some((k) => runTaskIds.has(k))).toBe(false);
    expect(tpl.byId.size).toBe(1 + 3 + 16);
  });

  it('hides runs from other owners', async () => {
    const { run, id } = await start();
    expect((await call('GET', `/runs/${run.id}`, undefined, 'eve')).status).toBe(404);
    expect((await call('GET', `/runs/${run.id}/tree`, undefined, 'eve')).status).toBe(404);
    expect((await call('PATCH', `/runs/${run.id}`, { name: 'x' }, 'eve')).status).toBe(404);
    expect((await call('POST', `/tasks/${id('castle')}/skip`, undefined, 'eve')).status).toBe(404);
  });
});
