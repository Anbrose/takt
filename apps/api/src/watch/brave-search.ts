import type { SearchHit, Searcher } from './search.ts';

const ENDPOINT = 'https://api.search.brave.com/res/v1/news/search';

interface BraveResult {
  url?: string;
  title?: string;
  description?: string;
  page_age?: string;
  meta_url?: { hostname?: string };
}

/** Brave Search news endpoint. */
export class BraveSearcher implements Searcher {
  constructor(private readonly apiKey: string) {}

  async search(query: string, freshness: 'pd' | 'pw'): Promise<SearchHit[]> {
    const url = `${ENDPOINT}?${new URLSearchParams({ q: query, count: '10', freshness })}`;
    const res = await fetch(url, {
      headers: { 'X-Subscription-Token': this.apiKey, Accept: 'application/json' },
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) throw new Error(`Brave search failed: ${res.status}`);
    const body = (await res.json()) as { results?: BraveResult[] };
    // One malformed result (no url, unparseable url) is dropped, never fails the paid search.
    return (body.results ?? []).slice(0, 10).flatMap((r) => {
      try {
        const url = r.url ?? '';
        const host = new URL(url).hostname;
        return [
          {
            url,
            title: r.title ?? '',
            snippet: r.description ?? '',
            source: r.meta_url?.hostname || host,
            publishedAt: r.page_age ?? null,
          },
        ];
      } catch {
        return [];
      }
    });
  }
}
