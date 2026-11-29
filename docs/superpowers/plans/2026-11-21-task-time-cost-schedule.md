# 任务耗时、花费与时间推算 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tasks get optional duration, cost (any currency) and a fixed start time. The app works out every task's start time, including travel between places, and the cost totals in the project's currency. Place becomes a plain optional field.

**Architecture:** The rules are pure functions in `packages/core` (TS), ported to `TaktCore` (Swift) and checked by one shared golden-case file:
- the time chain, parent durations and cost totals;
- currency conversion and formatting.

The API stores the new fields, returns a project's whole tree in one call, and serves cached daily exchange rates. iOS loads the tree, asks MapKit for transit travel times, and recomputes the whole schedule on the client, including the live drag preview. UI work starts only after the canvas mock is approved.

**Tech Stack:** TypeScript, Zod 4, Fastify 5, Drizzle and PGlite/Postgres, Vitest. Swift 6, SwiftUI iOS 17, swift-openapi-generator, MapKit, Swift Testing, XCUITest.

**Spec:** `docs/superpowers/specs/2026-11-21-task-time-cost-schedule-design.md`

## Global Constraints

- Only `name` is required when creating a task. Every other field starts folded, like today's 「+ 前置条件」.
- A task without a duration or cost is never shown as an error: no red, no warning, no dimming. A value that is missing simply isn't shown, and leaves no gap.
- Tasks without a place no longer show 「未定位」 and are not dimmed. In map mode they are left off the map.
- Copy is short values only: `40 分`, `2 小时`, `1 小时 20 分`, `¥300`, `10:40`, `晚 25 分`, `约 ¥12,400`.
- Every changing number animates per `design/guidelines.md`: rolling digits or a cross-fade, never a single-frame jump. Every conditional view needs a transition.
- Data formats:
  - money amount: decimal string;
  - currency: ISO 4217, `^[A-Z]{3}$`;
  - duration: whole minutes `>= 0`;
  - `startsAt`: absolute instant with offset;
  - project `timeZone`: IANA name.
- Migration defaults for existing rows: project `currency = 'CNY'`, `timeZone = 'Asia/Shanghai'`.
- New projects default to the phone's currency and time zone.
- Times are entered and shown in the project's `timeZone`, never the phone's current one. Changing `timeZone` never rewrites a stored `startsAt`.
- Exchange rates:
  - The app only gets them through our API.
  - Outbound requests carry nothing but currency codes.
  - Source: ECB daily rates via Frankfurter, cached per base per day.
- Travel time:
  - MapKit transit ETA, cached per unordered pair of points, with no departure time.
  - Fallback: straight-line km ÷ 30 km/h, marked as an estimate.
  - Map distances and 重排 stay straight-line, as they are today.
- Selection (勾选) never affects times or totals. Completed tasks still take up time.
- Every UI change is mocked on the Design canvas (`Phone` / `PhoneDark`) and approved before it is coded.

## Review Focus

1. **A fixed start on a nested level that crosses midnight.** Example: 东京 fixed at the next day 09:00 after 大阪 ends at 23:10. The result should be waiting, not lateness, and the 东京 children start at 09:00. The mirror case should report `晚 N 分` as a positive N. Covered by golden case `overnight-wait` and `late` in Task 1.
2. **Changing the project's time zone.** The stored `startsAt` instants stay the same; only their display shifts. Covered by API test `timeZone change keeps instants` (Task 3) and Swift test `displayFollowsProjectTimeZone` (Task 5).
3. **Odd money amounts.** Cases: `"12.5"` vs `"12.50"`, JPY with no decimals, negative amounts, an amount without a currency.
   - Rejected: negative amounts, and a cost with only one of its two parts (400).
   - Shown: `JPY 3,000`, or `¥3,000` when JPY is the home currency; `$12.50`.
   - Covered by API test `cost validation` (Task 3) and golden `format.money` (Task 1).
4. **The exchange-rate source is down, or a currency isn't covered (e.g. TWD).**
   - Totals skip that money and list it separately in its own currency.
   - When the source fails, the last cached rates come back with their date.
   - With nothing cached, the response is a 503 and the app shows totals without conversion.
   - Covered by API tests `fx falls back to cache` / `fx 503 without cache` (Task 4) and golden `cost.unconverted` (Task 1).
5. **Levels with nothing to schedule.** An empty level, or one where no task has a duration or start, shows no times and no `0 分`. Covered by golden case `no-anchor-no-durations` (Task 1) and Swift test `emptyLevelShowsNothing` (Task 5).

---

## File Structure

| File | Responsibility |
|---|---|
| `packages/core/src/schedule.ts` (new) | `PlanTask`, `Slot`, `schedule()`, `entryPoint()` / `exitPoint()` |
| `packages/core/src/money.ts` (new) | `Money`, `Rates`, `convert()`, `costTotals()`, `formatMoney()`, `formatMinutes()` |
| `packages/fixtures/data/schedule.json` (new) | Golden cases shared by TS and Swift |
| `apps/ios/TaktKit/Sources/TaktCore/Schedule.swift`, `Money.swift` (new) | Swift ports |
| `apps/api/src/db/schema.ts`, `migrations/0002_*.sql` | New columns plus the `fx_rates` table |
| `packages/contract/src/schemas.ts`, `routes.ts` | `Money`, `TreeTask`, `ProjectTree`, `UpdateTask`, `Rates`; routes `getProjectTree`, `updateTask`, `getRates` |
| `apps/api/src/routes/tasks.ts` (new) | `PATCH /tasks/{id}` |
| `apps/api/src/routes/projects.ts` | tree endpoint; currency / timeZone on create and update |
| `apps/api/src/services/fx.ts` + `routes/fx.ts` (new) | Rate fetching and caching; `GET /fx` |
| `apps/ios/TaktKit/Sources/TaktUI/TravelTimes.swift` (new) | MapKit ETA provider with cache and fallback |
| `apps/ios/TaktKit/Sources/TaktUI/ScheduleModel.swift` (new) | Loads the tree and rates; produces slots and totals for a level, given a preview order |
| UI files (Task 6) | Exact list fixed by the approved canvas |

---

### Task 0: Canvas mock (approval gate)

**Files:**
- Modify: canvas `project/Phone.dc.html` and `project/PhoneDark.dc.html` (https://claude.ai/artifact/P9mddKiiDZTGZtrFjXPLpb). Read the live canvas first; it is the source of truth.

The mock must show:
- 新建任务 with only 名称 open, and 地点 / 耗时 / 花费 folded behind `+` rows;
- an edit entry and an edit form with the same fields, plus 固定开始时间;
- cards showing `40 分 · ¥300 · 10:40` and a `晚 25 分` state;
- unlocated tasks at full opacity, with no 「未定位」;
- the level summary (total duration and `约 ¥…`);
- where the workflow start time is set (project / parent level);
- project settings for 汇总货币 and 时区.

- [ ] **Step 1:** Read `project/canvas.json`, `Phone.dc.html` and `PhoneDark.dc.html` from the canvas.
- [ ] **Step 2:** Add the states above to both artboards. Keep them in the same artboard so every transition animates.
- [ ] **Step 3:** Publish to the same canvas URL and send the user the link.
- [ ] **Step 4:** Wait for the user's approval. Record the approved decisions (entry point, control styles, summary position) at the top of Task 6 before starting it.

Tasks 1–5 do not depend on this gate and may run in parallel with it.

---

### Task 1: TS core — schedule, money, formatting

**Files:**
- Create: `packages/core/src/schedule.ts`, `packages/core/src/money.ts`, `packages/fixtures/data/schedule.json`, `packages/core/test/schedule.test.ts`
- Modify: `packages/core/src/index.ts` (export both modules)

**Interfaces:**
- Produces (TS):

```ts
export interface Money { amount: string; currency: string }
export interface PlanTask {
  id: string;
  lat: number | null; lng: number | null;
  durationMinutes: number | null;
  /** ISO instant, e.g. "2026-12-05T09:00:00+09:00" */
  startsAt: string | null;
  cost: Money | null;
  children: PlanTask[];          // execution order
}
export interface Travel { minutes: number; estimated: boolean }
export type TravelFn = (from: GeoPoint, to: GeoPoint) => Travel;
export interface Slot {
  /** epoch ms, null when no anchor above or before it */
  start: number | null;
  end: number | null;
  /** own (leaf) or derived (parent); null = unknown */
  durationMinutes: number | null;
  /** travel inserted right before this task (0 when none) */
  travelBeforeMinutes: number;
  travelEstimated: boolean;
  /** > 0 when the chain arrives after this task's fixed startsAt */
  lateMinutes: number | null;
  /** some task before it in the chain has no duration */
  approximate: boolean;
}
export function exitPoint(t: PlanTask): GeoPoint | null;   // last located descendant, else own
export function entryPoint(t: PlanTask): GeoPoint | null;  // first located descendant, else own
export function schedule(root: PlanTask, travel: TravelFn): Map<string, Slot>;

export interface Rates { base: string; date: string; rates: Record<string, number> } // 1 base = rates[X] X; rates[base] = 1
export function convert(m: Money, to: string, rates: Rates): number | null;          // null = unsupported
export interface CostTotal { amount: number; unconverted: Money[] }
export function costTotals(root: PlanTask, currency: string, rates: Rates | null): Map<string, CostTotal>;
export function formatMinutes(min: number): string;                                  // "40 分" | "2 小时" | "1 小时 20 分"
export function formatMoney(amount: number, currency: string, home: string): string;
```

`schedule()` rules (from spec §时间推算规则; these are the decisions the tests pin):
1. Walk each level in order. The level's start `S` is the parent's slot start; the root's is `root.startsAt`.
2. `cursor = S`, and `lastPoint = entryPoint(parent)` only if the parent itself is located. For each child `c`:
   - If `entryPoint(c)` and `lastPoint` both exist and differ, add `travel(lastPoint, entryPoint(c))` to the cursor and record it as `travelBeforeMinutes`. An unlocated task never moves `lastPoint`, so the travel lands before the next located task.
   - If `c.startsAt` is set:
     - when `cursor` is null or `cursor <= startsAt`: `start = startsAt` (waiting);
     - otherwise: `start = startsAt` and `lateMinutes = (cursor − startsAt) / 60000`.
   - Otherwise `start = cursor`.
   - A leaf's duration is `c.durationMinutes`. A null duration counts as 0 and sets `approximate` on every later task in the chain and on their descendants.
   - A parent's duration comes from recursing into its children:
     - when the children have absolute times, `(lastChild.end − firstChild.start)`;
     - otherwise the sum of the children's durations and travel;
     - null when no child has a duration.
   - `end = start + duration`. Then `cursor = end`, and `lastPoint = exitPoint(c) ?? lastPoint`.
3. A parent's own `durationMinutes` is ignored.

`costTotals()`:
- A task's total is its own cost plus the totals of all its descendants, converted to `currency`.
- With `rates == null`, only costs already in `currency` are added. Everything else goes to `unconverted`.

`formatMoney(amount, currency, home)`:
- Thousands separator `,`.
- Decimals: `JPY` and `KRW` show none (rounded); others show 2, dropping `.00`.
- Symbols, used only when `currency == home`: `CNY ¥`, `JPY ¥`, `USD $`, `EUR €`, `GBP £`, `HKD HK$`, `KRW ₩`. Anything else, or a non-home currency: `"<CODE> <amount>"`.

`formatMinutes`:
- Under 60: `"N 分"`.
- Whole hours: `"N 小时"`.
- Otherwise: `"H 小时 M 分"`.

- [ ] **Step 1: Write `packages/fixtures/data/schedule.json`** with the sections `schedule`, `cost` and `format`. Each `schedule` case has a `tree` (a PlanTask), a `travel` table and expected slots. The `travel` table lists unordered pairs `"idA|idB"` → `{minutes, estimated}`; any other pair gets `{minutes: 0, estimated: false}`. Cases:
  - `chain-basic`: root `startsAt 2026-12-05T10:00:00+09:00`; three unlocated leaves of 40 / 30 / 20 min. Starts 10:00, 10:40, 11:10; root duration 90.
  - `travel-between-places`: 大阪城 (located, 120) → 环球影城 (located, 240), travel 60. Second start = first start + 180; `travelBeforeMinutes` 60.
  - `unlocated-in-middle`: hotel (located, 30) → 超市扫货 (unlocated, 40) → museum (located, 90), travel hotel|museum 25. The supermarket starts right after the hotel. The museum gets `travelBeforeMinutes` 25 and starts at hotel end + 40 + 25.
  - `overnight-wait`: stage 大阪 ends 23:10; stage 东京 `startsAt` next day 09:00. 东京 starts 09:00, `lateMinutes` null, and its first child starts 09:00.
  - `late`: chain arrives 10:25 at a task fixed at 10:00 → `lateMinutes` 25.
  - `missing-duration`: second of three leaves has no duration. Third is `approximate: true`; first and second are false.
  - `no-anchor-no-durations`: no `startsAt` anywhere, no durations. Every slot has `start` null and `durationMinutes` null.
  - `parent-derived`: parent with two children of 30 / 45 and travel 15; parent's own duration of 999 is ignored. Without an anchor the parent's duration is 90. With an anchor it is the same 90, computed from start/end.
  - `cost` cases:
    - `cost.mixed`: CNY home, own CNY 100, child JPY 3000, rates `{base: CNY, rates: {CNY: 1, JPY: 20}}` → 250.
    - `cost.unconverted`: child TWD 500 with no TWD rate → amount excludes it, `unconverted` = [TWD 500].
    - `cost.no-rates`: rates null → only CNY added.
  - `format.minutes`: 0 → `0 分`, 40 → `40 分`, 60 → `1 小时`, 80 → `1 小时 20 分`, 125 → `2 小时 5 分`.
  - `format.money`: `(300, CNY, CNY)` → `¥300`; `(12.5, USD, USD)` → `$12.50`; `(3000, JPY, CNY)` → `JPY 3,000`; `(3000, JPY, JPY)` → `¥3,000`; `(1234567.891, EUR, EUR)` → `€1,234,567.89`; `(99.999, TWD, CNY)` → `TWD 100`.
- [ ] **Step 2: Write `packages/core/test/schedule.test.ts`**. Load the fixture and, for each case, assert `schedule()` / `costTotals()` / the formatters equal the expected values. Times are compared as ISO strings via `new Date(start).toISOString()`.
- [ ] **Step 3: Run** `pnpm --filter @takt/core test`. Expected: FAIL (modules missing).
- [ ] **Step 4: Implement** `schedule.ts` and `money.ts` per the interfaces and rules above. Add the exports to `index.ts`.
- [ ] **Step 5: Run** `pnpm --filter @takt/core test && pnpm -s typecheck && pnpm -s lint`. Expected: all pass; the previous 89 tests are still green.
- [ ] **Step 6: Commit** `feat(core): schedule, cost totals and formatting with golden cases`.

---

### Task 2: Swift core port

**Files:**
- Create: `apps/ios/TaktKit/Sources/TaktCore/Schedule.swift`, `Money.swift`, `apps/ios/TaktKit/Tests/TaktCoreTests/ScheduleGoldenTests.swift`

**Interfaces:**
- Consumes: `packages/fixtures/data/schedule.json` (Task 1).
- Produces (Swift, `public`, `Sendable`, mirroring Task 1 one-to-one):
  - `struct Money { amount: Decimal; currency: String }`
  - `struct PlanTask { id; lat: Double?; lng: Double?; durationMinutes: Int?; startsAt: Date?; cost: Money?; children: [PlanTask] }`
  - `struct Travel { minutes: Double; estimated: Bool }`
  - `struct Slot { start: Date?; end: Date?; durationMinutes: Double?; travelBeforeMinutes: Double; travelEstimated: Bool; lateMinutes: Double?; approximate: Bool }`
  - `enum Schedule { static func entryPoint(_:) -> GeoPoint?; static func exitPoint(_:) -> GeoPoint?; static func make(_ root: PlanTask, travel: (GeoPoint, GeoPoint) -> Travel) -> [String: Slot] }`
  - `struct Rates { base: String; date: String; rates: [String: Double] }`
  - `struct CostTotal { amount: Decimal; unconverted: [Money] }`
  - `enum MoneyMath { static func convert(_:to:rates:) -> Decimal?; static func totals(_ root: PlanTask, currency: String, rates: Rates?) -> [String: CostTotal]; static func formatMoney(_ amount: Decimal, _ currency: String, home: String) -> String; static func formatMinutes(_ min: Int) -> String }`

- [ ] **Step 1: Write `ScheduleGoldenTests.swift`**. It decodes `schedule.json` the same way `GoldenTests.swift` decodes `cases.json` (path relative to `#filePath`), with one `@Test` per section: `scheduleMatchesTypeScript`, `costMatchesTypeScript`, `formatMatchesTypeScript`. Each asserts every case's expected values, using `abs(a − b) < 1e-9` for doubles.
- [ ] **Step 2: Run** `cd apps/ios/TaktKit && swift test --filter ScheduleGolden`. Expected: FAIL (types missing).
- [ ] **Step 3: Implement** `Schedule.swift` and `Money.swift` as straight ports of Task 1. Use `Decimal` for money and round with `NSDecimalRound` `.plain`. Don't use `NumberFormatter`, which depends on locale: build the digits and `,` by hand so the output matches TS byte for byte.
- [ ] **Step 4: Run** `swift test`. Expected: all suites pass.
- [ ] **Step 5: Commit** `feat(TaktCore): port schedule and money rules`.

---

### Task 3: API — fields, tree, task update, project currency / time zone

**Files:**
- Modify: `apps/api/src/db/schema.ts`; generate `apps/api/src/db/migrations/0002_*.sql` with `pnpm --filter @takt/api db:generate`
- Modify: `packages/contract/src/schemas.ts`, `packages/contract/src/routes.ts`, `apps/api/src/services/tree.ts`, `apps/api/src/routes/projects.ts`, `apps/api/src/routes/levels.ts` (createTask accepts new fields), `apps/api/src/app.ts`
- Create: `apps/api/src/routes/tasks.ts`
- Test: `apps/api/test/api.test.ts`
- Regenerate: `pnpm -s openapi` (writes both `openapi.json` copies)

**Interfaces:**
- DB:
  - `tasks`:
    - `duration_minutes integer` (null; check `>= 0`);
    - `cost_amount numeric(14,2)`, `cost_currency text` (check: both null or both set; amount `>= 0`; currency `~ '^[A-Z]{3}$'`);
    - `starts_at timestamptz`.
  - `projects`:
    - `currency text not null default 'CNY'`;
    - `time_zone text not null default 'Asia/Shanghai'`.
- Contract (Zod `.meta({id})` names become Swift types):
  - `Money = { amount: string /^\d{1,12}(\.\d{1,2})?$/, currency: string /^[A-Z]{3}$/ }`
  - `TaskSummary` gains `durationMinutes: int|null`, `cost: Money|null`, `startsAt: datetime-with-offset|null`. `completed` becomes derived: a leaf uses `completedAt != null`; a parent is true when all its children are completed.
  - `TreeTask = TaskSummary + { parentId: uuid|null, position: int }`
  - `ProjectTree = { project: Project, tasks: TreeTask[] }`. Tasks are ordered parent-first, then by position, and include the root.
  - `Project` gains `currency`, `timeZone`. `CreateProject` gains optional `currency`, `timeZone`. `UpdateProject` becomes all-optional `{ name?, currency?, timeZone? }` with at least one key (else 400). `timeZone` is validated with `Intl.supportedValuesOf('timeZone')`.
  - `CreateTask` gains optional `durationMinutes`, `cost`, `startsAt`.
  - `UpdateTask` (all optional, `null` clears): `name`, `short`, `place`, `address`, `lat`, `lng`, `durationMinutes`, `cost`, `startsAt`. `lat` and `lng` must come together.
  - Routes:
    - `getProjectTree` `GET /projects/{projectId}/tree` → `ProjectTree` (404);
    - `updateTask` `PATCH /tasks/{taskId}` → `TaskSummary` (400, 404, 409).
- Errors:
  - `updateTask` on the root task → 409 `root_task` (rename the project instead);
  - non-null `durationMinutes` on a task with children → 409 `derived_duration`.

- [ ] **Step 1: Write failing API tests** in `api.test.ts`:
  - `tree returns every task with parentId and position`: seeded trip → `tasks.length` = 1 + 3 + 16; the root has `parentId` null; 大阪's children have positions `[0..5]`.
  - `create and update task fields`:
    - POST a child with `{name:'超市扫货', durationMinutes:40, cost:{amount:'300', currency:'CNY'}}` → echoed back;
    - PATCH `{startsAt:'2026-12-05T10:00:00+09:00'}` → instant preserved;
    - PATCH `{cost:null}` → `cost` null.
  - `cost validation`: `{amount:'-1', ...}`, `{amount:'12.345', ...}`, `{currency:'jpy', ...}` and `cost` with only `amount` all → 400.
  - `parent rules`: PATCH 大阪 `{durationMinutes:10}` → 409 `derived_duration`; PATCH root → 409 `root_task`.
  - `derived completion`: complete all six 大阪 leaves through `POST /tasks/{id}/complete` → 大阪's `completed` is true in the root level.
  - `project currency and time zone`:
    - create with `{name, currency:'JPY', timeZone:'Asia/Tokyo'}` → echoed back;
    - the default project has `CNY` / `Asia/Shanghai`;
    - `timeZone:'Mars/Base'` → 400;
    - `{}` → 400.
  - `timeZone change keeps instants`: set a task's `startsAt`, PATCH the project `timeZone` → the task's `startsAt` is the same instant.
- [ ] **Step 2: Run** `pnpm --filter @takt/api test`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement**, in order:
  1. Schema and generated migration.
  2. Contract schemas and routes, then `pnpm -s openapi`.
  3. `tree.ts`: map the new columns; derive `completed`. Return `cost.amount` normalised without trailing zeros (`'300'`, `'12.5'`).
  4. `projects.ts`: tree endpoint; create/update with currency and timeZone.
  5. `levels.ts` createTask fields.
  6. `tasks.ts` updateTask.
- [ ] **Step 4: Run** `pnpm -r test && pnpm -s lint && pnpm -s typecheck`. Expected: all green, `openapi.json is up to date`.
- [ ] **Step 5: Run** `cd apps/ios/TaktKit && swift build`. Expected: the generated client compiles. Fix `Backend.swift` call sites for the changed `UpdateProject` body: keep `renameProject` working by sending `{name}`.
- [ ] **Step 6: Commit** `feat(api): task duration/cost/startsAt, project tree, project currency and time zone`.

---

### Task 4: API — exchange rates

**Files:**
- Modify: `apps/api/src/db/schema.ts` (+ migration `0003_*`), `apps/api/src/config.ts`, `apps/api/src/app.ts`, contract `schemas.ts` / `routes.ts`
- Create: `apps/api/src/services/fx.ts`, `apps/api/src/routes/fx.ts`
- Test: `apps/api/test/fx.test.ts`

**Interfaces:**
- DB `fx_rates`: `base text`, `date date`, `rates jsonb`, `fetched_at timestamptz`; primary key `(base, date)`.
- Contract:
  - `Rates = { base, date: 'YYYY-MM-DD', rates: Record<string, number> }`. It always includes `rates[base] = 1`.
  - Route `getRates` `GET /fx?base=XXX` → `Rates` (400 bad code, 503 `fx_unavailable`).
- `services/fx.ts`: `export function createFx(db: Db, fetcher: (base: string) => Promise<{ date: string; rates: Record<string, number> }>, now: () => Date): { rates(base: string): Promise<Rates> }`.
  - A cached row fetched less than 12 h ago is returned as is.
  - Otherwise fetch and upsert by `(base, date)`.
  - If the fetch throws, return the newest cached row for that base.
  - With no cached row, throw `HttpError(503, 'fx_unavailable')`.
- Default fetcher: `GET ${FX_URL}?base=${base}`, with `FX_URL` from config defaulting to `https://api.frankfurter.dev/v1/latest`. Confirm the current Frankfurter path and response shape with one manual `curl` before wiring it. `buildApp` accepts an optional `fx` override for tests.

- [ ] **Step 1: Write `fx.test.ts`**, using a fake fetcher and a controllable `now`:
  - `fetches then serves from cache`: two calls within 12 h → fetcher called once; `rates.CNY === 1`.
  - `refetches after 12 h`.
  - `fx falls back to cache`: fetcher throws after one success → old rates with the old `date`.
  - `fx 503 without cache`: fetcher throws on first call → 503 `fx_unavailable`.
  - `bad base` → 400.
  - `outbound request carries only the code`: the fetcher receives exactly `'CNY'`.
- [ ] **Step 2: Run** `pnpm --filter @takt/api test`. Expected: FAIL.
- [ ] **Step 3: Implement** the table, migration, service, route, config and contract; then `pnpm -s openapi`.
- [ ] **Step 4: Run** `pnpm -r test && pnpm -s lint && pnpm -s typecheck`. Then make one live call: `curl 'localhost:3000/fx?base=CNY'` with the dev server running. Expected: JSON with a `JPY` rate.
- [ ] **Step 5: Commit** `feat(api): cached daily exchange rates`.

---

### Task 5: iOS data layer — tree, travel times, schedule model

**Files:**
- Modify: `apps/ios/TaktKit/Sources/TaktAPI/Backend.swift`, `apps/ios/TaktKit/Sources/TaktUI/InMemoryBackend.swift`, `PlanModel.swift`, `LevelModel.swift` (create with new fields)
- Create: `apps/ios/TaktKit/Sources/TaktUI/TravelTimes.swift`, `ScheduleModel.swift`
- Test: `apps/ios/TaktKit/Tests/TaktUITests/ScheduleModelTests.swift`, `apps/ios/TaktKit/Tests/TaktAPITests/LiveBackendTests.swift`

**Interfaces:**
- Consumes: Task 2 (`Schedule`, `MoneyMath`), Task 3/4 generated types.
- Produces:
  - `TaktBackend` additions:
    - `func tree(_ projectId: String) async throws -> ProjectTree`
    - `func updateTask(_ id: String, _ body: UpdateTaskBody) async throws -> TaskSummary`
    - `func updateProject(_ id: String, _ body: UpdateProjectBody) async throws -> Project`
    - `func rates(base: String) async throws -> Rates`
    - Typealiases: `ProjectTree`, `TreeTask`, `UpdateTaskBody`, `UpdateProjectBody`, `MoneyBody = Components.Schemas.Money`, `RatesBody`.
    - `InMemoryBackend` implements all four. Its fixed rates are `{CNY:1, JPY:20, USD:0.14}` relative to CNY, inverted for other bases.
  - `TravelTimes`, `@MainActor @Observable final class`:
    - `init(provider: any TravelProvider, cacheURL: URL?)`
    - `func minutes(_ a: GeoPoint, _ b: GeoPoint) -> Travel`: returns the cached value, or the straight-line estimate (`haversineKm / 30 * 60`, `estimated: true`) and queues a MapKit fetch.
    - `private(set) var version: Int` is bumped when results land.
    - `protocol TravelProvider: Sendable { func transitMinutes(_ a: GeoPoint, _ b: GeoPoint) async throws -> Double? }` with `MapKitTravelProvider` (`MKDirections.calculateETA`, `.transit`) and `StraightLineTravelProvider` for tests and previews.
    - Disk cache: `Caches/travel-times.json`, real results only. Back off on `MKError.loadingThrottled`. Port the queueing and back-off from `git show 9818116:apps/ios/TaktKit/Sources/TaktUI/Routing.swift`.
  - `ScheduleModel`, `@MainActor @Observable final class`, owned by `PlanModel`:
    - `init(project: Project, backend: any TaktBackend, travel: TravelTimes)`
    - `func load() async`: tree and rates. A rates failure leaves `rates = nil`.
    - `func slots(level parentId: String, order: [String]) -> [String: Slot]`: rebuilds `PlanTask` from the tree with `order` substituted for that parent's children, runs `Schedule.make`, and reads `travel.version` so SwiftUI tracks it.
    - `func totals(level parentId: String) -> (duration: Double?, cost: CostTotal)` for the summary.
    - `func refresh() async`: called after create, update, delete or reorder.
    - `var timeZone: TimeZone` from `project.timeZone`.
    - `func timeText(_ d: Date) -> String`: `HH:mm` in that zone.
  - `RootView` / `AppRoot` create one shared `TravelTimes`: MapKit in the app, straight-line in previews, tests and `-demo`.

- [ ] **Step 1: Write `ScheduleModelTests.swift`**, using `InMemoryBackend.sample()` with durations added through `updateTask`:
  - `slotsFollowPreviewOrder`: swapping two tasks in `order` swaps their start times.
  - `travelVersionRecomputes`: a fake provider resolves later → after `version` bumps, `travelBeforeMinutes` changes from the estimate to 60.
  - `displayFollowsProjectTimeZone`: the same `startsAt` reads `10:00` with `Asia/Tokyo` and `09:00` with `Asia/Shanghai`.
  - `emptyLevelShowsNothing`: a new empty project → `slots` is empty and `totals.duration` is nil.
  - `ratesFailureKeepsHomeCurrencyTotals`: backend fails `rates` → `totals.cost.unconverted` holds the JPY items, and the CNY items are summed.
- [ ] **Step 2: Extend `LiveBackendTests`** with a stub transport for `tree`, `updateTask` and `rates`. Decode `cost.amount` `"12.5"` and `startsAt` with an offset.
- [ ] **Step 3: Run** `swift test`. Expected: FAIL.
- [ ] **Step 4: Implement** the backend additions, `TravelTimes`, `ScheduleModel` and the `PlanModel` wiring.
- [ ] **Step 5: Run** `swift test`. Expected: all pass.
- [ ] **Step 6: Commit** `feat(ios): project tree, transit travel times, schedule model`.

---

### Task 6: iOS UI — per the approved canvas

**Precondition:** Task 0 approved. Fill in here the approved entry point for editing, the control styles for duration, cost and time, the summary position, and where the project start, currency and time zone are set.

**Files:**
- Modify: `NewTaskSheet.swift`, `TaskRow.swift`, `PlanScreen.swift`, `RouteSummary.swift`, `MapPanel.swift`, `ProjectListScreen.swift` (project settings)
- Create: `TaskEditSheet.swift`; a shared field group `TaskFields.swift` used by both sheets
- Test: `apps/ios/TaktAppUITests/PlanFlowUITests.swift`

**Interfaces:**
- Consumes: `ScheduleModel` (Task 5), `MoneyMath.formatMinutes` / `formatMoney` (Task 2), `TaktBackend.updateTask` / `updateProject`.

- [ ] **Step 1: Write failing UI tests**:
  - `testNewTaskOnlyNeedsName`: open 新建, type `超市扫货`, tap 添加 → the row appears. Only the 名称 field is visible before expanding.
  - `testDurationAndCostShowOnCard`: edit a task, set 40 分 and ¥300 → the row shows `40 分` and `¥300`.
  - `testStartTimeChainsDown`: set the level start at 10:00 and give the first task 40 分 → the second row shows `10:40`.
  - `testUnlocatedNotDimmed`: in map mode, an unlocated task's row has no `未定位` text.
  - `testLateShows`: fix the second task at 10:20 when the chain arrives at 10:40 → `晚 20 分`.
- [ ] **Step 2: Run** the UI tests on the iPhone 18 Pro simulator (`xcodebuild test … -only-testing:TaktAppUITests`). Expected: the new tests FAIL.
- [ ] **Step 3: Implement** the approved canvas:
  - folded optional fields in `TaskFields`;
  - `TaskEditSheet` (PATCH via `updateTask`, then `ScheduleModel.refresh()`);
  - card values with `.contentTransition(.numericText())` and transitions on every conditional value;
  - remove the `未定位` label and the 0.45 opacity in `TaskRow` / `RouteSummary`;
  - the level summary;
  - project currency and time-zone settings.
  - Recompute slots from `LevelModel.liveOrder` during drag.
- [ ] **Step 4: Run** all unit and UI tests. Expected: all pass, including the existing 9 UI tests. Fix the selectors in the existing tests if the canvas moved controls.
- [ ] **Step 5: Install on the device** (the build and install commands in `docs/decisions.md` / `apps/ios/README.md`, with `DEVELOPMENT_TEAM` on the command line) for the user to check the feel.
- [ ] **Step 6: Commit** `feat(ios): duration, cost and schedule in the plan UI`.

---

### Task 7: Docs, canvas sync, PR

**Files:**
- Modify: `docs/decisions.md` (new section 「耗时、花费与时间推算（第六阶段）」 with the decisions from the spec plus anything Task 6 settled), `design/takt-handoff/prototype/Phone*.dc.html` (copy of the approved canvas), `design/takt-handoff/HANDOFF.md` if anything it states is now wrong
- [ ] **Step 1:** Update the docs and copy the canvas artboards into the repo.
- [ ] **Step 2:** Run `pnpm -r test && pnpm -s lint && pnpm -s typecheck`, `swift test`, and the UI tests. Expected: all green.
- [ ] **Step 3:** Commit, push `task-time-cost`, and open a PR into `main` with a summary and test counts.
