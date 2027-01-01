-- Mess Manager v1.2 — changing currency and time zone in one save sent every member two
-- "Room settings changed" notifications (seen live 2027-01-01). Now it is one.
-- Non-destructive: only replaces the trigger function.

create or replace function public.on_room_event() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_new jsonb;
begin
  if coalesce(current_setting('mm.quiet_room_event', true), '') = '1' then
    return new;
  end if;
  if (old.country_code, old.currency, old.time_zone, old.settlement_cycle, old.pending_time_zone,
      old.pending_settlement_cycle)
     is distinct from
     (new.country_code, new.currency, new.time_zone, new.settlement_cycle, new.pending_time_zone,
      new.pending_settlement_cycle)
     and auth.uid() is not null then  -- skip automatic cycle roll-over
    -- One save can update the Room twice (currency, then time zone). Keep one notification per
    -- person: the first one keeps its "old" values and takes the latest "new" values.
    v_new := jsonb_build_object('currency', new.currency, 'time_zone', new.time_zone, 'cycle', new.settlement_cycle,
                                'pending_time_zone', new.pending_time_zone,
                                'pending_cycle', new.pending_settlement_cycle);
    update public.notifications
       set payload = payload || jsonb_build_object('room', new.name, 'new', v_new)
     where room_id = new.id and kind = 'room_settings_changed' and created_at = now();
    if found then
      return new;
    end if;
    perform public.notify_room(new.id, 'room_settings_changed', jsonb_build_object(
      'room', new.name,
      'old', jsonb_build_object('currency', old.currency, 'time_zone', old.time_zone, 'cycle', old.settlement_cycle),
      'new', v_new), false, null);
  end if;
  return new;
end;
$$;
