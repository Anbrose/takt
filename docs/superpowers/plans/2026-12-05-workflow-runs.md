# 工作流执行（Runs）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A project becomes a template; 「开始」 snapshots its tree into a run with its own start time. A project has many active and finished runs; inside a run the user reorders (across stages), skips, adds, edits, completes steps, sets fixed times and turns on 监测 — none of it touches the project or other runs.

**Architecture:** A run's tree lives in the existing `tasks` / `prerequisites` tables, tagged with `tasks.run_id` (null = template). Every tree helper is keyed by `TreeKey { projectId, runId }` instead of `projectId`, so levels, move, reorder, create, edit, prerequisites and watch routes work on run trees unchanged; template-only guards reject run-only fields. A new `runs` table + `routes/runs.ts` handle start (copy), list, detail, rename/retime/finish/reopen, delete, tree. `core/run.ts` learns `skipped`. iOS reuses `PlanModel`/`PlanScreen` with a run root, after the canvas is approved.

**Tech Stack:** Fastify 5, Drizzle + PGlite tests, Zod 4 contract → openapi → swift-openapi-generator, Vitest, SwiftUI / Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-04-workflow-runs-design.md`

## Global Constraints

- Run = snapshot. No sync between a run and its project in either direction; editing a project changes only future runs.
- Template tasks (`run_id is null`) never carry `startsAt`, `completedAt`, `skippedAt`, prerequisite `doneAt`, or a watch. Writes of these to a template task → 409 `template_only_in_run`.
- Current step = first leaf in order that is neither completed nor skipped. A parent is completed when every child is completed or skipped; a parent is skipped when it is itself skipped (skipping a stage skips everything below it).
- Run root's `startsAt` is the run's start. Changing it shifts every fixed `startsAt` in that run by the same delta.
- Auto-finish: when the last leaf becomes completed/skipped, `runs.finished_at` is set. Un-completing / un-skipping in a finished run clears it. Any other edit (create, delete, reorder, move, update, prerequisite, watch put) on a finished run → 409 `run_finished`.
- Delete inside a run only for steps with `source_task_id is null` (added in the run) → else 409 `template_step`.
- Watch: only on run tasks of an active run, only with a future fixed `startsAt` (existing rule). Skipped counts as done for scheduling. Finished runs: no checks, items still readable.
- Migration discards: template `completed_at`, `starts_at`, prerequisite `done_at`, and all watches + items on template tasks.
- Error codes (exact): `template_only_in_run`, `run_finished`, `template_step`, `empty_project`, `cross_tree`.
- UI: canvas first (Task 8 gate), minimal text (`ui-minimal-text`), motion per `design/guidelines.md`, no new top-level tabs.
- Contract in `packages/contract`, then `pnpm openapi`.

## Review Focus

1. Moving a task between a template tree and a run tree (or between two runs) via `moveTask` → 400 `cross_tree`, nothing moves. (Task 2 test.)
2. Starting two runs from one project, then editing run A (reorder, skip, rename step, tick a prerequisite) → run B and the template are byte-for-byte unchanged in `GET /runs/{B}/tree` and `GET /projects/{id}/tree`. (Task 5 test.)
3. Completing the last leaf, then 上一项 (reopen) → run active again with that step current; finishing via skip of the last stage behaves the same. (Task 5 test.)
4. Changing a run's start time with a fixed-time step watched → that step's `startsAt` shifts by the delta and its `next_check_at` is recomputed. (Task 6 test.)
5. Deleting the project while runs exist → runs, their tasks, watches and items cascade away; tick sees no orphans. (Task 1 + Task 6 test.)

---

### Task 1: Schema + migration

**Files:**
- Modify: `apps/api/src/db/schema.ts`
- Create: `apps/api/src/db/migrations/0005_runs.sql` (via `pnpm --filter @takt/api db:generate`, rename tag to `0005_runs`, then append the data statements below by hand)
- Modify: `apps/api/src/db/seed.ts` only if it writes `completedAt` / `startsAt` / `doneAt` on template tasks
- Test: `apps/api/test/runs.test.ts` (new)

**Interfaces — Produces:**
- `runs`: `id uuid pk default random`, `project_id uuid not null → projects.id on delete cascade`, `name text not null`, `finished_at timestamptz null`, `created_at timestamptz not null default now()`; index `(project_id, created_at)`.
- `tasks` adds: `run_id uuid null → runs.id on delete cascade`, `source_task_id uuid null` (no FK), `skipped_at timestamptz null`; index `(run_id)`.
- Replace unique `tasks_one_root_per_project` with `tasks_one_template_root` on `(project_id) where parent_id is null and run_id is null` and `tasks_one_run_root` on `(run_id) where parent_id is null and run_id is not null`.
- Data statements appended to the migration, in this order:
  ```sql
  delete from watch_items where task_id in (select id from tasks where run_id is null);
  delete from task_watches where task_id in (select id from tasks where run_id is null);
  update tasks set completed_at = null, starts_at = null where run_id is null;
  update prerequisites set done_at = null;
  ```

- [ ] **Step 1:** Write `runs.test.ts › migration › a seeded project still has exactly one template root and no runs`: after `seedTrip`, `select count(*) from runs` = 0 and `select count(*) from tasks where parent_id is null` = 1.
- [ ] **Step 2:** Run `pnpm --filter @takt/api test runs` → FAIL (`runs` does not exist).
- [ ] **Step 3:** Edit schema, generate and hand-edit the migration as above.
- [ ] **Step 4:** Run `pnpm --filter @takt/api test` → the new test passes and every existing test still passes (nothing reads `run_id` yet).
- [ ] **Step 5:** Commit `feat(api): runs table and run columns on tasks`.

### Task 2: Trees keyed by project + run

**Files:**
- Modify: `apps/api/src/services/tree.ts`, `apps/api/src/routes/levels.ts`, `routes/projects.ts`, `routes/tasks.ts`, `routes/watch.ts`, `routes/run.ts`, `services/watch-view.ts`, `services/watch-tick.ts` (every `loadTree(db, projectId)` / `projectOfTask` caller)
- Modify: `packages/core/src/types.ts`
- Test: `apps/api/test/runs.test.ts`, `apps/api/test/move.test.ts`

**Interfaces — Produces:**
- core `TaskNode` gains `skipped: boolean`.
- `export interface TreeKey { projectId: string; runId: string | null }`
- `ProjectTree` gains `runId: string | null`.
- `loadTree(db: Db, key: TreeKey): Promise<ProjectTree>` — selects `tasks where project_id = key.projectId and run_id is not distinct from key.runId`.
- `treeOfTask(db: Db, owner: string, taskId: string): Promise<TreeKey>` replaces `projectOfTask` (404 when not owned). Keep a thin `projectOfTask` = `(await treeOfTask(...)).projectId` only if a caller still needs just the project.
- Completion derivation: leaf `completed = completed_at != null`; `skipped = skipped_at != null || ancestor skipped`; parent `completed = children.every(c => c.completed || c.skipped)`.
- `summaryOf` adds `skipped`. `level()` adds `runId: tree.runId`.
- `moveTask`: both ends must share the `TreeKey` → else `HttpError(400, 'cross_tree', ...)` (replaces `cross_project`).
- `getProjectTree` / `assertProject` load the template tree (`runId: null`).

- [ ] **Step 1:** Write tests: `move.test.ts › rejects a move between the template and a run tree` (insert a run + run root + one child directly in the DB, POST move from template child into run root → 400 `cross_tree`, both levels unchanged); `runs.test.ts › template tree ignores run rows` (insert a run tree; `GET /projects/{id}/tree` task count unchanged).
- [ ] **Step 2:** Run them → FAIL.
- [ ] **Step 3:** Implement the interfaces above; fix every caller (typecheck drives the list).
- [ ] **Step 4:** `pnpm typecheck && pnpm --filter @takt/api test` → all pass.
- [ ] **Step 5:** Commit `refactor(api): trees keyed by project and run`.

### Task 3: `runView` understands skipped

**Files:**
- Modify: `packages/core/src/run.ts`
- Test: `packages/core/test/rules.test.ts`

**Interfaces — Produces:** `runView(topLevel)` unchanged signature. `flattenLeaves` still returns every leaf; `runView` works on `steps.filter(s => !s.task.skipped)` for `total`, `index`, `current`, `next`, `later`, `previous`. `describeNext` unchanged.

- [ ] **Step 1:** Tests in `rules.test.ts › runView skipped`: using `tripTree()` with sequence `cases.run.sequence`: (a) skipping leaf `sequence[1]` with `sequence[0]` completed → `current` is `sequence[2]`, `total` = `sequence.length - 1`, `previous` is `sequence[0]`; (b) skipping a whole stage (set `skipped` on the stage node and its leaves, as the server does) → none of its leaves appear in `current`/`next`/`later`; (c) all leaves completed or skipped → `finished: true`. Golden tests stay as they are (`skipped: false` everywhere — update `test/trip.ts` to set it).
- [ ] **Step 2:** Run `pnpm --filter @takt/core test` → (a)–(c) FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run → all pass, golden included.
- [ ] **Step 5:** Commit `feat(core): run view skips skipped steps`.

### Task 4: Contract

**Files:**
- Modify: `packages/contract/src/schemas.ts`, `packages/contract/src/routes.ts`
- Regenerate: `packages/contract/openapi.json`, `apps/ios/TaktKit/Sources/TaktAPI/openapi.json` (`pnpm openapi`)

**Interfaces — Produces (Zod, each with `.meta({id})`):**
- `TaskSummary` adds `skipped: z.boolean()`. `Level` and `ProjectTree` add `runId: z.uuid().nullable()`.
- `Project` adds `activeRuns: z.int().min(0)`.
- `Run = { id, projectId, name, rootTaskId, startsAt: iso, finishedAt: iso|null, createdAt: iso, done: int, total: int, watchNews: boolean }` (`done` = leaves completed or skipped).
- `RunList = { active: Run[], finished: Run[] }` (active by `startsAt` asc, finished by `finishedAt` desc).
- `StartRun = { startsAt: iso, name?: string(1..80) }`; `StartedRun = { run: Run }`.
- `UpdateRun = { name?, startsAt?, finished?: boolean }`.
- `RunDetail = { run: Run, state: RunState }` (`RunState` kept, `projectId` field kept, add `runId`).
- `RunParams = { runId: uuid }`.
- Routes: `listRuns GET /projects/{projectId}/runs → RunList`; `startRun POST /projects/{projectId}/runs → StartedRun` (201; 409); `getRun GET /runs/{runId} → RunDetail`; `updateRun PATCH /runs/{runId} → RunDetail`; `deleteRun DELETE /runs/{runId} → { id }`; `getRunTree GET /runs/{runId}/tree → ProjectTree`; `completeTask` / `reopenTask` keep their paths and now return `RunDetail`; new `skipTask POST /tasks/{taskId}/skip` and `unskipTask DELETE /tasks/{taskId}/skip → RunDetail`. Remove `resetRun` and the old `getRun /projects/{projectId}/run`.
- `CreateTask` / `UpdateTask` keep `startsAt` (valid only in runs; server enforces).

- [ ] **Step 1:** Edit schemas/routes.
- [ ] **Step 2:** `pnpm openapi && pnpm typecheck` → contract builds; API typecheck now fails on missing routes (expected — Task 5 fixes; do not commit API breakage alone, commit contract together with Task 5).

### Task 5: Runs service + routes

**Files:**
- Create: `apps/api/src/services/runs.ts`, `apps/api/src/routes/runs.ts`
- Delete: `apps/api/src/routes/run.ts` (its `runState` moves to `services/runs.ts`)
- Modify: `apps/api/src/app.ts`, `routes/levels.ts`, `routes/tasks.ts`, `routes/projects.ts` (guards, `activeRuns`)
- Test: `apps/api/test/runs.test.ts`; update the run-mode cases in `apps/api/test/api.test.ts` to go through a started run

**Interfaces — Produces (`services/runs.ts`):**
- `startRun(db, owner, projectId, { startsAt: Date, name?: string }): Promise<RunRow>` — one transaction: 409 `empty_project` when the template has no leaf; insert `runs` (default name = `${project.name} ${M/D in project tz}`); copy template tasks parent-first keeping `position`, `name, short, place, address, lat, lng, durationMinutes, costAmount, costCurrency`, setting `runId`, `sourceTaskId`, new `parentId`; root gets `startsAt`; copy prerequisites with `doneAt null`.
- `runOut(row, tree): Run`; `runState(tree)` (from old `run.ts`, plus `runId`); `runDetail(db, owner, runId)`.
- `syncFinished(tx, runId)` — sets `finished_at = now` when `runView(...).finished`, clears it otherwise when it was set by completion changes; called by complete/reopen/skip/unskip.
- `assertWritable(db, key: TreeKey, op: 'edit' | 'state')` — template + run-only field → `template_only_in_run`; finished run + `'edit'` → `run_finished`.
- `updateRun`: `startsAt` change shifts every `tasks.starts_at` in the run by `new − old` (root included) in one statement, then `refreshTreeWatches`; `finished: true` sets `finished_at`, `false` clears it.
- Guards wired into: `createTask`, `deleteTask` (+ `template_step` when run task has `source_task_id`), `reorderLevel`, `moveTask`, `updateTask` (`startsAt` on template → 409), `updatePrerequisite` (template → 409), `putWatch` (template → 409, finished → 409).
- `listProjects` / `getProject` fill `activeRuns`.

- [ ] **Step 1:** Write tests in `runs.test.ts`:
  - `start copies the tree`: POST start → 201; `GET /runs/{id}/tree` has the same names in the same order as the template, new ids, `sourceTaskId` matches, root `startsAt` = request.
  - `empty project cannot start` → 409 `empty_project`.
  - `runs are independent` (Review Focus 2): start A and B; in A reorder root level, skip one leaf, rename a step, tick a prerequisite, add a step; B's tree and template tree are unchanged.
  - `template rejects run-only writes`: PATCH template task `{startsAt}` → 409 `template_only_in_run`; POST `/tasks/{template}/complete` → 409; PATCH template prerequisite → 409.
  - `complete / skip drive the current step`: complete first leaf → `state.current` = second; skip second → current = third.
  - `auto-finish and reopen` (Review Focus 3): complete/skip every leaf → `run.finishedAt` set; DELETE `/tasks/{last}/complete` → `finishedAt` null, current = last.
  - `finished run is read-only`: after finishing, POST create child → 409 `run_finished`; complete/reopen still allowed.
  - `delete only added steps`: DELETE a copied step → 409 `template_step`; DELETE an added step → 200.
  - `retime shifts fixed times`: set a step `startsAt` = start+3h; PATCH run `startsAt` +1 day → that step = start+1d+3h.
  - `list splits active and finished`; `delete run` → 200 and template untouched; `project delete cascades runs`.
  - `activeRuns` on `GET /projects`.
- [ ] **Step 2:** Run `pnpm --filter @takt/api test runs` → FAIL.
- [ ] **Step 3:** Implement; register in `app.ts`; port the run-mode cases in `api.test.ts` to start a run first.
- [ ] **Step 4:** `pnpm typecheck && pnpm test` → all pass.
- [ ] **Step 5:** Commit contract + API together: `feat: runs — start, list, edit, complete, skip, finish`.

### Task 6: Watch only in runs

**Files:**
- Modify: `apps/api/src/routes/watch.ts`, `services/watch-view.ts`, `services/watch-tick.ts`, `services/watch-rules.ts` (only if `completed` needs to become `done`)
- Test: `apps/api/test/watch.test.ts`, `apps/api/test/watch-tick.test.ts` (move fixtures onto a started run's tasks)

**Interfaces:**
- Scheduling treats `completed || skipped` as done everywhere `completed` is passed today.
- `activeOthers` and the tick query add `tasks.run_id is not null` and join `runs` with `finished_at is null`.
- `projectsWithNews` counts only run tasks of active runs. `Run.watchNews` = same check per run.
- `refreshTreeWatches(db, key, now)` (renamed `refreshProject`) is called after complete/reopen/skip/unskip/retime.

- [ ] **Step 1:** Tests: `watch.test.ts › template task cannot be watched` → 409 `template_only_in_run`; `› skipping a watched step stops it` (`nextCheckAt` null); `› retime recomputes next check` (Review Focus 4); `watch-tick.test.ts › finished run is not checked`; `› project delete leaves no orphans` (Review Focus 5). Move existing fixtures to a run (helper `startTestRun(app, projectId, startsAt)` in a shared `test/helpers.ts`).
- [ ] **Step 2:** Run → new tests FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `pnpm test` → all pass.
- [ ] **Step 5:** Commit `feat(api): watches live on run steps`.

### Task 7: Docs + deploy note

**Files:** `docs/decisions.md`

- [ ] **Step 1:** Add a 「工作流执行」 section: runs reuse `tasks` with `run_id`; error codes; migration `0005_runs` discards template times, completion, prerequisite ticks and template watches (irreversible — run before deploying the new API, after a Neon branch snapshot).
- [ ] **Step 2:** Commit `docs: runs decisions`.

### Task 8: Canvas — GATE

Per `ui-changes-preview-on-design-canvas`: read the live canvas (`https://claude.ai/artifact/P9mddKiiDZTGZtrFjXPLpb`, `project/Phone.dc.html`, `project/PhoneDark.dc.html`), add states, publish, and **stop for the user's OK**. No iOS code until approved.

States to draw (light + dark):
1. Project plan without times: rows show duration/cost only; edit sheet without 开始时间 / 监测.
2. Entry to runs from a project (active-run count as a single number or dot on the project row; how the user reaches the run list — FAB speed-dial item or a control at the plan top; no new tab).
3. Start sheet: date + time only, default now rounded to next 15 min.
4. Run screen: current / next / later cards (from the prototype's 进行中), 完成, 上一项, skip.
5. Run edit: the plan list on the run tree — long-press drag (including into other stages), skip affordance, add step, fixed time + 监测 in the edit sheet.
6. Finished: end card; finished runs under the active ones, opening read-only.

- [ ] **Step 1:** Draw and publish; sync `design/takt-handoff/prototype/` copies after approval.
- [ ] **Step 2:** Wait for approval; record any changes the user asks for back into this plan's Tasks 9–10 before starting them.

### Task 9: iOS backend + models

**Files:**
- Modify: `apps/ios/TaktKit/Sources/TaktAPI/Backend.swift`, `Sources/TaktUI/InMemoryBackend.swift`, `PlanModel.swift`, `ScheduleModel.swift`, `TaskEditSheet.swift`
- Create: `Sources/TaktUI/RunsModel.swift`, `Sources/TaktUI/RunModel.swift`
- Test: `Tests/TaktUITests/RunsModelTests.swift`, `RunModelTests.swift`, `InMemoryBackendTests.swift`, `Tests/TaktAPITests/LiveBackendTests.swift`

**Interfaces — Produces:**
- `TaktBackend` adds `runs(_ projectId) -> RunList`, `startRun(_ projectId, startsAt: Date, name: String?) -> Run`, `run(_ runId) -> RunDetail`, `updateRun(_ runId, name: String?, startsAt: Date?, finished: Bool?) -> RunDetail`, `deleteRun(_ runId)`, `runTree(_ runId) -> ProjectTree`, `complete(_ taskId)`, `reopen(_ taskId)`, `skip(_ taskId)`, `unskip(_ taskId)` (each `-> RunDetail`). `InMemoryBackend` mirrors the server rules of Tasks 5–6 (same error codes).
- `PlanModel(project:, run: Run? = nil, ...)`: root = `run?.rootTaskId ?? project.rootTaskId`; `isRun: Bool`; `ScheduleModel` loads `runTree` when `run != nil`, else `tree`.
- `RunsModel(projectId:, backend:)`: `active`, `finished`, `load()`, `start(at:) -> Run`, `delete(_:)`.
- `RunModel(runId:, backend:)`: `detail`, `load()`, `complete()`, `previous()`, `skip(_:)`, `unskip(_:)`, `retime(_:)`, `finish()`.
- `TaskEditSheet` shows 开始时间 and `WatchSection` only when `plan.isRun`.

- [ ] **Step 1:** Tests: `InMemoryBackendTests › start copies, runs independent, auto-finish, template rejects startsAt` (same cases as Task 5, in memory); `RunModelTests › complete advances, previous reopens finished run`; `RunsModelTests › start appears in active, finish moves to finished`.
- [ ] **Step 2:** `cd apps/ios/TaktKit && swift test` → FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `swift test` → all pass.
- [ ] **Step 5:** Commit `feat(ios): runs backend and models`.

### Task 10: iOS screens (from the approved canvas)

**Files:** per canvas — expected `ProjectListScreen.swift` (count), `PlanScreen.swift` (run mode, skip), `RootView.swift` (routes), new `RunScreen.swift`, `StartRunSheet.swift`, `RunsListView.swift`; `apps/ios/TaktAppUITests/RunFlowUITests.swift`.

- [ ] **Step 1:** UI test `RunFlowUITests › start, complete, skip, previous, finish` against `InMemoryBackend`.
- [ ] **Step 2:** Run it → FAIL.
- [ ] **Step 3:** Build the screens to match the canvas pixel values and motion.
- [ ] **Step 4:** `xcodebuild test` for the app scheme (same command as CI) → pass; check light + dark on a simulator screenshot.
- [ ] **Step 5:** Commit `feat(ios): run screens`.
