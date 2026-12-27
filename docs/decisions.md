# 技术决定

开工前定下的事（对应 `design/takt-handoff/HANDOFF.md`「开工前需要先定的事」），2026-11-13 确认。

| #   | 事项       | 决定                                                                                                                                                         |
| --- | ---------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 1   | 后端       | Node.js（≥22）+ Fastify 5。请求/响应用 Zod 4 定义在 `packages/contract`，`openapi.json` 由它生成                                                             |
| 2   | iOS        | SwiftUI 为主，目标 iOS 17+；拖动排序先做技术验证，不够流畅就那一块改用 UIKit `UICollectionView`                                                              |
| 3   | 账号       | 先做单用户。`projects.owner_id` 已经预留，每个查询都按 owner 过滤；目前固定为 `local`                                                                        |
| 4   | 数据库     | PostgreSQL + Drizzle ORM。没有 `DATABASE_URL` 时用内嵌的 PGlite（开发和测试都用它）                                                                          |
| 5   | 地图       | iOS 用 MapKit 画地图；网页用 Google Maps JS 还是 Mapbox，到做网页时再定。~~「最短」默认按耗时~~ → 按**直线距离**（2026-11-14 改，见「地图（第四阶段）」）    |
| 6   | 路线计算   | ~~后端统一计算~~ → **iOS 端用 MapKit 计算**（2026-11-14 改）。后端 `plan` 接口仍按直线距离，作为参考实现；网页端以后需要另选一家地图服务，两端数字可能对不上 |
| 7   | AI 辅助    | 第一阶段不做。以后做成按钮形式（从模板生成 / 补全前置条件），不做对话框                                                                                      |
| 8   | 进行中进度 | 存在后端，按任务记 `completed_at`，不按下标记。当前项 = 按规划顺序第一个未完成的叶子任务                                                                     |
| 9   | 勾选范围   | 只在端上，不落库。调用 `GET /tasks/{id}/plan?scope=` 时作为参数传给后端                                                                                      |
| 10  | 紧急程度   | API 从一开始就支持；新建时界面默认「行前订」（`before`）                                                                                                     |
| 11  | 示例数据   | 日本旅行，见 `packages/fixtures/data/japan-trip.json`，用 `pnpm seed` 导入                                                                                   |

## 实现时补充的决定

- **Project 根任务**：每个 project 有一个隐藏的根任务（`parent_id` 为空），它的子任务就是第一级。这样任意一级都用同一组接口：`/tasks/{id}/children`。
- **同级顺序**：用整数 `position` 排序。保存顺序时在事务里把整列序号重写一遍，并用父任务的 `children_version` 做乐观锁：版本不对返回 409，ID 集合不对返回 400。
- **前置条件有独立 UUID**（原型用的是 `任务id:下标`，删改后会错位）。
- **最短路线**：第一项固定为起点；12 个点以内用 Held–Karp 精确求解，超过用最近邻 + 2-opt 近似（原型的穷举复杂度是 n!）。代价函数可以是非对称的，以后可以直接换成真实耗时矩阵。
- **重排**：只移动勾选范围内、并且有坐标的任务，它们重排后填回原来的位置。新顺序由 `plan` 接口返回在 `optimizedOrder` 里，端上展示后再用 `PUT …/order` 保存，保持「保存前不落库」。
- **进行中跨段**：「接下来」会列出新进入的每一层阶段自身的前置条件（从外到内），再加上下一项自己的。原型只有两层，这里推广到任意深度。
- **距离显示**：小于 100 km 保留一位小数，否则显示整数。原型会把 99.96 显示成 "100.0"，这里改成 "100"。舍入规则按 JS `toFixed`（按二进制精确值，恰好一半时进位），Swift 端要实现成一样，用 `packages/fixtures/data/cases.json` 的 `format` 用例对照。
- **`objective` / `travel`**：接口已经接收这两个参数，但在接入真实路线之前不影响结果。

## iOS（第二阶段）

- **工程结构**：逻辑和界面都放在 Swift Package `TaktKit` 里，状态逻辑可以直接在 Mac 上用 `swift test` 测试；Xcode 工程只是一个薄外壳，用文件夹同步组和本地包引用，工程文件很少需要改动。
- **API 客户端**：用 swift-openapi-generator 在构建时生成。它会跳过 `anyOf` 里的 `{type: "null"}`，所以 `packages/contract` 在导出时做一次转换：可为空的基本类型改写成 `type: [X, "null"]`；可为空的引用类型改成非必填（Swift 里对应可选值，服务端仍然总会返回这个键）。
- **日期**：服务端输出 `toISOString()`（带毫秒），客户端用 `.iso8601WithFractionalSeconds` 解析。
- **拖动排序**：用纯 SwiftUI（`DragGesture` 加上每行测得的高度）。邻近的行用动画让位，松手后由 SwiftUI 的布局动画完成 FLIP；VoiceOver 和方向键都可以调整顺序；开启「减少动态效果」后动画全部关闭。模拟器里的 XCUITest 已经覆盖了拖动、取消和保存。**手感还需要在真机上确认**，再决定要不要换成 UIKit。
- **关闭的底部栏和表单直接从视图层级中移除**，而不是挪到屏幕外，否则 VoiceOver 和 UI 测试都还能找到里面的按钮。
- **暂未做**：内置 Inter / Noto Sans SC 字体（目前用系统字体，放到第 8 步视觉阶段）；App 图标；拖到列表边缘时自动滚动；Bundle ID 暂用 `dev.takt.app`。

## 地图（第三阶段）

- **路线数据**：iOS 用 `MKDirections.calculateETA` 取每对点之间的真实里程和耗时（步行 / 公交 / 自驾）。假设来回相同，只按无序点对请求；10 个点以内请求全部点对，供 `重排` 使用，超过 10 个点只请求相邻两项。MapKit 大约每分钟允许 50 次请求，被限流时退避重试。
- **缓存**：真实结果存在 `Caches/route-costs.json`。取不到路线时（比如大阪 → 北海道没有公交）用直线距离加平均速度估算（步行 4.5、公交 30、自驾 40 km/h），估算值不写入磁盘，下次启动重新请求。
- **算法**：`TaktCore.Route` 移植了 TS 的最短路线和 `planRoute`，代价函数可以换，用原型的标准答案测试。「多绕」的阈值：距离 50 m，耗时 1 分钟。
- **`重排`**：和原型一样直接保存，不经过 `取消 / 保存`，采用乐观更新，失败时回滚。未保存的拖动期间隐藏。
- **地图模式**：卡片原地压缩成「勾选框 · 序号 · 名称 · 与上一项的距离或耗时 · 把手」，未定位的任务变淡。连线是按顺序的点状虚线，不是实际道路。进入或离开某一级时地图会关闭。默认按「耗时 · 公交」。
- **未做**：任务卡片与地图之间的共享元素过渡（第 5 步）；新建任务时的地点搜索，所以新建的任务都是「未定位」。

## 地图（第四阶段，2026-11-14）

- **不在 App 内选出行方式**：去掉「优化目标」和「出行方式」，距离、`重排` 一律按直线距离（和后端 `plan` 接口、原型一致）。`RouteMatrix` / `MKDirections.calculateETA` 整体删除，也就没有了 MapKit 每分钟约 50 次的限流问题。实际怎么走交给 Google 地图。
- **跳转 Google 地图**：用官方 Maps URL（不需要 API key、不计费）。实机测试的结论：
  - 公交模式**不支持途经点**（「could not calculate public transport directions」），所以地图下的「Google 地图」按钮按当前顺序打开整条路线，固定**自驾**；单段公交可用，留给以后「进行中」的「导航」按钮（iOS 还没有进行中模式）。
  - 只传坐标时 Google 会对到附近别的商家（环球影城变成 “Central Park”），所以传 **地点名 + 地址**；没有地址的旧数据退回坐标。
- **地址字段**：`tasks.address`（迁移 `0001_address`），`TaskSummary` / `CreateTask` / `RunTask` 都带上。示例数据补了日文地址。
- **地点联想**：新建时「地点」用 `MKLocalSearchCompleter`（免费、无 key、大陆可用），偏向当前这一级已有地点的范围。选中候选才算定位（存名称、地址、坐标）；手打的文字仍是「未定位」。手机为中文时 Apple 返回中文名，靠地址让 Google 对上——**需要真机确认**。
- **地图连线**：每段一条直线虚线 + 方向箭头，颜色沿路线由深到浅；点一个地点只突出它进出的两段，其余变灰，点地图空白处恢复。地图下面只显示总距离（界面尽量少文字）。
- **列表**：工具栏只剩通栏的「地图」；「新建」改为右下角悬浮 +；去掉「全选」（勾选本身保留）。**左滑删除**：卡片左滑，右侧滑出红色删除按钮盖住把手，一次只开一个；VoiceOver 用行上的「删除」动作。接口 `DELETE /tasks/{id}` 连同子任务一起删，返回父级，并给父级 `children_version` 加一。

## Project 列表（第五阶段，2026-11-21）

- **打开 App 先进 Project 列表**，每项只显示名字，新的在上面（服务端按 `created_at` 倒序）。点一下推入规划页；规划页最顶层左上角的返回按钮回到列表。
- **新建**：右下角圆形按钮（列表为空时换成居中的「新建」按钮），只有名称一个字段；创建后自动进入。
- **重命名 / 删除**：长按卡片弹出系统菜单。删除用系统确认框，标题「删除「名称」？」，连同整棵任务树一起删除（`ON DELETE CASCADE`），无法恢复。重命名会同步改隐藏根任务的名字。两者都是乐观更新，失败回滚并提示。
- **接口**：新增 `PATCH /projects/{id}`（重命名）、`DELETE /projects/{id}`（返回 `{id}`）。
- **推入动画**：规划页从右侧滑入，列表左移 28% 并变暗，曲线 `cubic-bezier(0.32, 0.72, 0, 1)`、420ms；推入结束后列表移出视图层级，返回前先放回去。没有用 `NavigationStack`，因为规划页有自己的标题栏，系统导航栏的样式和动画对不上画布。
- **未做**：边缘右滑返回手势；记住上次打开的 Project；网页端的 Project 列表；「减少动态效果」下其余界面仍是瞬间切换（准则要求改成淡入淡出，留待逐处审查）。

## 录音笔记（第六阶段，2026-11-24）

- **`notes` 表**：id 由客户端生成（UUID），`POST /notes` 幂等——同一个 id 重试返回 200 和同一条笔记，不会重复；别的 owner 用了同一个 id 返回 409。每个查询都按 `owner_id` 过滤。
- **录音存在 GCS**：对象路径 `notes/{ownerId}/{noteId}/{segmentIndex}.m4a`。上传用 resumable 会话 URL，读取用 1 小时有效的签名 URL（v4）。**音频不经过 API**，手机和 GCS 直连，API 只发 URL。
- **Bucket**：区域 `australia-southeast1`，统一访问控制并禁止公开访问。由 `scripts/notes-bucket.sh` 创建（需要 `GCP_PROJECT`，可重复运行），同时给 Cloud Run 默认服务账号 `roles/storage.objectAdmin`（bucket 上）和 `roles/iam.serviceAccountTokenCreator`（对自己，用于签名）。
- **`NOTES_BUCKET` 环境变量**：设置后用 GCS，没设置时用内存存储（开发和测试不需要 GCP 凭据）。`scripts/deploy-api.sh` **在这个分支上不存在**（部署脚本在别的工作区，还没合并）；等它合入后，部署时要加 `--set-env-vars NOTES_BUCKET=<脚本最后打印的值>`。
- **任务链提取（LLM）**：默认用 Vertex AI 上的 Gemini（`@google/genai` 的 Vertex 模式，`temperature` 0，JSON schema 结构化输出），模型和区域可配置，默认 `gemini-3.5-flash` / `global`。**还没有和 Claude 对比过**——对比会产生费用，等用户批准后再做；换模型或 SDK 只需改 `apps/api/src/llm/vertex-extractor.ts`。只把逐字稿文本发给模型。手动试跑：`apps/api/scripts/try-extract.ts <transcript.json>`（不在 CI 里跑）。
- **提取的限制**：未改动的逐字稿再次提取直接返回已有草稿，不调用、不计数；每条笔记最多提取 `NOTE_EXTRACT_LIMIT` 次（默认 10，超出 429 `extract_limit`）；每个 owner 每个 UTC 月最多 `LLM_MONTHLY_CALLS` 次模型调用（默认 300，超出 429 `budget_exceeded`）。长逐字稿按行切成约 3 万字的块，每块调用一次、各计一次；预算只在开始前检查，一次提取中途超出预算也会完成，不会做到一半失败。模型调用失败返回 502 `llm_failed`，只计已经发出的调用。
- **提取相关环境变量**：`LLM_PROVIDER`（`fake` 默认，返回空草稿，启动时打日志；`vertex`）、`VERTEX_PROJECT`、`VERTEX_LOCATION`、`LLM_MODEL`、`NOTE_EXTRACT_LIMIT`、`LLM_MONTHLY_CALLS`。
- **手机端转写与说话人**：录音按 300 秒一段存成 AAC（16 kHz 单声道 32 kbps），先存本地 `Application Support/Notes/{id}/`（`note.json` + `{index}.m4a`）。录音中的那一段先写成 16 位 PCM 的 `{index}.caf`（每段约 9.6 MB），这一段结束时再转成 `.m4a` 并删掉 `.caf`：`.m4a` 没关好就整个读不出来，`.caf` 被杀掉后仍能读到最后写入的缓冲，所以 App 被杀只丢最后几秒。下次启动（或网络恢复）时，没列进笔记的 `.caf` / `.m4a` 会被补成一段（真机上 `AVAudioRecorder` 写 `.caf` 被杀后的样子还需要确认；测试用的是写到一半时复制出来的文件）。每段用系统的 `SpeechTranscriber`（iOS 26，离线）转写，语言模型没下载好时段落先留着，装好后再转。停止录音、所有段都转完后，把全部段拼成一个 16 kHz 文件用 FluidAudio 的离线说话人分离跑**一次**（这样各段的说话人编号一致），编号按出现顺序改成 1、2、3…；分离失败就保留没有说话人的逐字稿。FluidAudio 固定 `0.18.4`，用 SwiftPM trait `["Diarizer"]`（包的 tools-version 因此升到 6.2），不带 TTS 和文本规范化的依赖，iOS 真机和模拟器都能链接。
- **模型与价格（未验证）**：上面的 `gemini-3.5-flash` / `global` 只是 `apps/api/src/config.ts` 里的实现默认值（设计文档和计划都没有指定模型，选择留给实现者），**没有**实测：Gemini 和 Claude 在 Vertex 上的中文提取质量、延迟、价格、悉尼区域可用性都没比较过，也没有任何延迟、费用或准确率数据，等用户批准付费对比后再定（对比后更新这一条）。`NOTE_EXTRACT_LIMIT` 和 `LLM_MONTHLY_CALLS` 的默认值（10、300）来自 `apps/api/src/config.ts`，只是占位，不是按费用算出来的。
- **GCS 未验证**：`scripts/notes-bucket.sh` 还没有运行过，bucket、授权、签名 URL、resumable 上传都只在内存替身下测过，没连过真实 GCS。
- **第二版界面**：首页只有 Project 列表，右下角悬浮按钮展开菜单（查找、笔记、录音、新建 Project）。第一次录音弹说明面板，「自动生成任务」开关（默认开）和 `introSeen` 只存手机本地（`notes.autoExtract`、`notes.introSeen`）；开着时文字稿传到服务端后自动提取一次，失败不重试。导入靠长按拖动：整条链或单步拖进底部「加入到项目」，在行上沿/下沿插入（`POST /notes/{id}/import` 的 `beforeTaskId`），行中间成为子任务（先确认），其他位置取消。任务从属关系用 `POST /tasks/{id}/move` 调整（规划页拖到行中间 = 放入并确认；非第一级顶部「移到上一级」不需要确认；立即保存，不进排序草稿）。导入时 `ImportedStep` 带必填 `stepId`（uuid），用来识别 `already_imported`。移动和导入都在一个事务里把涉及各级的 `position` 重写成 `0..n-1` 并给 `children_version` 加一。
- **查找范围**：Project 名、任务名、笔记标题、**笔记文字稿里的句子**（每条笔记最多 2 句），每组最多 20 条（`GET /search?q=`，不区分大小写的子串匹配）。文字稿也在范围内，因为用户确认的第二版画布就是这样显示的。
- **实现时的几个决定**：
  - 笔记标题用**手机本地时间**生成并随 `createNote` 发给服务端（服务端默认标题不会用到）。
  - 笔记列表的角标显示**链数**（`chainCount`）：`NoteSummary` 没有「剩余步数」，与画布上的数字不同，等接口补上。
  - 「移到上一级」**不确认**（可以再拖回去）；放入某个任务（变成子任务）**总是确认**。
  - `ImportPicker`（读屏用户的「加入到项目」逐级选择）是无障碍的后备路径，用原生列表样式，**没有画布画板**；用户可能想补一次画布设计。
  - 图标用 SF Symbols，代替画布里的 SVG，略有视觉差异。
  - 说话人分离失败时保留没有说话人的逐字稿，但带 `diarized` 标记，之后每次处理还会重试；本地录音只在上传确认**并且**分离完成后才删除。
  - 逐字稿的片段直接拼接，不加空格（中文）。
  - 语言标识用 `Locale.identifier` 形式（`zh_CN`），默认取 `Locale.current`（在支持列表里时），否则 `zh_CN`。
  - 离线时的笔记详情由本地笔记合成（没有任务链，`isLocalOnly` 禁用提取和导入）。
- **体积与依赖**：说话人模型约 21 MB，FluidAudio 全量编入约 22 MB（来自设计文档的技术验证，2026-11-23）；用 `Diarizer` trait 去掉 94 MB 的文本处理依赖之后，最终 App 增加的体积**未测量（unknown）**。
- **测试环境**：iOS UI 测试在 iPhone 17 / iOS 27.2 模拟器上跑，因为本机没有安装 iOS 26 运行时；iOS 26.0 特有的行为没有验证。App target 仍按 iOS 17 部署目标编译通过，说明 iOS 26 专属 API 都有 `@available` 保护。模拟器没有 `SpeechTranscriber`，UI 测试用假识别器。
- **已知的小问题（留待最终评审，部分影响真机）**：
  - `NotePlayer.close()` 关闭播放器时会停用音频会话，没有重新检查是否正在录音。
  - 一个永久失败的段会挡住之后的段和说话人分离，没有跳过策略。
  - 上传地址在多次同步之间不缓存，续传只在一次同步的 3 次重试内有效；没有退避。
  - 删除笔记时若 GCS 删除失败，音频对象会成为孤儿。
  - `VERTEX_LOCATION` 默认值等对比结果；数值型的限制和 `LLM_PROVIDER` 没有校验。
  - 其余见 `.superpowers/sdd/2026-11-24-notetaker/` 下各任务评审记录。

### 未验证 / 需要在真机上确认

- [ ] 1–2 小时后台录音：锁屏、来电中断后自动继续、耗电和发热。
- [ ] 真实中文对话的识别准确度（尤其日本地名）和说话人分离效果。
- [ ] 你的手机上 `SpeechTranscriber` 是否可用、语言模型下载流程。
- [ ] 蜂窝网络下向 GCS 上传（含断网续传）；需要先运行 `scripts/notes-bucket.sh` 并部署 `NOTES_BUCKET`。
- [ ] 从某一步跳到文字稿并播放，seek 到的位置是否准确。
- [ ] 录完之后立刻播放（录音和播放的音频会话切换）。
- [ ] 播放器开着时开始录音，再关闭播放器，录音不能被中断（`NotePlayer.close()` 的已知问题）。
- [ ] 长按拖动的手感（长按时长、移动阈值、底部「加入到项目」、悬停 0.5 秒开级）。
- [ ] VoiceOver 的「加入到项目」自定义操作和 `ImportPicker`（XCUITest 无法执行自定义操作）。
- [ ] 真实 Vertex 调用：模型选择、区域、延迟、费用、中文任务提取质量（需要用户先批准付费对比）。
- [ ] iOS 26.0 系统本身（本机只测了 iOS 27.2 模拟器）。

## 任务监测（第七阶段，2026-11-29）

- **数据表**：`task_watches`（每个任务一条：提前量 `lead`、关键词、`next_check_at`、`last_viewed_at`）、`watch_items`（收集到的新闻，按任务 + url 去重，随任务级联删除）、`watch_usage`（每人每月的搜索数和 LLM 调用数）、`search_cache`（按关键词和新鲜度缓存搜索结果，1 小时内复用，各任务共享）。
- **接口**：`GET/PUT/DELETE /tasks/{id}/watch`、`POST /tasks/{id}/watch/seen`。**`seen` 是显式的 POST**：设计稿建议读取时顺带标已读，但 GET 有副作用会让预取和重试把新闻吞掉。添加、删除、移动、导入任务都会重新计算 `next_check_at`。
- **提供方**：新闻搜索用 Brave（`SEARCH_PROVIDER=brave`），摘要用 Vertex 上的 Gemini Flash-Lite（开关是独立的 `WATCH_LLM_PROVIDER`，`fake`|`vertex`，和录音提取的 `LLM_PROVIDER` 分开，这样可以只开监测、不开提取；项目和区域沿用 `VERTEX_*`），天气和预警用 Apple WeatherKit。没配密钥时用假的提供方，启动日志会逐条说明。WeatherKit 的预警需要国家代码，由项目时区查一张小表（`countryOfTimeZone`）得到，表里没有的时区不查预警。
- **限额与费用依据**：同时开着的监测最多 20 个（只数未来开始、未完成的）；搜索每月 1000 次，Brave 价格是 US$5 / 1000 次（含新闻，另有每月 US$5 额度），约 US$5；LLM 每月 500 次（Flash-Lite，费用可忽略）；WeatherKit 在 Apple Developer 免费额度内，不设上限。失败的付费调用不计数；天气不走搜索。
- **定时检查**：Cloud Scheduler 每 15 分钟调用 `POST /internal/watch/tick`（不在公开契约和 openapi 里）。认证用**共享密钥**（请求头 `x-watch-token`，常量时间比较；没配 `WATCH_TICK_TOKEN` 时路由返回 404）。设计稿建议 OIDC，但 API 在 Firebase Hosting 后面，目前没有 OIDC 校验。同一时刻只跑一个 tick：用 Postgres 的 `pg_try_advisory_lock`，在专用连接上加锁和解锁（连接池安全）；拿不到锁就返回 `{ checked: 0, skipped: 0, busy: true }`。每个任务的失败互相隔离。
- **新增环境变量**：`WATCH_TICK_TOKEN`、`WATCH_LLM_PROVIDER`（`fake`|`vertex`）、`SEARCH_PROVIDER`（`fake`|`brave`）、`BRAVE_API_KEY`、`WATCH_LLM_MODEL`（默认 `gemini-3.5-flash-lite`）、`WATCH_MAX_ACTIVE`（20）、`WATCH_MONTHLY_SEARCHES`（1000）、`WATCH_MONTHLY_LLM_CALLS`（500）、`WEATHERKIT_TEAM_ID`、`WEATHERKIT_SERVICE_ID`、`WEATHERKIT_KEY_ID`、`WEATHERKIT_PRIVATE_KEY`（四个都设了才用真的）。
- **调度脚本**：`GCP_PROJECT=... WATCH_TICK_TOKEN=... API_URL=https://<服务>.a.run.app ./scripts/watch-scheduler.sh`，创建或更新任务 `takt-watch-tick`（`australia-southeast1`，`*/15 * * * *`，`--attempt-deadline 60s`），可重复运行。`API_URL` 必填，用 Cloud Run 的 run.app 地址：自定义域名走 Firebase Hosting，转发有 60 秒上限。
- **发布顺序**：API 和 TestFlight 一起发。已经装着的旧 iOS 版本在新键出现时会解码失败（之前的响应 schema 带 `additionalProperties: false`），所以这次之后 openapi 导出把**响应** schema 的 `additionalProperties: false` 去掉了（请求仍然严格，服务器用 zod 校验）；新加的响应字段 `TaskSummary.watch` / `watchBelow`、`Project.watchNews` 在契约里是可选的（服务器总会发），Swift 里是可选值，读的时候 `== true`。以后新加响应字段同样做成可选。
- **隐藏的消息**：摘要模型丢掉的搜索结果、以及摘要为空的结果，也存进 `watch_items`，`hidden = true`、`summary = ''`。这样下次检查时它们算「已知 url」，不会再发给 LLM；但消息列表、行上的数字、`watchBelow`、`watchNews` 都不算它们。
- **何时检查**：`PUT` 时如果提前量的窗口已经打开，并且是新监测、还没检查过、或改了提前量或关键词，`next_check_at` 设为现在（马上检查）；否则取已有值和新算值中较早的（不推迟已排好的检查）。改开始时间、完成状态变化时也一样取较早的。窗口还没打开时就是窗口打开的时刻，不会在窗口外检查。开始时间在过去的任务 `PUT` 返回 409 `no_starts_at`（和没设开始时间一样）。
- **active**：窗口已打开（现在 ≥ 开始时间 − 提前量）、还没开始、没完成、并且排了下一次检查。行上的暂停图标（`WatchBadge.paused`）只在监测 active 时出现。
- **超时**：Gemini 摘要 15 秒超时；录音笔记的任务提取 60 秒超时（评审要求 15 秒，但一段长转写的结构化输出可能超过 15 秒，所以放宽）。一次 tick 跑满 45 秒后不再开始新的任务（`deadlineMs`），留在 60 秒的调度时限内。Brave 的单条结果格式不对（没有 url、url 解析不了）只丢那一条，不让整次付费搜索失败。
- **模型和区域（2026-12-03 实测）**：项目 `pigdogie-takt` 的 Vertex 上，`us-central1` 的 2.5 系列和 3.x 型号全部返回 404；`global` 区域可用 `gemini-3.5-flash`、`gemini-3.5-flash-lite`、`gemini-3.1-flash-lite`、`gemini-3-flash-preview`。默认改为 `VERTEX_LOCATION=global`、`LLM_MODEL=gemini-3.5-flash`、`WATCH_LLM_MODEL=gemini-3.5-flash-lite`。真实调用各跑了一次：摘要 2.6 秒，丢掉了无关结果、没有判断词；提取 5.4 秒，结构正确。价格没有核对。
- **隐私**：检查时，任务名、地点和按项目时区的开始时间会和搜索结果的标题、摘要一起发给 Gemini（Vertex AI，区域由 `VERTEX_LOCATION` 决定，默认 `global`）。上架前要在隐私说明里写清楚。

### iOS

- **编辑任务**：点行里的任务名打开（`TaskEditSheet`）。只做名称、地点（沿用 新建任务 的地点联想，抽成 `PlaceField`）、开始时间（按项目时区）和监测；耗时、花费不在这里改。开始时间为空时是一个空输入框，点一下填「明天 10:00」，右侧 × 清除。
- **保存顺序**：先 `updateTask`（只发改过的字段，清除开始时间用 `ClearableField.startsAt`），再 `WatchModel.commit(switchOn:)`：开关打开且有开始时间时 `save()`，用户关掉开关且原来在监测时 `disable()`；**清除开始时间不删监测**（服务器把它变成不活跃，收集到的消息保留）。监测没加载成功时开关不可用、保存时不碰监测（否则会用默认值覆盖服务器上的关键词）。任务没保存成功就不碰监测；监测失败时弹层不关，提示用 `WatchModel.notice`，**草稿保留**（任何失败都不把提前量和关键词退回已保存的值）。保存进行中点遮罩不会关闭弹层；保存结束时只关闭同一个任务的弹层。
- **监测区**：没有开始时间时整块 40% 透明、开关不可用；开关打开后「提前」三段和关键词才展开（高度连续变化）。关键词的虚线 ＋ 变成行内输入框，回车加入；输入框里没回车的字在保存时也算。已在监测时标题右侧有 › 进入「消息」（画布上没有，行上没有新消息时只能从这里进）。
- **行上的标记**：有新消息显示数字（点开「消息」），暂停显示灰色暂停图标，下面有新消息显示小圆点；在监测但没有新消息时什么都不显示。Project 列表卡片有新消息时显示圆点（VoiceOver 读作卡片的值「有新消息」）。
- **消息页**：在规划页里推入（和其他页面一样从右侧滑入）。进入就 `markSeen()`；新消息的小圆点先留 1.4 秒再淡出。返回时行上的数字、上层的圆点（`PlanModel.watchChanged()` 重新取上层）和 Project 列表（关闭项目或从查找返回时重新取列表）跟着更新。
- **天气预警**：画布在天气卡片里有一行预警，但接口没有单独的预警字段（预警作为关键词「天气」的消息存进 `watch_items`），所以卡片里不显示预警行，预警出现在下面的消息里。
- **数字徽标颜色**：画布用 `--accent` 配白字，对比度不够 4.5:1，代码用 `Palette.fill` / `onFill`（和其他带字的填充一致）。
- **演示数据**：`-demo -demoWatchItem` 给 大阪 › 道顿堀 设开始时间、开监测、放一条未读消息和一份天气（`InMemoryBackend.seedDemoWatch()`），UI 测试用。

### 未验证

- [ ] 真实的 Brave 调用还没跑过。Vertex 摘要、WeatherKit 预报各真实调用过一次（2026-12-03，样例输入），没有在完整的 tick 里跑过。
- [ ] `scripts/watch-scheduler.sh` 没有运行过；`WATCH_TICK_TOKEN` 还没有部署到 Cloud Run。
- [ ] WeatherKit 的密钥和 Service ID 还没创建。
- [ ] Brave 价格来自公开博客，下单前再核对一次。
- [ ] iOS 监测界面只在 iPhone 17 模拟器（iOS 27.2）上用演示数据测过；真实天气图标映射（WeatherKit 的 conditionCode）没对过真数据。
- [ ] **上架前必须做**：天气的署名要用 Apple Weather 的标志加法律数据来源链接（`attributionUrl`），现在只是文字链接，App Store 审核会查。
- [ ] VoiceOver：消息页推入后，被盖住的规划页仍会被 UI 测试找到（`accessibilityHidden` 对它似乎不起作用），需要用 VoiceOver 实际确认。

## 工作流执行（第八阶段，2026-12-06）

- **模型**：项目是模板，「开始」把模板任务树复制成一次执行（`runs` 表）。执行**复用 `tasks` 表**：副本带 `run_id`，并用 `source_task_id` 记录来源，用 `skipped_at` 记录跳过。模板任务的 `run_id` 为空。唯一根索引拆成两个：每个项目一个模板根（`tasks_one_template_root`）、每次执行一个执行根（`tasks_one_run_root`）。删除执行或项目时任务级联删除。
- **模板上的变化**：模板不再有完成状态，也不再有开始时间的意义。模板接受 `startsAt: null`，是无操作（iOS 隐藏该字段，保持兼容）。前置条件的勾选只在执行里有意义，模板上不能勾。
- **接口新增**：`GET/POST /projects/{projectId}/runs`（列表、开始）、`GET/PATCH/DELETE /runs/{runId}`（详情、改名/改时间/结束/重开、删除）、`GET /runs/{runId}/tree`、`POST/DELETE /tasks/{taskId}/skip`（跳过、恢复）。
- **接口移除**：`GET /projects/{projectId}/run` 和 `POST /projects/{projectId}/run/reset`。`POST/DELETE /tasks/{taskId}/complete` 路径不变，但现在只作用于执行里的叶子任务，返回 `RunDetail`。
- **错误码**：409 `template_only_in_run`（完成、跳过、前置条件勾选、监测只能用在执行里，模板上调用即返回）；409 `run_finished`（改已结束的执行，包括往里导入笔记；要先重开）；409 `template_step`（从模板复制来的步骤只能跳过，不能删除；执行里新加的步骤可以删）；409 `empty_project`（模板没有步骤时不能开始）；400 `cross_tree`（任务只能在自己所在的树里移动，模板和各次执行互不相通）。
- **跳过**：阶段被跳过时其下所有任务一起跳过；执行视图（current / next / later）略过已跳过的步骤。
- **自动结束**：所有叶子都完成或跳过时执行自动结束。**删除一个新加的步骤也可能触发自动结束**（剩下的叶子都已完成）。对已结束的执行做上一项或恢复跳过会重开它。
- **监测只在执行的步骤上**：模板上不再有监测。结束的执行**不再收集**消息（结束或重开都会重新计算监测）；`Project.watchNews` 只统计进行中的执行。
- **搜索**：只返回模板任务，否则执行副本会让同一个任务重复出现。
- **迁移 `0005_runs`（不可逆）**：丢弃模板上的开始时间和完成状态、所有前置条件的勾选、模板上的监测及其消息。迁移在 API 启动时执行（`openDb`），所以部署顺序是：先建 Neon 分支快照 → 部署新 API（启动即迁移）→ 再发 iOS（旧版本调用已移除的 `/run` 会 404）。Cloud Run 滚动发布时旧版本还会短暂接流量，可能写入模板进度、或把执行的行混进项目树里读出来；只有一个用户，可以接受。
- **并发**：改执行进度或步骤的事务（完成、跳过及其撤销、新加/删除步骤、改执行开始时间）一开始先 `select … from runs where id = $1 for update` 锁住这次执行，再做 `run_finished` 等检查，这样同一手机上连点最后两步不会都漏掉“全部完成”。
- **暂缓（只有接口，没有界面）**：手动结束、改开始时间、给执行改名——接口和 `RunModel` 都支持，但确认过的画布没有画，所以 iOS 不露出入口。改执行开始时间时，若执行（按这次请求的结束/重开之后）是已结束状态，返回 409 `run_finished`。已有任务的「出发前要办」（前置条件）不能增、删、改：没有接口，只能改 `done`。

## 文件区（2026-12-27）

设计见 `docs/superpowers/specs/2026-12-27-project-files-design.md`，画布是「文件」画板（副本 `design/takt-handoff/prototype/Files.dc.html`）。

- **归属**：照片归项目（`project_files`），可以挂到某次执行的一步（`file_steps`，主键 `(file_id, run_id)`，所以每次执行最多一步）。只能挂在进行中执行的叶子步骤上，模板不能挂。删步骤或删执行时只去掉挂载，照片留下。
- **存储**：和录音同一个 bucket（`NOTES_BUCKET`），路径 `files/{owner}/{project}/{file}.jpg`，手机直传、限时 URL 读取。删项目时先删照片对象再删行。
- **端上**：照片转成最长边 2560 的 JPEG，去掉 EXIF（含拍摄地点）；存在 `Application Support/files/`，先显示后上传，失败的在启动、联网、打开文件区时重试。Project 列表也缓存，冷启动没网时能进文件区。
- **界面**：长按拖动用 `UIGestureRecognizerRepresentable`，要 iOS 18；iOS 17 用大图里的步骤按钮。只有一次执行或一个阶段时，不显示那一排。直接挂在项目下的步骤归到「其他」。在「编辑任务」里加的照片立刻挂上，不等「保存」。
- **标签**：显示最早一次进行中执行里的步骤；只挂在已结束执行上的照片不显示标签。离线冷启动时不知道哪些执行已结束，先显示最新一次执行里的步骤。
- **步骤下面又加了步骤**：照片仍挂在原来那一步，执行时在它下面的每一步都显示。
- **删除**：服务器还没确认收到的照片，删除记在 `deleted.json`，联网后补删，期间不再列出。删照片或项目之前先停掉正在进行的上传，免得云端留下没人指向的照片。
- **演示数据**：`-demo -demoFiles` 建一次 12/20 的执行和四张画出来的票，UI 测试用。

### 未验证

- [ ] 线上没有设 `NOTES_BUCKET`（见「部署」的环境变量）：要先运行 `scripts/notes-bucket.sh` 并设好它，照片才会存到云端。在那之前照片只在手机上，卸载 App 就没了。
- [ ] 真实 GCS 的上传、下载、删除没有跑过。
- [ ] 已知限制：从另一台手机删照片或项目时，如果这台正好在上传，云端仍可能留下一张没有记录的照片；没有做服务器端清理。项目在别的手机上删掉后，这台手机上的照片副本不会自动清掉。
- [ ] 「减少动态效果」下的淡入淡出只在代码里处理，没有实际看过。
- [ ] `WatchUITests` 的 `testNewsBadgeOpensMessagesAndClears` 和 `testSubscriptionsListsOpensAndStops` 从 2026-12-20 起失败：`seedDemoWatch()` 把日期写死在 12/20，过期后不能开监测（main 上同样失败，和文件区无关）。
- [ ] 拍照、相册选取和双指放大没有在真机上试过。

## 部署（2026-12-03 合入 main）

- **来源**：线上 `takt-api` 之前是从另一个工作区（`Backendhost-2`，未提交）部署的。这次把其中和部署有关的部分搬进 main：`Dockerfile`、`.dockerignore`、`scripts/deploy-api.sh`、API 口令、iOS 发送口令。那个工作区本身没动。
- **口令**：设了 `API_TOKEN` 时，除 `/health` 和 `/internal/*` 以外的请求都要带 `Authorization: Bearer <API_TOKEN>`，否则 401。`/internal/watch/tick` 用自己的 `x-watch-token`，因为 Cloud Scheduler 不带 API 口令。本地不设 `API_TOKEN` 就不检查。
- **iOS**：`TAKT_API_TOKEN` 构建设置 → Info.plist `TaktAPIToken` → `LiveBackend(token:)` 加请求头；也可以用同名环境变量。TestFlight 工作流从 GitHub secret `TAKT_API_TOKEN` 传入，值和 Secret Manager 的 `takt-api-token` 相同。
- **镜像**：Node 直接跑 TypeScript 源码，但代码里有参数属性（`constructor(private x)`），普通的类型剥离不支持，所以用 `--experimental-transform-types`。
- **部署脚本**：`GCP_PROJECT=pigdogie-takt ./scripts/deploy-api.sh`。用 `--update-secrets`，不带其他环境变量参数，所以服务上已有的 Brave、WeatherKit、Vertex、`WATCH_TICK_TOKEN` 等设置会保留（原脚本的 `--set-secrets` 会把它们全部清掉）。
- **线上环境变量**（2026-12-03）：`DATABASE_URL`、`API_TOKEN`（密钥）；`SEARCH_PROVIDER=brave`、`BRAVE_API_KEY`（密钥 `brave-key`）；`WEATHERKIT_TEAM_ID`、`WEATHERKIT_SERVICE_ID`、`WEATHERKIT_KEY_ID`、`WEATHERKIT_PRIVATE_KEY`（密钥 `weatherkit-p8`）；`WATCH_LLM_PROVIDER=vertex`、`VERTEX_PROJECT`、`VERTEX_LOCATION=global`、`WATCH_LLM_MODEL=gemini-3.5-flash-lite`；`WATCH_TICK_TOKEN`（密钥 `watch-tick-token`）；`LLM_PROVIDER=fake`（录音提取暂不启用）。

## 设计流程

- 设计的唯一来源是 Design 画布：<https://claude.ai/artifact/P9mddKiiDZTGZtrFjXPLpb>。`design/takt-handoff/prototype/` 是它的副本，2026-11-21 同步过（手机画板已含 Project 列表）。设计准则见 `design/guidelines.md`。
- **改 UI 先改画布**：在对应的画板（`Phone*.dc.html` 对应 iOS，`Main/Dark.dc.html` 对应网页，`Splash*`、`Icon*`）上做出效果，确认后再写进代码，并同步更新仓库里的副本。
