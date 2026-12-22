-- Idle Budget Mode (founder 2026-12-22): an optional monthly budget each member keeps for themselves.
--   * private: only the owner can read it (RLS), and only the owner's functions change it;
--   * "spent" = the member's own share of Room expenses dated inside the budget's days, in the
--     budget's currency, over all their Rooms. Expenses are only read, never changed;
--   * a budget covers a range of days (normally the calendar month). When it ends while the mode
--     is on, the next one starts by itself with the same amount and the ended one is shown once
--     as a summary. Money added during a budget, and money saved, never carry over;
--   * nothing here runs when an expense is saved, so adding expenses works exactly as before;
--   * deleting the account removes the budgets at once.
-- "Today" comes from the member's phone (a member's Rooms can be in several time zones); the
-- server accepts it only within a day of its own date.

create table public.budget_settings (
  user_id uuid primary key references auth.users (id) on delete cascade,
  enabled boolean not null default false,
  -- the member's date when the mode was last switched on: older budgets do not continue
  enabled_on date,
  updated_at timestamptz not null default now()
);

create table public.budget_periods (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  amount bigint not null check (amount > 0 and amount <= 1000000000000),
  -- added later for this budget only; the next one starts from `amount` again
  extra bigint not null default 0 check (extra >= 0 and extra <= 1000000000000),
  currency char(3) not null check (currency ~ '^[A-Z]{3}$'),
  currency_decimals smallint not null check (currency_decimals between 0 and 4),
  starts_on date not null,
  ends_on date not null,
  summary_seen_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_on >= starts_on and ends_on - starts_on < 62)
);
create index budget_periods_user_idx on public.budget_periods (user_id, ends_on desc);

alter table public.budget_settings enable row level security;
alter table public.budget_periods enable row level security;
create policy budget_settings_owner_read on public.budget_settings
  for select to authenticated using (user_id = (select auth.uid()));
create policy budget_periods_owner_read on public.budget_periods
  for select to authenticated using (user_id = (select auth.uid()));
revoke all on public.budget_settings, public.budget_periods from public, anon, authenticated;
grant select on public.budget_settings, public.budget_periods to authenticated;

-- The phone's date, kept within a day of the server's.
create function public.budget_today(p_today date) returns date
language sql stable set search_path = '' as $$
  select least(greatest(coalesce(p_today, current_date), current_date - 1), current_date + 1);
$$;

-- One budget with what the member's share came to in its days.
create function public.budget_json(b public.budget_periods) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', b.id, 'amount', b.amount, 'extra', b.extra, 'currency', b.currency,
    'decimals', b.currency_decimals, 'starts_on', b.starts_on, 'ends_on', b.ends_on,
    'spent', coalesce(sum(s.amount * public.expense_sign(e.is_credit)) filter (where e.currency = b.currency), 0),
    -- different currencies are never added together; the app says so when some were left out
    'other_currencies', coalesce(bool_or(e.currency <> b.currency and s.amount <> 0), false))
  from public.expense_splits s
  join public.expenses e on e.id = s.expense_id
  where s.user_id = b.user_id and e.deleted_at is null
    and e.expense_date between b.starts_on and b.ends_on;
$$;

-- Everything the app shows. Also starts the next budget(s) when the last one has ended.
create function public.my_budget(p_today date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.require_verified_user();
  v_today date := public.budget_today(p_today);
  st public.budget_settings;
  b public.budget_periods;
  prev public.budget_periods;
  v_start date;
begin
  -- the lock keeps two phones from starting the same new month twice
  select * into st from public.budget_settings where user_id = v_uid for update;
  select * into b from public.budget_periods where user_id = v_uid
   order by ends_on desc, created_at desc limit 1;

  if coalesce(st.enabled, false) then
    while b.id is not null and b.ends_on < v_today and b.ends_on >= st.enabled_on loop
      v_start := b.ends_on + 1;
      insert into public.budget_periods (user_id, amount, currency, currency_decimals, starts_on, ends_on)
      values (v_uid, b.amount, b.currency, b.currency_decimals, v_start,
              (v_start + interval '1 month')::date - 1)
      returning * into b;
    end loop;
    select * into prev from public.budget_periods
     where user_id = v_uid and ends_on < v_today and ends_on >= st.enabled_on
     order by ends_on desc, created_at desc limit 1;
    if prev.summary_seen_at is not null then
      prev := null;
    end if;
  end if;

  return jsonb_build_object(
    'enabled', coalesce(st.enabled, false),
    'today', v_today,
    'current', case when b.id is not null and v_today between b.starts_on and b.ends_on
                    then public.budget_json(b) end,
    'previous', case when prev.id is not null then public.budget_json(prev) end,
    -- to fill in the form after a break
    'last', case when b.id is not null then jsonb_build_object(
              'amount', b.amount, 'currency', b.currency, 'decimals', b.currency_decimals) end);
end;
$$;

create function public.set_budget_mode(p_on boolean, p_today date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.require_verified_user();
begin
  insert into public.budget_settings (user_id, enabled, enabled_on)
  values (v_uid, coalesce(p_on, false), public.budget_today(p_today))
  on conflict (user_id) do update
    set enabled = excluded.enabled,
        enabled_on = case when excluded.enabled and not public.budget_settings.enabled
                          then excluded.enabled_on else public.budget_settings.enabled_on end,
        updated_at = now();
end;
$$;

-- Set or change the running budget; saving one switches the mode on.
create function public.save_budget(p_amount bigint, p_currency text, p_decimals int,
                                   p_starts date, p_ends date, p_today date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.require_verified_user();
  v_today date := public.budget_today(p_today);
  v_currency text := upper(btrim(coalesce(p_currency, '')));
  v_id uuid;
begin
  if p_amount is null or p_amount <= 0 or p_amount > 1000000000000 then
    raise exception 'budget_amount_invalid' using errcode = '22023';
  end if;
  if v_currency !~ '^[A-Z]{3}$' or p_decimals is null or p_decimals not between 0 and 4 then
    raise exception 'budget_currency_invalid' using errcode = '22023';
  end if;
  if p_starts is null or p_ends is null or p_starts > v_today or p_ends < v_today
     or p_ends - p_starts >= 62 then
    raise exception 'budget_dates_invalid' using errcode = '22023';
  end if;
  perform public.set_budget_mode(true, v_today);
  perform 1 from public.budget_settings where user_id = v_uid for update;

  select id into v_id from public.budget_periods
   where user_id = v_uid and v_today between starts_on and ends_on
   order by ends_on desc, created_at desc limit 1;
  if v_id is null then
    insert into public.budget_periods (user_id, amount, currency, currency_decimals, starts_on, ends_on)
    values (v_uid, p_amount, v_currency, p_decimals, p_starts, p_ends);
  else
    update public.budget_periods
       set amount = p_amount, currency = v_currency,
           extra = case when currency = v_currency then extra else 0 end, currency_decimals = p_decimals,
           starts_on = p_starts, ends_on = p_ends, updated_at = now()
     where id = v_id;
  end if;
end;
$$;

-- Total added to the running budget (0 takes it back). The whole total is sent, so a retry
-- never adds twice.
create function public.set_budget_extra(p_extra bigint, p_today date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.require_verified_user();
  v_today date := public.budget_today(p_today);
begin
  if p_extra is null or p_extra < 0 or p_extra > 1000000000000 then
    raise exception 'budget_amount_invalid' using errcode = '22023';
  end if;
  update public.budget_periods set extra = p_extra, updated_at = now()
   where id = (select id from public.budget_periods
                where user_id = v_uid and v_today between starts_on and ends_on
                order by ends_on desc, created_at desc limit 1);
  if not found then
    raise exception 'budget_not_set' using errcode = 'P0002';
  end if;
end;
$$;

create function public.mark_budget_summary_seen(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.require_verified_user();
begin
  update public.budget_periods set summary_seen_at = now()
   where id = p_id and user_id = v_uid and summary_seen_at is null;
end;
$$;

create function public.erase_budgets_on_delete() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.budget_periods where user_id = new.id;
  delete from public.budget_settings where user_id = new.id;
  return new;
end;
$$;
create trigger profiles_erase_budgets
  after update of deleted_at on public.profiles
  for each row when (old.deleted_at is null and new.deleted_at is not null)
  execute function public.erase_budgets_on_delete();

revoke execute on function public.budget_today(date) from public, anon, authenticated;
revoke execute on function public.budget_json(public.budget_periods) from public, anon, authenticated;
revoke execute on function public.erase_budgets_on_delete() from public, anon, authenticated;
revoke execute on function public.my_budget(date) from public, anon;
revoke execute on function public.set_budget_mode(boolean, date) from public, anon;
revoke execute on function public.save_budget(bigint, text, int, date, date, date) from public, anon;
revoke execute on function public.set_budget_extra(bigint, date) from public, anon;
revoke execute on function public.mark_budget_summary_seen(uuid) from public, anon;
grant execute on function public.my_budget(date) to authenticated;
grant execute on function public.set_budget_mode(boolean, date) to authenticated;
grant execute on function public.save_budget(bigint, text, int, date, date, date) to authenticated;
grant execute on function public.set_budget_extra(bigint, date) to authenticated;
grant execute on function public.mark_budget_summary_seen(uuid) to authenticated;
