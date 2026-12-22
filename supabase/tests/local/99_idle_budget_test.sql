-- Idle Budget Mode: private, counts only my share in my currency, rolls over, never touches expenses.
\set ON_ERROR_STOP on
set timezone = 'UTC';
create function pg_temp.act(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), false);
  if p is null then execute 'reset role'; else execute 'set role authenticated'; end if;
end; $$;
create function pg_temp.fails(p_sql text, p_code text) returns void language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    assert sqlerrm like '%' || p_code || '%', p_sql || ' raised ' || sqlerrm;
    return;
  end;
  raise exception 'expected % from %', p_code, p_sql;
end; $$;
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
 ('aaaaaaaa-0000-0000-0000-000000000001', 'a@t.dev', now(), '{"display_name":"Asha","consent_version":"v"}'),
 ('bbbbbbbb-0000-0000-0000-000000000002', 'b@t.dev', now(), '{"display_name":"Bilal","consent_version":"v"}');
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
create temp table t as select public.create_room('Flat', 'IN', 'INR', 2, 'UTC') as inr,
                              public.create_room('Office', 'KW', 'KWD', 3, 'UTC') as kwd;
grant select on t to authenticated;
select pg_temp.act(null);
insert into public.room_members (room_id, user_id, role, status, joined_on)
select inr, 'bbbbbbbb-0000-0000-0000-000000000002', 'member', 'approved', current_date from t;

select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
-- off by default; on without an amount stays inactive
do $$ declare j jsonb := public.my_budget(current_date); begin
  assert not (j ->> 'enabled')::boolean and j -> 'current' = 'null', 'default off: ' || j;
  perform public.set_budget_mode(true, current_date);
  j := public.my_budget(current_date);
  assert (j ->> 'enabled')::boolean and j -> 'current' = 'null' and j -> 'previous' = 'null', 'on, not set: ' || j;
end $$;

-- validation
select pg_temp.fails('select public.save_budget(0, ''INR'', 2, current_date, current_date, current_date)', 'budget_amount_invalid');
select pg_temp.fails('select public.save_budget(-5, ''INR'', 2, current_date, current_date, current_date)', 'budget_amount_invalid');
select pg_temp.fails('select public.save_budget(100, ''rupee'', 2, current_date, current_date, current_date)', 'budget_currency_invalid');
select pg_temp.fails('select public.save_budget(100, ''INR'', 2, current_date + 2, current_date + 9, current_date)', 'budget_dates_invalid');
select pg_temp.fails('select public.save_budget(100, ''INR'', 2, current_date - 9, current_date - 2, current_date)', 'budget_dates_invalid');
select pg_temp.fails('select public.save_budget(100, ''INR'', 2, current_date - 70, current_date, current_date)', 'budget_dates_invalid');

-- my share only, in my currency; delete and credit are followed at once
select public.save_budget(300000, 'INR', 2, current_date, current_date + 10, current_date);
create temp table x as select public.create_expense((select inr from t), 'Rice', 100000, current_date,
  'aaaaaaaa-0000-0000-0000-000000000001', null, null, null, gen_random_uuid()) as id;
grant select on x to authenticated;
do $$ declare c jsonb := public.my_budget(current_date) -> 'current'; begin
  assert (c ->> 'spent')::bigint = 50000 and not (c ->> 'other_currencies')::boolean, 'share: ' || c;
end $$;
select public.create_expense((select kwd from t), 'Tea', 9000, current_date,
  'aaaaaaaa-0000-0000-0000-000000000001', null, null, null, gen_random_uuid());
do $$ declare c jsonb := public.my_budget(current_date) -> 'current'; begin
  assert (c ->> 'spent')::bigint = 50000 and (c ->> 'other_currencies')::boolean, 'other currency: ' || c;
end $$;
select public.edit_expense((select id from x), 'Rice', 120000, current_date, null, null, null, null);
do $$ begin
  assert (public.my_budget(current_date) -> 'current' ->> 'spent')::bigint = 60000, 'edit followed';
end $$;
-- changing the amount keeps one budget
select public.save_budget(500000, 'INR', 2, current_date, current_date + 10, current_date);
do $$ begin
  assert (public.my_budget(current_date) -> 'current' ->> 'amount')::bigint = 500000, 'amount edited';
  assert (select count(*) from public.budget_periods) = 1, 'still one budget';
end $$;

-- money added for this budget only: kept apart from the amount, replaced (not summed) on a retry
select public.set_budget_extra(300000, current_date);
select public.set_budget_extra(300000, current_date);
do $$ declare c jsonb := public.my_budget(current_date) -> 'current'; begin
  assert (c ->> 'amount')::bigint = 500000 and (c ->> 'extra')::bigint = 300000, 'extra: ' || c;
end $$;
select public.save_budget(500000, 'INR', 2, current_date, current_date + 10, current_date);
do $$ begin
  assert (public.my_budget(current_date) -> 'current' ->> 'extra')::bigint = 300000, 'saving keeps the extra';
end $$;
select pg_temp.fails('select public.set_budget_extra(-1, current_date)', 'budget_amount_invalid');

-- nobody else sees it, nobody writes directly
select pg_temp.fails('update public.budget_periods set amount = 1', 'permission denied');
select pg_temp.act('bbbbbbbb-0000-0000-0000-000000000002');
do $$ begin
  assert (select count(*) from public.budget_periods) = 0 and (select count(*) from public.budget_settings) = 0, 'private';
  assert not (public.my_budget(current_date) ->> 'enabled')::boolean, 'own setting';
  perform pg_temp.fails('select public.set_budget_extra(5, current_date)', 'budget_not_set');
  perform public.mark_budget_summary_seen(id) from public.budget_periods;
end $$;
select pg_temp.fails('select public.budget_json(null)', 'permission denied');

-- the month ends: the next budget starts with the same amount, the old one is summed up once
select pg_temp.act(null);
update public.budget_periods set starts_on = date_trunc('month', current_date - interval '1 month')::date,
                                 ends_on = date_trunc('month', current_date)::date - 1;
update public.budget_settings set enabled_on = date_trunc('month', current_date - interval '1 month')::date
 where enabled;
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
do $$ declare j jsonb := public.my_budget(current_date); begin
  assert (j -> 'current' ->> 'starts_on')::date = date_trunc('month', current_date)::date
     and (j -> 'current' ->> 'ends_on')::date = (date_trunc('month', current_date) + interval '1 month')::date - 1
     and (j -> 'current' ->> 'amount')::bigint = 500000 and (j -> 'current' ->> 'spent')::bigint = 60000, 'new month: ' || j;
  assert (j -> 'current' ->> 'extra')::bigint = 0 and (j -> 'previous' ->> 'extra')::bigint = 300000,
    'extra stays with its own month: ' || j;
  assert (j -> 'previous' ->> 'spent')::bigint = 0, 'summary: ' || j;
  perform public.my_budget(current_date);
  assert (select count(*) from public.budget_periods) = 2, 'rolled over once';
  perform public.mark_budget_summary_seen((j -> 'previous' ->> 'id')::uuid);
  assert public.my_budget(current_date) -> 'previous' = 'null', 'summary shown once';
end $$;

-- switched off: nothing is shown; on again later: the old budget does not continue by itself
select public.set_budget_mode(false, current_date);
select pg_temp.act(null);
delete from public.budget_periods where summary_seen_at is null;
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
select public.set_budget_mode(true, current_date);
do $$ declare j jsonb := public.my_budget(current_date); begin
  assert j -> 'current' = 'null' and j -> 'previous' = 'null' and (j -> 'last' ->> 'amount')::bigint = 500000,
    'asks again after a break: ' || j;
end $$;

-- account deletion removes the budget at once
select pg_temp.act(null);
update public.profiles set deleted_at = now() where id = 'aaaaaaaa-0000-0000-0000-000000000001';
do $$ begin
  assert not exists (select 1 from public.budget_periods) , 'budgets erased';
  assert not exists (select 1 from public.budget_settings where user_id = 'aaaaaaaa-0000-0000-0000-000000000001'), 'setting erased';
end $$;
select 'ALL DB TESTS PASSED';
