import Constants from 'expo-constants';
import * as Linking from 'expo-linking';
import * as WebBrowser from 'expo-web-browser';
import { Platform } from 'react-native';

import { handleAuthLink } from '../auth/AuthProvider';
import { supabase } from './supabase';

WebBrowser.maybeCompleteAuthSession();

/**
 * Google Sign-In through Supabase. Only name, email and picture are used (PRD §7.3).
 * Web: full-page redirect and back. Phone: system browser, then the app link brings the session.
 */
export async function signInWithGoogle(): Promise<'ok' | 'cancelled' | 'error'> {
  if (Platform.OS === 'web') {
    // Come back to the app's home, not the current screen path: the router shows paths like
    // /Login without the site's base folder (/mess-manager/), and that address is a 404.
    const base = (Constants.expoConfig?.experiments as { baseUrl?: string } | undefined)?.baseUrl ?? '';
    const back = `${window.location.origin}${base.replace(/\/$/, '')}/`;
    const { error } = await supabase.auth.signInWithOAuth({
      provider: 'google',
      options: { redirectTo: back },
    });
    return error ? 'error' : 'ok';
  }
  const redirectTo = Linking.createURL('auth-callback');
  const { data, error } = await supabase.auth.signInWithOAuth({
    provider: 'google',
    options: { redirectTo, skipBrowserRedirect: true },
  });
  if (error || !data.url) return 'error';
  const res = await WebBrowser.openAuthSessionAsync(data.url, redirectTo);
  if (res.type !== 'success') return 'cancelled';
  return (await handleAuthLink(res.url)) ? 'ok' : 'error';
}

/**
 * True when the current session came from a sign-in (password, Google or link) within the last
 * `minutes`. Mirrors the server's `recent_auth()` check, which reads the same `amr` claim.
 */
export function signedInRecently(accessToken: string | undefined, minutes = 9): boolean {
  if (!accessToken) return false;
  try {
    const part = accessToken.split('.')[1] ?? '';
    const json = atob(
      part
        .replace(/-/g, '+')
        .replace(/_/g, '/')
        .padEnd(Math.ceil(part.length / 4) * 4, '='),
    );
    const amr = (JSON.parse(json) as { amr?: { timestamp?: number }[] }).amr ?? [];
    const last = Math.max(0, ...amr.map((a) => Number(a.timestamp) || 0));
    return last >= Date.now() / 1000 - minutes * 60;
  } catch {
    return false;
  }
}
