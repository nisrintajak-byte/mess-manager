import { useTranslation } from 'react-i18next';
import { Pressable, StyleSheet, Text, View } from 'react-native';

import type { Budget } from '../lib/api';
import { budgetNumbers, budgetTotal } from '../lib/budget';
import { localizeDigits } from '../lib/digits';
import { formatMoney } from '../lib/money';
import { Badge, Button, Notice } from './components';
import { colors, font, radius, rowDirection, space, themedStyles } from './theme';

const TONE = { on_track: 'good', at_risk: 'warn', over: 'bad' } as const;

// amounts and dates read left to right, so in Arabic and Urdu they need placing at the right edge
const startEdge = () => ({
  alignItems: rowDirection() === 'row-reverse' ? ('flex-end' as const) : ('flex-start' as const),
});

const money = (v: number, b: Budget) => formatMoney(v, b.currency, b.decimals);

/** The running budget: how much is left, what is safe to spend per day, and a warning if needed. */
export function BudgetCard({
  budget,
  today,
  onPress,
  onAdd,
}: {
  budget: Budget;
  today: string;
  onPress?: () => void;
  /** offered with a warning: raise the budget for these days */
  onAdd?: () => void;
}) {
  const { t } = useTranslation();
  const n = budgetNumbers(budget, today);
  const fill = { on_track: colors.success, at_risk: colors.accent, over: colors.danger }[n.status];
  const left = localizeDigits(t('budget.daysLeft', { count: n.daysLeft }));
  return (
    <Pressable
      accessibilityRole={onPress ? 'button' : undefined}
      disabled={!onPress}
      onPress={onPress}
      style={({ pressed }) => [styles.card, pressed && styles.dim]}
    >
      <View style={[styles.head, { flexDirection: rowDirection() }]}>
        <Text style={[styles.title, styles.flex]}>{t('budget.cardTitle')}</Text>
        <Badge tone={TONE[n.status]}>{t(`budget.s_${n.status}`)}</Badge>
      </View>

      <Text style={[styles.big, n.remaining < 0 && { color: colors.danger }]}>
        {n.remaining < 0
          ? t('budget.overBy', { amount: money(-n.remaining, budget) })
          : t('budget.remaining', { amount: money(n.remaining, budget) })}
      </Text>
      <View
        style={[styles.track, { flexDirection: rowDirection() }]}
        accessibilityRole="progressbar"
        accessibilityValue={{ min: 0, max: 100, now: Math.min(n.percent, 100) }}
      >
        <View style={[styles.fill, { width: `${Math.min(n.percent, 100)}%`, backgroundColor: fill }]} />
      </View>
      <Text style={styles.meta}>
        {localizeDigits(
          t('budget.spentOf', {
            spent: money(budget.spent, budget),
            total: money(budgetTotal(budget), budget),
            percent: n.percent,
          }),
        )}
      </Text>
      {budget.extra > 0 ? (
        <Text style={styles.meta}>
          {localizeDigits(
            t('budget.withExtra', {
              first: money(budget.amount, budget),
              extra: money(budget.extra, budget),
            }),
          )}
        </Text>
      ) : null}

      <View style={[styles.head, styles.tiles, { flexDirection: rowDirection() }]}>
        <View style={[styles.tile, startEdge()]}>
          <Text style={styles.meta}>{t('budget.daily')}</Text>
          <Text style={styles.value}>{money(n.daily, budget)}</Text>
        </View>
        <View style={[styles.tile, startEdge()]}>
          <Text style={styles.meta}>{t('budget.timeLeft')}</Text>
          <Text style={styles.value}>{left}</Text>
        </View>
      </View>

      {n.status !== 'on_track' ? (
        <View style={styles.alert}>
          <Notice tone={n.status === 'over' ? 'error' : 'info'}>
            {n.status === 'over'
              ? t('budget.overAlert')
              : localizeDigits(
                  t('budget.riskAlert', { count: n.daysShort, daily: money(n.daily, budget) }) +
                    ' ' +
                    t('budget.projected', { amount: money(n.projected, budget) }),
                )}
          </Notice>
          {onAdd ? <Button title={t('budget.addMore')} variant="secondary" onPress={onAdd} /> : null}
        </View>
      ) : null}
      {budget.other_currencies ? (
        <Text style={styles.meta}>{t('budget.otherCurrencies', { currency: budget.currency })}</Text>
      ) : null}
    </Pressable>
  );
}

/** How the budget that just ended went; shown until the member closes it. */
export function BudgetSummary({
  budget,
  next,
  onClose,
  onChange,
}: {
  budget: Budget;
  /** the budget running now */
  next: Budget | null;
  onClose: () => void;
  onChange: () => void;
}) {
  const { t } = useTranslation();
  const total = budgetTotal(budget);
  const diff = total - budget.spent;
  const tone = diff < 0 ? colors.danger : colors.success;
  const rows: { label: string; value: number; strong?: boolean; color?: string }[] = [
    ...(budget.extra > 0
      ? [
          { label: t('budget.rowFirst'), value: budget.amount },
          { label: t('budget.rowExtra'), value: budget.extra },
          { label: t('budget.rowFinal'), value: total, strong: true },
        ]
      : [{ label: t('budget.rowBudget'), value: total }]),
    { label: t('budget.rowSpent'), value: budget.spent },
    {
      label: t(diff < 0 ? 'budget.rowOver' : 'budget.rowSaved'),
      value: Math.abs(diff),
      strong: true,
      color: tone,
    },
  ];
  // within the final budget, but only because more was added
  const pastFirst = budget.spent - budget.amount;
  const message =
    diff < 0
      ? t('budget.msgOver', { amount: money(-diff, budget) })
      : pastFirst > 0
        ? t('budget.msgPastFirst', { amount: money(pastFirst, budget) })
        : diff === 0
          ? t('budget.msgExact')
          : t('budget.msgSaved', { amount: money(diff, budget) });
  return (
    <View style={styles.card}>
      <Text style={styles.title}>{t('budget.summaryTitle')}</Text>
      <View style={startEdge()}>
        <Text style={styles.meta}>
          {localizeDigits(t('cycle.range', { from: budget.starts_on, to: budget.ends_on }))}
        </Text>
      </View>
      <View style={styles.alert}>
        {rows.map((r) => (
          <View key={r.label} style={[styles.sumRow, { flexDirection: rowDirection() }]}>
            <Text style={[styles.sumLabel, r.strong && styles.strong]}>{r.label}</Text>
            <Text style={[styles.sumValue, r.strong && styles.strong, r.color ? { color: r.color } : null]}>
              {money(r.value, budget)}
            </Text>
          </View>
        ))}
      </View>
      <View style={styles.alert}>
        <Notice tone={diff < 0 || pastFirst > 0 ? 'info' : 'success'}>{message}</Notice>
      </View>
      {next ? (
        <Text style={styles.meta}>{t('budget.renewed', { amount: money(next.amount, next) })}</Text>
      ) : null}
      <View style={styles.alert}>
        <Button title={t('budget.summaryOk')} onPress={onClose} />
        <Button title={t('budget.change')} variant="link" onPress={onChange} />
      </View>
    </View>
  );
}

const styles = themedStyles(() =>
  StyleSheet.create({
    flex: { flex: 1 },
    dim: { opacity: 0.7 },
    card: {
      backgroundColor: colors.surface,
      borderRadius: radius.lg,
      padding: space.lg,
      marginBottom: space.md,
      borderWidth: 1,
      borderColor: colors.border,
    },
    head: { alignItems: 'center', gap: space.md },
    title: { fontSize: font.md, fontWeight: '700', color: colors.text },
    big: { fontSize: font.xl, fontWeight: '700', color: colors.text, marginTop: space.sm },
    track: {
      height: 10,
      borderRadius: 5,
      backgroundColor: colors.border,
      overflow: 'hidden',
      marginTop: space.sm,
      marginBottom: space.xs,
    },
    fill: { height: 10, borderRadius: 5 },
    meta: { fontSize: font.sm, color: colors.textMuted, marginTop: 2 },
    tiles: { marginTop: space.md, alignItems: 'stretch' },
    tile: { flex: 1, backgroundColor: colors.bg, borderRadius: radius.md, padding: space.md },
    value: { fontSize: font.lg, fontWeight: '700', color: colors.text, marginTop: 2 },
    alert: { marginTop: space.md },
    sumRow: { justifyContent: 'space-between', gap: space.md, paddingVertical: space.xs },
    sumLabel: { flex: 1, fontSize: font.md, color: colors.textMuted },
    sumValue: { fontSize: font.md, color: colors.text },
    strong: { fontWeight: '700', color: colors.text },
  }),
);
