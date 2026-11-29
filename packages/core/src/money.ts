import type { Money, PlanTask } from './schedule.ts';

/** 1 `base` = `rates[X]` X; `rates[base]` = 1. */
export interface Rates {
  base: string;
  date: string;
  rates: Record<string, number>;
}

export interface CostTotal {
  amount: number;
  unconverted: Money[];
}

/** null = the currency is not supported by `rates`. */
export function convert(m: Money, to: string, rates: Rates): number | null {
  const amount = Number(m.amount);
  if (m.currency === to) return amount;
  const rate = (code: string) => rates.rates[code] ?? (code === rates.base ? 1 : undefined);
  const from = rate(m.currency);
  const target = rate(to);
  if (from === undefined || target === undefined || from === 0) return null;
  return (amount / from) * target;
}

/** Own cost plus all descendants', in `currency`. Costs that cannot be converted are listed, not added. */
export function costTotals(root: PlanTask, currency: string, rates: Rates | null): Map<string, CostTotal> {
  const out = new Map<string, CostTotal>();
  const walk = (t: PlanTask): CostTotal => {
    const total: CostTotal = { amount: 0, unconverted: [] };
    if (t.cost) {
      const v = rates ? convert(t.cost, currency, rates) : t.cost.currency === currency ? Number(t.cost.amount) : null;
      if (v === null) total.unconverted.push(t.cost);
      else total.amount += v;
    }
    for (const child of t.children) {
      const c = walk(child);
      total.amount += c.amount;
      total.unconverted.push(...c.unconverted);
    }
    out.set(t.id, total);
    return total;
  };
  walk(root);
  return out;
}

/** "40 分" | "2 小时" | "1 小时 20 分" */
export function formatMinutes(min: number): string {
  if (min < 60) return `${min} 分`;
  const h = Math.floor(min / 60);
  const m = min % 60;
  return m === 0 ? `${h} 小时` : `${h} 小时 ${m} 分`;
}

const SYMBOLS: Record<string, string> = { CNY: '¥', JPY: '¥', USD: '$', EUR: '€', GBP: '£', HKD: 'HK$', KRW: '₩' };
const NO_DECIMALS = new Set(['JPY', 'KRW']);

/** Symbol only when `currency` is the home currency; otherwise "<CODE> <amount>". */
export function formatMoney(amount: number, currency: string, home: string): string {
  const fixed = Math.abs(amount).toFixed(NO_DECIMALS.has(currency) ? 0 : 2);
  const [int = '0', frac] = fixed.split('.');
  const grouped = int.replace(/\B(?=(\d{3})+$)/g, ',');
  const body = frac && frac !== '00' ? `${grouped}.${frac}` : grouped;
  const sign = amount < 0 && Number(fixed) !== 0 ? '-' : '';
  const symbol = currency === home ? SYMBOLS[currency] : undefined;
  return symbol ? `${sign}${symbol}${body}` : `${sign}${currency} ${body}`;
}
