import type { Budget } from './api';

/**
 * Idle Budget Mode (founder 2026-12-22). The server gives the budget and what was spent; the
 * numbers derived from "today" are worked out here. Amounts are integers in minor units.
 */
export type BudgetStatus = 'on_track' | 'at_risk' | 'over';

export interface BudgetNumbers {
  status: BudgetStatus;
  /** negative when over budget */
  remaining: number;
  /** 0–…, may pass 100 */
  percent: number;
  daysTotal: number;
  /** today included */
  daysElapsed: number;
  /** today included */
  daysLeft: number;
  /** safe to spend per day from today; 0 when nothing is left */
  daily: number;
  /** spending by the last day at this pace */
  projected: number;
  /** at this pace, how many days before the last day the money runs out (0 = it lasts) */
  daysShort: number;
}

const DAY = 86_400_000;
const utc = (iso: string) => Date.parse(`${iso}T00:00:00Z`);
/** Days from one YYYY-MM-DD to another, both included. */
export function daysBetween(from: string, to: string): number {
  return Math.round((utc(to) - utc(from)) / DAY) + 1;
}

/** The final budget: the amount set first plus what was added for these days. */
export const budgetTotal = (b: Pick<Budget, 'amount' | 'extra'>) => b.amount + b.extra;

export function budgetNumbers(
  b: Pick<Budget, 'amount' | 'extra' | 'spent' | 'starts_on' | 'ends_on'>,
  today: string,
): BudgetNumbers {
  const total = budgetTotal(b);
  const daysTotal = daysBetween(b.starts_on, b.ends_on);
  const daysElapsed = Math.min(Math.max(daysBetween(b.starts_on, today), 1), daysTotal);
  const daysLeft = daysTotal - daysElapsed + 1;
  const spent = Math.max(b.spent, 0);
  const remaining = total - b.spent;
  // average per day so far > ideal per day × 1.1 — multiplied out to stay in whole numbers
  const fast = spent * daysTotal * 10 > total * daysElapsed * 11;
  const status: BudgetStatus = remaining <= 0 ? 'over' : fast ? 'at_risk' : 'on_track';
  const lasts = spent > 0 ? Math.floor((total * daysElapsed) / spent) : daysTotal;
  return {
    status,
    remaining,
    percent: Math.round((spent * 100) / total),
    daysTotal,
    daysElapsed,
    daysLeft,
    daily: Math.max(Math.floor(remaining / daysLeft), 0),
    projected: Math.round((spent * daysTotal) / daysElapsed),
    daysShort: Math.max(daysTotal - lasts, 0),
  };
}

/** First and last day of the calendar month a date is in. */
export function monthRange(iso: string): { from: string; to: string } {
  const [y = 0, m = 1] = iso.split('-').map(Number);
  return { from: `${iso.slice(0, 7)}-01`, to: new Date(Date.UTC(y, m, 0)).toISOString().slice(0, 10) };
}

/** The server accepts a budget of at most 62 days that includes today. */
export function budgetDatesOk(from: string, to: string, today: string): boolean {
  return !!from && !!to && from <= today && to >= today && daysBetween(from, to) <= 62;
}
