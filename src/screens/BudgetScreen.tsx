import { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { Switch } from 'react-native';

import { api, Budget, BudgetState, RoomOverview } from '../lib/api';
import { budgetDatesOk, monthRange } from '../lib/budget';
import { currencyDecimals } from '../lib/countries';
import { localizeDigits } from '../lib/digits';
import { dbErrorKey } from '../lib/errors';
import { isNetworkError } from '../lib/net';
import { formatMinor, formatMoney, parseAmount } from '../lib/money';
import { BudgetCard } from '../ui/BudgetCard';
import {
  Body,
  Button,
  Card,
  Chip,
  ChipRow,
  Field,
  Label,
  Meta,
  Notice,
  Row,
  Screen,
  Spacer,
} from '../ui/components';
import { DateInput } from '../ui/DateInput';
import { useLoader } from '../ui/hooks';
import { colors } from '../ui/theme';

/** Idle Budget Mode (founder 2026-12-22): switch, amount, days. The card itself is on Home. */
export function BudgetScreen() {
  const { t } = useTranslation();
  const [error, setError] = useState<string | null>(null);
  // shown at once while the switch is being saved
  const [turning, setTurning] = useState<boolean | null>(null);
  const [saved, setSaved] = useState(false);
  const { data, loading, reload } = useLoader(async () => {
    const [state, rooms] = await Promise.all([api.myBudget(), api.myRoomsOverview().catch(() => [])]);
    return { state, rooms };
  });

  const fail = (e: unknown) =>
    setError(isNetworkError(e) ? t('budget.needsInternet') : t(dbErrorKey(e as { message?: string })));

  async function done() {
    setError(null);
    setSaved(true);
    await reload();
  }

  async function toggle(on: boolean) {
    setError(null);
    setSaved(false);
    setTurning(on);
    try {
      await api.setBudgetMode(on);
      await reload();
    } catch (e) {
      fail(e);
    } finally {
      setTurning(null);
    }
  }

  if (!data) {
    return (
      <Screen>
        {loading ? (
          <Body muted>{t('common.loading')}</Body>
        ) : (
          <>
            <Notice tone="error">{t('common.genericError')}</Notice>
            <Button title={t('common.retry')} variant="secondary" onPress={() => void reload()} />
          </>
        )}
      </Screen>
    );
  }

  const { state, rooms } = data;
  const on = turning ?? state.enabled;
  const b = state.current;
  return (
    <Screen>
      <Card>
        <Row>
          <Label>{t('budget.title')}</Label>
          <Switch
            value={on}
            disabled={turning !== null}
            onValueChange={(v) => void toggle(v)}
            trackColor={{ true: colors.primary, false: colors.border }}
            accessibilityLabel={t('budget.title')}
          />
        </Row>
        <Body muted>{t('budget.explain')}</Body>
      </Card>
      {error ? <Notice tone="error">{error}</Notice> : null}
      {on && saved ? <Notice tone="success">{t('budget.saved')}</Notice> : null}
      {state.enabled && on ? (
        <>
          {b ? (
            <>
              <BudgetCard budget={b} today={state.today} />
              <AddMore key={`${b.id}-${b.extra}`} budget={b} onSaved={done} onError={fail} />
            </>
          ) : null}
          <BudgetForm
            // a new form when another budget is running (new month, first one saved)
            key={b?.id ?? 'new'}
            state={state}
            rooms={rooms}
            onError={fail}
            onSaved={done}
          />
        </>
      ) : null}
    </Screen>
  );
}

/** Raise the running budget only; the next one starts from the usual amount again. */
function AddMore({
  budget,
  onSaved,
  onError,
}: {
  budget: Budget;
  onSaved: () => Promise<void>;
  onError: (e: unknown) => void;
}) {
  const { t } = useTranslation();
  const [amount, setAmount] = useState('');
  const [bad, setBad] = useState(false);
  const [busy, setBusy] = useState(false);

  async function save(extra: number) {
    setBusy(true);
    try {
      await api.setBudgetExtra(extra);
      await onSaved();
    } catch (e) {
      onError(e);
    } finally {
      setBusy(false);
    }
  }
  function add() {
    const minor = parseAmount(amount, budget.decimals);
    setBad(!minor);
    if (minor) void save(budget.extra + minor);
  }

  return (
    <Card>
      <Field
        label={t('budget.addAsk', { currency: budget.currency })}
        value={amount}
        onChangeText={setAmount}
        keyboardType="decimal-pad"
        placeholder={formatMinor(0, budget.decimals)}
        error={bad ? t('errors.budget_amount_invalid') : null}
      />
      <Button title={t('budget.addMore')} variant="secondary" onPress={add} loading={busy} />
      {budget.extra > 0 ? (
        <Button
          title={t('budget.addUndo', {
            amount: formatMoney(budget.extra, budget.currency, budget.decimals),
          })}
          variant="link"
          disabled={busy}
          onPress={() => void save(0)}
        />
      ) : null}
      <Meta>{t('budget.addHint')}</Meta>
    </Card>
  );
}

type Days = 'month' | 'today' | 'own';

function BudgetForm({
  state,
  rooms,
  onSaved,
  onError,
}: {
  state: BudgetState;
  rooms: RoomOverview[];
  onSaved: () => Promise<void>;
  onError: (e: unknown) => void;
}) {
  const { t } = useTranslation();
  const { today, current, last } = state;
  const month = monthRange(today);
  // the Rooms' currencies, plus the one already in use
  const currencies = [...new Set([...(last ? [last.currency] : []), ...rooms.map((r) => r.currency)])];
  const [currency, setCurrency] = useState(current?.currency ?? last?.currency ?? currencies[0] ?? '');
  const decimals =
    rooms.find((r) => r.currency === currency)?.decimals ??
    (last?.currency === currency ? last.decimals : currencyDecimals(currency));
  const [amount, setAmount] = useState(last ? formatMinor(last.amount, last.decimals) : '');
  const [days, setDays] = useState<Days>(
    !current || (current.starts_on === month.from && current.ends_on === month.to) ? 'month' : 'own',
  );
  const [from, setFrom] = useState(current?.starts_on ?? month.from);
  const [to, setTo] = useState(current?.ends_on ?? month.to);
  const [errors, setErrors] = useState<{ amount?: string; dates?: string }>({});
  const [busy, setBusy] = useState(false);

  function pick(d: Days) {
    setDays(d);
    if (d === 'own') return;
    setFrom(d === 'today' ? today : month.from);
    setTo(month.to);
  }

  async function save() {
    const minor = parseAmount(amount, decimals);
    const e: typeof errors = {};
    if (minor === null || minor <= 0) e.amount = t('errors.budget_amount_invalid');
    if (!budgetDatesOk(from, to, today)) e.dates = t('errors.budget_dates_invalid');
    setErrors(e);
    if (minor === null || e.amount || e.dates) return;
    setBusy(true);
    try {
      await api.saveBudget({ amount: minor, currency, decimals, from, to });
      await onSaved();
    } catch (err) {
      onError(err);
    } finally {
      setBusy(false);
    }
  }

  // the budget follows Room expenses, so it needs a Room's currency
  if (!currency) return <Notice tone="info">{t('budget.needRoom')}</Notice>;

  return (
    <Card>
      <Field
        big
        label={t('budget.ask', { currency })}
        value={amount}
        onChangeText={setAmount}
        keyboardType="decimal-pad"
        placeholder={formatMinor(0, decimals)}
        error={errors.amount}
      />
      {currencies.length > 1 ? (
        <>
          <Label>{t('budget.currency')}</Label>
          <ChipRow>
            {currencies.map((c) => (
              <Chip key={c} on={c === currency} label={c} onPress={() => setCurrency(c)} />
            ))}
          </ChipRow>
        </>
      ) : null}
      <Label>{t('budget.days')}</Label>
      <ChipRow>
        <Chip on={days === 'month'} label={t('budget.wholeMonth')} onPress={() => pick('month')} />
        <Chip on={days === 'today'} label={t('budget.fromToday')} onPress={() => pick('today')} />
        <Chip on={days === 'own'} label={t('budget.ownDates')} onPress={() => pick('own')} />
      </ChipRow>
      {days === 'own' ? (
        <>
          <DateInput label={t('budget.from')} value={from} onChange={setFrom} />
          <DateInput label={t('budget.to')} value={to} onChange={setTo} error={errors.dates} />
        </>
      ) : (
        <>
          <Meta>{localizeDigits(t('cycle.range', { from, to }))}</Meta>
          <Meta>{t(days === 'month' ? 'budget.wholeMonthInfo' : 'budget.fromTodayInfo')}</Meta>
        </>
      )}
      <Meta>{t('budget.repeats')}</Meta>
      <Spacer />
      <Button title={t('budget.save')} onPress={() => void save()} loading={busy} />
    </Card>
  );
}
