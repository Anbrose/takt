import { hasGeo, type GeoPoint } from './types.ts';

export interface Money {
  amount: string;
  currency: string;
}

export interface PlanTask {
  id: string;
  lat: number | null;
  lng: number | null;
  durationMinutes: number | null;
  /** ISO instant, e.g. "2026-12-05T09:00:00+09:00" */
  startsAt: string | null;
  cost: Money | null;
  /** execution order */
  children: PlanTask[];
}

export interface Travel {
  minutes: number;
  estimated: boolean;
}
export type TravelFn = (from: GeoPoint, to: GeoPoint) => Travel;

export interface Slot {
  /** epoch ms, null when no anchor above or before it */
  start: number | null;
  end: number | null;
  /** own (leaf) or derived (parent); null = unknown */
  durationMinutes: number | null;
  /** travel inserted right before this task (0 when none) */
  travelBeforeMinutes: number;
  travelEstimated: boolean;
  /** > 0 when the chain arrives after this task's fixed startsAt */
  lateMinutes: number | null;
  /** some task before it in the chain has no duration */
  approximate: boolean;
}

const MIN = 60_000;

const own = (t: PlanTask): GeoPoint | null => (hasGeo(t) ? { lat: t.lat, lng: t.lng } : null);

/** Last located descendant, else its own place. */
export function exitPoint(t: PlanTask): GeoPoint | null {
  for (let i = t.children.length - 1; i >= 0; i--) {
    const p = exitPoint(t.children[i]!);
    if (p) return p;
  }
  return own(t);
}

/** First located descendant, else its own place. */
export function entryPoint(t: PlanTask): GeoPoint | null {
  for (const c of t.children) {
    const p = entryPoint(c);
    if (p) return p;
  }
  return own(t);
}

const samePoint = (a: GeoPoint, b: GeoPoint) => a.lat === b.lat && a.lng === b.lng;

interface Level {
  /** null when no child has a duration */
  durationMinutes: number | null;
  /** some task in the level has no duration, so whatever follows is approximate */
  unknown: boolean;
}

/** Pure: lays the tree out from `root.startsAt`, inserting `travel` between located tasks. */
export function schedule(root: PlanTask, travel: TravelFn): Map<string, Slot> {
  const slots = new Map<string, Slot>();

  const level = (parent: PlanTask, start: number | null, approximate: boolean): Level => {
    let cursor = start;
    let lastPoint = entryPoint(parent);
    let sum = 0;
    let known = false;
    let unknown = false;
    let first: Slot | null = null;
    let last: Slot | null = null;

    for (const c of parent.children) {
      const entry = entryPoint(c);
      let travelMinutes = 0;
      let estimated = false;
      if (entry && lastPoint && !samePoint(entry, lastPoint)) {
        const t = travel(lastPoint, entry);
        travelMinutes = t.minutes;
        estimated = t.estimated;
      }
      if (cursor !== null) cursor += travelMinutes * MIN;
      sum += travelMinutes;

      let begin = cursor;
      let late: number | null = null;
      if (c.startsAt) {
        const fixed = Date.parse(c.startsAt);
        if (cursor !== null && cursor > fixed) late = (cursor - fixed) / MIN;
        begin = fixed;
      }

      const approx = approximate || unknown;
      let duration: number | null;
      let inner = false;
      if (c.children.length > 0) {
        const sub = level(c, begin, approx);
        duration = sub.durationMinutes;
        inner = sub.unknown;
      } else {
        duration = c.durationMinutes;
        inner = duration === null;
      }
      if (duration !== null) known = true;
      if (inner) unknown = true;

      const end = begin === null ? null : begin + (duration ?? 0) * MIN;
      const slot: Slot = {
        start: begin,
        end,
        durationMinutes: duration,
        travelBeforeMinutes: travelMinutes,
        travelEstimated: estimated,
        lateMinutes: late,
        approximate: approx,
      };
      slots.set(c.id, slot);
      first ??= slot;
      last = slot;
      sum += duration ?? 0;
      cursor = end;
      lastPoint = exitPoint(c) ?? lastPoint;
    }

    if (!first || !last || !known) return { durationMinutes: null, unknown: true };
    const absolute = first.start !== null && last.end !== null;
    return { durationMinutes: absolute ? (last.end! - first.start!) / MIN : sum, unknown };
  };

  const start = root.startsAt ? Date.parse(root.startsAt) : null;
  const durationMinutes = root.children.length > 0 ? level(root, start, false).durationMinutes : root.durationMinutes;
  slots.set(root.id, {
    start,
    end: start === null ? null : start + (durationMinutes ?? 0) * MIN,
    durationMinutes,
    travelBeforeMinutes: 0,
    travelEstimated: false,
    lateMinutes: null,
    approximate: false,
  });
  return slots;
}
