# 任务信息收集（监测）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A user turns on 监测 for a task that has a hand-set `startsAt`, picks a lead (1h / 1d / 1m) and keywords; a scheduled backend job collects weather (WeatherKit) and news (search API + Gemini Flash-Lite summaries) into the task, shown in the iOS app with a new-message marker.

**Architecture:** New tables `task_watches`, `watch_items`, `watch_usage`, `search_cache`. Pure scheduling rules in `services/watch-rules.ts`; a tick engine `services/watch-tick.ts` driven by `POST /internal/watch/tick` (Cloud Scheduler, every 15 min, shared-secret header). Three swappable providers (`Searcher`, `Summarizer`, `Weather`), each with a fake used when credentials are missing. iOS gets backend calls + a `WatchModel`, then UI from the approved canvas.

**Tech Stack:** Fastify 5, Drizzle, Zod 4 contract → openapi → swift-openapi-generator, `@google/genai` (Vertex), Brave Search API, Apple WeatherKit REST (ES256 JWT via `node:crypto`), SwiftUI.

**Spec:** `docs/superpowers/specs/2026-11-29-task-watch-design.md`

## Global Constraints

- Only a hand-set `tasks.starts_at` counts; derived schedule times never do. No `startsAt` → cannot enable (409 `no_starts_at`).
- Lead values exactly: `1h`, `1d`, `1m` (1m = 30 days).
- Preset keywords: task has a place → own place + descendants' places (deduped, non-empty, tree order) + `天气`; no place anywhere → `[]`. Preset computed only when the user enables; never auto-updated.
- AI only collects: summaries state facts; the prompt forbids 建议 / 不宜 / 可以放心-style judgement.
- Every news item's URL must come from the search API response (model refers to results by index only).
- `published_at` only from the search API; never from the model.
- Weather never goes through the LLM.
- No LLM call when a check finds no new URLs. At most one LLM call per task per check.
- Search results cached per normalized keyword for 1 hour, shared across tasks.
- Monthly caps per owner: `WATCH_MONTHLY_SEARCHES` (default 1000), `WATCH_MONTHLY_LLM_CALLS` (default 500), plus `WATCH_MAX_ACTIVE` (default 20) enabled watches. Defaults target ≈ US$5/month — re-check against Brave's current price in Task 4 and adjust the defaults in `config.ts` + `docs/decisions.md`.
- Every provider has a fake; with no credentials the server starts and tests run with no external accounts.
- UI: canvas first (Task 7 gate), minimal text, motion per `design/guidelines.md`.
- Contract in `packages/contract`, then `pnpm openapi` (regenerates both openapi.json copies).

## Review Focus

1. User changes `startsAt` after enabling (later, earlier, into the past, cleared) → `next_check_at` recomputed; cleared/past = inactive but settings kept; restored when a future time is set again. (Task 3 + Task 5 tests.)
2. Same article found under two keywords or on two checks → stored once per task; new-count doesn't double. (Task 5.)
3. Budget hits the cap mid-tick → remaining tasks skipped, no provider called, `paused: true` reported; next month resumes. (Task 5.)
4. One provider throws (search down, Vertex 5xx, WeatherKit 401) → that task's check fails soft: no items, `next_check_at` still advances, other tasks proceed, usage only counts calls actually made. (Task 5.)
5. Task deleted or project deleted while watched → cascade removes watch and items; tick never sees orphans. (Task 1 FK + Task 5.)

---

### Task 1: Schema, migration, contract

**Files:**
- Modify: `apps/api/src/db/schema.ts`
- Create: `apps/api/src/db/migrations/0004_*.sql` (via `pnpm --filter @takt/api db:generate`; rename tag to `0004_task_watch`)
- Modify: `packages/contract/src/schemas.ts`, `packages/contract/src/routes.ts`
- Regenerate: `packages/contract/openapi.json`, `apps/ios/TaktKit/Sources/TaktAPI/openapi.json`
- Test: `apps/api/test/watch.test.ts` (new; migration smoke only here)

**Interfaces — Produces:**
- Tables:
  - `task_watches`: `task_id uuid pk → tasks.id on delete cascade`, `lead text check in ('1h','1d','1m')`, `keywords text[] not null`, `next_check_at timestamptz null`, `last_checked_at timestamptz null`, `last_viewed_at timestamptz not null default now()`, `weather jsonb null` (type `WatchWeather`), `created_at`.
  - `watch_items`: `id uuid pk default random`, `task_id → tasks.id cascade`, `keyword text`, `summary text`, `url text`, `source text`, `published_at timestamptz null`, `found_at timestamptz not null`; unique `(task_id, url)`; index `(task_id, found_at desc)`.
  - `watch_usage`: `owner_id text`, `month text` (`YYYY-MM` UTC), `searches int default 0`, `llm_calls int default 0`; pk `(owner_id, month)`.
  - `search_cache`: `key text pk`, `results jsonb` (`SearchHit[]`), `fetched_at timestamptz`.
- Zod (all `.meta({id})`):
  - `WatchLead = z.enum(['1h','1d','1m'])`
  - `WatchKeyword = z.string().trim().min(1).max(40)`; `PutWatch = { lead: WatchLead, keywords: z.array(WatchKeyword).max(10) }`
  - `WatchItem = { id, keyword, summary, url: z.url(), source, publishedAt: iso|null, foundAt: iso, isNew: boolean }`
  - `WatchWeather = { asOf: iso, at: iso, temperatureC: number, precipitationChance: number /*0..1*/, conditionCode: string, attributionUrl: z.url() }`
  - `TaskWatch = { lead, keywords, active: boolean, paused: boolean, nextCheckAt: iso|null, lastCheckedAt: iso|null, weather: WatchWeather|null, items: WatchItem[] }`
  - `WatchView = { watch: TaskWatch|null, presetKeywords: string[] }`
  - `WatchBadge = { newCount: int>=0, paused: boolean }`; add to `TaskSummary`: `watch: WatchBadge.nullable()`, `watchBelow: z.boolean()` (some descendant has newCount>0). Add to `Project`: `watchNews: z.boolean()`.
- Routes: `getWatch GET /tasks/{taskId}/watch → WatchView`; `putWatch PUT /tasks/{taskId}/watch body PutWatch → WatchView` (errors 400/404/409); `deleteWatch DELETE /tasks/{taskId}/watch → WatchView`; `seenWatch POST /tasks/{taskId}/watch/seen → WatchView`.

- [ ] **Step 1:** Add tables to `schema.ts`; run `pnpm --filter @takt/api db:generate`; rename to `0004_task_watch` (sql + journal tag). Check the SQL creates only the four tables and constraints.
- [ ] **Step 2:** Add schemas + routes to contract; set `watch: null, watchBelow: false` in `summaryOf` and `watchNews: false` in `projectOut` as placeholders (Task 3 fills them).
- [ ] **Step 3:** `pnpm openapi && pnpm test && pnpm typecheck` → all pass (existing tests updated only where they deep-equal a TaskSummary/Project).
- [ ] **Step 4:** Commit `feat(api): task watch schema and contract`.

### Task 2: Pure watch rules

**Files:**
- Create: `apps/api/src/services/watch-rules.ts`
- Test: `apps/api/test/watch-rules.test.ts`

**Interfaces — Produces:**
- `LEAD_MS: Record<WatchLead, number>` = `{ '1h': 3_600_000, '1d': 86_400_000, '1m': 30*86_400_000 }`
- `nextCheckAt(now: Date, startsAt: Date | null, lead: WatchLead, completed: boolean): Date | null` — null when `startsAt` null, `startsAt <= now`, or completed. If `now < startsAt - lead` → returns `startsAt - lead`. Else interval by time left `t = startsAt - now`: `t > 7d` → 24h; `1d < t <= 7d` → 6h; `1h < t <= 1d` → 1h; `t <= 1h` → 15 min; result `min(now + interval, startsAt)`.
- `presetKeywords(task: Loaded): string[]` — places of `task` then descendants depth-first in position order, trimmed, non-empty, deduped; if any, append `天气`.
- `weatherInRange(now: Date, startsAt: Date): boolean` — `startsAt - now <= 10d`.
- `monthOf(d: Date): string` — UTC `YYYY-MM`.
- `cacheKey(keyword: string): string` — NFKC, trim, lowercase.

- [ ] **Step 1: Write failing tests**

```ts
const S = new Date('2026-12-20T01:00:00Z');
expect(nextCheckAt(new Date('2026-11-01T00:00Z'), S, '1d', false)).toEqual(new Date('2026-12-19T01:00:00Z')); // window not open
expect(nextCheckAt(new Date('2026-12-01T00:00Z'), S, '1m', false)).toEqual(new Date('2026-12-02T00:00Z'));  // >7d → daily
expect(nextCheckAt(new Date('2026-12-17T00:00Z'), S, '1m', false)).toEqual(new Date('2026-12-17T06:00Z'));  // 6h
expect(nextCheckAt(new Date('2026-12-19T12:00Z'), S, '1m', false)).toEqual(new Date('2026-12-19T13:00Z'));  // 1h
expect(nextCheckAt(new Date('2026-12-20T00:50Z'), S, '1h', false)).toEqual(new Date('2026-12-20T01:00Z'));  // 15m capped at start
expect(nextCheckAt(S, S, '1d', false)).toBeNull();
expect(nextCheckAt(new Date('2026-12-19T12:00Z'), null, '1d', false)).toBeNull();
expect(nextCheckAt(new Date('2026-12-19T12:00Z'), S, '1d', true)).toBeNull();
// presetKeywords on seeded trip: a stop with children 浅草寺, 晴空塔, 浅草寺 → ['浅草寺','晴空塔','天气']; leaf without place → []
expect(cacheKey(' Ｏsaka ')).toBe('osaka');
expect(weatherInRange(new Date('2026-12-09T23:00Z'), S)).toBe(true);
expect(weatherInRange(new Date('2026-12-09T00:00Z'), S)).toBe(false);
```

- [ ] **Step 2:** `pnpm --filter @takt/api test watch-rules` → FAIL (module missing).
- [ ] **Step 3:** Implement the five functions.
- [ ] **Step 4:** Same command → PASS.
- [ ] **Step 5:** Commit `feat(api): watch scheduling rules`.

### Task 3: Watch routes and badges

**Files:**
- Create: `apps/api/src/routes/watch.ts`, `apps/api/src/services/watch-view.ts`
- Modify: `apps/api/src/app.ts` (register), `apps/api/src/routes/tasks.ts` (recompute `next_check_at` when `startsAt` changes), `apps/api/src/services/tree.ts` (`summaryOf` badge), `apps/api/src/routes/projects.ts` (`watchNews`), `apps/api/src/routes/run.ts` (`POST/DELETE /tasks/{id}/complete` call `refreshNextCheck`), `apps/api/src/routes/levels.ts` (pass badges to `summaryOf`)
- Modify: `apps/api/src/config.ts` (`watchMaxActive`, `watchMonthlySearches`, `watchMonthlyLlmCalls`)
- Test: `apps/api/test/watch.test.ts`

**Interfaces:**
- Consumes: Task 1 tables/schemas, Task 2 rules.
- Produces: `watchView(db, owner, taskId, now): Promise<WatchView>`; `refreshNextCheck(db, taskId, now): Promise<void>` (reads task `startsAt`/completed + watch lead, writes `next_check_at`; no-op without a watch); `badgesFor(db, taskIds: string[]): Promise<Map<string, WatchBadge>>`; `isPaused(db, owner, now): Promise<boolean>` (either usage counter ≥ its cap this month).
- `summaryOf(l, badges?: Map<string, WatchBadge>)` — `watchBelow` computed from badges over the subtree. Callers that build lists (levels, tree, project) load badges once per tree.

- [ ] **Step 1: Write failing tests** (in `watch.test.ts`, using `call()` like `api.test.ts`):
  - `GET watch` on a task with place, no watch → `{watch: null, presetKeywords: [...places, '天气']}`; leaf without place → `presetKeywords: []`.
  - `PUT watch` without `startsAt` → 409 `no_starts_at`; on root → 409 `root_task`; 11 keywords → 400; keywords `[' 大阪 ','大阪']` → stored `['大阪']`.
  - After `PATCH /tasks/{id}` `startsAt` = now+2d then `PUT {lead:'1d'}` → `active: true`, `nextCheckAt` = startsAt−1d.
  - `PATCH startsAt: null` → `active: false`, `nextCheckAt: null`, lead/keywords unchanged; set again → active.
  - Mark task complete → inactive.
  - `WATCH_MAX_ACTIVE` reached (build app with `watchLimits` override = 1) → second PUT 409 `watch_limit`.
  - Insert two `watch_items` directly with `found_at` > `last_viewed_at` → task's `watch.newCount === 2`, parent level row `watchBelow === true`, `GET /projects` → `watchNews === true`; `POST seen` → `newCount 0`, `isNew` false on items, `watchBelow` false.
  - Delete the task → `task_watches` and `watch_items` rows gone.
- [ ] **Step 2:** `pnpm --filter @takt/api test watch` → FAIL.
- [ ] **Step 3:** Implement. `buildApp` gains `watchLimits = { maxActive, monthlySearches, monthlyLlmCalls }` from config and `now = () => new Date()`.
- [ ] **Step 4:** `pnpm test && pnpm typecheck` → PASS.
- [ ] **Step 5:** Commit `feat(api): watch settings, badges and seen`.

### Task 4: Providers (search, summarizer, weather)

**Files:**
- Create: `apps/api/src/watch/search.ts` (interface + `FakeSearcher`), `apps/api/src/watch/brave-search.ts`, `apps/api/src/watch/summarizer.ts` (interface, prompt, schema, `FakeSummarizer`), `apps/api/src/watch/vertex-summarizer.ts`, `apps/api/src/watch/weather.ts` (interface + `FakeWeather`), `apps/api/src/watch/weatherkit.ts`
- Modify: `apps/api/src/config.ts`
- Test: `apps/api/test/watch-providers.test.ts`

**Interfaces — Produces:**
```ts
export interface SearchHit { url: string; title: string; snippet: string; source: string; publishedAt: string | null }
export interface Searcher { search(query: string, freshness: 'pd' | 'pw'): Promise<SearchHit[]> }   // ≤10 hits
export interface SummarizeInput { task: { name: string; place: string; startsAtLocal: string }; hits: (SearchHit & { keyword: string })[] }
export interface Summarizer { summarize(input: SummarizeInput): Promise<{ index: number; summary: string }[]> } // index into hits; omitted = irrelevant
export interface Forecast { at: string; temperatureC: number; precipitationChance: number; conditionCode: string; attributionUrl: string; alerts: { id: string; summary: string; detailsUrl: string; source: string; issuedAt: string | null }[] }
export interface Weather { forecast(lat: number, lng: number, at: Date): Promise<Forecast | null> } // null = no hourly data for `at`
```
- Config (env): `SEARCH_PROVIDER` (`fake`|`brave`), `BRAVE_API_KEY`; `WATCH_LLM_MODEL` default `gemini-2.5-flash-lite` (uses existing `LLM_PROVIDER`/`VERTEX_*`); `WEATHERKIT_TEAM_ID`, `WEATHERKIT_SERVICE_ID`, `WEATHERKIT_KEY_ID`, `WEATHERKIT_PRIVATE_KEY` (PEM; all four set → real, else fake); `WATCH_TICK_TOKEN`.
- Brave: `GET https://api.search.brave.com/res/v1/news/search?q=&count=10&freshness=` with `X-Subscription-Token`; map `url,title,description,meta_url.hostname→source,page_age→publishedAt`. 8 s timeout.
- WeatherKit: ES256 JWT (`kid`=key id, `id`=`team.service` header; `iss` team, `sub` service, `exp` now+1h), cached until 5 min before expiry. `GET https://weatherkit.apple.com/api/v1/weather/zh/{lat}/{lng}?dataSets=forecastHourly,weatherAlerts&hourlyStart=&hourlyEnd=` (the hour containing `at`); pick that hour; alerts from `weatherAlerts.alerts[]` (`id`, `description`, `detailsUrl`, `source`, `issuedTime`); `attributionUrl` = `https://developer.apple.com/weatherkit/data-source-attribution/`.
- Summarizer prompt (Chinese): input numbered hits; output JSON `{ items: [{ index, summary }] }`; one sentence ≤ 60 字; 只陈述事实，不给建议、不评价是否适合出行; drop hits unrelated to the task's place/time/keyword.

- [ ] **Step 1:** Look up Brave Search API's current per-request price; if 1000 searches/month ≠ ≈US$5, change `watchMonthlySearches` default so it does and note the number for Task 6's decisions entry.
- [ ] **Step 2: Write failing tests** with a stubbed `fetch` (`vi.stubGlobal`): Brave maps a recorded response fixture to `SearchHit[]` (missing `page_age` → `publishedAt: null`); WeatherKit picks the hour containing `at`, returns `null` when no hour covers it, maps alerts; JWT header has `alg: 'ES256'`, `kid`, `id` (verify signature with the test key via `crypto.verify`); `VertexSummarizer` drops returned indexes that are out of range (stub `generateContent`).
- [ ] **Step 3:** Run `pnpm --filter @takt/api test watch-providers` → FAIL.
- [ ] **Step 4:** Implement; `defaultWatchProviders()` in `app.ts` picks real or fake from config (pattern of `defaultExtractor`), and `main.ts` logs one line per fake in use.
- [ ] **Step 5:** Tests PASS; `pnpm typecheck` clean.
- [ ] **Step 6:** Commit `feat(api): watch providers (Brave, Gemini Flash-Lite, WeatherKit) with fakes`.

### Task 5: Tick engine

**Files:**
- Create: `apps/api/src/services/watch-tick.ts`
- Test: `apps/api/test/watch-tick.test.ts`

**Interfaces:**
- Consumes: Tasks 1–4.
- Produces: `runTick(deps: { db: Db; searcher: Searcher; summarizer: Summarizer; weather: Weather; limits: WatchLimits; now: Date; maxTasks?: number /*default 20*/ }): Promise<{ checked: number; skipped: number }>`

Algorithm (order matters for cost):
1. Select watches with `next_check_at <= now`, join task (`starts_at > now`, not completed) and project (owner, timeZone), order by `next_check_at`, limit `maxTasks`.
2. Per task: if `isPaused(owner)` → skip (leave `next_check_at`), count skipped.
3. Weather (keyword list contains `天气`, task has lat/lng, `weatherInRange`): `forecast()`; write `weather` snapshot; each alert → `watch_items` (`keyword '天气'`, `url detailsUrl`, `source`, `published_at issuedAt`) insert-on-conflict-do-nothing.
4. Other keywords: for each, `search_cache` hit < 1 h old → reuse; else check `searches < cap` (stop searching for this owner if not), call `search(keyword, last_checked_at ? 'pd' : 'pw')`, increment `searches`, upsert cache.
5. Merge hits, dedupe by URL, drop URLs already in `watch_items` for this task. Empty → no LLM call.
6. Else if `llm_calls < cap`: one `summarize()`, increment `llm_calls`; insert returned items (`found_at = now`). Over cap → no call, insert nothing; still advance `next_check_at` in step 8 (no hot loop); `paused` shows in the UI.
7. Any provider error in steps 3–6: log, keep what succeeded, continue.
8. Write `last_checked_at = now`, `next_check_at = nextCheckAt(...)`.

- [ ] **Step 1: Write failing tests** (fakes record calls; seed trip; set `startsAt`, enable watch through the API):
  - due task with keywords `['大阪']`, searcher returns 2 hits → summarizer called once, 2 items stored, `next_check_at` advanced per rules.
  - second tick with same hits → searcher served from cache within 1 h (0 searcher calls), summarizer **not** called, items still 2.
  - two tasks both with `大阪` due in the same tick → searcher called once.
  - summarizer returns index 5 for 2 hits → nothing stored for it; omitted index → not stored.
  - same URL under two keywords → one item.
  - `searches` at cap → searcher not called, `paused: true` in `GET watch`; set clock to next month → runs.
  - searcher throws → no items, `next_check_at` advanced, a second due task still processed, `searches` not incremented.
  - weather: task 3 days out with lat/lng → snapshot stored, alert becomes item; 20 days out → weather not called.
  - task with `startsAt` in the past or completed → not selected.
  - `maxTasks: 1` with 2 due → `checked 1`, other remains due.
- [ ] **Step 2:** `pnpm --filter @takt/api test watch-tick` → FAIL.
- [ ] **Step 3:** Implement `runTick`.
- [ ] **Step 4:** PASS; `pnpm test && pnpm typecheck && pnpm lint`.
- [ ] **Step 5:** Commit `feat(api): watch tick engine`.

### Task 6: Internal tick route, scheduler script, docs

**Files:**
- Create: `apps/api/src/routes/internal.ts`, `scripts/watch-scheduler.sh`
- Modify: `apps/api/src/app.ts`, `apps/api/src/main.ts`, `docs/decisions.md`, `README.md` (API table)
- Test: `apps/api/test/watch.test.ts` (route auth)

**Interfaces:**
- `POST /internal/watch/tick` — not in the public contract/openapi (register directly on Fastify). Requires header `x-watch-token` equal to `config.watchTickToken`; unset token → route returns 404 (disabled). Response `{ checked, skipped }`.
- `scripts/watch-scheduler.sh`: needs `GCP_PROJECT`, `API_URL` (default `https://api.takt.pigdogie.com.au`), `WATCH_TICK_TOKEN`; creates/updates Cloud Scheduler job `takt-watch-tick` in `australia-southeast1`, schedule `*/15 * * * *`, `POST $API_URL/internal/watch/tick` with the header; idempotent (create or update).

- [ ] **Step 1: Failing tests:** no header → 401; wrong token → 401; right token → 200 `{checked, skipped}`; token unset → 404.
- [ ] **Step 2:** FAIL → implement → PASS.
- [ ] **Step 3:** `docs/decisions.md` new section 「任务监测（第七阶段，2026-11-29）」: tables, providers, env vars, caps and their dollar basis (from Task 4 Step 1), tick auth by shared secret (spec suggested OIDC; shared secret chosen because the API is behind Firebase Hosting and has no OIDC verification yet), `seen` is an explicit POST (spec suggested GET side effect), unverified items: real Brave/Vertex/WeatherKit calls, scheduler script not yet run. README API table rows for the four watch routes.
- [ ] **Step 4:** Commit `feat(api): scheduled watch tick endpoint and Cloud Scheduler script`.

### Task 7: Canvas mock — GATE (user approval required)

The task-time-cost UI for setting `startsAt` is **not built on iOS yet** (no edit form exists). The watch needs it, so this mock includes the minimal task edit entry with 开始时间.

**Files:** live canvas `https://claude.ai/artifact/P9mddKiiDZTGZtrFjXPLpb`, artboards `project/Phone.dc.html`, `project/PhoneDark.dc.html` (read the live canvas first; it differs from the repo copy).

- [ ] **Step 1:** Read the live Phone/PhoneDark artboards.
- [ ] **Step 2:** Add states: (a) task edit sheet: 开始时间 picker + 监测 section (3-segment lead `1小时 / 1天 / 1个月`, keyword chips with add/remove, disabled until 开始时间 set); (b) task row with new-count badge; parent row/project card dot; (c) 消息 list: weather card (temp, rain %, condition icon, Apple Weather mark + link) then items (summary, source, found time, tap opens URL); (d) paused icon state; (e) empty state. Minimal text, icons over words.
- [ ] **Step 3:** Publish to the same canvas URL, send link, **wait for approval**. Apply requested changes.
- [ ] **Step 4:** Sync approved artboards to `design/takt-handoff/prototype/`; commit `design: task watch screens`.

### Task 8: iOS backend + WatchModel

**Files:**
- Modify: `apps/ios/TaktKit/Sources/TaktAPI/Backend.swift` (protocol + live client), `apps/ios/TaktKit/Sources/TaktUI/InMemoryBackend.swift`, test stubs in `apps/ios/TaktKit/Tests/TaktNotesTests/NoteSyncTests.swift`
- Create: `apps/ios/TaktKit/Sources/TaktUI/WatchModel.swift`
- Test: `apps/ios/TaktKit/Tests/TaktUITests/WatchModelTests.swift`, `apps/ios/TaktKit/Tests/TaktUITests/InMemoryBackendTests.swift`

**Interfaces — Produces:**
```swift
func watch(_ taskId: String) async throws -> WatchView
func putWatch(_ taskId: String, lead: WatchLead, keywords: [String]) async throws -> WatchView
func deleteWatch(_ taskId: String) async throws -> WatchView
func seenWatch(_ taskId: String) async throws -> WatchView
@MainActor @Observable final class WatchModel {
  init(backend: any TaktBackend, taskId: String)
  var view: WatchView?; var draftLead: WatchLead; var draftKeywords: [String]
  var canEnable: Bool   // task has startsAt
  func load() async; func save() async; func disable() async; func markSeen() async
  func addKeyword(_ s: String); func removeKeyword(_ s: String)   // trim, dedupe, max 10, ≤40 chars
}
```
- InMemoryBackend mirrors server rules: `no_starts_at` 409, preset keywords, dedupe; exposes `addWatchItem(taskId:…)` for tests.

- [ ] **Step 1: Failing tests:** load without watch → `draftKeywords == presetKeywords`; save without startsAt → error surfaced, `view` unchanged; `addKeyword(" 大阪 ")` twice → one; 11th keyword ignored; `markSeen` clears `newCount`; save failure rolls back draft.
- [ ] **Step 2:** `swift test --filter WatchModelTests` (in `apps/ios/TaktKit`) → FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `swift test` → PASS.
- [ ] **Step 5:** Commit `feat(ios): watch backend calls and WatchModel`.

### Task 9: iOS UI from the approved canvas

**Files:** per approved canvas — expected: create `TaktUI/TaskEditSheet.swift`, `TaktUI/WatchScreen.swift`; modify `TaskRow.swift`, `ProjectListScreen.swift`, `PlanScreen.swift`; UI test `apps/ios/TaktAppUITests/WatchUITests.swift`.

- [ ] **Step 1:** Write failing XCUITest (demo backend): open a task → set 开始时间 → enable 监测 `1天` → chip `天气` present; add `ABC`; back → row shows no badge; seed an item via demo hook → badge `1`, parent dot visible; open 消息 → item shown, badge gone.
- [ ] **Step 2:** Run on iPhone 17 simulator → FAIL.
- [ ] **Step 3:** Build the screens to match the canvas; transitions interpolated; VoiceOver labels on badge/dot/chips; reduced motion respected.
- [ ] **Step 4:** UI tests + `swift test` + `xcodebuild build-for-testing` PASS.
- [ ] **Step 5:** Update `docs/decisions.md` iOS notes; commit `feat(ios): task watch screens`.
