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
  forecast(lat: number, lng: number, at: Date): Promise<Forecast | null>;
}

export class FakeWeather implements Weather {
  readonly calls: { lat: number; lng: number; at: Date }[] = [];
  constructor(private result: Forecast | Error | null = null) {}
  async forecast(lat: number, lng: number, at: Date): Promise<Forecast | null> {
    this.calls.push({ lat, lng, at });
    if (this.result instanceof Error) throw this.result;
    return this.result && structuredClone(this.result);
  }
}
