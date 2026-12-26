-- For each of these accounts and each window, the period $2, today and this
-- month: what is used of it now, and its limit, if it has one.
select
  a.account,
  w.kind,
  l.limit_micro,
  coalesce(t.used_micro, 0)::bigint as used_micro
from unnest($1::text[]) as a (account)
cross join unnest(array[$2::text, 'day', 'month']) as w (kind)
left join usage.cap l on l.account = a.account and l.period = w.kind
left join usage.share_total t
  on t.account = a.account
  and t.period = usage.window_key(w.kind, $2, now())
order by a.account, w.kind;
