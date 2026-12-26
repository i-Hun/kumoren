-- The total of one share in the window of $3 days ago: 'day' or 'month'.
select coalesce((
  select t.used_micro
  from usage.share_total t
  where t.account = $1
    and t.period = usage.window_key(
      $2, 'all', now() - make_interval(days => $3::int)
    )
), 0)::bigint as used_micro;
