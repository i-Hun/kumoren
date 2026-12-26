//// This module contains the code to run the sql queries defined in
//// `./test/usage/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import pog

/// Adds one microdollar to the reserved counter of one budget. A test uses this
/// to make a hold that no record explains.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn bump_reserved(
  db: pog.Connection,
  account: String,
  arg_2: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Adds one microdollar to the reserved counter of one budget. A test uses this
-- to make a hold that no record explains.
update usage.budget
set reserved_micro = reserved_micro + 1
where account = $1 and period = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Adds one microdollar to the settled counter of one budget. A test uses this
/// to make a debit that no record explains.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn bump_settled(
  db: pog.Connection,
  account: String,
  arg_2: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Adds one microdollar to the settled counter of one budget. A test uses this
-- to make a debit that no record explains.
update usage.budget
set settled_micro = settled_micro + 1
where account = $1 and period = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Changes the total of one share. A test uses this to make a total that no
/// reservation explains, and to put it back.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn bump_share_total(
  db: pog.Connection,
  account: String,
  arg_2: String,
  arg_3: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Changes the total of one share. A test uses this to make a total that no
-- reservation explains, and to put it back.
update usage.share_total
set used_micro = used_micro + $3
where account = $1 and period = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Changes a charge. The trigger must refuse this.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn change_charge(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Changes a charge. The trigger must refuse this.
update usage.charge
set cost_micro = cost_micro + 1
where request_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `commit_mode` query
/// defined in `./test/usage/sql/commit_mode.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type CommitModeRow {
  CommitModeRow(mode: String)
}

/// Whether the commit of this transaction waits for the disk.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn commit_mode(
  db: pog.Connection,
) -> Result(pog.Returned(CommitModeRow), pog.QueryError) {
  let decoder = {
    use mode <- decode.field(0, decode.string)
    decode.success(CommitModeRow(mode:))
  }

  "-- Whether the commit of this transaction waits for the disk.
select current_setting('synchronous_commit') as mode;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Deletes a charge. The trigger must refuse this.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn delete_charge(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Deletes a charge. The trigger must refuse this.
delete from usage.charge
where request_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A test returns the hold of one reservation to its budget, as if the
/// reservation never held it.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn drop_reservation_hold(
  db: pog.Connection,
  account: String,
  arg_2: String,
  arg_3: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A test returns the hold of one reservation to its budget, as if the
-- reservation never held it.
update usage.budget
set reserved_micro = reserved_micro - $3
where account = $1 and period = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// As before the migration: a history without totals.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn empty_share_totals(
  db: pog.Connection,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- As before the migration: a history without totals.
delete from usage.share_total;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `fill_share_totals` query
/// defined in `./test/usage/sql/fill_share_totals.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FillShareTotalsRow {
  FillShareTotalsRow(filled: Int)
}

/// Sums the history into the totals, as the migration does.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn fill_share_totals(
  db: pog.Connection,
) -> Result(pog.Returned(FillShareTotalsRow), pog.QueryError) {
  let decoder = {
    use filled <- decode.field(0, decode.int)
    decode.success(FillShareTotalsRow(filled:))
  }

  "-- Sums the history into the totals, as the migration does.
select usage.fill_share_totals() as filled;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A test writes a charge before its reservation is settled.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_charge(
  db: pog.Connection,
  arg_1: String,
  arg_2: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A test writes a charge before its reservation is settled.
insert into usage.charge (
  request_id,
  model_actual,
  input_tokens,
  output_tokens,
  cost_micro
)
values ($1, 'model-1', 10, 20, $2);
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.int(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A reservation of $5 microdollars that was made $4 days ago, as the hub would
/// have left it: not sent yet and held by the budget.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_past_reservation(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  account: String,
  arg_4: Int,
  arg_5: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A reservation of $5 microdollars that was made $4 days ago, as the hub would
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
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.int(arg_4))
  |> pog.parameter(pog.int(arg_5))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Runs the `insert_past_share` query
/// defined in `./test/usage/sql/insert_past_share.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_past_share(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "insert into usage.share (request_id, account) values ($1, $2);
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A test puts a request into an earlier day: the turn comes first.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_past_turn(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A test puts a request into an earlier day: the turn comes first.
insert into usage.turn (turn_id) values ($1);
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `is_on_disk` query
/// defined in `./test/usage/sql/is_on_disk.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type IsOnDiskRow {
  IsOnDiskRow(on_disk: Bool)
}

/// Whether the disk has more of the log than up to a position.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn is_on_disk(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(IsOnDiskRow), pog.QueryError) {
  let decoder = {
    use on_disk <- decode.field(0, decode.bool)
    decode.success(IsOnDiskRow(on_disk:))
  }

  "-- Whether the disk has more of the log than up to a position.
select pg_current_wal_flush_lsn() > $1::text::pg_lsn as on_disk;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `log_end` query
/// defined in `./test/usage/sql/log_end.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LogEndRow {
  LogEndRow(position: String)
}

/// The end of the log of PostgreSQL, also what is not yet on the disk.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn log_end(
  db: pog.Connection,
) -> Result(pog.Returned(LogEndRow), pog.QueryError) {
  let decoder = {
    use position <- decode.field(0, decode.string)
    decode.success(LogEndRow(position:))
  }

  "-- The end of the log of PostgreSQL, also what is not yet on the disk.
select pg_current_wal_insert_lsn()::text as position;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `read_share_total` query
/// defined in `./test/usage/sql/read_share_total.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReadShareTotalRow {
  ReadShareTotalRow(kept_micro: Int, summed_micro: Int)
}

/// The kept total of one share, and what its reservations explain: the rule
/// before there were totals, summed over the whole history.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn read_share_total(
  db: pog.Connection,
  t_account: String,
  t_period: String,
) -> Result(pog.Returned(ReadShareTotalRow), pog.QueryError) {
  let decoder = {
    use kept_micro <- decode.field(0, decode.int)
    use summed_micro <- decode.field(1, decode.int)
    decode.success(ReadShareTotalRow(kept_micro:, summed_micro:))
  }

  "-- The kept total of one share, and what its reservations explain: the rule
-- before there were totals, summed over the whole history.
select
  coalesce((
    select t.used_micro
    from usage.share_total t
    where t.account = $1 and t.period = $2
  ), 0)::bigint as kept_micro,
  coalesce((
    select sum(
      case
        when r.state = 'settled' then coalesce(c.cost_micro, r.maximum_micro)
        when r.state in ('reserved', 'sent') then r.maximum_micro
        else 0
      end
    )
    from usage.share s
    join usage.reservation r on r.request_id = s.request_id
    left join usage.charge c on c.request_id = r.request_id
    where s.account = $1 and r.period = $2
  ), 0)::bigint as summed_micro;
"
  |> pog.query
  |> pog.parameter(pog.text(t_account))
  |> pog.parameter(pog.text(t_period))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `read_window_total` query
/// defined in `./test/usage/sql/read_window_total.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReadWindowTotalRow {
  ReadWindowTotalRow(used_micro: Int)
}

/// The total of one share in the window of $3 days ago: 'day' or 'month'.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn read_window_total(
  db: pog.Connection,
  t_account: String,
  arg_2: String,
  arg_3: Int,
) -> Result(pog.Returned(ReadWindowTotalRow), pog.QueryError) {
  let decoder = {
    use used_micro <- decode.field(0, decode.int)
    decode.success(ReadWindowTotalRow(used_micro:))
  }

  "-- The total of one share in the window of $3 days ago: 'day' or 'month'.
select coalesce((
  select t.used_micro
  from usage.share_total t
  where t.account = $1
    and t.period = usage.window_key(
      $2, 'all', now() - make_interval(days => $3::int)
    )
), 0)::bigint as used_micro;
"
  |> pog.query
  |> pog.parameter(pog.text(t_account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Puts the reserved counter of one budget back, at the end of the drift test.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn restore_reserved(
  db: pog.Connection,
  account: String,
  arg_2: String,
  reserved_micro: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Puts the reserved counter of one budget back, at the end of the drift test.
update usage.budget
set reserved_micro = $3
where account = $1 and period = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(reserved_micro))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Puts the settled counter of one budget back, at the end of the drift test.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn restore_settled(
  db: pog.Connection,
  account: String,
  arg_2: String,
  settled_micro: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Puts the settled counter of one budget back, at the end of the drift test.
update usage.budget
set settled_micro = $3
where account = $1 and period = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(account))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(settled_micro))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A test sets the state of one reservation, e.g. to show a settled reservation
/// that has no charge.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn set_reservation_state(
  db: pog.Connection,
  arg_1: String,
  state: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- A test sets the state of one reservation, e.g. to show a settled reservation
-- that has no charge.
update usage.reservation
set state = $2
where request_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(state))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Empties the journal. The trigger must refuse this.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn truncate_charges(
  db: pog.Connection,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Empties the journal. The trigger must refuse this.
truncate usage.charge;
"
  |> pog.query
  |> pog.returning(decoder)
  |> pog.execute(db)
}
