import { createSign } from 'node:crypto';
import type { Forecast, Weather } from './weather.ts';

export const ATTRIBUTION_URL = 'https://developer.apple.com/weatherkit/data-source-attribution/';
const HOUR = 3_600_000;

export interface WeatherKitCreds {
  teamId: string;
  serviceId: string;
  keyId: string;
  /** PEM, PKCS#8 EC P-256. */
  privateKey: string;
}

const b64 = (v: object | Buffer) =>
  (Buffer.isBuffer(v) ? v : Buffer.from(JSON.stringify(v))).toString('base64url');

export function signJwt(c: WeatherKitCreds, nowMs: number): { token: string; expMs: number } {
  const iat = Math.floor(nowMs / 1000);
  const exp = iat + 3600;
  const head = b64({ alg: 'ES256', kid: c.keyId, id: `${c.teamId}.${c.serviceId}` });
  const body = b64({ iss: c.teamId, sub: c.serviceId, iat, exp });
  const sig = createSign('SHA256').update(`${head}.${body}`).sign({ key: c.privateKey, dsaEncoding: 'ieee-p1363' });
  return { token: `${head}.${body}.${b64(sig)}`, expMs: exp * 1000 };
}

interface HourlyForecast {
  forecastStart: string;
  temperature: number;
  precipitationChance: number;
  conditionCode: string;
}
interface WkAlert {
  id: string;
  description: string;
  detailsUrl: string;
  source: string;
  issuedTime?: string;
}

export class WeatherKit implements Weather {
  private jwt: { token: string; expMs: number } | null = null;
  constructor(
    private readonly creds: WeatherKitCreds,
    private readonly now: () => Date = () => new Date(),
  ) {}

  private token(): string {
    const t = this.now().getTime();
    if (!this.jwt || t >= this.jwt.expMs - 5 * 60_000) this.jwt = signJwt(this.creds, t);
    return this.jwt.token;
  }

  async forecast(lat: number, lng: number, at: Date, countryCode: string | null): Promise<Forecast | null> {
    const start = new Date(Math.floor(at.getTime() / HOUR) * HOUR);
    const end = new Date(start.getTime() + HOUR);
    const q = new URLSearchParams({
      dataSets: countryCode ? 'forecastHourly,weatherAlerts' : 'forecastHourly',
      hourlyStart: start.toISOString().replace('.000Z', 'Z'),
      hourlyEnd: end.toISOString().replace('.000Z', 'Z'),
    });
    if (countryCode) q.set('countryCode', countryCode);
    const res = await fetch(`https://weatherkit.apple.com/api/v1/weather/zh/${lat}/${lng}?${q}`, {
      headers: { Authorization: `Bearer ${this.token()}` },
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) throw new Error(`WeatherKit failed: ${res.status}`);
    const body = (await res.json()) as {
      forecastHourly?: { hours?: HourlyForecast[] };
      weatherAlerts?: { alerts?: WkAlert[] };
    };
    const hour = (body.forecastHourly?.hours ?? []).find((h) => {
      const t = Date.parse(h.forecastStart);
      return t <= at.getTime() && at.getTime() < t + HOUR;
    });
    if (!hour) return null;
    return {
      at: hour.forecastStart,
      temperatureC: hour.temperature,
      precipitationChance: hour.precipitationChance,
      conditionCode: hour.conditionCode,
      attributionUrl: ATTRIBUTION_URL,
      alerts: (countryCode ? (body.weatherAlerts?.alerts ?? []) : []).map((a) => ({
        id: a.id,
        summary: a.description,
        detailsUrl: a.detailsUrl,
        source: a.source,
        issuedAt: a.issuedTime ?? null,
      })),
    };
  }
}
