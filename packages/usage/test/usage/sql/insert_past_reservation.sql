-- A reservation of $5 microdollars that was made $4 days ago, as the hub would
-- have left it: not sent yet and held by the budget.
with held as (
  update usage.budget
  set reserved_micro = reserved_micro + $5::bigint
  where account = $3 and period = 'all'
  returning account
)
insert into usage.reservation (
  request_id, turn_id, account, period, route, request_digest, price_version,
  maximum_micro, state, created_at
)
select
  $1, $2, held.account, 'all', 'chat', 'sha256:past', 'v1', $5::bigint,
  'reserved', now() - make_interval(days => $4::int)
from held;
