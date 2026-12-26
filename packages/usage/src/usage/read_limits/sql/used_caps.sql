-- The limits of these accounts in the window $2 and what is used of each now,
-- counted as in read_caps of a reservation.
select
  l.account,
  l.limit_micro,
  coalesce(t.used_micro, 0)::bigint as used_micro
from usage.cap l
left join usage.share_total t
  on t.account = l.account
  and t.period = usage.window_key(l.period, $2, now())
where l.account = any($1::text[]) and l.period = $2;
