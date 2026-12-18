import { useCallback, useEffect, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Modal, StyleSheet, View } from 'react-native';

import { useAuth } from '../auth/AuthProvider';
import {
  authenticateBiometric,
  biometricAvailable,
  getLockConfig,
  lockSupported,
  verifyPin,
} from '../lib/appLock';
import { createAttemptLimiter } from '../lib/attemptLimiter';
import { signedInRecently, signInWithGoogle } from '../lib/googleAuth';
import { registerReauthHandler } from '../lib/reauth';
import { supabase } from '../lib/supabase';
import { Body, Button, Field, Notice, Spacer, Title } from './components';
import { colors, radius, space, themedStyles } from './theme';

type Method = 'password' | 'google' | 'pin' | 'none';

/** Mount once. Shows the "confirm it's you" prompt for sensitive actions (see lib/reauth.ts). */
export function ReauthHost() {
  const { t } = useTranslation();
  const { session } = useAuth();
  const [open, setOpen] = useState(false);
  const [method, setMethod] = useState<Method>('password');
  const [secret, setSecret] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const resolver = useRef<((ok: boolean) => void) | null>(null);
  const [limiter] = useState(() => createAttemptLimiter(5, 30_000));
  const email = session?.user.email ?? '';
  const hasPassword = !!session?.user.identities?.some((i) => i.provider === 'email');
  // Google-only accounts confirm with a fresh Google sign-in, which the server's recent_auth()
  // (account deletion) also accepts. A PIN alone would pass here but fail on the server.
  const hasGoogle = !hasPassword && !!session?.user.identities?.some((i) => i.provider === 'google');
  const accessToken = session?.access_token;

  const finish = useCallback((ok: boolean) => {
    setOpen(false);
    setSecret('');
    setError(null);
    resolver.current?.(ok);
    resolver.current = null;
  }, []);

  useEffect(() => {
    registerReauthHandler(async () => {
      if (hasGoogle && signedInRecently(accessToken)) return true;
      if (hasGoogle) {
        setMethod('google');
        setOpen(true);
        return new Promise<boolean>((resolve) => {
          resolver.current = resolve;
        });
      }
      const cfg = await getLockConfig();
      let m: Method = hasPassword ? 'password' : cfg.enabled ? 'pin' : 'none';
      if (m === 'pin' && cfg.biometric && (await biometricAvailable())) {
        if (await authenticateBiometric(t('reauth.title'))) return true;
      }
      if (!hasPassword && !cfg.enabled) m = 'none';
      setMethod(m);
      setOpen(true);
      return new Promise<boolean>((resolve) => {
        resolver.current = resolve;
      });
    });
    return () => registerReauthHandler(null);
  }, [hasPassword, hasGoogle, accessToken, t]);

  async function confirmWithGoogle() {
    setError(null);
    setBusy(true);
    // Phones come back here with a fresh session. The web reloads the page after Google, so the
    // person taps the action again and passes through signedInRecently().
    const r = await signInWithGoogle();
    setBusy(false);
    if (r === 'ok') finish(true);
    else if (r === 'error') setError(t('auth.googleFailed'));
  }

  async function submit() {
    if (limiter.secondsLeft() > 0) {
      setError(t('lock.tooMany', { seconds: limiter.secondsLeft() }));
      return;
    }
    setBusy(true);
    let ok = false;
    if (method === 'password') {
      const { error: err } = await supabase.auth.signInWithPassword({ email, password: secret });
      ok = !err;
    } else if (method === 'pin' && lockSupported) {
      ok = await verifyPin(secret);
    }
    setBusy(false);
    if (ok) {
      limiter.reset();
      finish(true);
    } else {
      limiter.fail();
      setSecret('');
      setError(t('reauth.wrong'));
    }
  }

  return (
    <Modal visible={open} transparent animationType="fade" onRequestClose={() => finish(false)}>
      <View style={styles.backdrop}>
        <View style={styles.box}>
          <Title>{t('reauth.title')}</Title>
          {method === 'none' ? (
            <Notice tone="info">{t('reauth.noMethod')}</Notice>
          ) : method === 'google' ? (
            <>
              <Body muted>{t('reauth.googleBody')}</Body>
              <Spacer />
              {error ? <Notice tone="error">{error}</Notice> : null}
              <Button title={t('auth.google')} onPress={() => void confirmWithGoogle()} loading={busy} />
            </>
          ) : (
            <>
              <Body muted>{t(method === 'password' ? 'reauth.passwordBody' : 'reauth.pinBody')}</Body>
              <Spacer />
              {error ? <Notice tone="error">{error}</Notice> : null}
              <Field
                label={t(method === 'password' ? 'auth.password' : 'lock.pinLabel')}
                value={secret}
                onChangeText={setSecret}
                secureTextEntry
                keyboardType={method === 'pin' ? 'number-pad' : 'default'}
                autoCapitalize="none"
                autoFocus
                onSubmitEditing={() => void submit()}
              />
              <Button
                title={t('common.confirm')}
                onPress={() => void submit()}
                loading={busy}
                disabled={!secret}
              />
            </>
          )}
          <Button title={t('common.cancel')} variant="link" onPress={() => finish(false)} />
        </View>
      </View>
    </Modal>
  );
}

const styles = themedStyles(() =>
  StyleSheet.create({
    backdrop: {
      flex: 1,
      backgroundColor: 'rgba(0,0,0,0.5)',
      justifyContent: 'center',
      padding: space.lg,
    },
    box: {
      backgroundColor: colors.surface,
      borderRadius: radius.lg,
      padding: space.lg,
      width: '100%',
      maxWidth: 420,
      alignSelf: 'center',
    },
  }),
);
