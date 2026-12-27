import { sql } from 'drizzle-orm';
import type { SearchHit } from '../watch/search.ts';
import {
  boolean,
  check,
  date,
  doublePrecision,
  index,
  integer,
  jsonb,
  numeric,
  pgTable,
  primaryKey,
  text,
  timestamp,
  uniqueIndex,
  uuid,
  type AnyPgColumn,
} from 'drizzle-orm/pg-core';
import type { z } from 'zod';
import type * as C from '@takt/contract';

type Chain = z.infer<typeof C.Chain>;
type ImportedStep = z.infer<typeof C.ImportedStep>;
type Speaker = z.infer<typeof C.Speaker>;
type TranscriptLine = z.infer<typeof C.TranscriptLine>;
type WatchWeather = z.infer<typeof C.WatchWeather>;

export const projects = pgTable(
  'projects',
  {
    id: uuid().primaryKey().defaultRandom(),
    /** Single-user for now; every query is scoped by owner so accounts can be added without a migration. */
    ownerId: text('owner_id').notNull(),
    name: text().notNull(),
    /** Home currency: costs are totalled in it. */
    currency: text().notNull().default('CNY'),
    /** IANA zone the schedule is shown in. */
    timeZone: text('time_zone').notNull().default('Asia/Shanghai'),
    createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [index('projects_owner_idx').on(t.ownerId, t.createdAt)],
);

/** A snapshot execution of a project: its task tree is copied into `tasks` tagged with this run's id. */
export const runs = pgTable(
  'runs',
  {
    id: uuid().primaryKey().defaultRandom(),
    projectId: uuid('project_id')
      .notNull()
      .references(() => projects.id, { onDelete: 'cascade' }),
    name: text().notNull(),
    finishedAt: timestamp('finished_at', { withTimezone: true }),
    createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [index('runs_project_idx').on(t.projectId, t.createdAt)],
);

/**
 * Adjacency-list tree. Each project has exactly one template root (parent_id and run_id null) and
 * each run one root (parent_id null); a root's children are the first visible level. Sibling order = `position` (0..n-1), rewritten in full on save.
 */
export const tasks = pgTable(
  'tasks',
  {
    id: uuid().primaryKey().defaultRandom(),
    projectId: uuid('project_id')
      .notNull()
      .references(() => projects.id, { onDelete: 'cascade' }),
    parentId: uuid('parent_id').references((): AnyPgColumn => tasks.id, { onDelete: 'cascade' }),
    /** Null for the project's template tree; set for a task copied into a run. */
    runId: uuid('run_id').references(() => runs.id, { onDelete: 'cascade' }),
    /** The template task a run task was copied from (no FK: the template may change or lose it). */
    sourceTaskId: uuid('source_task_id'),
    position: integer().notNull(),
    name: text().notNull(),
    short: text().notNull(),
    place: text().notNull().default(''),
    /** Full postal address from the place search; with `place` it identifies the spot for map apps. */
    address: text().notNull().default(''),
    lat: doublePrecision(),
    lng: doublePrecision(),
    /** Leaf duration; a parent's is derived from its children. */
    durationMinutes: integer('duration_minutes'),
    costAmount: numeric('cost_amount', { precision: 14, scale: 2 }),
    costCurrency: text('cost_currency'),
    startsAt: timestamp('starts_at', { withTimezone: true }),
    completedAt: timestamp('completed_at', { withTimezone: true }),
    skippedAt: timestamp('skipped_at', { withTimezone: true }),
    /** Optimistic-concurrency version of this task's child list (membership + order). */
    childrenVersion: integer('children_version').notNull().default(0),
    createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [
    index('tasks_parent_idx').on(t.parentId, t.position),
    index('tasks_project_idx').on(t.projectId),
    index('tasks_run_idx').on(t.runId),
    uniqueIndex('tasks_one_template_root')
      .on(t.projectId)
      .where(sql`${t.parentId} is null and ${t.runId} is null`),
    uniqueIndex('tasks_one_run_root')
      .on(t.runId)
      .where(sql`${t.parentId} is null and ${t.runId} is not null`),
    check('tasks_geo_pair', sql`(${t.lat} is null) = (${t.lng} is null)`),
    check('tasks_duration_nonneg', sql`${t.durationMinutes} is null or ${t.durationMinutes} >= 0`),
    check(
      'tasks_cost_valid',
      sql`(${t.costAmount} is null) = (${t.costCurrency} is null) and (${t.costAmount} is null or (${t.costAmount} >= 0 and ${t.costCurrency} ~ '^[A-Z]{3}$'))`,
    ),
  ],
);

export const prerequisites = pgTable(
  'prerequisites',
  {
    id: uuid().primaryKey().defaultRandom(),
    taskId: uuid('task_id')
      .notNull()
      .references(() => tasks.id, { onDelete: 'cascade' }),
    position: integer().notNull(),
    action: text().notNull(),
    urgency: text({ enum: ['early', 'before', 'onsite'] }).notNull(),
    doneAt: timestamp('done_at', { withTimezone: true }),
  },
  (t) => [
    index('prerequisites_task_idx').on(t.taskId, t.position),
    check('prerequisites_urgency', sql`${t.urgency} in ('early', 'before', 'onsite')`),
  ],
);

/** A recorded note. The id is chosen by the client so a retried create is idempotent. */
export const notes = pgTable(
  'notes',
  {
    id: uuid().primaryKey(),
    ownerId: text('owner_id').notNull(),
    title: text().notNull(),
    locale: text().notNull(),
    durationMs: integer('duration_ms').notNull().default(0),
    transcript: jsonb().$type<TranscriptLine[]>().notNull().default([]),
    speakers: jsonb().$type<Speaker[]>().notNull().default([]),
    transcriptHash: text('transcript_hash'),
    /** The AI draft; its `version` lives in `extractionVersion`. */
    extraction: jsonb().$type<{ chains: Chain[] }>().notNull().default({ chains: [] }),
    extractionVersion: integer('extraction_version').notNull().default(0),
    /** Hash of the transcript the current draft was extracted from. */
    extractedHash: text('extracted_hash'),
    extractCount: integer('extract_count').notNull().default(0),
    imported: jsonb().$type<ImportedStep[]>().notNull().default([]),
    createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
    updatedAt: timestamp('updated_at', { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [index('notes_owner_idx').on(t.ownerId, t.createdAt.desc())],
);

export const noteSegments = pgTable(
  'note_segments',
  {
    noteId: uuid('note_id')
      .notNull()
      .references(() => notes.id, { onDelete: 'cascade' }),
    index: integer().notNull(),
    durationMs: integer('duration_ms').notNull(),
    uploadedAt: timestamp('uploaded_at', { withTimezone: true }),
  },
  (t) => [primaryKey({ columns: [t.noteId, t.index] })],
);

/** A photo kept with a project (文件区). The id is chosen by the client so a retried create is idempotent. */
export const projectFiles = pgTable(
  'project_files',
  {
    id: uuid().primaryKey(),
    projectId: uuid('project_id')
      .notNull()
      .references(() => projects.id, { onDelete: 'cascade' }),
    width: integer().notNull(),
    height: integer().notNull(),
    uploadedAt: timestamp('uploaded_at', { withTimezone: true }),
    createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [index('project_files_project_idx').on(t.projectId, t.createdAt.desc())],
);

/** The step a file is attached to in a run: one per run, by the primary key. */
export const fileSteps = pgTable(
  'file_steps',
  {
    fileId: uuid('file_id')
      .notNull()
      .references(() => projectFiles.id, { onDelete: 'cascade' }),
    runId: uuid('run_id')
      .notNull()
      .references(() => runs.id, { onDelete: 'cascade' }),
    taskId: uuid('task_id')
      .notNull()
      .references(() => tasks.id, { onDelete: 'cascade' }),
  },
  (t) => [
    primaryKey({ columns: [t.fileId, t.runId] }),
    index('file_steps_run_idx').on(t.runId),
    index('file_steps_task_idx').on(t.taskId),
  ],
);

/** Monthly count of LLM extractions per owner (rate limit). */
export const llmUsage = pgTable(
  'llm_usage',
  {
    ownerId: text('owner_id').notNull(),
    month: text().notNull(),
    calls: integer().notNull().default(0),
  },
  (t) => [primaryKey({ columns: [t.ownerId, t.month] })],
);

/** Daily exchange-rate snapshots per base currency; the newest row doubles as the offline fallback. */
export const fxRates = pgTable(
  'fx_rates',
  {
    base: text().notNull(),
    date: date({ mode: 'string' }).notNull(),
    rates: jsonb().$type<Record<string, number>>().notNull(),
    fetchedAt: timestamp('fetched_at', { withTimezone: true }).notNull(),
  },
  (t) => [primaryKey({ columns: [t.base, t.date] })],
);

/** A task's watch: collects news/weather before its start time. One row per watched task. */
export const taskWatches = pgTable(
  'task_watches',
  {
    taskId: uuid('task_id')
      .primaryKey()
      .references(() => tasks.id, { onDelete: 'cascade' }),
    lead: text({ enum: ['1h', '1d', '1m'] }).notNull(),
    keywords: text().array().notNull(),
    nextCheckAt: timestamp('next_check_at', { withTimezone: true }),
    lastCheckedAt: timestamp('last_checked_at', { withTimezone: true }),
    lastViewedAt: timestamp('last_viewed_at', { withTimezone: true }).notNull().defaultNow(),
    weather: jsonb().$type<WatchWeather>(),
    createdAt: timestamp('created_at', { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [check('task_watches_lead', sql`${t.lead} in ('1h', '1d', '1m')`)],
);

export const watchItems = pgTable(
  'watch_items',
  {
    id: uuid().primaryKey().defaultRandom(),
    taskId: uuid('task_id')
      .notNull()
      .references(() => tasks.id, { onDelete: 'cascade' }),
    keyword: text().notNull(),
    summary: text().notNull(),
    url: text().notNull(),
    source: text().notNull(),
    publishedAt: timestamp('published_at', { withTimezone: true }),
    foundAt: timestamp('found_at', { withTimezone: true }).notNull(),
    /** A hit the summariser dropped (or summarised to nothing): kept so it is never re-sent, never shown or counted. */
    hidden: boolean().notNull().default(false),
  },
  (t) => [
    uniqueIndex('watch_items_task_url').on(t.taskId, t.url),
    index('watch_items_task_found_idx').on(t.taskId, t.foundAt.desc()),
  ],
);

/** Monthly count of searches and LLM calls spent on watches per owner (rate limit). */
export const watchUsage = pgTable(
  'watch_usage',
  {
    ownerId: text('owner_id').notNull(),
    month: text().notNull(),
    searches: integer().notNull().default(0),
    llmCalls: integer('llm_calls').notNull().default(0),
  },
  (t) => [primaryKey({ columns: [t.ownerId, t.month] })],
);

/** Shared web-search results keyed by normalised query. */
export const searchCache = pgTable('search_cache', {
  key: text().primaryKey(),
  results: jsonb().$type<SearchHit[]>().notNull(),
  fetchedAt: timestamp('fetched_at', { withTimezone: true }).notNull(),
});
