import { timingSafeEqual } from 'node:crypto';
import Fastify, { type FastifyServerOptions } from 'fastify';
import type { Db } from './db/client.ts';
import { installErrorHandler, type ResolveOwner } from './http.ts';
import { config } from './config.ts';
import { FakeExtractor, type ExtractLimits, type Extractor } from './llm/extractor.ts';
import { VertexExtractor } from './llm/vertex-extractor.ts';
import { fileRoutes } from './routes/files.ts';
import { fxRoutes } from './routes/fx.ts';
import { levelRoutes } from './routes/levels.ts';
import { noteRoutes } from './routes/notes.ts';
import { projectRoutes } from './routes/projects.ts';
import { runRoutes } from './routes/runs.ts';
import { searchRoutes } from './routes/search.ts';
import { MemoryAudioStore, type AudioStore } from './storage/audio-store.ts';
import { taskRoutes } from './routes/tasks.ts';
import { internalRoutes, type TickLock } from './routes/internal.ts';
import { watchRoutes } from './routes/watch.ts';
import type { WatchAppCtx } from './services/watch-tick.ts';
import { defaultWatchLimits, type WatchLimits } from './services/watch-view.ts';
import { BraveSearcher } from './watch/brave-search.ts';
import { FakeSearcher, type Searcher } from './watch/search.ts';
import { FakeSummarizer, type Summarizer } from './watch/summarizer.ts';
import { VertexSummarizer } from './watch/vertex-summarizer.ts';
import { FakeWeather, type Weather } from './watch/weather.ts';
import { WeatherKit } from './watch/weatherkit.ts';
import { createFx, httpFetcher, type Fx } from './services/fx.ts';

/** Single-user until accounts land: every request acts as this owner. */
export const DEFAULT_OWNER = 'local';

export interface AppOptions {
  db: Db;
  resolveOwner?: ResolveOwner;
  fx?: Fx;
  logger?: FastifyServerOptions['logger'];
  /**
   * When set, every route except /health and /internal/* (which checks its own token)
   * needs `Authorization: Bearer <apiToken>`.
   */
  apiToken?: string;
  audioStore?: AudioStore;
  extractor?: Extractor;
  limits?: ExtractLimits;
  watchLimits?: WatchLimits;
  /** Shared secret for POST /internal/watch/tick; null disables the route. */
  watchTickToken?: string | null;
  /** Overrides the tick's advisory lock (main.ts passes a pool-safe one). */
  tickLock?: TickLock;
  searcher?: Searcher;
  summarizer?: Summarizer;
  weather?: Weather;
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

export interface WatchProviders {
  searcher: Searcher;
  summarizer: Summarizer;
  weather: Weather;
  /** Names of providers that fell back to fakes. */
  fakes: string[];
}

export function defaultWatchProviders(): WatchProviders {
  const fakes: string[] = [];
  let searcher: Searcher;
  if (config.searchProvider === 'brave') {
    if (!config.braveApiKey) throw new Error('SEARCH_PROVIDER=brave requires BRAVE_API_KEY');
    searcher = new BraveSearcher(config.braveApiKey);
  } else {
    searcher = new FakeSearcher();
    fakes.push('search');
  }
  let summarizer: Summarizer;
  if (config.watchLlmProvider === 'vertex') {
    if (!config.vertexProject) throw new Error('WATCH_LLM_PROVIDER=vertex requires VERTEX_PROJECT');
    summarizer = new VertexSummarizer({
      project: config.vertexProject,
      location: config.vertexLocation,
      model: config.watchLlmModel,
    });
  } else {
    summarizer = new FakeSummarizer();
    fakes.push('summarizer');
  }
  let weather: Weather;
  const { weatherKitTeamId: teamId, weatherKitServiceId: serviceId, weatherKitKeyId: keyId, weatherKitPrivateKey: privateKey } = config;
  if (teamId && serviceId && keyId && privateKey) {
    weather = new WeatherKit({ teamId, serviceId, keyId, privateKey });
  } else {
    weather = new FakeWeather();
    fakes.push('weather');
  }
  return { searcher, summarizer, weather, fakes };
}

export function buildApp({
  db,
  resolveOwner = () => DEFAULT_OWNER,
  fx = createFx(db, httpFetcher(config.fxUrl), () => new Date()),
  logger = false,
  apiToken,
  audioStore = new MemoryAudioStore(),
  extractor = defaultExtractor(),
  limits = { perNote: config.noteExtractLimit, monthlyCalls: config.llmMonthlyCalls },
  watchLimits = defaultWatchLimits(),
  watchTickToken,
  tickLock,
  searcher,
  summarizer,
  weather,
  now = () => new Date(),
}: AppOptions) {
  const providers = searcher && summarizer && weather ? null : defaultWatchProviders();
  const watch: WatchAppCtx = {
    now,
    limits: watchLimits,
    searcher: searcher ?? providers!.searcher,
    summarizer: summarizer ?? providers!.summarizer,
    weather: weather ?? providers!.weather,
  };
  const app = Fastify({ logger });
  installErrorHandler(app);
  if (apiToken) {
    const expected = Buffer.from(`Bearer ${apiToken}`);
    app.addHook('onRequest', async (req, reply) => {
      const path = req.url.split('?')[0]!;
      if (path === '/health' || path.startsWith('/internal/')) return;
      const got = Buffer.from(req.headers.authorization ?? '');
      if (got.length !== expected.length || !timingSafeEqual(got, expected)) {
        return reply.code(401).send({ error: 'unauthorized', message: 'unauthorized' });
      }
    });
  }
  app.get('/health', async () => ({ ok: true }));
  projectRoutes(app, db, resolveOwner, watch, audioStore);
  levelRoutes(app, db, resolveOwner, watch);
  taskRoutes(app, db, resolveOwner, watch);
  runRoutes(app, db, resolveOwner, watch);
  watchRoutes(app, db, resolveOwner, watch);
  internalRoutes(app, db, watch, watchTickToken === undefined ? config.watchTickToken : (watchTickToken ?? undefined), tickLock);
  searchRoutes(app, db, resolveOwner);
  noteRoutes(app, db, resolveOwner, audioStore, extractor, limits);
  fileRoutes(app, db, resolveOwner, audioStore);
  fxRoutes(app, fx, resolveOwner);
  return app;
}
