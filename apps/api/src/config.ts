import { fileURLToPath } from 'node:url';

export const config = {
  port: Number(process.env.PORT ?? 3000),
  host: process.env.HOST ?? '127.0.0.1',
  /** Real Postgres when set; otherwise embedded PGlite under apps/api/.data/. */
  databaseUrl: process.env.DATABASE_URL || undefined,
  /** Shared secret for the deployed API; unset locally (no auth). */
  apiToken: process.env.API_TOKEN || undefined,
  /** GCS bucket for note audio; unset = in-memory store (dev, tests). */
  notesBucket: process.env.NOTES_BUCKET || undefined,
  /** `fake` returns no chains (dev, tests); `vertex` calls Gemini on Vertex AI. */
  llmProvider: (process.env.LLM_PROVIDER ?? 'fake') as 'fake' | 'vertex',
  vertexProject: process.env.VERTEX_PROJECT || undefined,
  vertexLocation: process.env.VERTEX_LOCATION ?? 'global',
  llmModel: process.env.LLM_MODEL ?? 'gemini-3.5-flash',
  noteExtractLimit: Number(process.env.NOTE_EXTRACT_LIMIT ?? 10),
  llmMonthlyCalls: Number(process.env.LLM_MONTHLY_CALLS ?? 300),
  /** Watches enabled at once per owner. */
  watchMaxActive: Number(process.env.WATCH_MAX_ACTIVE ?? 20),
  watchMonthlySearches: Number(process.env.WATCH_MONTHLY_SEARCHES ?? 1000),
  watchMonthlyLlmCalls: Number(process.env.WATCH_MONTHLY_LLM_CALLS ?? 500),
  searchProvider: (process.env.SEARCH_PROVIDER ?? 'fake') as 'fake' | 'brave',
  braveApiKey: process.env.BRAVE_API_KEY || undefined,
  /** Watch summaries; independent of note extraction's `LLM_PROVIDER`. */
  watchLlmProvider: (process.env.WATCH_LLM_PROVIDER ?? 'fake') as 'fake' | 'vertex',
  watchLlmModel: process.env.WATCH_LLM_MODEL ?? 'gemini-3.5-flash-lite',
  weatherKitTeamId: process.env.WEATHERKIT_TEAM_ID || undefined,
  weatherKitServiceId: process.env.WEATHERKIT_SERVICE_ID || undefined,
  weatherKitKeyId: process.env.WEATHERKIT_KEY_ID || undefined,
  /** PEM; literal `\n` sequences are accepted for single-line env values. */
  weatherKitPrivateKey: process.env.WEATHERKIT_PRIVATE_KEY?.replace(/\\n/g, '\n') || undefined,
  /** Shared secret for the watch tick endpoint. */
  watchTickToken: process.env.WATCH_TICK_TOKEN || undefined,
  fxUrl: process.env.FX_URL ?? 'https://api.frankfurter.dev/v1/latest',
  dataDir: process.env.PGLITE_DIR ?? fileURLToPath(new URL('../.data/pglite', import.meta.url)),
};
