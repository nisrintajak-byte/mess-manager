import { taskPushKind } from '../pushPayload';

describe('taskPushKind', () => {
  it('reads the kind from the JSON string Android delivers', () => {
    const dataString = JSON.stringify({ kind: 'settlement_generated', room_id: 'r1' });
    expect(taskPushKind({ notification: null, data: { dataString } })).toBe('settlement_generated');
  });
  it('reads a plain kind too', () => {
    expect(taskPushKind({ data: { kind: 'need_created' } })).toBe('need_created');
  });
  it('ignores anything else', () => {
    for (const p of [
      null,
      undefined,
      {},
      { data: {} },
      { data: { dataString: 'x{' } },
      { data: { dataString: 'null' } },
    ])
      expect(taskPushKind(p)).toBeUndefined();
  });
});
