import { generateKeyPairSync, verify } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { BraveSearcher } from '../src/watch/brave-search.ts';
import { VertexSummarizer } from '../src/watch/vertex-summarizer.ts';
import { WeatherKit, signJwt } from '../src/watch/weatherkit.ts';

const fixture = (n: string) => JSON.parse(readFileSync(new URL(`./fixtures/${n}`, import.meta.url), 'utf8'));
const stubFetch = (body: unknown) => {
  const f = vi.fn(async () => new Response(JSON.stringify(body), { status: 200 }));
  vi.stubGlobal('fetch', f);
  return f;
};
afterEach(() => vi.unstubAllGlobals());

describe('BraveSearcher', () => {
  it('maps results and nulls a missing page_age', async () => {
    const f = stubFetch(fixture('brave-news.json'));
    const hits = await new BraveSearcher('k').search('京都 祇園祭', 'pd');
    expect(hits).toEqual([
      {
        url: 'https://www.example-news.jp/a/1',
        title: '祇園祭 山鉾巡行は予定通り実施',
        snippet: '京都市は17日の山鉾巡行を予定通り行うと発表した。',
        source: 'www.example-news.jp',
        publishedAt: '2026-07-17T01:20:00',
      },
      {
        url: 'https://kyoto.example.org/traffic',
        title: '京都駅周辺で交通規制',
        snippet: '四条通などで終日交通規制。',
        source: 'kyoto.example.org',
        publishedAt: null,
      },
    ]);
    const [url, init] = f.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toContain('https://api.search.brave.com/res/v1/news/search?');
    expect(url).toContain('count=10');
    expect(url).toContain('freshness=pd');
    expect((init.headers as Record<string, string>)['X-Subscription-Token']).toBe('k');
  });

  it('drops a malformed hit instead of failing the whole search', async () => {
    stubFetch(fixture('brave-news-bad.json'));
    const hits = await new BraveSearcher('k').search('大阪', 'pd');
    expect(hits).toEqual([
      {
        url: 'https://osaka.example.jp/n/1',
        title: '大阪城公園 夜間閉園',
        snippet: '',
        source: 'osaka.example.jp',
        publishedAt: null,
      },
    ]);
  });
});

describe('WeatherKit', () => {
  const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'P-256' });
  const pem = privateKey.export({ type: 'pkcs8', format: 'pem' }) as string;
  const creds = { teamId: 'TEAM', serviceId: 'com.x.svc', keyId: 'KEY1', privateKey: pem };
  const at = new Date('2026-07-17T02:30:00Z');

  it('signs an ES256 JWT with kid and id headers', () => {
    const { token, expMs } = signJwt(creds, Date.UTC(2026, 6, 17));
    const [h, p, s] = token.split('.') as [string, string, string];
    expect(JSON.parse(Buffer.from(h, 'base64url').toString())).toEqual({
      alg: 'ES256',
      kid: 'KEY1',
      id: 'TEAM.com.x.svc',
    });
    const claims = JSON.parse(Buffer.from(p, 'base64url').toString());
    expect(claims).toMatchObject({ iss: 'TEAM', sub: 'com.x.svc' });
    expect(claims.exp * 1000).toBe(expMs);
    expect(expMs - Date.UTC(2026, 6, 17)).toBe(3_600_000);
    const ok = verify('SHA256', Buffer.from(`${h}.${p}`), { key: publicKey, dsaEncoding: 'ieee-p1363' }, Buffer.from(s, 'base64url'));
    expect(ok).toBe(true);
  });

  it('picks the hour containing `at`, maps alerts, and caches the JWT', async () => {
    const f = stubFetch(fixture('weatherkit.json'));
    const wk = new WeatherKit(creds, () => new Date('2026-07-17T00:00:00Z'));
    const fc = await wk.forecast(35.01, 135.77, at, 'JP');
    expect(fc).toEqual({
      at: '2026-07-17T02:00:00Z',
      temperatureC: 28.4,
      precipitationChance: 0.7,
      conditionCode: 'Rain',
      attributionUrl: 'https://developer.apple.com/weatherkit/data-source-attribution/',
      alerts: [
        {
          id: 'alert-1',
          summary: '大雨注意報',
          detailsUrl: 'https://example.jma.go.jp/alert/1',
          source: '気象庁',
          issuedAt: '2026-07-17T00:30:00Z',
        },
      ],
    });
    const url = (f.mock.calls[0] as unknown as [string])[0];
    expect(url).toContain('/api/v1/weather/zh/35.01/135.77?');
    expect(decodeURIComponent(url)).toContain('countryCode=JP');
    expect(decodeURIComponent(url)).toContain('weatherAlerts');
    expect(decodeURIComponent(url)).toContain('hourlyStart=2026-07-17T02:00:00Z');
    expect(decodeURIComponent(url)).toContain('hourlyEnd=2026-07-17T03:00:00Z');
    await wk.forecast(35.01, 135.77, at, 'JP');
    const auth = (i: number) => ((f.mock.calls[i] as unknown as [string, RequestInit])[1].headers as Record<string, string>).Authorization;
    expect(auth(1)).toBe(auth(0));
  });

  it('omits alerts and countryCode when the country is unknown', async () => {
    const f = stubFetch(fixture('weatherkit.json'));
    const fc = await new WeatherKit(creds).forecast(35.01, 135.77, at, null);
    const url = decodeURIComponent((f.mock.calls[0] as unknown as [string])[0]);
    expect(url).not.toContain('countryCode');
    expect(url).not.toContain('weatherAlerts');
    expect(fc?.alerts).toEqual([]);
    expect(fc?.conditionCode).toBe('Rain');
  });

  it('returns null when no hour covers `at`', async () => {
    stubFetch(fixture('weatherkit.json'));
    const wk = new WeatherKit(creds);
    expect(await wk.forecast(35.01, 135.77, new Date('2026-07-17T09:00:00Z'), 'JP')).toBeNull();
  });
});

describe('VertexSummarizer', () => {
  it('drops out-of-range and duplicate indexes', async () => {
    const generateContent = vi.fn(async () => ({
      text: JSON.stringify({
        items: [
          { index: 1, summary: 'b' },
          { index: 5, summary: 'x' },
          { index: 1, summary: 'dup' },
          { index: 0, summary: 'a' },
        ],
      }),
    }));
    const s = new VertexSummarizer(
      { project: 'p', location: 'l', model: 'm' },
      { models: { generateContent } } as never,
    );
    const hit = { url: 'u', title: 't', snippet: 's', source: 'src', publishedAt: null, keyword: 'k' };
    const out = await s.summarize({
      task: { name: 'n', place: 'p', startsAtLocal: '2026-07-17 10:00' },
      hits: [hit, hit],
    });
    expect(out).toEqual([
      { index: 1, summary: 'b' },
      { index: 0, summary: 'a' },
    ]);
    const [req] = generateContent.mock.calls[0] as unknown as [{ config: { abortSignal?: AbortSignal } }];
    expect(req.config.abortSignal).toBeInstanceOf(AbortSignal);
  });
});
