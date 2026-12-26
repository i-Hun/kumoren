-- Owner: packages/usage. Applied migrations are never edited; add a new file.

-- A limit is of one window: all that a period holds, a day or a month, both of
-- the calendar of UTC. Each window has its own row in usage.share_total, so a
-- reservation still reads one row for each limit, however long the history is.
-- A request counts in the day and the month of its reservation, also when it is
-- settled later. 'day' and 'month' are therefore no names of a period.

create function usage.window_key(
  kind text, period text, at timestamptz
) returns text language sql stable as $$
  select case kind
    when 'day' then 'day/' || to_char(at at time zone 'UTC', 'YYYY-MM-DD')
    when 'month' then 'month/' || to_char(at at time zone 'UTC', 'YYYY-MM')
    else period
  end
$$;

-- The order of the locks is that of 0061, and in one account that of the
-- windows here.
create or replace function usage.move_share_totals(
  moved_request text, moved_period text, delta_micro bigint
) returns void language sql as $$
  insert into usage.share_total (account, period, used_micro)
  select
    s.account,
    usage.window_key(w.kind, moved_period, r.created_at),
    delta_micro
  from usage.share s
  join usage.reservation r on r.request_id = s.request_id
  cross join (values (1, 'all'), (2, 'day'), (3, 'month')) as w (place, kind)
  where s.request_id = moved_request
  order by convert_to(s.account, 'UTF8'), w.place
  on conflict (account, period) do update
  set used_micro = usage.share_total.used_micro + excluded.used_micro
$$;

create or replace function usage.count_share() returns trigger
language plpgsql as $$
begin
  insert into usage.share_total (account, period, used_micro)
  select
    new.account,
    usage.window_key(w.kind, r.period, r.created_at),
    usage.counted_micro(r.state, r.maximum_micro, c.cost_micro)
  from usage.reservation r
  cross join (values (1, 'all'), (2, 'day'), (3, 'month')) as w (place, kind)
  left join usage.charge c on c.request_id = r.request_id
  where r.request_id = new.request_id
  order by w.place
  on conflict (account, period) do update
  set used_micro = usage.share_total.used_micro + excluded.used_micro;
  return null;
end
$$;

create or replace function usage.fill_share_totals() returns bigint
language sql as $$
  with filled as (
    insert into usage.share_total (account, period, used_micro)
    select
      s.account,
      usage.window_key(w.kind, r.period, r.created_at),
      sum(usage.counted_micro(r.state, r.maximum_micro, c.cost_micro))
    from usage.share s
    join usage.reservation r on r.request_id = s.request_id
    cross join (values ('all'), ('day'), ('month')) as w (kind)
    left join usage.charge c on c.request_id = r.request_id
    group by 1, 2
    returning account
  )
  select count(*) from filled
$$;

-- As in 0061: nothing may be written between the sum and the new triggers.
lock table usage.reservation, usage.share, usage.charge
in share row exclusive mode;

delete from usage.share_total;

do $$ begin perform usage.fill_share_totals(); end $$;
