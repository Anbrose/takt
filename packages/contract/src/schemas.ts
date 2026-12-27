import { z } from 'zod';
import { URGENCIES } from '@takt/core';

// Every schema with `.meta({ id })` becomes a named component in openapi.json (and a named Swift type).

export const Urgency = z.enum(URGENCIES).meta({
  id: 'Urgency',
  description: 'early = 尽早订（限量）, before = 行前订, onsite = 现场办',
});

const Lat = z.number().min(-90).max(90);
const Lng = z.number().min(-180).max(180);

export const Prerequisite = z
  .object({ id: z.uuid(), action: z.string(), urgency: Urgency, done: z.boolean() })
  .meta({ id: 'Prerequisite' });

const CurrencyCode = z.string().regex(/^[A-Z]{3}$/);

const TIME_ZONES = new Set<string>([...Intl.supportedValuesOf('timeZone'), 'UTC']);
const TimeZone = z.string().refine((z) => TIME_ZONES.has(z), { message: 'Unknown IANA time zone' });

const StartsAt = z.iso.datetime({ offset: true });

export const Money = z
  .object({ amount: z.string().regex(/^\d{1,12}(\.\d{1,2})?$/), currency: CurrencyCode })
  .meta({ id: 'Money', description: 'amount is a decimal string (no float rounding), at most 2 decimals.' });

export const WatchLead = z.enum(['1h', '1d', '1m']).meta({
  id: 'WatchLead',
  description: 'How long before the task starts the watch begins: 1h, 1d or 1 month.',
});

export const WatchKeyword = z.string().trim().min(1).max(40);

export const PutWatch = z
  .object({ lead: WatchLead, keywords: z.array(WatchKeyword).max(10) })
  .meta({ id: 'PutWatch' });

export const WatchItem = z
  .object({
    id: z.uuid(),
    keyword: z.string(),
    summary: z.string(),
    url: z.url(),
    source: z.string(),
    publishedAt: z.iso.datetime().nullable(),
    foundAt: z.iso.datetime(),
    /** Found since the user last viewed the watch. */
    isNew: z.boolean(),
  })
  .meta({ id: 'WatchItem' });

export const WatchWeather = z
  .object({
    asOf: z.iso.datetime(),
    at: z.iso.datetime(),
    temperatureC: z.number(),
    /** 0..1 */
    precipitationChance: z.number().min(0).max(1),
    conditionCode: z.string(),
    attributionUrl: z.url(),
  })
  .meta({ id: 'WatchWeather', description: 'Forecast for the task location at its start time.' });

export const TaskWatch = z
  .object({
    lead: WatchLead,
    keywords: z.array(z.string()),
    /** The lead window is open (now >= startsAt - lead, before startsAt, task not done) and a check is scheduled. */
    active: z.boolean(),
    /** Monthly search budget is spent. */
    paused: z.boolean(),
    nextCheckAt: z.iso.datetime().nullable(),
    lastCheckedAt: z.iso.datetime().nullable(),
    weather: WatchWeather.nullable(),
    items: z.array(WatchItem),
  })
  .meta({ id: 'TaskWatch' });

export const WatchView = z
  .object({ watch: TaskWatch.nullable(), presetKeywords: z.array(z.string()) })
  .meta({ id: 'WatchView', description: 'watch null = not watching. presetKeywords are suggestions for this task.' });

export const WatchBadge = z
  /** paused: the monthly budget is spent and the watch is active (an inactive watch never shows a pause). */
  .object({ newCount: z.int().min(0), paused: z.boolean() })
  .meta({ id: 'WatchBadge' });

export const TaskSummary = z
  .object({
    id: z.uuid(),
    name: z.string(),
    short: z.string(),
    place: z.string(),
    address: z.string(),
    lat: Lat.nullable(),
    lng: Lng.nullable(),
    /** Leaf: done. Parent: every child done or skipped. */
    completed: z.boolean(),
    /** Skipped in a run (itself or an ancestor stage). Always false in a project template. */
    skipped: z.boolean(),
    prerequisites: z.array(Prerequisite),
    childCount: z.int().min(0),
    /** Own duration (leaf only; a parent's is derived from its children). */
    durationMinutes: z.int().min(0).nullable(),
    cost: Money.nullable(),
    /** Fixed start instant (UTC); null = follows the previous task. Run tasks only. */
    startsAt: StartsAt.nullable(),
    /** Watch badge; null = not watched. Optional for older servers; the server always sends it. */
    watch: WatchBadge.nullable().optional(),
    /** Some descendant has unseen watch news. Optional for older servers; the server always sends it. */
    watchBelow: z.boolean().optional(),
    /**
     * Added during the run, with nothing copied from the project below it: it can be deleted (copied steps can
     * only be skipped). Always false in a project template. Optional for older servers.
     */
    added: z.boolean().optional(),
  })
  .meta({
    id: 'TaskSummary',
    description:
      'One row of a level list. lat/lng null = 未定位. place + address identify the spot for map apps.',
  });

export const TreeTask = TaskSummary.extend({ parentId: z.uuid().nullable(), position: z.int().min(0) }).meta({
  id: 'TreeTask',
  description: 'A task with its place in the tree.',
});

export const Crumb = z.object({ id: z.uuid(), name: z.string() }).meta({ id: 'Crumb' });

export const WatchListItem = z
  .object({
    projectId: z.uuid(),
    projectName: z.string(),
    /** The run (执行) the watched step belongs to: watches live only in runs. */
    runId: z.uuid(),
    runName: z.string(),
    /** IANA zone the project's times are shown in. */
    timeZone: z.string(),
    /** Names of the levels between the project root and the task (both excluded), outermost first. */
    path: z.array(z.string()),
    task: TaskSummary,
    /** The task has started (startsAt in the past or unset) or its run is finished: nothing more will be collected. */
    ended: z.boolean(),
  })
  .meta({ id: 'WatchListItem' });

export const WatchList = z
  .object({ items: z.array(WatchListItem) })
  .meta({ id: 'WatchList', description: "All of the owner's watches: upcoming by start time, then ended (latest first)." });

export const Project = z
  .object({
    id: z.uuid(),
    name: z.string(),
    rootTaskId: z.uuid(),
    currency: CurrencyCode,
    timeZone: z.string(),
    createdAt: z.iso.datetime(),
    /** Some task in the project has unseen watch news. Optional for older servers; the server always sends it. */
    watchNews: z.boolean().optional(),
    /** Runs of this project that are not finished. */
    activeRuns: z.int().min(0),
  })
  .meta({
    id: 'Project',
    description: 'rootTaskId is the hidden top task whose children are the first level.',
  });

export const ProjectList = z.object({ projects: z.array(Project) }).meta({ id: 'ProjectList' });

export const ProjectTree = z
  .object({ project: Project, runId: z.uuid().nullable(), tasks: z.array(TreeTask) })
  .meta({
    id: 'ProjectTree',
    description:
      'Every task of one tree (root included), parent-first then by position. runId null = the project template, else that run.',
  });

export const CreateProject = z
  .object({
    name: z.string().trim().min(1).max(200),
    currency: CurrencyCode.optional(),
    timeZone: TimeZone.optional(),
  })
  .meta({ id: 'CreateProject', description: 'currency defaults to CNY, timeZone to Asia/Shanghai.' });

export const UpdateProject = z
  .object({
    name: z.string().trim().min(1).max(200).optional(),
    currency: CurrencyCode.optional(),
    timeZone: TimeZone.optional(),
  })
  .refine((b) => Object.values(b).some((v) => v !== undefined), { message: 'Give at least one field' })
  .meta({ id: 'UpdateProject' });

export const DeletedProject = z.object({ id: z.uuid() }).meta({ id: 'DeletedProject' });

export const Level = z
  .object({
    projectId: z.uuid(),
    /** null = the project template, else the run this level belongs to. */
    runId: z.uuid().nullable(),
    task: Crumb,
    /** Root first, ending with `task`. */
    breadcrumb: z.array(Crumb),
    /** Bumped on every change to this level's membership or order. Send it back when saving an order. */
    version: z.int().min(0),
    children: z.array(TaskSummary),
  })
  .meta({ id: 'Level', description: 'One level of the task tree, children in execution order.' });

export const NewPrerequisite = z
  .object({ action: z.string().trim().min(1).max(200), urgency: Urgency.optional() })
  .meta({ id: 'NewPrerequisite', description: 'urgency defaults to before (行前订).' });

export const CreateTask = z
  .object({
    name: z.string().trim().min(1).max(200),
    short: z.string().trim().min(1).max(40).optional(),
    place: z.string().trim().max(200).optional(),
    address: z.string().trim().max(300).optional(),
    lat: Lat.nullable().optional(),
    lng: Lng.nullable().optional(),
    prerequisites: z.array(NewPrerequisite).max(50).optional(),
    durationMinutes: z.int().min(0).nullable().optional(),
    cost: Money.nullable().optional(),
    startsAt: StartsAt.nullable().optional(),
  })
  .refine((b) => (b.lat == null) === (b.lng == null), { message: 'lat and lng must be given together' })
  .meta({ id: 'CreateTask', description: 'Appended at the end of the level. short defaults to name.' });

export const UpdateTask = z
  .object({
    name: z.string().trim().min(1).max(200).optional(),
    short: z.string().trim().min(1).max(40).optional(),
    place: z.string().trim().max(200).optional(),
    address: z.string().trim().max(300).optional(),
    lat: Lat.nullable().optional(),
    lng: Lng.nullable().optional(),
    durationMinutes: z.int().min(0).nullable().optional(),
    cost: Money.nullable().optional(),
    startsAt: StartsAt.nullable().optional(),
  })
  .refine((b) => (b.lat === undefined) === (b.lng === undefined) && (b.lat == null) === (b.lng == null), {
    message: 'lat and lng must be given together',
  })
  .meta({ id: 'UpdateTask', description: 'Every field optional; null clears durationMinutes, cost, startsAt, lat/lng.' });

export const ReorderLevel = z
  .object({ ids: z.array(z.uuid()).max(500), version: z.int().min(0) })
  .meta({ id: 'ReorderLevel', description: 'The complete new order of the level (same ids, any order).' });

export const MoveTask = z
  .object({ parentTaskId: z.uuid(), beforeTaskId: z.uuid().optional() })
  .meta({
    id: 'MoveTask',
    description: 'Moves a task under parentTaskId, before beforeTaskId, or at the end when omitted.',
  });

export const UpdatePrerequisite = z.object({ done: z.boolean() }).meta({ id: 'UpdatePrerequisite' });

export const Objective = z.enum(['distance', 'time']).meta({ id: 'Objective' });
export const Travel = z.enum(['walk', 'transit', 'drive']).meta({ id: 'Travel' });

export const Leg = z
  .object({
    taskId: z.uuid(),
    kind: z.enum(['start', 'leg', 'unlocated', 'outOfScope']),
    /** Set only for kind = leg: km from the previous located, in-scope task. */
    km: z.number().nullable(),
  })
  .meta({ id: 'Leg' });

export const TaskPrerequisite = z
  .object({ taskId: z.uuid(), taskName: z.string(), prerequisite: Prerequisite })
  .meta({ id: 'TaskPrerequisite' });

export const LevelPlan = z
  .object({
    taskId: z.uuid(),
    objective: Objective,
    travel: Travel,
    scopeIds: z.array(z.uuid()),
    route: z.object({
      legs: z.array(Leg),
      totalKm: z.number().nullable(),
      bestKm: z.number().nullable(),
      extraKm: z.number(),
      status: z.enum(['needMore', 'optimal', 'detour']),
      /** Full order of the level after 重排; null unless status = detour. Save it with PUT …/order. */
      optimizedOrder: z.array(z.uuid()).nullable(),
    }),
    prep: z.object({
      items: z.array(TaskPrerequisite),
      remaining: z.int().min(0),
      noPrepCount: z.int().min(0),
    }),
  })
  .meta({
    id: 'LevelPlan',
    description:
      'Map + 准备清单 for one level and scope. Distances are straight-line until real routing lands; objective/travel are accepted but do not change results yet.',
  });

export const RunTask = z
  .object({
    id: z.uuid(),
    name: z.string(),
    place: z.string(),
    address: z.string(),
    lat: Lat.nullable(),
    lng: Lng.nullable(),
    prerequisites: z.array(Prerequisite),
  })
  .meta({ id: 'RunTask' });

export const RunStep = z
  .object({ task: RunTask, path: z.array(Crumb).meta({ description: 'Stages from top level to parent.' }) })
  .meta({ id: 'RunStep' });

export const NextStep = z
  .object({
    step: RunStep,
    km: z.number().nullable(),
    stage: z.object({ from: Crumb.nullable(), to: Crumb.nullable() }).nullable(),
    prerequisites: z.array(TaskPrerequisite),
  })
  .meta({
    id: 'NextStep',
    description:
      'stage is set when the next step is in a different stage; prerequisites then include every entered stage’s own.',
  });

export const RunState = z
  .object({
    projectId: z.uuid(),
    runId: z.uuid(),
    total: z.int().min(0),
    index: z.int().min(0),
    finished: z.boolean(),
    current: RunStep.nullable(),
    next: NextStep.nullable(),
    later: z.array(RunStep),
    previousTaskId: z.uuid().nullable(),
  })
  .meta({
    id: 'RunState',
    description: '进行中: current = first leaf in run order that is neither completed nor skipped.',
  });

export const Run = z
  .object({
    id: z.uuid(),
    projectId: z.uuid(),
    name: z.string(),
    /** The run's hidden root task; its children are the run's first level. */
    rootTaskId: z.uuid(),
    /** The run's start (its root task's startsAt). */
    startsAt: z.iso.datetime(),
    /** null = active. */
    finishedAt: z.iso.datetime().nullable(),
    createdAt: z.iso.datetime(),
    /** Leaves completed or skipped. */
    done: z.int().min(0),
    /** Leaves. */
    total: z.int().min(0),
    /** Some task in the run has unseen watch news. */
    watchNews: z.boolean(),
  })
  .meta({ id: 'Run', description: 'One execution of a project: a snapshot copy of its task tree.' });

export const RunList = z
  .object({ active: z.array(Run), finished: z.array(Run) })
  .meta({ id: 'RunList', description: 'active by startsAt ascending, finished by finishedAt descending.' });

const RunName = z.string().trim().min(1).max(80);

export const StartRun = z
  .object({ startsAt: StartsAt, name: RunName.optional() })
  .meta({ id: 'StartRun', description: 'name defaults to the project name + the start date (M/D).' });

export const StartedRun = z.object({ run: Run }).meta({ id: 'StartedRun' });

export const UpdateRun = z
  .object({ name: RunName.optional(), startsAt: StartsAt.optional(), finished: z.boolean().optional() })
  .refine((b) => Object.values(b).some((v) => v !== undefined), { message: 'Give at least one field' })
  .meta({
    id: 'UpdateRun',
    description:
      'startsAt shifts every fixed start in the run by the same amount (409 run_finished on a run finished after this body). finished true ends the run, false reopens it.',
  });

export const RunDetail = z.object({ run: Run, state: RunState }).meta({ id: 'RunDetail' });

export const DeletedRun = z.object({ id: z.uuid() }).meta({ id: 'DeletedRun' });

// Notes (录音笔记): recording, on-device transcript, task-chain extraction.
const Ms = z.int().min(0);

export const TranscriptLine = z
  .object({ startMs: Ms, endMs: Ms, text: z.string().max(5000), speaker: z.string().nullable() })
  .meta({ id: 'TranscriptLine', description: 'speaker is a Speaker id, null = unlabelled.' });

export const Speaker = z
  .object({ id: z.string().min(1).max(20), name: z.string().trim().min(1).max(40) })
  .meta({ id: 'Speaker' });

export const Quote = z.object({ startMs: Ms, endMs: Ms }).meta({
  id: 'Quote',
  description: 'The transcript span a step was drawn from.',
});

export const ChainStep = z
  .object({
    id: z.uuid(),
    name: z.string().trim().min(1).max(200),
    place: z.string().max(200).nullable(),
    quote: Quote,
  })
  .meta({ id: 'ChainStep' });

export const Chain = z
  .object({
    id: z.uuid(),
    name: z.string().trim().min(1).max(200),
    steps: z.array(ChainStep).min(1).max(100),
  })
  .meta({ id: 'Chain' });

export const Extraction = z.object({ version: Ms, chains: z.array(Chain).max(50) }).meta({
  id: 'Extraction',
  description: 'The AI draft. version increases on every change; stale writes get 409.',
});

export const ImportedStep = z
  .object({
    stepId: z.uuid(),
    chainName: z.string(),
    stepName: z.string(),
    taskId: z.uuid(),
    parentTaskId: z.uuid(),
    importedAt: z.iso.datetime(),
  })
  .meta({ id: 'ImportedStep' });

export const NoteSegment = z
  .object({ index: z.int().min(0).max(999), durationMs: Ms, uploaded: z.boolean() })
  .meta({ id: 'NoteSegment' });

export const NoteSummary = z
  .object({
    id: z.uuid(),
    title: z.string(),
    locale: z.string(),
    durationMs: Ms,
    createdAt: z.iso.datetime(),
    hasTranscript: z.boolean(),
    chainCount: z.int().min(0),
    importedCount: z.int().min(0),
  })
  .meta({ id: 'NoteSummary' });

export const Note = NoteSummary.extend({
  transcript: z.array(TranscriptLine),
  speakers: z.array(Speaker),
  segments: z.array(NoteSegment),
  extraction: Extraction,
  imported: z.array(ImportedStep),
}).meta({ id: 'Note' });

export const NoteList = z.object({ notes: z.array(NoteSummary) }).meta({ id: 'NoteList' });

export const CreateNote = z
  .object({
    id: z.uuid(),
    title: z.string().trim().min(1).max(100).optional(),
    locale: z.string().min(2).max(20),
    createdAt: z.iso.datetime().optional(),
  })
  .meta({
    id: 'CreateNote',
    description: 'Client-chosen id makes a retried create idempotent.',
  });

export const UpdateNote = z
  .object({
    title: z.string().trim().min(1).max(100).optional(),
    durationMs: Ms.optional(),
    transcript: z.array(TranscriptLine).max(20000).optional(),
    speakers: z.array(Speaker).max(20).optional(),
  })
  .meta({ id: 'UpdateNote' });

export const UpdateExtraction = z.object({ version: Ms, chains: z.array(Chain).max(50) }).meta({
  id: 'UpdateExtraction',
  description: 'version is the one the edit was based on; mismatch = 409.',
});

export const CompleteSegment = z.object({ durationMs: Ms }).meta({ id: 'CompleteSegment' });

export const UploadTicket = z
  .object({ uploadUrl: z.url(), expiresAt: z.iso.datetime() })
  .meta({ id: 'UploadTicket', description: 'Signed URL; the phone PUTs the file straight to storage.' });

export const AudioUrls = z
  .object({
    segments: z.array(
      z.object({ index: z.int().min(0), durationMs: Ms, url: z.url(), expiresAt: z.iso.datetime() }),
    ),
  })
  .meta({ id: 'AudioUrls' });

export const PickedPlace = z
  .object({ place: z.string().max(200), address: z.string().max(300), lat: Lat, lng: Lng })
  .meta({ id: 'PickedPlace' });

export const ImportPick = z
  .object({
    chainId: z.uuid(),
    stepIds: z.array(z.uuid()).min(1).max(100),
    places: z.record(z.uuid(), PickedPlace).optional(),
  })
  .meta({ id: 'ImportPick', description: 'places is keyed by step id.' });

export const ImportNote = z
  .object({
    parentTaskId: z.uuid(),
    beforeTaskId: z.uuid().optional(),
    picks: z.array(ImportPick).min(1).max(50),
  })
  .meta({ id: 'ImportNote', description: 'Inserted before beforeTaskId (a child of parentTaskId), else appended.' });

export const MoveResult = z
  .object({ from: Level, to: Level })
  .meta({ id: 'MoveResult', description: 'from and to are the same level when the parent is unchanged.' });

export const ImportResult = z.object({ level: Level, note: Note }).meta({ id: 'ImportResult' });

export const DeletedNote = z.object({ id: z.uuid() }).meta({ id: 'DeletedNote' });

// Project files (文件区): photos of tickets and bookings, attachable to steps of a run.
export const FileStep = z
  .object({ runId: z.uuid(), taskId: z.uuid(), taskName: z.string() })
  .meta({ id: 'FileStep', description: 'The step of one run a file is attached to (at most one per run).' });

const Pixels = z.int().min(1).max(20000);

export const ProjectFile = z
  .object({
    id: z.uuid(),
    projectId: z.uuid(),
    width: Pixels,
    height: Pixels,
    /** The photo is in storage; before that only the phone that added it has it. */
    uploaded: z.boolean(),
    createdAt: z.iso.datetime(),
    steps: z.array(FileStep),
  })
  .meta({ id: 'ProjectFile', description: 'A JPEG photo kept with a project.' });

export const FileList = z.object({ files: z.array(ProjectFile) }).meta({ id: 'FileList' });

export const CreateFile = z
  .object({ id: z.uuid(), width: Pixels, height: Pixels })
  .meta({ id: 'CreateFile', description: 'Client-chosen id makes a retried create idempotent.' });

export const FileUrl = z.object({ url: z.url(), expiresAt: z.iso.datetime() }).meta({ id: 'FileUrl' });

export const AttachFile = z.object({ taskId: z.uuid() }).meta({ id: 'AttachFile' });

export const DeletedFile = z.object({ id: z.uuid() }).meta({ id: 'DeletedFile' });

export const Rates = z
  .object({
    base: z.string().regex(/^[A-Z]{3}$/),
    date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    rates: z.record(z.string(), z.number()),
  })
  .meta({ id: 'Rates', description: 'Units of each currency per 1 unit of base; rates[base] = 1.' });

export const ApiError = z
  .object({ error: z.string(), message: z.string(), issues: z.array(z.unknown()).optional() })
  .meta({ id: 'ApiError' });

// Path / query parameters (flat, primitives only).
export const ProjectParams = z.object({ projectId: z.uuid() });
export const FxQuery = z.object({ base: z.string().regex(/^[A-Z]{3}$/) });
export const TaskParams = z.object({ taskId: z.uuid() });
export const RunParams = z.object({ runId: z.uuid() });
export const PrerequisiteParams = z.object({ prerequisiteId: z.uuid() });
export const PlanQuery = z.object({
  scope: z
    .string()
    .optional()
    .meta({ description: 'Comma-separated child ids (勾选). Omit for the whole level.' }),
  objective: Objective.optional(),
  travel: Travel.optional(),
});
export const NoteParams = z.object({ noteId: z.uuid() });
export const FileParams = z.object({ fileId: z.uuid() });
export const FileStepParams = z.object({ fileId: z.uuid(), runId: z.uuid() });
export const SegmentParams = z.object({
  noteId: z.uuid(),
  index: z.coerce.number().int().min(0).max(999),
});

export const SearchQuery = z.object({ q: z.string().trim().min(1).max(100) });
export const SearchResult = z
  .object({
    projects: z.array(z.object({ id: z.uuid(), name: z.string() })),
    tasks: z.array(
      z.object({
        id: z.uuid(),
        name: z.string(),
        projectId: z.uuid(),
        parentTaskId: z.uuid(),
        path: z.array(z.string()).meta({ description: 'Project name, then ancestors below the hidden root, ending at the parent.' }),
      }),
    ),
    notes: z.array(
      z.object({
        noteId: z.uuid(),
        title: z.string(),
        lineIndex: z.int().min(0).nullable().meta({ description: 'null = the title matched.' }),
        startMs: z.int().min(0).nullable(),
        text: z.string(),
      }),
    ),
  })
  .meta({ id: 'SearchResult' });
