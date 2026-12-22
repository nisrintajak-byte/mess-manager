import { budgetDatesOk, budgetNumbers, daysBetween, monthRange } from '../budget';

const month = { starts_on: '2026-12-01', ends_on: '2026-12-31' };

describe('budgetNumbers', () => {
  test('on track: remaining ÷ days left, today included', () => {
    const n = budgetNumbers({ ...month, amount: 310000, extra: 0, spent: 100000 }, '2026-12-11');
    expect(n).toMatchObject({
      status: 'on_track',
      remaining: 210000,
      percent: 32,
      daysTotal: 31,
      daysElapsed: 11,
      daysLeft: 21,
      daily: 10000,
      daysShort: 0,
    });
  });

  test('10% buffer: exactly 1.1 × the ideal pace is still on track, one more unit is not', () => {
    // ideal 10000 a day; 10 days × 11000 = 110000
    expect(budgetNumbers({ ...month, amount: 310000, extra: 0, spent: 110000 }, '2026-12-10').status).toBe(
      'on_track',
    );
    const n = budgetNumbers({ ...month, amount: 310000, extra: 0, spent: 110001 }, '2026-12-10');
    expect(n.status).toBe('at_risk');
    expect(n.daysShort).toBe(3); // the money lasts 28 full days of 31
    expect(n.projected).toBe(341003);
  });

  test('used up or crossed = over; nothing left to spend per day', () => {
    expect(budgetNumbers({ ...month, amount: 5000, extra: 0, spent: 5000 }, '2026-12-31')).toMatchObject({
      status: 'over',
      remaining: 0,
      daily: 0,
      daysLeft: 1,
    });
    expect(budgetNumbers({ ...month, amount: 5000, extra: 0, spent: 6000 }, '2026-12-05')).toMatchObject({
      status: 'over',
      remaining: -1000,
      percent: 120,
      daily: 0,
    });
  });

  test('nothing spent, or only a correction in my favour', () => {
    expect(budgetNumbers({ ...month, amount: 31000, extra: 0, spent: 0 }, '2026-12-01')).toMatchObject({
      status: 'on_track',
      percent: 0,
      daily: 1000,
      projected: 0,
      daysShort: 0,
    });
    expect(budgetNumbers({ ...month, amount: 31000, extra: 0, spent: -500 }, '2026-12-01').percent).toBe(0);
  });

  test('started mid-month: only the days from then on count', () => {
    const n = budgetNumbers(
      { starts_on: '2026-12-15', ends_on: '2026-12-31', amount: 17000, extra: 0, spent: 0 },
      '2026-12-15',
    );
    expect(n).toMatchObject({ daysTotal: 17, daysElapsed: 1, daysLeft: 17, daily: 1000 });
  });
});

test('money added for this month counts in every number', () => {
  const b = { ...month, amount: 500000, extra: 300000, spent: 700000 };
  expect(budgetNumbers(b, '2026-12-22')).toMatchObject({ remaining: 100000, percent: 88, daily: 10000 });
  expect(budgetNumbers({ ...b, extra: 0 }, '2026-12-22')).toMatchObject({
    status: 'over',
    remaining: -200000,
  });
});

test('month range and days', () => {
  expect(monthRange('2028-02-10')).toEqual({ from: '2028-02-01', to: '2028-02-29' });
  expect(monthRange('2026-12-31')).toEqual({ from: '2026-12-01', to: '2026-12-31' });
  expect(daysBetween('2026-12-31', '2027-01-01')).toBe(2);
});

test('budget dates must include today and stay within 62 days', () => {
  expect(budgetDatesOk('2026-12-01', '2026-12-31', '2026-12-22')).toBe(true);
  expect(budgetDatesOk('2026-12-23', '2026-12-31', '2026-12-22')).toBe(false);
  expect(budgetDatesOk('2026-12-01', '2026-12-21', '2026-12-22')).toBe(false);
  expect(budgetDatesOk('2026-11-01', '2027-01-01', '2026-12-22')).toBe(true);
  expect(budgetDatesOk('2026-11-01', '2027-01-02', '2026-12-22')).toBe(false);
  expect(budgetDatesOk('', '2026-12-31', '2026-12-22')).toBe(false);
});
