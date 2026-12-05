import { describe, expect, it } from 'vitest';
import type { TaskNode } from '@takt/core';
import type { Loaded } from '../src/services/tree.ts';
import {
  cacheKey,
  countryOfTimeZone,
  isWindowOpen,
  keepEarlier,
  LEAD_MS,
  monthOf,
  nextCheckAt,
  presetKeywords,
  weatherInRange,
} from '../src/services/watch-rules.ts';

const S = new Date('2026-12-20T01:00:00Z');

const node = (id: string, place: string | null, children: TaskNode[] = []): TaskNode => ({
  id,
  name: id,
  short: '',
  place: place ?? '',
  address: '',
  lat: null,
  lng: null,
  completed: false,
  skipped: false,
  prerequisites: [],
  children,
});
const loaded = (n: TaskNode): Loaded => ({ row: {} as Loaded['row'], node: n, parent: null });

describe('watch rules', () => {
  it('LEAD_MS', () => {
    expect(LEAD_MS).toEqual({ '1h': 3_600_000, '1d': 86_400_000, '1m': 30 * 86_400_000 });
  });

  it('nextCheckAt', () => {
    expect(nextCheckAt(new Date('2026-11-01T00:00Z'), S, '1d', false)).toEqual(new Date('2026-12-19T01:00:00Z'));
    expect(nextCheckAt(new Date('2026-12-01T00:00Z'), S, '1m', false)).toEqual(new Date('2026-12-02T00:00Z'));
    expect(nextCheckAt(new Date('2026-12-17T00:00Z'), S, '1m', false)).toEqual(new Date('2026-12-17T06:00Z'));
    expect(nextCheckAt(new Date('2026-12-19T12:00Z'), S, '1m', false)).toEqual(new Date('2026-12-19T13:00Z'));
    expect(nextCheckAt(new Date('2026-12-20T00:50Z'), S, '1h', false)).toEqual(new Date('2026-12-20T01:00Z'));
    expect(nextCheckAt(S, S, '1d', false)).toBeNull();
    expect(nextCheckAt(new Date('2026-12-19T12:00Z'), null, '1d', false)).toBeNull();
    expect(nextCheckAt(new Date('2026-12-19T12:00Z'), S, '1d', true)).toBeNull();
  });

  it('isWindowOpen and keepEarlier', () => {
    const inWindow = new Date('2026-12-17T00:00Z');
    expect(isWindowOpen(inWindow, S, '1m')).toBe(true);
    expect(isWindowOpen(inWindow, S, '1d')).toBe(false);
    expect(isWindowOpen(new Date('2026-12-19T01:00Z'), S, '1d')).toBe(true);
    const soon = new Date('2026-12-17T00:05Z');
    const late = new Date('2026-12-18T00:00Z');
    // Inside the window: the earlier of stored and computed (17T06:00).
    expect(keepEarlier(inWindow, S, '1m', false, soon)).toEqual(soon);
    expect(keepEarlier(inWindow, S, '1m', false, late)).toEqual(new Date('2026-12-17T06:00Z'));
    expect(keepEarlier(inWindow, S, '1m', false, null)).toEqual(new Date('2026-12-17T06:00Z'));
    // Outside the window: the window's opening, never an earlier stored check.
    expect(keepEarlier(inWindow, S, '1d', false, soon)).toEqual(new Date('2026-12-19T01:00Z'));
    // Nothing left to watch: null wins.
    expect(keepEarlier(inWindow, S, '1m', true, soon)).toBeNull();
    expect(keepEarlier(inWindow, null, '1m', false, soon)).toBeNull();
  });

  it('presetKeywords', () => {
    const stop = loaded(node('stop', null, [node('a', '浅草寺'), node('b', '晴空塔'), node('c', ' 浅草寺 ')]));
    expect(presetKeywords(stop)).toEqual(['浅草寺', '晴空塔', '天气']);
    expect(presetKeywords(loaded(node('leaf', '')))).toEqual([]);
  });

  it('cacheKey, weatherInRange, monthOf', () => {
    expect(cacheKey(' Ｏsaka ')).toBe('osaka');
    expect(weatherInRange(new Date('2026-12-10T01:00Z'), S)).toBe(true);
    expect(weatherInRange(new Date('2026-12-09T23:00Z'), S)).toBe(false);
    expect(monthOf(new Date('2026-12-31T23:59:59Z'))).toBe('2026-12');
  });

  it('countryOfTimeZone', () => {
    expect(countryOfTimeZone('Asia/Tokyo')).toBe('JP');
    expect(countryOfTimeZone('Asia/Shanghai')).toBe('CN');
    expect(countryOfTimeZone('Asia/Hong_Kong')).toBe('HK');
    expect(countryOfTimeZone('Asia/Taipei')).toBe('TW');
    expect(countryOfTimeZone('Asia/Seoul')).toBe('KR');
    expect(countryOfTimeZone('Asia/Singapore')).toBe('SG');
    expect(countryOfTimeZone('Australia/Sydney')).toBe('AU');
    expect(countryOfTimeZone('Australia/Perth')).toBe('AU');
    expect(countryOfTimeZone('Europe/London')).toBe('GB');
    expect(countryOfTimeZone('America/New_York')).toBe('US');
    expect(countryOfTimeZone('America/Los_Angeles')).toBe('US');
    expect(countryOfTimeZone('Europe/Paris')).toBeNull();
    expect(countryOfTimeZone('UTC')).toBeNull();
  });
});
