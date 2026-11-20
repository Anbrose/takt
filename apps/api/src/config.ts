import { fileURLToPath } from 'node:url';

export const config = {
  port: Number(process.env.PORT ?? 3000),
  host: process.env.HOST ?? '127.0.0.1',
  /** Real Postgres when set; otherwise embedded PGlite under apps/api/.data/. */
  databaseUrl: process.env.DATABASE_URL || undefined,
  fxUrl: process.env.FX_URL ?? 'https://api.frankfurter.dev/v1/latest',
  dataDir: process.env.PGLITE_DIR ?? fileURLToPath(new URL('../.data/pglite', import.meta.url)),
};
