-- Saving currency and time zone together tells each member once, with the final values.
\set ON_ERROR_STOP on
create function pg_temp.act(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), false);
  if p is null then execute 'reset role'; else execute 'set role authenticated'; end if;
end; $$;
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
 ('aaaaaaaa-0000-0000-0000-000000000001', 'a@t.dev', now(), '{"display_name":"Asha","consent_version":"v"}');
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
create temp table t as select public.create_room('Flat', 'IN', 'INR', 2, 'Asia/Kolkata') as room;
select public.update_room_settings((select room from t), 'Flat', 'KW', 'KWD', 3, 'Asia/Kuwait', 'monthly');
select pg_temp.act(null);
do $$ declare p jsonb; begin
  assert (select count(*) from public.notifications where kind = 'room_settings_changed') = 1, 'one notification';
  select payload into p from public.notifications where kind = 'room_settings_changed';
  assert p -> 'old' ->> 'currency' = 'INR' and p -> 'old' ->> 'time_zone' = 'Asia/Kolkata', p::text;
  assert p -> 'new' ->> 'currency' = 'KWD' and p -> 'new' ->> 'time_zone' = 'Asia/Kuwait', p::text;
end $$;
-- a later save is a new notification
select pg_temp.act('aaaaaaaa-0000-0000-0000-000000000001');
select public.update_room_settings((select room from t), 'Flat', 'KW', 'KWD', 3, 'Asia/Kolkata', 'monthly');
select pg_temp.act(null);
do $$ begin
  assert (select count(*) from public.notifications where kind = 'room_settings_changed') = 2, 'second save tells again';
end $$;
select 'ALL DB TESTS PASSED' as result;
