import { getPref, setPref } from './prefs';

/**
 * "Send the link again" stays hidden after a confirmation email goes out (founder 2026-12-22),
 * so nobody taps it by mistake and uses up the email limit. First minute: no mention of it.
 * Second minute: a countdown. After two minutes: the button. Each new email restarts the wait.
 */
export const RESEND_QUIET_MS = 60_000;
export const RESEND_WAIT_MS = 120_000;

export type ResendState = { phase: 'quiet' | 'countdown' | 'ready'; secondsLeft: number };

/** `sentAt` null = no email known to have been sent from this phone, so nothing to wait for. */
export function resendState(sentAt: number | null, now: number): ResendState {
  const passed = sentAt === null ? RESEND_WAIT_MS : now - sentAt;
  // passed < 0: the phone's clock was moved back; never leave the person stuck without the button
  if (passed < 0 || passed >= RESEND_WAIT_MS) return { phase: 'ready', secondsLeft: 0 };
  return {
    phase: passed < RESEND_QUIET_MS ? 'quiet' : 'countdown',
    secondsLeft: Math.ceil((RESEND_WAIT_MS - passed) / 1000),
  };
}

const PREF = 'verifySent';
let last: { email: string; at: number } | null = null;

/** Remember when the email went out, also across an app restart. */
export async function markVerifySent(email: string, at = Date.now()): Promise<void> {
  last = { email, at };
  await setPref(PREF, JSON.stringify(last));
}

export async function verifySentAt(email: string): Promise<number | null> {
  if (last?.email === email) return last.at;
  try {
    const saved = JSON.parse((await getPref(PREF)) ?? 'null') as typeof last;
    return saved?.email === email && typeof saved.at === 'number' ? saved.at : null;
  } catch {
    return null;
  }
}
