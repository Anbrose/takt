import type { z } from 'zod';
import type { WatchLead as WatchLeadSchema } from '@takt/contract';
import type { TaskNode } from '@takt/core';
import type { Loaded } from './tree.ts';

/** Scheduling treats a skipped step (or one below a skipped stage) like a completed one. */
export const isDone = (l: Loaded) => l.node.completed || l.node.skipped;

type WatchLead = z.infer<typeof WatchLeadSchema>;

const HOUR = 3_600_000;
const DAY = 24 * HOUR;

export const LEAD_MS: Record<WatchLead, number> = { '1h': HOUR, '1d': DAY, '1m': 30 * DAY };

/**
 * When to check next: null if there is nothing left to watch, else the start of the window or the next
 * poll. `done` = the step is completed or skipped, or its run is finished.
 */
export function nextCheckAt(now: Date, startsAt: Date | null, lead: WatchLead, done: boolean): Date | null {
  if (!startsAt || done || startsAt <= now) return null;
  const opens = startsAt.getTime() - LEAD_MS[lead];
  if (now.getTime() < opens) return new Date(opens);
  const left = startsAt.getTime() - now.getTime();
  const interval = left > 7 * DAY ? DAY : left > DAY ? 6 * HOUR : left > HOUR ? HOUR : 15 * 60_000;
  return new Date(Math.min(now.getTime() + interval, startsAt.getTime()));
}

/** The lead window has opened (now >= startsAt - lead). Says nothing about startsAt having passed. */
export function isWindowOpen(now: Date, startsAt: Date, lead: WatchLead): boolean {
  return now.getTime() >= startsAt.getTime() - LEAD_MS[lead];
}

/**
 * next_check_at after an edit, given the stored one: never postpones a check already scheduled inside
 * the window. Outside the window (or with nothing left to watch) it is simply the computed value, so a
 * check never runs before the window opens.
 */
export function keepEarlier(
  now: Date,
  startsAt: Date | null,
  lead: WatchLead,
  done: boolean,
  existing: Date | null,
): Date | null {
  const computed = nextCheckAt(now, startsAt, lead, done);
  if (computed === null || existing === null || !isWindowOpen(now, startsAt!, lead)) return computed;
  return existing < computed ? existing : computed;
}

/** Places of the task then its descendants (depth-first, position order), plus weather when any. */
export function presetKeywords(task: Loaded): string[] {
  const out: string[] = [];
  const walk = (n: TaskNode) => {
    const p = n.place.trim();
    if (p && !out.includes(p)) out.push(p);
    for (const c of n.children) walk(c);
  };
  walk(task.node);
  return out.length > 0 ? [...out, '天气'] : out;
}

export function weatherInRange(now: Date, startsAt: Date): boolean {
  return startsAt.getTime() - now.getTime() <= 10 * DAY;
}

export function monthOf(d: Date): string {
  return d.toISOString().slice(0, 7);
}

export function cacheKey(keyword: string): string {
  return keyword.normalize('NFKC').trim().toLowerCase();
}

const ZONE_COUNTRY: Record<string, string> = {
  'Asia/Tokyo': 'JP',
  'Asia/Shanghai': 'CN',
  'Asia/Hong_Kong': 'HK',
  'Asia/Taipei': 'TW',
  'Asia/Seoul': 'KR',
  'Asia/Singapore': 'SG',
  'Europe/London': 'GB',
  'America/New_York': 'US',
  'America/Chicago': 'US',
  'America/Denver': 'US',
  'America/Los_Angeles': 'US',
};

/** ISO 3166 alpha-2 country of an IANA zone, for weather alerts; null when unknown. */
export function countryOfTimeZone(tz: string): string | null {
  if (tz.startsWith('Australia/')) return 'AU';
  return ZONE_COUNTRY[tz] ?? null;
}
