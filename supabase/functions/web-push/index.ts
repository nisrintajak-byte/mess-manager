/**
 * web-push — sends one in-app notification to the user's browsers as a phone notification
 * (works with the site closed: Chrome on Android, desktop browsers; iPhone only for a site added
 * to the Home Screen). Called by the database for each new notification (x-worker-secret).
 * Text is written in the user's language from the same translations the app uses.
 * The VAPID private key is read from the database vault (web_push_vapid_key).
 */
import { createClient } from '@supabase/supabase-js';
import webpush from 'web-push';

import { RTL_LANGS, translator } from '../send-emails/i18n.ts';
import { minorToDecimal } from '../send-emails/report.ts';

export const VAPID_PUBLIC_KEY =
  'BNRRwCWd99HH-Wg5i9vDtXrn9lGUmBxelxp2fVdDKeA0VBfcY3z5ditTurTLpyesdnuwMcp3jGQZ-3QghQWa7FQ';
const VAPID_SUBJECT = 'https://tech.utplgroup.com/mess-manager/';

const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, {
  auth: { persistSession: false },
});

let vapidPrivate: string | null = null;
async function privateKey(): Promise<string> {
  if (!vapidPrivate) {
    const { data } = await db.rpc('web_push_vapid_key');
    vapidPrivate = (data as string | null) ?? '';
  }
  return vapidPrivate;
}

const str = (v: unknown) => (v === null || v === undefined ? '' : String(v));

function decimalsOf(currency: string): number {
  try {
    return (
      new Intl.NumberFormat('en', { style: 'currency', currency }).resolvedOptions().maximumFractionDigits ??
      2
    );
  } catch {
    return 2;
  }
}

/** Same wording as the in-app inbox (src/lib/notifText.ts). */
export function pushText(kind: string, p: Record<string, unknown>, lang: string) {
  const t = translator(lang);
  const cur = str(p.currency);
  const dec = typeof p.decimals === 'number' ? p.decimals : decimalsOf(cur);
  const money = (v: unknown) =>
    cur ? `${cur} ${minorToDecimal(Number(v) * (p.credit ? -1 : 1), dec)}` : str(v);
  const vars: Record<string, string> = {
    name: str(p.name),
    room: str(p.room),
    by: str(p.by),
    title: str(p.title),
    from: str(p.from),
    to: str(p.to),
    due: str(p.due),
    reason: str(p.reason),
    date: str(p.original_date),
    deleteOn: str(p.delete_on),
    count: str(p.count),
    amount: p.amount !== undefined ? money(p.amount) : '',
  };
  if (kind === 'settlement_generated') {
    const net = Number(p.net ?? 0);
    vars.result =
      net === 0
        ? t('settlement.even')
        : net < 0
          ? t('settlement.toPay', { amount: `${cur} ${minorToDecimal(-net, dec)}` })
          : t('settlement.toReceive', { amount: `${cur} ${minorToDecimal(net, dec)}` });
  }
  if (kind === 'auto_settle_changed') {
    const mode = str(p.mode);
    vars.mode = mode === 'off' ? t('auto.off') : t(`room.cycle_${mode}`);
  }
  if (kind === 'dispute_resolved') vars.outcome = t(`flag.s_${str(p.outcome)}`).toLowerCase();
  if (kind === 'dispute_raised') vars.reason = t(`flag.r_${str(p.reason)}`);
  const key = kind === 'settlement_generated' && p.auto === true ? 'settlement_auto' : kind;
  let body = t(`inbox.k_${key}`, vars);
  if (body === `inbox.k_${key}`) body = t('inbox.k_other');
  return { title: vars.room || t('app.name'), body, dir: RTL_LANGS.has(lang) ? 'rtl' : 'ltr', lang };
}

async function send(notificationId: string) {
  let { data: job, error } = await db.rpc('web_push_job', { p_notification: notificationId });
  if (error) {
    await new Promise((r) => setTimeout(r, 1000));
    ({ data: job, error } = await db.rpc('web_push_job', { p_notification: notificationId }));
  }
  if (error) console.warn(`web_push_job ${notificationId}: ${error.message}`);
  if (error || !job) return { sent: 0 };
  const msg = pushText(job.kind, job.payload ?? {}, job.language ?? 'en');
  const payload = JSON.stringify({
    ...msg,
    tag: notificationId,
    kind: job.kind,
    room_id: job.room_id,
    loud: job.loud === true,
    sticky: job.sticky === true,
  });
  const vapidDetails = {
    subject: VAPID_SUBJECT,
    publicKey: VAPID_PUBLIC_KEY,
    privateKey: await privateKey(),
  };
  let sent = 0;
  for (const sub of job.subscriptions as { endpoint: string; keys: { p256dh: string; auth: string } }[]) {
    try {
      const req = webpush.generateRequestDetails(sub, payload, { vapidDetails, TTL: 86400, urgency: 'high' });
      const res = await fetch(req.endpoint, { method: req.method, headers: req.headers, body: req.body });
      if (res.status === 404 || res.status === 410)
        await db.rpc('web_push_gone', { p_endpoint: sub.endpoint });
      else if (res.ok) sent++;
    } catch {
      // one broken browser must not stop the others
    }
  }
  const app = await sendToApp(notificationId, job, msg);
  return { sent, app };
}

/**
 * The phone app (Expo push → Firebase on Android). Every message carries its text, so Android
 * shows it by itself with the app closed. A settlement used to go as data only and the app had to
 * post it; a closed app never did (2026-12-31). The app still pins it when it is next opened.
 */
// deno-lint-ignore no-explicit-any
async function sendToApp(notificationId: string, job: any, msg: { title: string; body: string }) {
  const tokens = (job.expo_tokens ?? []) as string[];
  if (!tokens.length) return 0;
  const p = (job.payload ?? {}) as Record<string, unknown>;
  const data: Record<string, string> = { notification_id: notificationId, kind: str(job.kind) };
  for (const k of ['room_id', 'settlement_id', 'expense_id', 'need_id'])
    if (k === 'room_id' ? job.room_id : p[k]) data[k] = str(k === 'room_id' ? job.room_id : p[k]);
  const kind = str(job.kind);
  const messages = tokens.map((to) => ({
    to,
    title: msg.title,
    body: msg.body,
    data,
    priority: 'high',
    sound: job.loud === true ? 'need_alert.wav' : 'default',
    channelId:
      job.loud === true
        ? 'need_alert'
        : kind.startsWith('settlement') || kind.includes('payment')
          ? 'settlement'
          : 'default',
  }));
  // Projects with Expo "enhanced push security" need an access token (Edge Function secret).
  const expoToken = Deno.env.get('EXPO_ACCESS_TOKEN');
  const headers: Record<string, string> = { 'Content-Type': 'application/json', Accept: 'application/json' };
  if (expoToken) headers.Authorization = `Bearer ${expoToken}`;
  const errors: string[] = [];
  const receipts = new Map<string, string>(); // Expo ticket id → phone token
  let ok = 0;
  try {
    const res = await fetch('https://exp.host/--/api/v2/push/send', {
      method: 'POST',
      headers,
      body: JSON.stringify(messages),
    });
    const out = (await res.json().catch(() => ({}))) as {
      data?: { id?: string; status?: string; message?: string; details?: { error?: string } }[];
      errors?: { code?: string; message?: string }[];
    };
    if (!res.ok || out.errors?.length)
      errors.push(
        `http ${res.status}: ${(out.errors ?? []).map((e) => `${e.code} ${e.message}`).join('; ')}`,
      );
    for (const [i, ticket] of (Array.isArray(out.data) ? out.data : []).entries()) {
      if (ticket.status === 'ok') {
        ok++;
        if (ticket.id) receipts.set(ticket.id, tokens[i]);
      } else {
        errors.push(`${ticket.details?.error ?? 'error'}: ${ticket.message ?? ''}`);
        if (ticket.details?.error === 'DeviceNotRegistered')
          await db.rpc('push_token_gone', { p_token: tokens[i] });
      }
    }
  } catch (e) {
    errors.push(`fetch failed: ${String(e)}`);
  }
  // Without this, a failed phone push left no trace anywhere (Need alert silent, 2026-12-18).
  if (errors.length) console.warn(`expo push ${notificationId} (${job.kind}): ${errors.join(' | ')}`);
  // deno-lint-ignore no-explicit-any
  if (receipts.size)
    (globalThis as any).EdgeRuntime?.waitUntil(checkReceipts(notificationId, kind, receipts, headers));
  return errors.length ? { ok, errors } : ok;
}

/**
 * "ok" above only means Expo took the message. Firebase's answer comes a little later as a
 * receipt: log what it was, and stop using phones where the app is gone.
 */
async function checkReceipts(
  notificationId: string,
  kind: string,
  pending: Map<string, string>,
  headers: Record<string, string>,
) {
  let delivered = 0;
  const errors: string[] = [];
  for (const waitMs of [10_000, 30_000]) {
    await new Promise((r) => setTimeout(r, waitMs));
    try {
      const res = await fetch('https://exp.host/--/api/v2/push/getReceipts', {
        method: 'POST',
        headers,
        body: JSON.stringify({ ids: [...pending.keys()] }),
      });
      const out = (await res.json()) as {
        data?: Record<string, { status?: string; message?: string; details?: { error?: string } }>;
      };
      for (const [id, r] of Object.entries(out.data ?? {})) {
        const token = pending.get(id);
        if (!token) continue;
        pending.delete(id);
        if (r.status === 'ok') delivered++;
        else {
          errors.push(`${r.details?.error ?? 'error'}: ${r.message ?? ''}`);
          if (r.details?.error === 'DeviceNotRegistered') await db.rpc('push_token_gone', { p_token: token });
        }
      }
    } catch (e) {
      console.warn(`expo receipts ${notificationId}: ${String(e)}`);
    }
    if (!pending.size) break;
  }
  const line = `expo receipts ${notificationId} (${kind}): delivered ${delivered}, no answer yet ${pending.size}`;
  if (errors.length) console.warn(`${line}, failed: ${errors.join(' | ')}`);
  else console.log(line);
}

/**
 * Is the caller our own database? The check itself can fail for a moment (a 401 from the API lost
 * a payment reminder on 2027-01-01), so only a real "no" refuses the caller.
 */
async function callerAllowed(secret: string): Promise<boolean> {
  for (const waitMs of [0, 500, 2000]) {
    if (waitMs) await new Promise((r) => setTimeout(r, waitMs));
    const { data, error } = await db.rpc('worker_check', { p_secret: secret });
    if (!error) return data === true;
    console.warn(`worker_check failed: ${error.message}`);
  }
  return false;
}

Deno.serve(async (req) => {
  if (!(await callerAllowed(req.headers.get('x-worker-secret') ?? '')))
    return new Response('forbidden', { status: 403 });
  const body = await req.json().catch(() => ({}));
  if (body?.selftest) {
    // encryption + signing work with a made-up browser key
    const pair = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
    const raw = new Uint8Array(await crypto.subtle.exportKey('raw', pair.publicKey));
    const b64 = (u: Uint8Array) =>
      btoa(String.fromCharCode(...u))
        .replace(/\+/g, '-')
        .replace(/\//g, '_')
        .replace(/=+$/, '');
    const req2 = webpush.generateRequestDetails(
      {
        endpoint: 'https://example.com/push/x',
        keys: { p256dh: b64(raw), auth: b64(crypto.getRandomValues(new Uint8Array(16))) },
      },
      JSON.stringify(pushText('need_created', { name: 'Asha', title: 'Milk', room: 'Flat' }, 'hi')),
      {
        vapidDetails: {
          subject: VAPID_SUBJECT,
          publicKey: VAPID_PUBLIC_KEY,
          privateKey: await privateKey(),
        },
      },
    );
    return Response.json({
      ok: true,
      headers: Object.keys(req2.headers),
      text: pushText('need_created', { name: 'Asha', title: 'Milk', room: 'Flat' }, 'hi'),
    });
  }
  return Response.json(await send(String(body?.notification_id ?? '')));
});
