//// This module contains the code to run the sql queries defined in
//// `./src/usage/find_drift/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// A row you get from running the `find_drift` query
/// defined in `./src/usage/find_drift/sql/find_drift.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindDriftRow {
  FindDriftRow(
    account: String,
    period: String,
    settled_micro: Int,
    charged_micro: Int,
    reserved_micro: Int,
    held_micro: Int,
    mismatched_requests: Int,
  )
}

/// Budgets whose counters are not explained by their records. Each aggregate is
/// one subquery, so no join multiplies rows. Three things can disagree: the
/// settled counter and all charges, the reserved counter and the holds, and a
/// reservation whose state and charge tell different stories.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_drift(
  db: pog.Connection,
) -> Result(pog.Returned(FindDriftRow), pog.QueryError) {
  let decoder = {
    use account <- decode.field(0, decode.string)
    use period <- decode.field(1, decode.string)
    use settled_micro <- decode.field(2, decode.int)
    use charged_micro <- decode.field(3, decode.int)
    use reserved_micro <- decode.field(4, decode.int)
    use held_micro <- decode.field(5, decode.int)
    use mismatched_requests <- decode.field(6, decode.int)
    decode.success(FindDriftRow(
      account:,
      period:,
      settled_micro:,
      charged_micro:,
      reserved_micro:,
      held_micro:,
      mismatched_requests:,
    ))
  }

  "-- Budgets whose counters are not explained by their records. Each aggregate is
-- one subquery, so no join multiplies rows. Three things can disagree: the
-- settled counter and all charges, the reserved counter and the holds, and a
-- reservation whose state and charge tell different stories.
select
  d.account,
  d.period,
  d.settled_micro,
  d.charged_micro,
  d.reserved_micro,
  d.held_micro,
  d.mismatched_requests
from (
  select
    b.account,
    b.period,
    b.settled_micro,
    coalesce(ch.charged_micro, 0)::bigint as charged_micro,
    b.reserved_micro,
    coalesce(hd.held_micro, 0)::bigint as held_micro,
    coalesce(mm.mismatched_requests, 0)::bigint as mismatched_requests
  from usage.budget b
  left join (
    select r.account, r.period, sum(c.cost_micro) as charged_micro
    from usage.charge c
    join usage.reservation r on r.request_id = c.request_id
    group by r.account, r.period
  ) ch on ch.account = b.account and ch.period = b.period
  left join (
    select r.account, r.period, sum(r.maximum_micro) as held_micro
    from usage.reservation r
    where r.state in ('reserved', 'sent')
    group by r.account, r.period
  ) hd on hd.account = b.account and hd.period = b.period
  left join (
    select r.account, r.period, count(*)::bigint as mismatched_requests
    from usage.reservation r
    where (r.state = 'settled') is distinct from (
      exists (
        select 1
        from usage.charge c
        where c.request_id = r.request_id
      )
    )
    group by r.account, r.period
  ) mm on mm.account = b.account and mm.period = b.period
) d
where d.settled_micro <> d.charged_micro
  or d.reserved_micro <> d.held_micro
  or d.mismatched_requests > 0
order by d.account, d.period;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_share_drift` query
/// defined in `./src/usage/find_drift/sql/find_share_drift.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindShareDriftRow {
  FindShareDriftRow(
    account: String,
    period: String,
    used_micro: Int,
    counted_micro: Int,
  )
}

/// Shares whose total is not what their reservations count: a settled one its
/// cost, or its maximum when no charge explains it; a sent or a reserved one its
/// maximum; a released one nothing. A missing total is zero. Each reservation
/// counts in its period, its day and its month.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_share_drift(
  db: pog.Connection,
) -> Result(pog.Returned(FindShareDriftRow), pog.QueryError) {
  let decoder = {
    use account <- decode.field(0, decode.string)
    use period <- decode.field(1, decode.string)
    use used_micro <- decode.field(2, decode.int)
    use counted_micro <- decode.field(3, decode.int)
    decode.success(FindShareDriftRow(
      account:,
      period:,
      used_micro:,
      counted_micro:,
    ))
  }

  "-- Shares whose total is not what their reservations count: a settled one its
-- cost, or its maximum when no charge explains it; a sent or a reserved one its
-- maximum; a released one nothing. A missing total is zero. Each reservation
-- counts in its period, its day and its month.
select
  d.account,
  d.period,
  d.used_micro,
  d.counted_micro
from (
  select
    coalesce(t.account, h.account) as account,
    coalesce(t.period, h.period) as period,
    coalesce(t.used_micro, 0)::bigint as used_micro,
    coalesce(h.counted_micro, 0)::bigint as counted_micro
  from usage.share_total t
  full join (
    select
      s.account,
      usage.window_key(w.kind, r.period, r.created_at) as period,
      sum(
        case
          when r.state = 'settled' then coalesce(c.cost_micro, r.maximum_micro)
          when r.state in ('reserved', 'sent') then r.maximum_micro
          else 0
        end
      ) as counted_micro
    from usage.share s
    join usage.reservation r on r.request_id = s.request_id
    cross join (values ('all'), ('day'), ('month')) as w (kind)
    left join usage.charge c on c.request_id = r.request_id
    group by 1, 2
  ) h on h.account = t.account and h.period = t.period
) d
where d.used_micro <> d.counted_micro
order by d.account, d.period;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}
