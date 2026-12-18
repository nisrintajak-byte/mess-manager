-- Automatic settlement (founder 2026-12-18), part 2.
-- An Admin picks Off / Weekly / Every 2 weeks / Monthly for a Room. On the last day of each
-- period, at 10 PM in the Room's own time zone (the country the Room belongs to), the server
-- settles the period for everyone and every member gets the usual "Settlement ready"
-- notification (inbox + phone push). Runs from pg_cron every 15 minutes, so it works with
-- nobody's app open and for half-hour time zones (India +5:30, Iran, Nepal ...).
--
-- Entries dated the last day of an automatically settled period that arrive after 10 PM go to
-- the next period (the period is already closed); earlier days stay locked as before.

-- ---------------------------------------------------------------------------
-- Columns
-- ---------------------------------------------------------------------------
alter table public.rooms add column if not exists auto_settle boolean not null default false;
alter table public.settlements add column if not exists auto boolean not null default false;

-- ---------------------------------------------------------------------------
-- Two-week periods end on the Sunday of the following week (14 days from a Monday).
-- Text compare: the enum value 'biweekly' is new (see 20261218100000).
-- ---------------------------------------------------------------------------
create or replace function public.cycle_end(p_start date, p_kind public.settlement_cycle) returns date
language sql immutable set search_path = '' as $$
  select case p_kind::text
    when 'daily' then p_start
    when 'weekly' then p_start + ((7 - extract(isodow from p_start)::int) % 7)  -- through Sunday
    when 'biweekly' then p_start + ((7 - extract(isodow from p_start)::int) % 7) + 7
    else (date_trunc('month', p_start) + interval '1 month - 1 day')::date
  end;
$$;

-- ---------------------------------------------------------------------------
-- Balances without the caller check, for the server job. The public one keeps its check.
-- ---------------------------------------------------------------------------
create or replace function public.cycle_balances_internal(p_cycle uuid)
returns table (user_id uuid, paid bigint, share bigint, net bigint)
language plpgsql stable security definer set search_path = '' as $$
declare
  c public.cycles;
begin
  select * into c from public.cycles where id = p_cycle;
  return query
  with live as (
    select * from public.expenses where cycle_id = p_cycle and deleted_at is null
  ),
  people as (
    select rm.user_id from public.room_members rm
     where rm.room_id = c.room_id and rm.joined_on is not null
       and rm.joined_on <= c.ends_on and (rm.left_on is null or rm.left_on >= c.starts_on)
    union select paid_by from live
    union select s.user_id from public.expense_splits s join live l on l.id = s.expense_id
  ),
  paid as (select paid_by as uid, sum(amount * public.expense_sign(is_credit)) as amt from live group by paid_by),
  owed as (
    select s.user_id as uid, sum(s.amount * public.expense_sign(l.is_credit)) as amt
    from public.expense_splits s join live l on l.id = s.expense_id group by s.user_id
  )
  select p.user_id, coalesce(pd.amt, 0)::bigint, coalesce(o.amt, 0)::bigint,
         (coalesce(pd.amt, 0) - coalesce(o.amt, 0))::bigint
  from (select distinct people.user_id from people) p
  left join paid pd on pd.uid = p.user_id
  left join owed o on o.uid = p.user_id;
end;
$$;

create or replace function public.cycle_balances(p_cycle uuid)
returns table (user_id uuid, paid bigint, share bigint, net bigint)
language plpgsql stable security definer set search_path = '' as $$
declare
  c public.cycles;
begin
  select * into c from public.cycles where id = p_cycle;
  if c.id is null or not public.is_room_member(c.room_id) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  return query select * from public.cycle_balances_internal(p_cycle);
end;
$$;

-- ---------------------------------------------------------------------------
-- The settlement itself, shared by the Admin's button and the automatic job.
-- Callers check who may settle and which day is allowed.
-- ---------------------------------------------------------------------------
create or replace function public.settle_cycle_internal(p_cycle uuid, p_until date, p_actor uuid, p_auto boolean)
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  c public.cycles;
  v_today date;
  v_id uuid;
  v_total bigint;
  v_check bigint;
  v_old_end date;
begin
  select * into c from public.cycles where id = p_cycle for update;
  if c.id is null then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if c.status = 'locked' then
    raise exception 'already_settled' using errcode = '22023';
  end if;
  if exists (select 1 from public.cycles where room_id = c.room_id and starts_on < c.starts_on
             and status = 'open') then
    raise exception 'earlier_cycle_open' using errcode = '22023';
  end if;
  v_today := public.room_today(c.room_id);

  if p_until < c.ends_on then
    v_old_end := c.ends_on;
    update public.cycles set ends_on = p_until where id = p_cycle returning * into c;
    if exists (select 1 from public.cycles where room_id = c.room_id and starts_on > p_until) then
      -- a later cycle already exists: the days in between get their own open cycle
      insert into public.cycles (room_id, starts_on, ends_on, kind, time_zone, currency, currency_decimals)
      values (c.room_id, p_until + 1, v_old_end, c.kind, c.time_zone, c.currency, c.currency_decimals);
    else
      perform public.ensure_cycles(c.room_id, v_today);
    end if;
    update public.expenses e set cycle_id = n.id
      from public.cycles n
     where e.cycle_id = p_cycle and n.room_id = c.room_id and n.status = 'open'
       and e.expense_date between n.starts_on and n.ends_on;
  end if;

  select coalesce(sum(amount * public.expense_sign(is_credit)), 0) into v_total
  from public.expenses where cycle_id = p_cycle and deleted_at is null;

  insert into public.settlements (room_id, cycle_id, total, currency, currency_decimals, generated_by, auto)
  values (c.room_id, p_cycle, v_total, c.currency, c.currency_decimals, p_actor, coalesce(p_auto, false))
  returning id into v_id;

  insert into public.settlement_lines (settlement_id, room_id, user_id, share, paid, net)
  select v_id, c.room_id, b.user_id, b.share, b.paid, b.net
  from public.cycle_balances_internal(p_cycle) b;

  select coalesce(sum(net), 0) into v_check from public.settlement_lines where settlement_id = v_id;
  if v_check <> 0 then
    raise exception 'settlement_unbalanced' using errcode = 'XX000';
  end if;

  update public.cycles set status = 'locked', locked_at = now(), locked_by = p_actor where id = p_cycle;
  return v_id;
end;
$$;

-- The Admin's settlement: same rules as before (a day inside the cycle, before today).
create or replace function public.generate_settlement_until(p_cycle uuid, p_until date)
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.require_verified_user();
  c public.cycles;
  v_today date;
begin
  select * into c from public.cycles where id = p_cycle;
  if c.id is null or not public.is_room_admin(c.room_id) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if c.status = 'locked' then
    raise exception 'already_settled' using errcode = '22023';
  end if;
  v_today := public.room_today(c.room_id);
  if c.starts_on >= v_today then
    raise exception 'cycle_not_ended' using errcode = '22023';
  end if;
  if p_until is null or p_until < c.starts_on or p_until > c.ends_on or p_until >= v_today then
    raise exception 'date_invalid' using errcode = '22023';
  end if;
  return public.settle_cycle_internal(p_cycle, p_until, v_uid, false);
end;
$$;

-- ---------------------------------------------------------------------------
-- Late entries for the last day of an automatically settled period go to the next period.
-- ---------------------------------------------------------------------------
create or replace function public.cycle_for_date(p_room uuid, p_date date) returns public.cycles
language plpgsql security definer set search_path = '' as $$
declare
  c public.cycles;
begin
  perform public.ensure_cycles(p_room, p_date);
  select * into c from public.cycles
   where room_id = p_room and p_date between starts_on and ends_on;
  if c.status = 'locked' and p_date = c.ends_on
     and exists (select 1 from public.settlements s where s.cycle_id = c.id and s.auto) then
    perform public.ensure_cycles(p_room, p_date + 1);
    select * into c from public.cycles where room_id = p_room and starts_on = p_date + 1;
  end if;
  return c;
end;
$$;

-- ---------------------------------------------------------------------------
-- The job: every Room with automatic settlement on, every period whose last day has reached
-- 10 PM (Room time), oldest first. One Room's problem never stops the others.
-- ---------------------------------------------------------------------------
create or replace function public.run_auto_settlements() returns int
language plpgsql security definer set search_path = '' as $$
declare
  r record;
  c public.cycles;
  v_actor uuid;
  v_local timestamp;
  v_count int := 0;
begin
  for r in select id, time_zone from public.rooms where auto_settle and deleted_at is null loop
    begin
      v_local := now() at time zone r.time_zone;
      perform public.ensure_cycles(r.id, v_local::date);
      select user_id into v_actor from public.room_members
       where room_id = r.id and status = 'approved' and role = 'admin'
       order by joined_on nulls last, requested_at limit 1;
      if v_actor is null then
        continue;
      end if;
      for c in select * from public.cycles
                where room_id = r.id and status = 'open'
                  and (ends_on < v_local::date
                       or (ends_on = v_local::date and v_local::time >= time '22:00'))
                order by starts_on loop
        perform public.settle_cycle_internal(c.id, c.ends_on, v_actor, true);
        v_count := v_count + 1;
      end loop;
      -- the next period exists right away, so new entries have somewhere to go
      perform public.ensure_cycles(r.id, v_local::date + 1);
    exception when others then
      raise warning 'auto settlement failed for room %: %', r.id, sqlerrm;
    end;
  end loop;
  return v_count;
end;
$$;

-- ---------------------------------------------------------------------------
-- What the Room shows: the chosen mode and when the next automatic settlement happens.
-- ---------------------------------------------------------------------------
create or replace function public.auto_settle_info(p_room uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r public.rooms;
  c public.cycles;
  v_local timestamp;
  v_next date;
begin
  if not public.is_room_member(p_room) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  select * into r from public.rooms where id = p_room;
  v_local := now() at time zone r.time_zone;
  perform public.ensure_cycles(p_room, v_local::date);
  select * into c from public.cycles where room_id = p_room and status = 'open'
   order by starts_on limit 1;
  v_next := case when c.id is null then null
                 when c.ends_on < v_local::date then v_local::date
                 else c.ends_on end;
  return jsonb_build_object(
    'mode', case when r.auto_settle then coalesce(r.pending_settlement_cycle, r.settlement_cycle)::text
                 else 'off' end,
    'current_kind', r.settlement_cycle::text,
    'next_on', case when r.auto_settle then v_next end,
    'at', '22:00',
    'time_zone', r.time_zone);
end;
$$;

-- Admin turns it on/off or picks the period. Changing the period follows the usual rule:
-- right away if nothing is recorded yet, otherwise from the next period.
create or replace function public.set_auto_settle(p_room uuid, p_mode text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.require_verified_user();
  r public.rooms;
  v_result text := 'saved';
  v_info jsonb;
begin
  if not public.is_room_admin(p_room) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if p_mode is null or p_mode not in ('off', 'daily', 'weekly', 'biweekly', 'monthly') then
    raise exception 'invalid_mode' using errcode = '22023';
  end if;
  select * into r from public.rooms where id = p_room and deleted_at is null;
  if r.id is null then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  -- this action sends its own notification below
  perform set_config('mm.quiet_room_event', '1', true);
  if p_mode <> 'off' and p_mode <> coalesce(r.pending_settlement_cycle, r.settlement_cycle)::text then
    v_result := public.update_room_settings(p_room, r.name, r.country_code, r.currency, r.currency_decimals,
                                            coalesce(r.pending_time_zone, r.time_zone),
                                            p_mode::public.settlement_cycle);
  end if;
  update public.rooms set auto_settle = (p_mode <> 'off') where id = p_room;
  perform set_config('mm.quiet_room_event', '', true);
  v_info := public.auto_settle_info(p_room);
  perform public.notify_room(p_room, 'auto_settle_changed', jsonb_build_object(
    'room', r.name, 'by', public.display_name(v_uid), 'mode', p_mode,
    'next_on', v_info ->> 'next_on', 'time_zone', r.time_zone), false, v_uid);
  return v_info || jsonb_build_object('result', v_result);
end;
$$;

-- ---------------------------------------------------------------------------
-- Notifications: auto settlements are marked, empty automatic periods stay quiet,
-- and changes made through set_auto_settle are not announced twice.
-- ---------------------------------------------------------------------------
create or replace function public.on_settlement_line() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  s public.settlements;
  c public.cycles;
begin
  select * into s from public.settlements where id = new.settlement_id;
  select * into c from public.cycles where id = s.cycle_id;
  if s.auto and not exists (select 1 from public.expenses e where e.cycle_id = c.id and e.deleted_at is null) then
    return new; -- nothing was spent in this period: lock it silently
  end if;
  perform public.notify(new.user_id, new.room_id, 'settlement_generated', jsonb_build_object(
    'settlement_id', s.id, 'room', public.room_name(new.room_id), 'from', c.starts_on, 'to', c.ends_on,
    'net', new.net, 'currency', s.currency, 'decimals', s.currency_decimals,
    'status', case when new.net >= 0 then 'settled' else 'pending' end,
    'auto', s.auto,
    'due', (s.generated_at at time zone c.time_zone)::date + 7));
  insert into public.settlement_acks (settlement_id, user_id) values (s.id, new.user_id)
  on conflict do nothing;
  return new;
end;
$$;

create or replace function public.on_room_event() returns trigger
language plpgsql security definer set search_path = '' as $$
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
    perform public.notify_room(new.id, 'room_settings_changed', jsonb_build_object(
      'room', new.name,
      'old', jsonb_build_object('currency', old.currency, 'time_zone', old.time_zone, 'cycle', old.settlement_cycle),
      'new', jsonb_build_object('currency', new.currency, 'time_zone', new.time_zone, 'cycle', new.settlement_cycle,
                                'pending_time_zone', new.pending_time_zone,
                                'pending_cycle', new.pending_settlement_cycle)), false, null);
  end if;
  return new;
end;
$$;

-- English fallback text (used only where the push worker is not set up).
create or replace function public.push_text(n public.notifications) returns text[]
language sql stable set search_path = '' as $$
  select case n.kind
    when 'join_request' then array['Join request', coalesce(n.payload ->> 'name', 'Someone') || ' wants to join ' || coalesce(n.payload ->> 'room', 'your Room')]
    when 'join_approved' then array['Request approved', 'You can now enter ' || coalesce(n.payload ->> 'room', 'the Room')]
    when 'join_rejected' then array['Request declined', 'Your request to join ' || coalesce(n.payload ->> 'room', 'the Room') || ' was declined']
    when 'member_removed' then array['Removed from Room', 'You were removed from ' || coalesce(n.payload ->> 'room', 'a Room')]
    when 'admin_promoted' then array['You are now an Admin', coalesce(n.payload ->> 'room', 'Room')]
    when 'expense_added' then array['New expense', coalesce(n.payload ->> 'by', '') || ' added ' || coalesce(n.payload ->> 'title', '')]
    when 'expense_edited' then array['Expense edited', coalesce(n.payload ->> 'title', '')]
    when 'expense_deleted' then array['Expense deleted', coalesce(n.payload ->> 'title', '')]
    when 'room_settings_changed' then array['Room settings changed', coalesce(n.payload ->> 'room', '')]
    when 'auto_settle_changed' then array['Automatic settlement', coalesce(n.payload ->> 'room', '') || ': ' || coalesce(n.payload ->> 'mode', '')]
    when 'settlement_generated' then array[case when (n.payload ->> 'auto')::boolean then 'Automatic settlement ready' else 'Settlement ready' end, coalesce(n.payload ->> 'room', '') || ' · ' || coalesce(n.payload ->> 'from', '') || ' – ' || coalesce(n.payload ->> 'to', '')]
    when 'payment_claimed' then array['Payment to confirm', coalesce(n.payload ->> 'name', '') || ' marked a payment as paid']
    when 'payment_confirmed' then array['Payment confirmed', coalesce(n.payload ->> 'room', '')]
    when 'payment_rejected' then array['Payment rejected', coalesce(n.payload ->> 'reason', '')]
    when 'payment_reminder' then array['Payment reminder', 'Please pay your share for ' || coalesce(n.payload ->> 'room', 'your Room')]
    when 'confirm_reminder' then array['Payments to confirm', coalesce(n.payload ->> 'count', '') || ' payment(s) in ' || coalesce(n.payload ->> 'room', 'your Room') || ' wait for your confirmation']
    when 'dispute_raised' then array['Dispute raised', coalesce(n.payload ->> 'name', '') || ' flagged an item']
    when 'dispute_resolved' then array['Dispute resolved', coalesce(n.payload ->> 'outcome', '')]
    when 'need_created' then array['Need request', coalesce(n.payload ->> 'title', '')]
    when 'need_accepted' then array['Need accepted', coalesce(n.payload ->> 'name', '') || ' will buy ' || coalesce(n.payload ->> 'title', '')]
    when 'need_completed' then array['Need completed', coalesce(n.payload ->> 'title', '')]
    when 'expense_late_entry' then array['Late entry', coalesce(n.payload ->> 'title', '')]
    when 'member_account_deleted' then array['Member left', coalesce(n.payload ->> 'name', '') || ' deleted their account']
    when 'room_deleted' then array['Room deleted', coalesce(n.payload ->> 'name', '') || ' deleted ' || coalesce(n.payload ->> 'room', 'the Room')]
    when 'retention_reminder' then array['Download your reports', 'Records of ' || coalesce(n.payload ->> 'from', '') || ' – ' || coalesce(n.payload ->> 'to', '') || ' will be deleted on ' || coalesce(n.payload ->> 'delete_on', '')]
    else array['Mess Manager', 'You have a new notification']
  end;
$$;

-- ---------------------------------------------------------------------------
-- Grants: only the two Room actions are public.
-- ---------------------------------------------------------------------------
revoke execute on function public.cycle_balances_internal(uuid) from public, anon, authenticated;
revoke execute on function public.settle_cycle_internal(uuid, date, uuid, boolean) from public, anon, authenticated;
revoke execute on function public.run_auto_settlements() from public, anon, authenticated;
revoke execute on function public.auto_settle_info(uuid) from public, anon;
revoke execute on function public.set_auto_settle(uuid, text) from public, anon;
grant execute on function public.auto_settle_info(uuid) to authenticated;
grant execute on function public.set_auto_settle(uuid, text) to authenticated;

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('mm-auto-settle', '*/15 * * * *', 'select public.run_auto_settlements();');
  end if;
end $$;
