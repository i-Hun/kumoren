-- Whether no budget is left: that of the installation, or a limit of one of the
-- shares in this period, today or this month. What a share used is its total, as
-- in read_caps of a reservation.
select (
  not exists (
    select 1 from usage.budget b
    where b.account = $1 and b.period = $2
      and b.limit_micro > b.reserved_micro + b.settled_micro
  )
  or exists (
    select 1 from usage.cap c
    where c.account = any($3::text[]) and c.period in ($2, 'day', 'month')
      and c.limit_micro <= coalesce((
        select t.used_micro
        from usage.share_total t
        where t.account = c.account
          and t.period = usage.window_key(c.period, $2, now())
      ), 0)
  )
) as exhausted;
