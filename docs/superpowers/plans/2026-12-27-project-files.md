# 文件区 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** 每个项目一个照片文件区，照片可以挂到执行的步骤上，执行到那里直接显示。

**Architecture:** 后端加 `project_files` / `file_steps` 两张表和 8 个接口，照片直传 GCS（复用录音的存储接口）。iOS 端 `FileStore`（磁盘）+ `FilesModel`（每个项目一个，文件区、执行页、编辑步骤共用）+ 画布上的界面。

**Tech Stack:** Fastify 5、Drizzle、Zod 4；SwiftUI iOS 17+、ImageIO、PhotosUI。

**Spec:** `docs/superpowers/specs/2026-12-27-project-files-design.md`

## Global Constraints

- iOS 17+；`swift test` 在 macOS 14 上能跑（UIKit 代码放在 `#if os(iOS)` 里）。
- 界面少字；所有变化都有连续过渡；「减少动态效果」下改成淡入淡出。
- 触控目标 ≥ 44 pt；文字对比度 ≥ 4.5:1。
- 不新增第三方依赖。

## Review Focus

1. 飞行模式下添加照片：立刻显示，联网后只上传一次。
2. 照片还没上传完就挂到步骤：先建好服务器上的行，再挂。
3. 删除项目：GCS 里不留孤儿对象。
4. 步骤被删、执行被删：照片还在，只是标签消失。
5. 重复的上传、确认请求：结果一样，不报错。

### Task 1: 后端
**Files:** `packages/contract/src/{schemas,routes}.ts`、`apps/api/src/db/schema.ts` + 迁移 `0006`、`apps/api/src/storage/*`、`apps/api/src/routes/{files,projects}.ts`、`apps/api/src/app.ts`；Test: `apps/api/test/files.test.ts`
- [ ] 先写 `files.test.ts`：规格「接口」表里的每个返回和错误码、级联、归属隔离、重复请求
- [ ] 实现；`pnpm --filter @takt/api db:generate`；`pnpm openapi`
- [ ] `pnpm test`、`pnpm typecheck`、`pnpm lint` 通过后提交

### Task 2: iOS 数据层
**Files:** `TaktAPI/Backend.swift`、`TaktUI/InMemoryBackend.swift`、`TaktUI/{FileImage,FileStore,FilesModel}.swift`、`PlanModel.swift`（`AppModel.files(for:)`、列表缓存）；Test: `TaktUITests/FilesModelTests.swift`
- [ ] 测试：离线添加后重试只上传一次、挂载前先建行、失败回滚、删除、离线读缓存、步骤分组、列表缓存
- [ ] 实现，`swift test` 通过后提交

### Task 3: iOS 界面
**Files:** `TaktUI/{FilesScreen,FileViewer,StepDock,PhotoSources}.swift`，改 `RootView`、`PlanScreen`、`RunScreen`、`TaskEditSheet`、`AppRoot`；工程加 `NSCameraUsageDescription`；Test: `TaktAppUITests/FilesUITests.swift`
- [ ] UI 测试：进入、放大、拖到步骤、执行卡片显示、删除
- [ ] 实现，逐屏和画布对照（浅色、深色）后提交

### Task 4: 文档
- [ ] `docs/decisions.md`、`design/guidelines.md` 无新规则则不改、画布副本 `design/takt-handoff/prototype/Files.dc.html`、README 接口表
