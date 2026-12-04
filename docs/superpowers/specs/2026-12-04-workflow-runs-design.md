# 工作流执行（进行中 / 已完成）— 设计

日期：2026-12-04 · 状态：待确认

## 为什么做

Project 是一套**会在不同时间重复跑的流程**。现在的「进行中」模式只能跑一次：完成状态直接写在任务上（`tasks.completed_at`），「重来」会清空整个 project。所以没法同时开好几次执行，也没法保留以前跑过的记录，更不能「这一次换个顺序」。

这一轮把「执行」做成独立的东西：project 是模板，每次「开始」都从它复制出一份执行。执行里的一切改动只属于这一次，用户可以随时知道这次做到了哪一步。

## 目标

1. 在 project 上「开始」一次执行。开始时选这次的**开始日期和时间**。
2. 同一个 project 可以**同时有多个进行中的执行**，也会**积累多个已完成的执行**。
3. 执行是开始那一刻 project 的**快照**。之后改 project 不影响已有的执行，只影响以后新开的。
4. 在进行中的执行里给用户**最大自由**，所有改动只动这次的副本：
   - **调顺序**：任意移动，可以跨阶段，也可以整个阶段一起挪。
   - **跳过**：步骤标成跳过，保留在列表里，可以恢复。
   - **临时加步骤**：任意位置都能加。
   - **改内容**：名字、地点、耗时、花费、固定时刻、出发前要办，都能改。
5. 「做到哪一步」按执行计算：当前步骤是这次执行里第一个既没完成、也没跳过的叶子步骤。
6. 每一步的预计时刻按这次执行的开始时间推算。
7. 新闻监测跟着执行走：在执行步骤的实际时刻之前收集消息。

## 不做

- 执行和 project 之间任何形式的同步。不做实时模式，不做「把执行里的改动写回 project」。
- 把执行另存为新的 project 或模板。
- 多人协作执行，比如分给不同的人。
- 网页端界面。规则放在 `packages/core`，网页以后直接用。
- 执行的统计和对比，比如「这次比上次快多少」。

## 绝不能出现的情况

- 在执行里做的任何改动影响到 project 或其他执行。
- 改 project 让进行中或已完成的执行内容变了。
- 已完成的执行被悄悄改写。已完成的执行只读；要改，先「重新打开」它（见下文）。
- 界面上多出说明文字或状态词（遵守 `design/guidelines.md`，只显示关键值）。
- 任何列表变化或数值变化在一帧之内跳变（遵守动效规则）。

## 约束

- **先画画布再写代码**：所有界面改动先在 Design 画布的 `Phone` / `PhoneDark` 画板上做出来，用户确认后再实现 iOS。
- 共享规则写在 `packages/core`（TS），对应的 Swift 写在 `TaktCore`。两边都用 `packages/fixtures` 的同一套标准用例测试。
- 接口先在 `packages/contract` 定义，再生成 `openapi.json` 和 Swift 客户端。
- 所有查询都按 `owner` 限定，和现有做法一致。

## 考虑过的做法

一开始比较了三种结构，前提是还要支持「实时跟随 project」：

1. 执行自己的步骤表，可空的内容字段读的时候回退到 project。
2. 一律复制，实时执行靠修改 project 时推送同步。
3. 只记操作日志，读的时候在 project 上重放。

用户后来决定**只要快照**，同步问题就不存在了，剩下一种合理做法：**开始时把整棵树复制成执行自己的树**，之后执行和 project 完全独立。方案 3 是过度设计，跨阶段移动和编辑交织以后很难推断。

## 已经定下的做法

### 数据

新增三张表，结构对应 `tasks` 和 `prerequisites`：

**`runs`**

| 字段 | 说明 |
|---|---|
| `id` | uuid |
| `projectId` | 来源 project。project 删除时级联删除它的执行 |
| `name` | 默认是 project 名，加上开始日期（如「京都 12/10」），可以改 |
| `startsAt` | 这次执行的开始时刻（带时区） |
| `timeZone` | 开始时从 project 复制 |
| `currency` | 开始时从 project 复制 |
| `finishedAt` | 空表示进行中 |
| `createdAt` | 创建时间 |

**`run_steps`**：邻接表结构，和 `tasks` 一样。每个执行有一个根节点，`parentId` 为空。

- `id`、`runId`、`parentId`、`position`
- `sourceTaskId`：来自哪个 project 任务，只作记录，不建外键。project 任务删除后不影响执行。临时加的步骤为空。
- 内容字段从 `tasks` 原样复制：`name`、`short`、`place`、`address`、`lat`、`lng`、`durationMinutes`、`costAmount`、`costCurrency`
- 固定时刻：`startDay` 和 `startTime`，含义见下节「时刻」
- `completedAt`、`skippedAt`
- `childrenVersion`：并发控制，做法同 `tasks`

**`run_prerequisites`**：结构同 `prerequisites`，外键指向 `run_steps`。复制时 `doneAt` 清空。

### 开始一次执行

1. 在一个事务里读 project 的整棵树，逐个复制成 `run_steps` 和 `run_prerequisites`，顺序保持不变。
2. 根步骤的开始时刻等于用户选的 `runs.startsAt`。
3. 复制 watch 设置，见下文「新闻监测」。
4. 空 project（没有任何叶子任务）不能开始。

### 时刻：project 不再记绝对日期

现在的 `tasks.starts_at` 是绝对时间，不适合重复跑的模板。改成**相对于执行开始的「第几天 + 钟点」**：

- `tasks.starts_at` 换成 `start_day`（整数，0 表示第一天）和 `start_time`（`HH:MM`，按 project 时区）。两个字段要么都有，要么都空。
- 根任务只记 `start_time`，作为新执行的默认开始钟点。开始执行时由用户选日期，钟点默认取这个值。
- 执行里的固定时刻换算成绝对时间：开始日期 + `start_day` 天，再取 `start_time`（按执行的时区）。
- project 的计划视图照常推算时刻，显示为「第几天 + 钟点」。只有一天的 project 只显示钟点。
- `packages/core` 的 `schedule()` 继续接收绝对时间。project 视图用一个虚拟的第 0 天来算，执行视图用真实开始时间来算。
- **迁移**（我的决定）：对每个 project，把树里最早的 `starts_at` 按 project 时区换算出日期，作为第 0 天。这样 `start_day` 不会是负数。每个 `starts_at` 都按 project 时区换算成「相对天数 + 钟点」。根任务原来有 `starts_at` 的，钟点作为默认开始钟点。`start_day` 有约束：必须 ≥ 0。

### 执行里的操作

都只作用于 `run_steps` 和 `run_prerequisites`：

| 操作 | 规则 |
|---|---|
| 完成 / 取消完成 | 只对叶子步骤。阶段的完成状态由子步骤推算：全部完成或跳过即为完成 |
| 跳过 / 恢复 | 对任意步骤。跳过一个阶段等于跳过它下面的全部步骤 |
| 调顺序 | 同级重排，以及把步骤或阶段移到另一个阶段下（含移到顶层） |
| 加步骤 | 在任意阶段下的任意位置加，可以加叶子，也可以加阶段 |
| 删步骤 | 只能删临时加的步骤。从模板复制来的步骤只能跳过，保证执行记录完整 |
| 改内容 | 和 project 任务的编辑字段一样 |
| 出发前要办 | 勾选、增、删、改 |
| 改开始时间 | 改 `runs.startsAt`，所有推算时刻随之更新 |

- **我的决定**：所有叶子步骤都完成或跳过时，执行**自动**变为已完成（写入 `finishedAt`）。用户也可以手动「结束」，没做完的步骤原样保留。
- **我的决定**：在已完成的执行上取消完成或恢复跳过，执行**自动重新打开**（`finishedAt` 清空）。这样刚做完最后一步时，「上一项」照样能用。其他编辑（调顺序、加步骤、改内容）在已完成的执行上不允许，返回 409。界面上已完成的执行只显示结束卡片和「上一项」。也可以用 `PATCH` 显式重新打开。
- 删除一次执行（进行中或已完成都可以）需要确认。

### 当前步骤

`packages/core/src/run.ts` 的 `runView` 改为接收执行树。当前步骤是按顺序第一个既没完成、也没跳过的叶子步骤。`next`、`later`、`previous` 都跳过已跳过的步骤。其他逻辑不变：阶段切换、路程距离、进入阶段时汇总出发前要办。

### 新闻监测

- project 任务上的 watch 只是**模板设置**（提前量和关键词），本身不再收集。
- 开始执行时，有 watch 设置的任务把设置复制到对应的执行步骤上，成为真正的 watch。
- **我的决定**：watch 的时刻只看步骤的**固定时刻**（`startDay` + `startTime` 换算成这次执行里的绝对时间），不看按顺序推算出来的时刻。这和原 watch 设计一致：没有固定时刻就不能开 watch。服务端不需要路程模型。改执行开始时间、改步骤固定时刻时，重新计算这个步骤的 `nextCheckAt`。
- 其余规则不变：提前量、到时刻停止、步骤完成后停止。跳过的步骤也停止，恢复后继续。
- **我的决定**：进行中执行的步骤可以自由开、改、关 watch，临时加的步骤也可以。project 任务上改 watch 模板，只影响以后新开的执行。
- **我的决定**：开始执行时，如果复制过来的 watch 会超过同时监测上限，执行照常开始。超出的那部分 watch 按步骤顺序关闭，设置保留，用户可以之后手动打开。开始接口的返回里带上被关闭的数量。
- 未读条目的提示放在执行步骤列表上。project 行汇总它所有进行中执行的未读数。
- 数据：`task_watches` 只保留模板字段（`lead`、`keywords`），调度字段（`nextCheckAt` 等）移走。新建 `run_step_watches`（结构同原 `task_watches`，主键改为 `runStepId`）和 `run_watch_items`（结构同原 `watch_items`）。tick 引擎改为扫描 `run_step_watches`。
- 每月用量上限（`watch_usage`）按 owner 统计，不变。同时监测的数量上限改为按进行中执行的步骤计算。
- **我的决定**：迁移时丢弃现有 watch 已经收集到的条目（`watch_items`），只保留设置。

### 准备清单

- **我的决定**：project 计划视图里的准备清单变成纯模板：只列出事项，不能勾选，不显示剩余数。勾选和剩余数只在执行里出现，由 `run_prerequisites.doneAt` 决定。`core/prep.ts` 的剩余数计算改为作用于执行。

### 退役的东西

- `tasks.completed_at`、`prerequisites.done_at` 和接口 `getRun`、`completeTask`、`reopenTask`、`resetRun` 都删除。
- 新接口挂在 `/runs/...` 和 `/run-steps/...` 下。
- **我的决定**：现有 project 里已经勾掉的进度丢弃，不迁移成执行。

### 接口（草案，最终以 contract 为准）

- `GET /projects/{projectId}/runs`：执行列表，进行中的在前，各自带进度（已完成数 / 总数）。
- `POST /projects/{projectId}/runs`：开始执行，参数为 `startsAt` 和可选的 `name`。
- `GET /runs/{runId}`：执行概要，加上当前步骤视图（取代原来的 `getRun`）。
- `PATCH /runs/{runId}`：改名、改开始时间、结束、重新打开。
- `DELETE /runs/{runId}`：删除执行。
- `GET /run-steps/{stepId}/children`，`POST` 同一路径：执行的分级浏览和编辑，对应 `getLevel`、`createTask`。
- `PATCH`、`DELETE /run-steps/{stepId}`，`PUT .../children/order`，`POST .../move`：对应 project 任务的同名操作。
- `POST`、`DELETE /run-steps/{stepId}/complete`，`POST`、`DELETE /run-steps/{stepId}/skip`：完成和跳过。
- `PATCH /run-prerequisites/{id}`：出发前要办的勾选和编辑。
- watch：`/tasks/{taskId}/watch` 只读写模板（`lead`、`keywords`）。`/run-steps/{stepId}/watch`（含条目、已读）承担原来 watch 接口的全部功能。

### iOS 界面（方向，细节在画布上定）

- 首页仍然只有 project 列表。project 行上显示进行中执行的数量，只用一个数字或圆点，不加文字。
- 进入 project 后，计划视图顶部（或 FAB 菜单里）有「开始」。点了弹出一个底部面板，只选日期和时间。
- 进行中的执行要有入口，比如 project 内的分段切换或执行列表。具体形式在画布上定：遵守「首页只放 project、次要功能进 FAB、长按拖动引导」的方向，不加顶层标签页。
- 执行画面沿用原型里「进行中」的卡片：当前、下一项、之后。另有一个编辑态，用和计划视图相同的分级列表和拖动交互来调顺序、跳过、加步骤。
- 已完成的执行收在列表下方，打开后只读。

## 留给实现者决定

- 列表和执行画面的具体布局与动效，在画布上和用户确认。
- 执行步骤的编辑接口是复用 `tasks` 路由的实现（按表参数化），还是单独写一套。
- 执行树的加载是否复用 `services/tree.ts`（建议抽成按表参数化）。
- `TaktCore` 里 Swift 版 `runView` 的改法要和 TS 保持对称。
