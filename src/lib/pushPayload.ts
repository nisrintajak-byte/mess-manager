/**
 * The notification kind inside a background task payload. On Android our own data is not at the
 * top level: expo-notifications hands it over as a JSON string in `data.dataString`.
 */
export function taskPushKind(payload: unknown): string | undefined {
  const d = (payload as { data?: { kind?: unknown; dataString?: unknown } } | null | undefined)?.data;
  if (typeof d?.kind === 'string') return d.kind;
  if (typeof d?.dataString !== 'string') return undefined;
  try {
    const kind = (JSON.parse(d.dataString) as { kind?: unknown } | null)?.kind;
    return typeof kind === 'string' ? kind : undefined;
  } catch {
    return undefined;
  }
}
