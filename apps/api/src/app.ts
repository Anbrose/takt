import Fastify, { type FastifyServerOptions } from 'fastify';
import type { Db } from './db/client.ts';
import { installErrorHandler, type ResolveOwner } from './http.ts';
import { config } from './config.ts';
import { FakeExtractor, type ExtractLimits, type Extractor } from './llm/extractor.ts';
import { VertexExtractor } from './llm/vertex-extractor.ts';
import { fxRoutes } from './routes/fx.ts';
import { levelRoutes } from './routes/levels.ts';
import { noteRoutes } from './routes/notes.ts';
import { projectRoutes } from './routes/projects.ts';
import { runRoutes } from './routes/run.ts';
import { searchRoutes } from './routes/search.ts';
import { MemoryAudioStore, type AudioStore } from './storage/audio-store.ts';
import { taskRoutes } from './routes/tasks.ts';
import { watchRoutes } from './routes/watch.ts';
import { defaultWatchLimits, type WatchLimits } from './services/watch-view.ts';
import { createFx, httpFetcher, type Fx } from './services/fx.ts';

/** Single-user until accounts land: every request acts as this owner. */
export const DEFAULT_OWNER = 'local';

export interface AppOptions {
  db: Db;
  resolveOwner?: ResolveOwner;
  fx?: Fx;
  logger?: FastifyServerOptions['logger'];
  audioStore?: AudioStore;
  extractor?: Extractor;
  limits?: ExtractLimits;
  watchLimits?: WatchLimits;
  now?: () => Date;
}

export function defaultExtractor(): Extractor {
  if (config.llmProvider === 'vertex') {
    if (!config.vertexProject) throw new Error('LLM_PROVIDER=vertex requires VERTEX_PROJECT');
    return new VertexExtractor({
      project: config.vertexProject,
      location: config.vertexLocation,
      model: config.llmModel,
    });
  }
  return new FakeExtractor([]);
}

export function buildApp({
  db,
  resolveOwner = () => DEFAULT_OWNER,
  fx = createFx(db, httpFetcher(config.fxUrl), () => new Date()),
  logger = false,
  audioStore = new MemoryAudioStore(),
  extractor = defaultExtractor(),
  limits = { perNote: config.noteExtractLimit, monthlyCalls: config.llmMonthlyCalls },
  watchLimits = defaultWatchLimits(),
  now = () => new Date(),
}: AppOptions) {
  const watch = { now, limits: watchLimits };
  const app = Fastify({ logger });
  installErrorHandler(app);
  app.get('/health', async () => ({ ok: true }));
  projectRoutes(app, db, resolveOwner, watch);
  levelRoutes(app, db, resolveOwner, watch);
  taskRoutes(app, db, resolveOwner, watch);
  runRoutes(app, db, resolveOwner, watch);
  watchRoutes(app, db, resolveOwner, watch);
  searchRoutes(app, db, resolveOwner);
  noteRoutes(app, db, resolveOwner, audioStore, extractor, limits);
  fxRoutes(app, fx, resolveOwner);
  return app;
}
