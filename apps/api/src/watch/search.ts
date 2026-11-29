/** One web search hit as cached. */
export interface SearchHit {
  url: string;
  title: string;
  snippet: string;
  source: string;
  publishedAt: string | null;
}

export interface Searcher {
  /** At most 10 hits; `pd` = past day, `pw` = past week. */
  search(query: string, freshness: 'pd' | 'pw'): Promise<SearchHit[]>;
}

export class FakeSearcher implements Searcher {
  readonly calls: { query: string; freshness: 'pd' | 'pw' }[] = [];
  constructor(private hits: SearchHit[] | Error = []) {}
  async search(query: string, freshness: 'pd' | 'pw'): Promise<SearchHit[]> {
    this.calls.push({ query, freshness });
    if (this.hits instanceof Error) throw this.hits;
    return structuredClone(this.hits);
  }
}
