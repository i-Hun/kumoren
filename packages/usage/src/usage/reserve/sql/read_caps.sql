-- The limits of the shares of the new reservation $2 with what their
-- reservations hold, this one too. Each limit reads the one total of its window:
-- the period, or the day or month of the reservation. The totals are locked
-- since the shares were written. The limits are not: a change of a limit reads
-- no total, so whatever the timing, it is the same as if it came before or after
-- the whole reservation.
select c.account, c.limit_micro, t.used_micro
from usage.reservation r
join usage.cap c
  on c.account = any($1::text[]) and c.period in (r.period, 'day', 'month')
join usage.share_total t
  on t.account = c.account
  and t.period = usage.window_key(c.period, r.period, r.created_at)
where r.request_id = $2
order by c.account, c.period;
