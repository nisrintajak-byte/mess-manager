import { markVerifySent, resendState, verifySentAt } from '../resendTimer';

jest.mock('../prefs', () => {
  const store: Record<string, string> = {};
  return {
    getPref: async (k: string) => store[k] ?? null,
    setPref: async (k: string, v: string) => void (store[k] = v),
  };
});

const T = 1_000_000_000;

test('no resend in the first minute, countdown in the second, button after two', () => {
  expect(resendState(T, T).phase).toBe('quiet');
  expect(resendState(T, T + 59_999).phase).toBe('quiet');
  expect(resendState(T, T + 60_000)).toEqual({ phase: 'countdown', secondsLeft: 60 });
  expect(resendState(T, T + 119_500)).toEqual({ phase: 'countdown', secondsLeft: 1 });
  expect(resendState(T, T + 120_000)).toEqual({ phase: 'ready', secondsLeft: 0 });
});

test('never stuck: no known email, or the clock moved back', () => {
  expect(resendState(null, T).phase).toBe('ready');
  expect(resendState(T, T - 5_000).phase).toBe('ready');
});

test('remembers the time per email, and a new email restarts the wait', async () => {
  await markVerifySent('a@x.com', T);
  expect(await verifySentAt('a@x.com')).toBe(T);
  expect(await verifySentAt('b@x.com')).toBeNull();
  await markVerifySent('a@x.com', T + 130_000);
  expect(resendState(await verifySentAt('a@x.com'), T + 131_000).phase).toBe('quiet');
});
