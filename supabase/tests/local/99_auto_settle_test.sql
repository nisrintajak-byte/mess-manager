-- Automatic settlement: Admin setting, 10 PM Room-time job, notifications, late entries.
\set ON_ERROR_STOP on
set timezone = 'Asia/Kuwait';
create function pg_temp.act(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), false);
  if p is null then execute 'reset role'; else execute 'set role authenticated'; end if;
end; $$;
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
 ('aaaaaaaa-0000-0000-0000-000000000001', 'a@t.dev', now(), '{"display_name":"Asha","consent_version":"v"}'),
 ('bbbbbbbb-0000-0000-0000-000000000002', 'b@t.dev', now(), '{"display_name":"Bilal","consent_version":"v"}');

-- Two zones picked from the clock: one where it is now 22:00–22:59, one where it is 20:00–20:59.
create temp table z as select
  (select name from pg_timezone_names where name like 'Etc/GMT%'
     and (now() at time zone name)::time >= time '22:00' and (now() at time zone name)::time < time '23:00'
   limit 1) as late,
  (select name from pg_timezone_names where name like 'Etc/GMT%'
     and (now() at time zone name)::time >= time '20:00' and (now() at time zone name)::time < time '21:00'
   limit 1) as early;
grant select on z to authenticated;

-- two-week periods: Monday → Sunday of the next week
do $$ begin
  assert public.cycle_end('2026-12-14', 'biweekly') = '2026-12-27', 'biweekly from Monday';
  assert public.cycle_end('2026-12-17', 'biweekly') = '2026-12-27', 'biweekly from Thursday';
end $$;

select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
create temp table t as select public.create_room('Flat', 'IN', 'INR', 2, 'Asia/Kolkata') as room,
                              public.create_room('Hostel', 'IN', 'INR', 2, 'Asia/Kolkata') as room2;
grant select on t to authenticated;
select pg_temp.act(null);
update public.rooms set time_zone = (select late from z) where id = (select room from t);
update public.rooms set time_zone = (select early from z) where id = (select room2 from t);
create temp table d as select (now() at time zone (select late from z))::date as today,
                              (now() at time zone (select early from z))::date as today2;
grant select on d to authenticated;
-- Room 1: an empty period, a finished period, and a period that ends today (it is past 10 PM there)
update public.rooms set created_at = now() - interval '30 days' where id = (select room from t);
delete from public.cycles where room_id = (select room from t);
insert into public.cycles (room_id, starts_on, ends_on, kind, time_zone, currency, currency_decimals)
select room, today - 25, today - 21, 'monthly'::public.settlement_cycle, (select late from z), 'INR', 2 from t, d union all
select room, today - 20, today - 8, 'monthly'::public.settlement_cycle, (select late from z), 'INR', 2 from t, d union all
select room, today - 7, today, 'monthly'::public.settlement_cycle, (select late from z), 'INR', 2 from t, d;
update public.room_members set joined_on = (select today from d) - 25 where room_id = (select room from t);
insert into public.room_members (room_id, user_id, role, status, joined_on)
select room, 'bbbbbbbb-0000-0000-0000-000000000002', 'member', 'approved', (select today from d) - 25 from t;
-- Room 2: a period that ends today, but it is only ~8 PM there
update public.rooms set created_at = now() - interval '10 days' where id = (select room2 from t);
delete from public.cycles where room_id = (select room2 from t);
insert into public.cycles (room_id, starts_on, ends_on, kind, time_zone, currency, currency_decimals)
select room2, today2 - 5, today2, 'monthly'::public.settlement_cycle, (select early from z), 'INR', 2 from t, d;
update public.room_members set joined_on = (select today2 from d) - 5 where room_id = (select room2 from t);

select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
select public.create_expense((select room from t), 'Rice', 9000, (select today from d) - 15,
  'aaaaaaaa-0000-0000-0000-000000000001', null, null, null, gen_random_uuid());
select public.create_expense((select room from t), 'Milk', 1000, (select today from d) - 2,
  'aaaaaaaa-0000-0000-0000-000000000001', null, null, null, gen_random_uuid());
select public.create_expense((select room2 from t), 'Tea', 500, (select today2 from d) - 1,
  'aaaaaaaa-0000-0000-0000-000000000001', null, null, null, gen_random_uuid());

-- Only Admins may change it; bad values are refused.
select pg_temp.act('bbbbbbbb-0000-0000-0000-000000000002');
do $$ begin
  begin
    perform public.set_auto_settle((select room from t), 'weekly');
    assert false, 'members cannot change automatic settlement';
  exception when others then assert sqlerrm like '%not_allowed%', sqlerrm; end;
  assert (select auto_settle_info((select room from t)) ->> 'mode') = 'off', 'off by default';
end $$;
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
do $$ declare v jsonb; begin
  begin
    perform public.set_auto_settle((select room from t), 'yearly');
    assert false, 'unknown mode';
  exception when others then assert sqlerrm like '%invalid_mode%', sqlerrm; end;
  -- same period as now: just switches it on
  v := public.set_auto_settle((select room from t), 'monthly');
  assert v ->> 'mode' = 'monthly' and v ->> 'result' = 'saved', v::text;
  -- a different period while entries exist: from the next period
  v := public.set_auto_settle((select room from t), 'biweekly');
  assert v ->> 'mode' = 'biweekly' and v ->> 'current_kind' = 'monthly', v::text;
  assert v ->> 'result' like 'effective_next_cycle:%', v::text;
  assert (v ->> 'next_on')::date = (select today from d), 'an overdue period settles today';
  perform public.set_auto_settle((select room2 from t), 'monthly');
end $$;
select pg_temp.act(null);
do $$ begin
  assert (select count(*) from public.notifications where user_id = 'bbbbbbbb-0000-0000-0000-000000000002'
          and kind = 'auto_settle_changed') = 2, 'member told about each change';
  assert (select count(*) from public.notifications where kind = 'room_settings_changed') = 0,
    'no second settings notification';
  assert (select pending_settlement_cycle::text from public.rooms where id = (select room from t)) = 'biweekly';
end $$;

-- The job (cron runs it every 15 minutes).
do $$ declare n int; begin
  n := public.run_auto_settlements();
  assert n = 3, 'three periods settled in Room 1, none in Room 2: ' || n;
  assert (select count(*) from public.cycles where room_id = (select room from t) and status = 'open'
          and ends_on <= (select today from d)) = 0, 'everything up to today is settled';
  assert (select bool_and(auto) from public.settlements where room_id = (select room from t)), 'marked automatic';
  assert (select total from public.settlements s join public.cycles c on c.id = s.cycle_id
          where c.starts_on = (select today - 7 from d) and c.room_id = (select room from t)) = 1000,
    'today''s period includes Milk';
  assert (select status from public.cycles where room_id = (select room2 from t)
          and ends_on = (select today2 from d)) = 'open', 'before 10 PM nothing happens';
  -- the next period already exists, with the new two-week length
  assert (select kind::text from public.cycles where room_id = (select room from t)
          and starts_on = (select today + 1 from d)) = 'biweekly', 'next period uses the pending length';
  -- notifications: one per member for the two periods with entries, none for the empty one
  assert (select count(*) from public.notifications where user_id = 'bbbbbbbb-0000-0000-0000-000000000002'
          and kind = 'settlement_generated' and (payload ->> 'auto')::boolean) = 2, 'members notified';
  assert public.run_auto_settlements() = 0, 'running again does nothing';
end $$;

-- An entry for today after the 10 PM settlement goes to the next period.
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
select public.create_expense((select room from t), 'Late bread', 300, (select today from d),
  'aaaaaaaa-0000-0000-0000-000000000001', null, null, null, gen_random_uuid());
do $$ begin
  begin
    perform public.create_expense((select room from t), 'Backdated', 300, (select today - 3 from d),
      'aaaaaaaa-0000-0000-0000-000000000001', null, null, null, gen_random_uuid());
    assert false, 'earlier days of a settled period stay locked';
  exception when others then assert sqlerrm like '%cycle_locked%', sqlerrm; end;
end $$;
create temp table nx as select (public.auto_settle_info((select room from t)) ->> 'next_on')::date as next_on;
select pg_temp.act(null);
do $$ begin
  assert (select next_on from nx) = public.cycle_end((select today + 1 from d), 'biweekly'),
    'next run at the end of the new period';
  assert (select c.starts_on from public.expenses e join public.cycles c on c.id = e.cycle_id
          where e.title = 'Late bread') = (select today + 1 from d), 'late entry in the next period';
  assert (select c.status from public.expenses e join public.cycles c on c.id = e.cycle_id
          where e.title = 'Late bread') = 'open';
end $$;

-- Switching off stops the job.
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
select public.set_auto_settle((select room2 from t), 'off');
select pg_temp.act(null);
do $$ begin
  assert (select auto_settle from public.rooms where id = (select room2 from t)) = false;
  -- internals are not callable by app users
  assert not has_function_privilege('authenticated', 'public.run_auto_settlements()', 'execute');
  assert not has_function_privilege('authenticated', 'public.settle_cycle_internal(uuid, date, uuid, boolean)', 'execute');
  assert not has_function_privilege('anon', 'public.set_auto_settle(uuid, text)', 'execute');
end $$;
select 'ALL DB TESTS PASSED';
