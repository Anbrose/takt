import Fastify, { type FastifyServerOptions } from 'fastify';
import type { Db } from './db/client.ts';
import { installErrorHandler, type ResolveOwner } from './http.ts';
import { config } from './config.ts';
import { fxRoutes } from './routes/fx.ts';
import { levelRoutes } from './routes/levels.ts';
import { projectRoutes } from './routes/projects.ts';
import { runRoutes } from './routes/run.ts';
import { taskRoutes } from './routes/tasks.ts';
import { createFx, httpFetcher, type Fx } from './services/fx.ts';

/** Single-user until accounts land: every request acts as this owner. */
export const DEFAULT_OWNER = 'local';

export interface AppOptions {
  db: Db;
  resolveOwner?: ResolveOwner;
  fx?: Fx;
  logger?: FastifyServerOptions['logger'];
}

export function buildApp({ db, resolveOwner = () => DEFAULT_OWNER,
  fx = createFx(db, httpFetcher(config.fxUrl), () => new Date()),
  logger = false }: AppOptions) {
  const app = Fastify({ logger });
  installErrorHandler(app);
  app.get('/health', async () => ({ ok: true }));
  projectRoutes(app, db, resolveOwner);
  levelRoutes(app, db, resolveOwner);
  taskRoutes(app, db, resolveOwner);
  runRoutes(app, db, resolveOwner);
  fxRoutes(app, fx, resolveOwner);
  return app;
}
