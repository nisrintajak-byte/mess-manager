import type { NativeStackScreenProps } from '@react-navigation/native-stack';
import { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';

import { authErrorKey } from '../../lib/errors';
import { supabase } from '../../lib/supabase';
import { authRedirectTo } from '../../lib/authRedirect';
import { markVerifySent, resendState, verifySentAt } from '../../lib/resendTimer';
import type { AuthStackParamList } from '../../navigation/types';
import { Body, Button, Notice, Screen, Spacer, Title } from '../../ui/components';

type Props = NativeStackScreenProps<AuthStackParamList, 'CheckEmail'>;

export function CheckEmailScreen({ route, navigation }: Props) {
  const { t } = useTranslation();
  const { email, unconfirmed } = route.params;
  const [notice, setNotice] = useState<{ tone: 'success' | 'error'; text: string } | null>(
    unconfirmed ? { tone: 'error', text: t('auth.verifyStill') } : null,
  );
  const [busy, setBusy] = useState(false);
  // undefined while loading: the resend button must not flash before we know
  const [sentAt, setSentAt] = useState<number | null | undefined>(undefined);
  const [now, setNow] = useState(Date.now);

  useEffect(() => {
    let alive = true;
    void verifySentAt(email).then((at) => {
      if (!alive) return;
      setNow(Date.now());
      setSentAt(at);
    });
    // Compared with the clock, so time spent in the mail app counts too.
    const timer = setInterval(() => setNow(Date.now()), 1000);
    return () => {
      alive = false;
      clearInterval(timer);
    };
  }, [email]);

  const resendInfo = sentAt === undefined ? null : resendState(sentAt, now);

  async function restartWait() {
    const at = Date.now();
    setSentAt(at);
    setNow(at);
    await markVerifySent(email, at);
  }

  async function resend() {
    setBusy(true);
    const { error } = await supabase.auth.resend({
      type: 'signup',
      email,
      options: { emailRedirectTo: authRedirectTo() },
    });
    const key = error ? authErrorKey(error) : null;
    // Sent, or the server says "too often": wait again. Other errors (no network): allow a retry.
    if (!key || key === 'auth.errors.tooManyAttempts') await restartWait();
    setBusy(false);
    setNotice(key ? { tone: 'error', text: t(key) } : { tone: 'success', text: t('auth.verifyResent') });
  }

  return (
    <Screen>
      <Spacer size="xl" />
      <Title>{t('auth.verifyTitle')}</Title>
      <Body>{t('auth.verifyBody', { email })}</Body>
      <Body muted>{t('auth.verifySpam')}</Body>
      <Spacer size="xl" />
      {notice ? <Notice tone={notice.tone}>{notice.text}</Notice> : null}
      <Button
        title={t('auth.verifyDone')}
        onPress={() => navigation.replace('Login', { notice: t('auth.signupDone', { email }) })}
      />
      {resendInfo?.phase === 'countdown' ? (
        <Body muted>{t('auth.verifyResendIn', { seconds: resendInfo.secondsLeft })}</Body>
      ) : null}
      {resendInfo?.phase === 'ready' ? (
        <Button title={t('auth.verifyResend')} variant="secondary" onPress={resend} loading={busy} />
      ) : null}
    </Screen>
  );
}
