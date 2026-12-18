import { useCallback, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';

import { api, AutoSettleInfo, AutoSettleMode } from '../lib/api';
import { localizeDigits } from '../lib/digits';
import { dbErrorKey } from '../lib/errors';
import { Card, Chip, ChipRow, Label, Meta, Notice } from './components';

const MODES: AutoSettleMode[] = ['off', 'weekly', 'biweekly', 'monthly'];

export function autoSettleModeLabel(mode: string, t: (k: string) => string): string {
  return mode === 'off' ? t('auto.off') : t(`room.cycle_${mode}`);
}

/**
 * Automatic settlement: Off / Weekly / Every 2 weeks / Monthly. Admins pick with one tap
 * (saved right away); members see the setting and the next date. Runs on the server at 10 PM
 * Room time on the last day of each period.
 */
export function AutoSettleCard({
  roomId,
  isAdmin,
  onChanged,
}: {
  roomId: string;
  isAdmin: boolean;
  onChanged?: (info: AutoSettleInfo) => void;
}) {
  const { t } = useTranslation();
  const [info, setInfo] = useState<AutoSettleInfo | null>(null);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ tone: 'success' | 'error'; text: string } | null>(null);

  const load = useCallback(() => {
    api
      .autoSettleInfo(roomId)
      .then(setInfo)
      .catch(() => setInfo(null));
  }, [roomId]);
  useEffect(load, [load]);

  async function pick(mode: AutoSettleMode) {
    if (!info || busy || mode === info.mode) return;
    setBusy(true);
    setNotice(null);
    try {
      const res = await api.setAutoSettle(roomId, mode);
      setInfo(res);
      onChanged?.(res);
      setNotice({
        tone: 'success',
        text: res.result?.startsWith('effective_next_cycle:')
          ? t('auto.savedNext', { date: localizeDigits(res.result.split(':')[1] ?? '') })
          : t('auto.saved'),
      });
    } catch (e) {
      setNotice({ tone: 'error', text: t(dbErrorKey(e as { message?: string })) });
    } finally {
      setBusy(false);
    }
  }

  if (!info) return null;
  const zone = info.time_zone.replace(/_/g, ' ');
  // a Room on daily periods keeps its choice visible
  const modes = info.mode === 'daily' ? (['off', 'daily', ...MODES.slice(1)] as AutoSettleMode[]) : MODES;

  return (
    <Card>
      <Label>{t('auto.title')}</Label>
      {isAdmin ? (
        <ChipRow>
          {modes.map((m) => (
            <Chip
              key={m}
              on={info.mode === m}
              onPress={() => void pick(m)}
              label={autoSettleModeLabel(m, t)}
            />
          ))}
        </ChipRow>
      ) : (
        <Meta>{autoSettleModeLabel(info.mode, t)}</Meta>
      )}
      {info.mode !== 'off' && info.next_on ? (
        <Meta>{localizeDigits(t('auto.next', { date: info.next_on, zone }))}</Meta>
      ) : (
        <Meta>{t('auto.offInfo')}</Meta>
      )}
      <Meta>{t('auto.hint', { zone })}</Meta>
      {!isAdmin ? <Meta>{t('auto.adminOnly')}</Meta> : null}
      {notice ? <Notice tone={notice.tone}>{notice.text}</Notice> : null}
    </Card>
  );
}
