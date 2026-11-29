export interface Forecast {
  at: string;
  temperatureC: number;
  precipitationChance: number;
  conditionCode: string;
  attributionUrl: string;
  alerts: { id: string; summary: string; detailsUrl: string; source: string; issuedAt: string | null }[];
}

export interface Weather {
  /** `null` = no hourly data for `at`. */
  /** `countryCode` (ISO 3166 alpha-2) is required for alerts; null = forecast only. */
  forecast(lat: number, lng: number, at: Date, countryCode: string | null): Promise<Forecast | null>;
}

export class FakeWeather implements Weather {
  readonly calls: { lat: number; lng: number; at: Date; countryCode: string | null }[] = [];
  constructor(private result: Forecast | Error | null = null) {}
  async forecast(lat: number, lng: number, at: Date, countryCode: string | null): Promise<Forecast | null> {
    this.calls.push({ lat, lng, at, countryCode });
    if (this.result instanceof Error) throw this.result;
    return this.result && structuredClone(this.result);
  }
}
