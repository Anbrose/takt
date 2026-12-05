import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import cases from '@takt/fixtures/cases.json' with { type: 'json' };
import { buildApp } from '../src/app.ts';
import { openDb, type DbHandle } from '../src/db/client.ts';
import { seedTrip } from '../src/db/seed.ts';
import { inRun, startTestRun } from './helpers.ts';

let handle: DbHandle;
let app: ReturnType<typeof buildApp>;
let ids: Map<string, string>;
let project: { id: string; rootTaskId: string };
const id = (key: string) => ids.get(key)!;

beforeEach(async () => {
  handle = await openDb();
  app = buildApp({
    db: handle.db,
    resolveOwner: (req) => (req.headers['x-test-owner'] as string) ?? 'local',
  });
  ({ ids, project } = await seedTrip(handle.db, 'local'));
});
afterEach(async () => {
  await app.close();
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

/** Starts a run of the seeded project; `rid(key)` is the run's copy of a fixture task. */
async function startRun() {
  const { run, runIds } = await startTestRun(app, handle.db, project.id, '2026-12-10T01:00:00.000Z');
  const map = inRun(ids, runIds);
  return { run, rid: (key: string) => map.get(key)! };
}

const level = (taskId: string) => call('GET', `/tasks/${taskId}/children`);
const names = (l: { body: { children: { name: string }[] } }) => l.body.children.map((c) => c.name);

describe('projects & levels', () => {
  it('lists the seeded project with its root task', async () => {
    const r = await call('GET', '/projects');
    expect(r.status).toBe(200);
    expect(r.body.projects).toEqual([
      expect.objectContaining({ id: project.id, name: '日本旅行', rootTaskId: project.rootTaskId }),
    ]);
    expect((await call('GET', `/projects/${project.id}`)).body.name).toBe('日本旅行');
  });

  it('reads one level at a time, any depth, in order', async () => {
    const root = await level(project.rootTaskId);
    expect(names(root)).toEqual(['大阪', '东京', '北海道']);
    expect(root.body.children.map((c: { childCount: number }) => c.childCount)).toEqual([6, 5, 5]);
    expect(root.body.breadcrumb.map((c: { name: string }) => c.name)).toEqual(['日本旅行']);

    const osaka = await level(id('osaka'));
    expect(osaka.body.breadcrumb.map((c: { name: string }) => c.name)).toEqual(['日本旅行', '大阪']);
    expect(osaka.body.children[1]).toMatchObject({
      name: '日本环球影城',
      childCount: 0,
      prerequisites: [
        { action: '购买指定日期入园门票', urgency: 'before', done: false },
        { action: '抢购快速通关券', urgency: 'early', done: false },
      ],
    });
  });

  it('creates a project with an empty first level', async () => {
    const p = await call('POST', '/projects', { name: '  周末  ' });
    expect(p.status).toBe(201);
    expect(p.body.name).toBe('周末');
    expect((await level(p.body.rootTaskId)).body.children).toEqual([]);
    expect((await call('POST', '/projects', { name: '' })).status).toBe(400);
  });

  it('lists newest first', async () => {
    const a = await call('POST', '/projects', { name: '搬家' });
    const r = await call('GET', '/projects');
    expect(r.body.projects.map((p: { name: string }) => p.name)).toEqual(['搬家', '日本旅行']);
    expect(r.body.projects[0].id).toBe(a.body.id);
  });

  it('renames a project and its root task', async () => {
    const r = await call('PATCH', `/projects/${project.id}`, { name: '  关西之旅 ' });
    expect(r.status).toBe(200);
    expect(r.body).toMatchObject({ id: project.id, name: '关西之旅', rootTaskId: project.rootTaskId });
    expect((await call('GET', `/projects/${project.id}`)).body.name).toBe('关西之旅');
    const osaka = await level(id('osaka'));
    expect(osaka.body.breadcrumb.map((c: { name: string }) => c.name)).toEqual(['关西之旅', '大阪']);
    expect((await call('PATCH', `/projects/${project.id}`, { name: ' ' })).status).toBe(400);
  });

  it('deletes a project with its whole tree', async () => {
    const keep = await call('POST', '/projects', { name: '搬家' });
    const r = await call('DELETE', `/projects/${project.id}`);
    expect(r.status).toBe(200);
    expect(r.body).toEqual({ id: project.id });
    expect((await call('GET', '/projects')).body.projects.map((p: { id: string }) => p.id)).toEqual([keep.body.id]);
    expect((await call('GET', `/projects/${project.id}`)).status).toBe(404);
    expect((await level(id('osaka'))).status).toBe(404);
    expect((await call('DELETE', `/projects/${project.id}`)).status).toBe(404);
  });
});

describe('新建', () => {
  it('appends at the end of the current level, bumps the version', async () => {
    const before = await level(id('osaka'));
    const r = await call('POST', `/tasks/${id('osaka')}/children`, {
      name: '黑门市场',
      prerequisites: [{ action: '查营业时间' }, { action: '限量券', urgency: 'early' }],
    });
    expect(r.status).toBe(201);
    expect(r.body).toMatchObject({
      name: '黑门市场',
      short: '黑门市场',
      place: '',
      lat: null,
      lng: null,
      childCount: 0,
    });
    expect(r.body.prerequisites.map((p: { urgency: string }) => p.urgency)).toEqual(['before', 'early']);

    const after = await level(id('osaka'));
    expect(names(after).at(-1)).toBe('黑门市场');
    expect(after.body.version).toBe(before.body.version + 1);
  });

  it('works at any depth (a leaf can get children)', async () => {
    const sub = await call('POST', `/tasks/${id('usj')}/children`, { name: '哈利波特园区' });
    expect(sub.status).toBe(201);
    expect((await level(id('usj'))).body.breadcrumb.length).toBe(3);
    expect((await level(id('osaka'))).body.children[1].childCount).toBe(1);
  });

  it('keeps positions unique under concurrent creates', async () => {
    await Promise.all(
      ['a', 'b', 'c', 'd'].map((n) => call('POST', `/tasks/${id('tokyo')}/children`, { name: n })),
    );
    const l = await level(id('tokyo'));
    expect(l.body.children).toHaveLength(9);
    expect(new Set(names(l)).size).toBe(9);
  });

  it('validates input', async () => {
    const post = (b: unknown) => call('POST', `/tasks/${id('osaka')}/children`, b);
    expect((await post({ name: '   ' })).status).toBe(400);
    expect((await post({ name: 'x', lat: 34 })).body.error).toBe('validation');
    expect((await post({ name: 'x', prerequisites: [{ action: 'y', urgency: 'soon' }] })).status).toBe(400);
    expect(
      (await call('POST', `/tasks/00000000-0000-4000-8000-000000000000/children`, { name: 'x' })).status,
    ).toBe(404);
  });
});

describe('地点', () => {
  it('stores the address picked in the place search and returns it everywhere', async () => {
    const r = await call('POST', `/tasks/${id('osaka')}/children`, {
      name: '吃螃蟹',
      place: '黑门市场',
      address: '大阪府大阪市中央区日本橋2丁目4-1',
      lat: 34.6654,
      lng: 135.5063,
    });
    expect(r.body).toMatchObject({ place: '黑门市场', address: '大阪府大阪市中央区日本橋2丁目4-1' });
    expect((await level(id('osaka'))).body.children.at(-1).address).toBe('大阪府大阪市中央区日本橋2丁目4-1');
    expect((await level(id('osaka'))).body.children[1].address).toBe('大阪府大阪市此花区桜島2丁目1-33');
    const plain = await call('POST', `/tasks/${id('osaka')}/children`, { name: '随便逛逛' });
    expect(plain.body.address).toBe('');
  });
});

describe('删除', () => {
  it('removes a task with everything under it and renumbers the level', async () => {
    const before = await level(id('osaka'));
    const r = await call('DELETE', `/tasks/${id('usj')}`);
    expect(r.status).toBe(200);
    expect(r.body.task.id).toBe(id('osaka'));
    expect(names(r)).toEqual(['大阪城天守阁', '道顿堀', '海游馆', '梅田蓝天大厦空中庭园', '通天阁']);
    expect(r.body.version).toBe(before.body.version + 1);
    expect((await level(id('usj'))).status).toBe(404);

    // Positions stay dense: a reorder with the new version and ids works.
    const ids2 = r.body.children.map((c: { id: string }) => c.id).reverse();
    const saved = await call('PUT', `/tasks/${id('osaka')}/children/order`, {
      ids: ids2,
      version: r.body.version,
    });
    expect(saved.status).toBe(200);

    const stage = await call('DELETE', `/tasks/${id('tokyo')}`);
    expect(names(stage)).toEqual(['大阪', '北海道']);
    expect((await level(id('sensoji'))).status).toBe(404);
  });

  it('refuses the root, unknown ids and other owners', async () => {
    expect((await call('DELETE', `/tasks/${project.rootTaskId}`)).body.error).toBe('cannot_delete_root');
    expect((await call('DELETE', '/tasks/00000000-0000-4000-8000-000000000000')).status).toBe(404);
    expect((await call('DELETE', `/tasks/${id('usj')}`, undefined, 'someone-else')).status).toBe(404);
    expect(names(await level(id('osaka')))).toContain('日本环球影城');
  });
});

describe('保存顺序', () => {
  it('replaces the order of one level', async () => {
    const l = await level(id('osaka'));
    const reversed = [...l.body.children].reverse().map((c: { id: string }) => c.id);
    const r = await call('PUT', `/tasks/${id('osaka')}/children/order`, {
      ids: reversed,
      version: l.body.version,
    });
    expect(r.status).toBe(200);
    expect(r.body.children.map((c: { id: string }) => c.id)).toEqual(reversed);
    expect(r.body.version).toBe(l.body.version + 1);
    expect(names(await level(id('osaka')))[0]).toBe('通天阁');
  });

  it('rejects a stale version with 409', async () => {
    const l = await level(id('osaka'));
    const ids2 = l.body.children.map((c: { id: string }) => c.id);
    await call('POST', `/tasks/${id('osaka')}/children`, { name: '新' });
    const r = await call('PUT', `/tasks/${id('osaka')}/children/order`, {
      ids: ids2,
      version: l.body.version,
    });
    expect(r.status).toBe(409);
    expect(r.body.error).toBe('version_conflict');
  });

  it('rejects a list that is not exactly the children, and changes nothing', async () => {
    const l = await level(id('osaka'));
    const all = l.body.children.map((c: { id: string }) => c.id);
    for (const bad of [all.slice(1), [...all.slice(1), all[1]], [...all.slice(1), id('ghibli')]]) {
      const r = await call('PUT', `/tasks/${id('osaka')}/children/order`, {
        ids: bad,
        version: l.body.version,
      });
      expect(r.status).toBe(400);
      expect(r.body.error).toBe('not_a_permutation');
    }
    const again = await level(id('osaka'));
    expect(again.body.version).toBe(l.body.version);
    expect(names(again)).toEqual(names(l));
  });
});

describe('plan: route + 准备清单', () => {
  const golden = (name: string) => cases.route.find((c) => c.name === name)!;

  it('whole level: distance, detour and the 重排 order match the prototype', async () => {
    const r = await call('GET', `/tasks/${id('osaka')}/plan`);
    expect(r.status).toBe(200);
    const g = golden('osaka');
    expect(r.body.route.totalKm).toBeCloseTo(g.totalKm, 9);
    expect(r.body.route.bestKm).toBeCloseTo(g.bestKm, 9);
    expect(r.body.route.status).toBe('detour');
    expect(r.body.route.optimizedOrder).toEqual(g.bestOrder.map(id));
    expect(r.body.route.legs[0]).toEqual({ taskId: id('castle'), kind: 'start', km: null });
    expect(r.body.objective).toBe('time');
  });

  it('saving the 重排 order makes the level optimal', async () => {
    const plan = await call('GET', `/tasks/${id('osaka')}/plan`);
    const l = await level(id('osaka'));
    await call('PUT', `/tasks/${id('osaka')}/children/order`, {
      ids: plan.body.route.optimizedOrder,
      version: l.body.version,
    });
    const after = await call('GET', `/tasks/${id('osaka')}/plan`);
    expect(after.body.route.status).toBe('optimal');
    expect(after.body.route.extraKm).toBeCloseTo(0, 9);
  });

  it('scope filters but keeps list order; unknown ids are rejected', async () => {
    const scope = [id('kaiyukan'), id('castle'), id('dotonbori')].join(',');
    const r = await call('GET', `/tasks/${id('osaka')}/plan?scope=${scope}&travel=walk`);
    expect(r.body.scopeIds).toEqual([id('castle'), id('dotonbori'), id('kaiyukan')]);
    expect(r.body.travel).toBe('walk');
    expect(r.body.route.totalKm).toBeCloseTo(golden('osaka:subset').totalKm, 9);
    expect(r.body.prep.items.map((i: { taskName: string }) => i.taskName)).toEqual([
      '海游馆',
      '大阪城天守阁',
    ]);
    expect(r.body.prep.noPrepCount).toBe(1);

    expect((await call('GET', `/tasks/${id('osaka')}/plan?scope=${id('ghibli')}`)).body.error).toBe(
      'unknown_scope',
    );
    expect((await call('GET', `/tasks/${id('osaka')}/plan?objective=fast`)).status).toBe(400);
  });

  it('准备清单 order matches the prototype and shares done state with run mode', async () => {
    const { run, rid } = await startRun();
    const l = await level(rid('osaka'));
    // cases.prep uses `key:index` ids; map them to real prerequisite ids.
    const preId = new Map<string, string>();
    for (const c of l.body.children) {
      const key = [...ids.keys()].find((k) => rid(k) === c.id)!;
      c.prerequisites.forEach((p: { id: string }, i: number) => preId.set(`${key}:${i}`, p.id));
    }
    const r = await call('GET', `/tasks/${rid('osaka')}/plan`);
    const want = cases.prep.find((p) => p.level === 'osaka')!.order.map((k) => preId.get(k));
    expect(r.body.prep.items.map((i: { prerequisite: { id: string } }) => i.prerequisite.id)).toEqual(want);

    const castleTicket = preId.get('castle:0')!;
    const done = await call('PATCH', `/prerequisites/${castleTicket}`, { done: true });
    expect(done.body).toMatchObject({ id: castleTicket, done: true });
    expect((await call('GET', `/tasks/${rid('osaka')}/plan`)).body.prep.remaining).toBe(
      r.body.prep.remaining - 1,
    );
    const detail = await call('GET', `/runs/${run.id}`);
    expect(detail.body.state.current.task.prerequisites[0]).toMatchObject({ id: castleTicket, done: true });

    expect((await call('PATCH', `/prerequisites/${castleTicket}`, { done: false })).body.done).toBe(false);
  });
});

describe('进行中', () => {
  it('walks the plan depth-first and crosses stages', async () => {
    const { run, rid } = await startRun();
    const state = async (res: ReturnType<typeof call>) => ({ body: (await res).body.state });
    let r = await state(call('GET', `/runs/${run.id}`));
    expect(r.body).toMatchObject({ total: 16, index: 0, finished: false, previousTaskId: null });
    expect(r.body.current.task.name).toBe('大阪城天守阁');
    expect(r.body.current.path).toEqual([{ id: rid('osaka'), name: '大阪' }]);
    expect(r.body.next.step.task.name).toBe('日本环球影城');
    expect(r.body.next.km).toBeCloseTo(cases.run.steps[0]!.nextKm!, 9);
    expect(r.body.later.map((s: { task: { name: string } }) => s.task.name)).toEqual([
      '道顿堀',
      '海游馆',
      '梅田蓝天大厦空中庭园',
    ]);

    for (const key of ['castle', 'usj', 'dotonbori', 'kaiyukan', 'umeda']) {
      const res = call('POST', `/tasks/${rid(key)}/complete`);
      expect((await res).status).toBe(200);
      r = await state(res);
    }
    expect(r.body.current.task.name).toBe('通天阁');
    expect(r.body.next.stage).toEqual({
      from: { id: rid('osaka'), name: '大阪' },
      to: { id: rid('tokyo'), name: '东京' },
    });
    expect(
      r.body.next.prerequisites.map((p: { prerequisite: { action: string } }) => p.prerequisite.action),
    ).toEqual(['预订东京住宿', '购买大阪→东京新干线车票', '抢购指定日期时段门票']);

    r = await state(call('DELETE', `/tasks/${r.body.previousTaskId}/complete`));
    expect(r.body.current.task.name).toBe('梅田蓝天大厦空中庭园');
  });

  it('follows the saved order and finishes', async () => {
    const { run, rid } = await startRun();
    const l = await level(run.rootTaskId);
    const order = l.body.children.map((c: { id: string }) => c.id).reverse();
    await call('PUT', `/tasks/${run.rootTaskId}/children/order`, { ids: order, version: l.body.version });
    let r = await call('GET', `/runs/${run.id}`);
    expect(r.body.state.current.task.name).toBe('大通公园');
    for (const s of cases.run.sequence) r = await call('POST', `/tasks/${rid(s)}/complete`);
    expect(r.body.state).toMatchObject({ finished: true, index: 16, current: null, next: null });
  });

  it('only leaves are steps', async () => {
    const { run, rid } = await startRun();
    const r = await call('POST', `/tasks/${rid('osaka')}/complete`);
    expect(r.status).toBe(409);
    expect(r.body.error).toBe('not_a_leaf');
    expect((await call('POST', `/tasks/${run.rootTaskId}/complete`)).status).toBe(409);
  });
});

describe('duration, cost, time and project settings', () => {
  it('tree returns every task with parentId and position', async () => {
    const r = await call('GET', `/projects/${project.id}/tree`);
    expect(r.status).toBe(200);
    expect(r.body.tasks).toHaveLength(1 + 3 + 16);
    expect(r.body.tasks[0]).toMatchObject({ id: project.rootTaskId, parentId: null });
    const osaka = r.body.tasks.filter((t: { parentId: string | null }) => t.parentId === id('osaka'));
    expect(osaka.map((t: { position: number }) => t.position)).toEqual([0, 1, 2, 3, 4, 5]);
    expect(r.body.project).toMatchObject({ id: project.id });
    expect((await call('GET', `/projects/${project.id}/tree`, undefined, 'someone-else')).status).toBe(404);
  });

  it('create and update task fields', async () => {
    const { rid } = await startRun();
    const c = await call('POST', `/tasks/${rid('osaka')}/children`, {
      name: '超市扫货',
      durationMinutes: 40,
      cost: { amount: '300.00', currency: 'CNY' },
    });
    expect(c.status).toBe(201);
    expect(c.body).toMatchObject({ durationMinutes: 40, cost: { amount: '300', currency: 'CNY' }, startsAt: null });
    const u = await call('PATCH', `/tasks/${c.body.id}`, { startsAt: '2026-12-05T10:00:00+09:00' });
    expect(u.status).toBe(200);
    expect(new Date(u.body.startsAt).getTime()).toBe(Date.parse('2026-12-05T10:00:00+09:00'));
    const u2 = await call('PATCH', `/tasks/${c.body.id}`, { cost: null });
    expect(u2.body.cost).toBeNull();
    expect(u2.body.durationMinutes).toBe(40);
    const u3 = await call('PATCH', `/tasks/${c.body.id}`, { cost: { amount: '12.50', currency: 'JPY' }, name: '改名' });
    expect(u3.body).toMatchObject({ name: '改名', cost: { amount: '12.5', currency: 'JPY' } });
    expect((await call('PATCH', `/tasks/${c.body.id}`, { lat: 1 })).status).toBe(400);
  });

  it('cost validation', async () => {
    for (const cost of [
      { amount: '-1', currency: 'CNY' },
      { amount: '12.345', currency: 'CNY' },
      { amount: '5', currency: 'jpy' },
      { amount: '5' },
    ]) {
      const leaf = (await level(id('osaka'))).body.children[0].id;
      expect((await call('PATCH', `/tasks/${leaf}`, { cost })).status).toBe(400);
      expect((await call('POST', `/tasks/${id('osaka')}/children`, { name: 'x', cost })).status).toBe(400);
    }
  });

  it('parent rules', async () => {
    const r = await call('PATCH', `/tasks/${id('osaka')}`, { durationMinutes: 10 });
    expect(r.status).toBe(409);
    expect(r.body.error).toBe('derived_duration');
    expect((await call('PATCH', `/tasks/${id('osaka')}`, { durationMinutes: null })).status).toBe(200);
    const root = await call('PATCH', `/tasks/${project.rootTaskId}`, { name: 'x' });
    expect(root.status).toBe(409);
    expect(root.body.error).toBe('root_task');
  });

  it('derived completion', async () => {
    const { run, rid } = await startRun();
    const leaves = (await level(rid('osaka'))).body.children as { id: string }[];
    const before = await level(run.rootTaskId);
    expect(before.body.children[0].completed).toBe(false);
    for (const l of leaves) await call('POST', `/tasks/${l.id}/complete`);
    const after = await level(run.rootTaskId);
    expect(after.body.children[0].completed).toBe(true);
    expect(after.body.children[1].completed).toBe(false);
  });

  it('project currency and time zone', async () => {
    const p = await call('POST', '/projects', { name: '东京', currency: 'JPY', timeZone: 'Asia/Tokyo' });
    expect(p.status).toBe(201);
    expect(p.body).toMatchObject({ currency: 'JPY', timeZone: 'Asia/Tokyo' });
    expect((await call('GET', `/projects/${project.id}`)).body).toMatchObject({
      currency: 'CNY',
      timeZone: 'Asia/Shanghai',
    });
    expect((await call('POST', '/projects', { name: 'x', timeZone: 'Mars/Base' })).status).toBe(400);
    expect((await call('PATCH', `/projects/${project.id}`, { timeZone: 'Mars/Base' })).status).toBe(400);
    expect((await call('PATCH', `/projects/${project.id}`, {})).status).toBe(400);
    const u = await call('PATCH', `/projects/${project.id}`, { currency: 'USD' });
    expect(u.body).toMatchObject({ currency: 'USD', name: '日本旅行' });
    const t = await call('PATCH', `/projects/${project.id}`, { name: '新名' });
    expect(t.body.name).toBe('新名');
  });

  it('timeZone change keeps instants', async () => {
    const { rid } = await startRun();
    const leaf = (await level(rid('osaka'))).body.children[0].id;
    const at = '2026-12-05T10:00:00+09:00';
    await call('PATCH', `/tasks/${leaf}`, { startsAt: at });
    await call('PATCH', `/projects/${project.id}`, { timeZone: 'Asia/Tokyo' });
    const got = (await level(rid('osaka'))).body.children[0];
    expect(new Date(got.startsAt).getTime()).toBe(Date.parse(at));
  });
});

describe('ownership & errors', () => {
  it("hides other owners' data behind 404", async () => {
    expect((await call('GET', '/projects', undefined, 'someone-else')).body.projects).toEqual([]);
    expect((await call('GET', `/tasks/${id('osaka')}/children`, undefined, 'someone-else')).status).toBe(404);
    const { run } = await startRun();
    expect((await call('GET', `/runs/${run.id}`, undefined, 'someone-else')).status).toBe(404);
    const pre = (await level(id('osaka'))).body.children[0].prerequisites[0].id;
    expect((await call('PATCH', `/prerequisites/${pre}`, { done: true }, 'someone-else')).status).toBe(404);
    expect((await call('PATCH', `/projects/${project.id}`, { name: 'x' }, 'someone-else')).status).toBe(404);
    expect((await call('DELETE', `/projects/${project.id}`, undefined, 'someone-else')).status).toBe(404);
    expect((await call('GET', `/projects/${project.id}`)).status).toBe(200);
  });

  it('returns ApiError shapes', async () => {
    expect((await call('GET', '/tasks/not-a-uuid/children')).body).toMatchObject({ error: 'validation' });
    expect((await call('GET', '/nope')).body).toMatchObject({ error: 'not_found' });
  });
});

describe('api token', () => {
  it('rejects requests without the bearer token, but leaves /health and /internal open', async () => {
    const guarded = buildApp({ db: handle.db, apiToken: 's3cret', watchTickToken: 'tick' });
    try {
      expect((await guarded.inject({ url: '/health' })).statusCode).toBe(200);
      expect((await guarded.inject({ url: '/projects' })).statusCode).toBe(401);
      expect((await guarded.inject({ url: '/projects?x=1' })).statusCode).toBe(401);
      const wrong = { authorization: 'Bearer nope' };
      expect((await guarded.inject({ url: '/projects', headers: wrong })).statusCode).toBe(401);
      const ok = { authorization: 'Bearer s3cret' };
      expect((await guarded.inject({ url: '/projects', headers: ok })).statusCode).toBe(200);
      // The tick route has its own x-watch-token check instead of the bearer token.
      const tick = (headers: Record<string, string>) =>
        guarded.inject({ method: 'POST', url: '/internal/watch/tick', headers });
      expect((await tick({})).statusCode).toBe(401);
      expect((await tick({ 'x-watch-token': 'tick' })).statusCode).toBe(200);
    } finally {
      await guarded.close();
    }
  });
});
