// Golden cases in @takt/fixtures/schedule.json are shared with the Swift port.
import { describe, expect, it } from 'vitest';
import fixture from '@takt/fixtures/schedule.json' with { type: 'json' };
import { costTotals, formatMinutes, formatMoney, schedule, type PlanTask, type Rates, type TravelFn } from '../src/index.ts';

function pointIds(tree: PlanTask): Map<string, string> {
  const ids = new Map<string, string>();
  const walk = (t: PlanTask) => {
    if (t.lat !== null && t.lng !== null && !ids.has(`${t.lat},${t.lng}`)) ids.set(`${t.lat},${t.lng}`, t.id);
    t.children.forEach(walk);
  };
  walk(tree);
  return ids;
}

function travelFn(tree: PlanTask, table: Record<string, { minutes: number; estimated: boolean }>): TravelFn {
  const ids = pointIds(tree);
  return (a, b) => {
    const x = ids.get(`${a.lat},${a.lng}`)!;
    const y = ids.get(`${b.lat},${b.lng}`)!;
    return table[`${x}|${y}`] ?? table[`${y}|${x}`] ?? { minutes: 0, estimated: false };
  };
}

describe('schedule (golden)', () => {
  it.each(fixture.schedule.map((c) => [c.name, c] as const))('%s', (_, c) => {
    const tree = c.tree as PlanTask;
    const slots = schedule(tree, travelFn(tree, c.travel as Record<string, { minutes: number; estimated: boolean }>));
    for (const [id, want] of Object.entries(c.expected as unknown as Record<string, Record<string, unknown>>)) {
      const slot = slots.get(id)!;
      expect(slot, id).toBeDefined();
      const { start, end, ...rest } = want;
      if (start !== undefined) expect(slot.start === null ? null : new Date(slot.start).toISOString(), `${id}.start`).toBe(start);
      if (end !== undefined) expect(slot.end === null ? null : new Date(slot.end).toISOString(), `${id}.end`).toBe(end);
      expect(slot, id).toMatchObject(rest);
    }
  });
});

describe('cost (golden)', () => {
  it.each(fixture.cost.map((c) => [c.name, c] as const))('%s', (_, c) => {
    const totals = costTotals(c.tree as PlanTask, c.currency, c.rates as Rates | null);
    for (const [id, want] of Object.entries(c.expected)) {
      expect(totals.get(id)!.amount, id).toBeCloseTo(want.amount, 9);
      expect(totals.get(id)!.unconverted, id).toEqual(want.unconverted);
    }
  });
});

describe('format (golden)', () => {
  it.each(fixture.format.minutes.map((c) => [c.min, c.text] as const))('formatMinutes(%d) = %s', (min, text) => {
    expect(formatMinutes(min)).toBe(text);
  });
  it.each(fixture.format.money.map((c) => [`${c.amount} ${c.currency} home ${c.home}`, c] as const))('formatMoney %s', (_, c) => {
    expect(formatMoney(c.amount, c.currency, c.home)).toBe(c.text);
  });
});
