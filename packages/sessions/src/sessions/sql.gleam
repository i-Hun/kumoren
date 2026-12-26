//// This module contains the code to run the sql queries defined in
//// `./src/sessions/sql`.
//// > 🐿️ This module was generated automatically using v4.7.0 of
//// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
////

import gleam/dynamic/decode
import gleam/option.{type Option}
import pog

/// A row you get from running the `acknowledge_corrections` query
/// defined in `./src/sessions/sql/acknowledge_corrections.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type AcknowledgeCorrectionsRow {
  AcknowledgeCorrectionsRow(sequence: Int, body: String)
}

/// An arrival between poll and write stays unread. The caller compares the
/// entire returned prefix with the journal batch and rolls back on mismatch.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn acknowledge_corrections(
  db: pog.Connection,
  target_turn_id: String,
  journal_key: String,
  last_sequence: Int,
) -> Result(pog.Returned(AcknowledgeCorrectionsRow), pog.QueryError) {
  let decoder = {
    use sequence <- decode.field(0, decode.int)
    use body <- decode.field(1, decode.string)
    decode.success(AcknowledgeCorrectionsRow(sequence:, body:))
  }

  "-- An arrival between poll and write stays unread. The caller compares the
-- entire returned prefix with the journal batch and rolls back on mismatch.
with delivered as (
  update sessions.message set journal_key = $2
  where target_turn_id = $1 and journal_key is null
    and coalesce(position, sequence) <= (
      select coalesce(last.position, last.sequence) from sessions.message last
      where last.target_turn_id = $1 and last.sequence = $3
    )
  returning sequence, body, position
)
select sequence, body from delivered order by coalesce(position, sequence);
"
  |> pog.query
  |> pog.parameter(pog.text(target_turn_id))
  |> pog.parameter(pog.text(journal_key))
  |> pog.parameter(pog.int(last_sequence))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `find_summary` query
/// defined in `./src/sessions/sql/find_summary.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type FindSummaryRow {
  FindSummaryRow(through_sequence: Int, body: String)
}

/// Runs the `find_summary` query
/// defined in `./src/sessions/sql/find_summary.sql`.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn find_summary(
  db: pog.Connection,
  writer_id: String,
  arg_2: String,
) -> Result(pog.Returned(FindSummaryRow), pog.QueryError) {
  let decoder = {
    use through_sequence <- decode.field(0, decode.int)
    use body <- decode.field(1, decode.string)
    decode.success(FindSummaryRow(through_sequence:, body:))
  }

  "select through_sequence, body from sessions.summary
where writer_id = $1 and request_key = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(writer_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Starts a waiting turn for one message. A turn of a team session, whose
/// sandbox is ':turn', is named after itself; the others get their sandbox with
/// the first claim.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn insert_turn(
  db: pog.Connection,
  arg_1: String,
  arg_2: String,
  arg_3: Int,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Starts a waiting turn for one message. A turn of a team session, whose
-- sandbox is ':turn', is named after itself; the others get their sandbox with
-- the first claim.
insert into sessions.turn (turn_id, session_id, message_sequence, sandbox_name)
select $1, s.session_id, $3,
  case when s.sandbox_name = ':turn' then sessions.turn_sandbox($1) end
from sessions.session s
where s.session_id = $2;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `latest_summary` query
/// defined in `./src/sessions/sql/latest_summary.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LatestSummaryRow {
  LatestSummaryRow(
    session_id: String,
    message_position: Int,
    through_position: Option(Int),
    body: Option(String),
  )
}

/// Use positions for both the publishing turn and the cut. A writer sees its
/// own progress, later turns only work published by a successful writer.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn latest_summary(
  db: pog.Connection,
  arg_1: String,
) -> Result(pog.Returned(LatestSummaryRow), pog.QueryError) {
  let decoder = {
    use session_id <- decode.field(0, decode.string)
    use message_position <- decode.field(1, decode.int)
    use through_position <- decode.field(2, decode.optional(decode.int))
    use body <- decode.field(3, decode.optional(decode.string))
    decode.success(LatestSummaryRow(
      session_id:,
      message_position:,
      through_position:,
      body:,
    ))
  }

  "-- Use positions for both the publishing turn and the cut. A writer sees its
-- own progress, later turns only work published by a successful writer.
select active.session_id, coalesce(here.position, here.sequence) as message_position,
       s.through_position, s.body
from sessions.turn active
join sessions.message here on here.session_id = active.session_id and here.sequence = active.message_sequence
left join lateral (
  select coalesce(cut.position, cut.sequence) as through_position, summary.body
  from sessions.summary
  join sessions.message cut on cut.session_id = summary.session_id and cut.sequence = summary.through_sequence
  join sessions.turn writer on writer.turn_id = summary.writer_id
  join sessions.message written on written.session_id = writer.session_id and written.sequence = writer.message_sequence
  where summary.session_id = active.session_id
    and (writer.turn_id = active.turn_id or
         (writer.state = 'done' and coalesce(written.position, written.sequence) < coalesce(here.position, here.sequence)))
  order by through_position desc
  limit 1
) s on true
where active.turn_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `list_exchanges` query
/// defined in `./src/sessions/sql/list_exchanges.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ListExchangesRow {
  ListExchangesRow(
    sequence: Int,
    slot: Int,
    question: String,
    answer: String,
    corrections: List(String),
  )
}

/// $2 and $3 are the positions of the summary cut and the current question.
/// Do not read the answers of exchanges that the summary already covers.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn list_exchanges(
  db: pog.Connection,
  previous_session_id: String,
  arg_2: Int,
  arg_3: Int,
) -> Result(pog.Returned(ListExchangesRow), pog.QueryError) {
  let decoder = {
    use sequence <- decode.field(0, decode.int)
    use slot <- decode.field(1, decode.int)
    use question <- decode.field(2, decode.string)
    use answer <- decode.field(3, decode.string)
    use corrections <- decode.field(4, decode.list(decode.string))
    decode.success(ListExchangesRow(
      sequence:,
      slot:,
      question:,
      answer:,
      corrections:,
    ))
  }

  "-- $2 and $3 are the positions of the summary cut and the current question.
-- Do not read the answers of exchanges that the summary already covers.
select m.sequence, coalesce(m.position, m.sequence) as slot, m.body as question,
       case when coalesce(m.position, m.sequence) > $2 then a.body else '' end as answer,
       array(
         select c.body from sessions.message c
         where c.target_turn_id = previous.turn_id and c.journal_key is not null
         order by coalesce(c.position, c.sequence)
       ) as corrections
from sessions.turn previous
join sessions.message m on m.session_id = previous.session_id and m.sequence = previous.message_sequence
join sessions.answer a on a.turn_id = previous.turn_id
where previous.session_id = $1 and previous.state = 'done'
  and coalesce(m.position, m.sequence) < $3
order by slot;
"
  |> pog.query
  |> pog.parameter(pog.text(previous_session_id))
  |> pog.parameter(pog.int(arg_2))
  |> pog.parameter(pog.int(arg_3))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_claim` query
/// defined in `./src/sessions/sql/lock_claim.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockClaimRow {
  LockClaimRow(holds: Bool, due: Bool)
}

/// Locks a turn and the session that the caller knows for it, and says whether
/// this claim may still write. `due`: the lease has lost more than a tenth of $4
/// seconds since it was moved; for 0 seconds it never is.
///
/// The session comes first: a turn is only found through the answer of the
/// sub-select, which waits for the lock of the session. One statement is enough,
/// because every fact here is in the locked row itself, and a statement that
/// waited reads that row again. The clock is read after both locks, so
/// `materialized` must stay. What belongs to the turn in other tables may be
/// older: read it in a statement of its own.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_claim(
  db: pog.Connection,
  turn_id: String,
  session_id: String,
  arg_3: Int,
  arg_4: Int,
) -> Result(pog.Returned(LockClaimRow), pog.QueryError) {
  let decoder = {
    use holds <- decode.field(0, decode.bool)
    use due <- decode.field(1, decode.bool)
    decode.success(LockClaimRow(holds:, due:))
  }

  "-- Locks a turn and the session that the caller knows for it, and says whether
-- this claim may still write. `due`: the lease has lost more than a tenth of $4
-- seconds since it was moved; for 0 seconds it never is.
--
-- The session comes first: a turn is only found through the answer of the
-- sub-select, which waits for the lock of the session. One statement is enough,
-- because every fact here is in the locked row itself, and a statement that
-- waited reads that row again. The clock is read after both locks, so
-- `materialized` must stay. What belongs to the turn in other tables may be
-- older: read it in a statement of its own.
with locked as materialized (
  select claim_number, state, stop_requested_at, lease_expires_at
  from sessions.turn
  where turn_id = $1
    and session_id = (
      select session_id from sessions.session
      where session_id = $2
      for update
    )
  for update
)
select
  (claim_number = $3 and state = 'running' and stop_requested_at is null
    and lease_expires_at > clock_timestamp()) is true as holds,
  (lease_expires_at < clock_timestamp() + make_interval(secs => $4::int * 0.9))
    is true as due
from locked;
"
  |> pog.query
  |> pog.parameter(pog.text(turn_id))
  |> pog.parameter(pog.text(session_id))
  |> pog.parameter(pog.int(arg_3))
  |> pog.parameter(pog.int(arg_4))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_parent` query
/// defined in `./src/sessions/sql/lock_parent.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockParentRow {
  LockParentRow(session_id: String)
}

/// A turn never changes session. Lock its parent before taking the turn lock.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_parent(
  db: pog.Connection,
  t_urn_id: String,
) -> Result(pog.Returned(LockParentRow), pog.QueryError) {
  let decoder = {
    use session_id <- decode.field(0, decode.string)
    decode.success(LockParentRow(session_id:))
  }

  "-- A turn never changes session. Lock its parent before taking the turn lock.
select s.session_id
from sessions.session s
join sessions.turn t on t.session_id = s.session_id
where t.turn_id = $1
for update of s;
"
  |> pog.query
  |> pog.parameter(pog.text(t_urn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_session` query
/// defined in `./src/sessions/sql/lock_session.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockSessionRow {
  LockSessionRow(session_id: String)
}

/// Take the same lock as a turn opening. Look for turns in a separate
/// statement so the snapshot includes any opening that we waited for.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_session(
  db: pog.Connection,
  session_id: String,
) -> Result(pog.Returned(LockSessionRow), pog.QueryError) {
  let decoder = {
    use session_id <- decode.field(0, decode.string)
    decode.success(LockSessionRow(session_id:))
  }

  "-- Take the same lock as a turn opening. Look for turns in a separate
-- statement so the snapshot includes any opening that we waited for.
select session_id from sessions.session where session_id = $1 for update;
"
  |> pog.query
  |> pog.parameter(pog.text(session_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `lock_turn` query
/// defined in `./src/sessions/sql/lock_turn.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type LockTurnRow {
  LockTurnRow(turn_id: String)
}

/// Locks the turn row until commit.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn lock_turn(
  db: pog.Connection,
  turn_id: String,
) -> Result(pog.Returned(LockTurnRow), pog.QueryError) {
  let decoder = {
    use turn_id <- decode.field(0, decode.string)
    decode.success(LockTurnRow(turn_id:))
  }

  "-- Locks the turn row until commit.
select turn_id
from sessions.turn
where turn_id = $1
for update;
"
  |> pog.query
  |> pog.parameter(pog.text(turn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `mark_stopped` query
/// defined in `./src/sessions/sql/mark_stopped.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type MarkStoppedRow {
  MarkStoppedRow(session_id: String)
}

/// Marks the turn stopped and keeps the time of the first request to stop.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn mark_stopped(
  db: pog.Connection,
  turn_id: String,
) -> Result(pog.Returned(MarkStoppedRow), pog.QueryError) {
  let decoder = {
    use session_id <- decode.field(0, decode.string)
    decode.success(MarkStoppedRow(session_id:))
  }

  "-- Marks the turn stopped and keeps the time of the first request to stop.
update sessions.turn
set
  state = 'stopped',
  stop_requested_at = coalesce(stop_requested_at, clock_timestamp()),
  finished_at = clock_timestamp()
where turn_id = $1
returning session_id;
"
  |> pog.query
  |> pog.parameter(pog.text(turn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `next_message` query
/// defined in `./src/sessions/sql/next_message.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type NextMessageRow {
  NextMessageRow(sequence: Int)
}

/// The caller holds the session lock. A running turn includes a pending stop.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn next_message(
  db: pog.Connection,
  m_session_id: String,
) -> Result(pog.Returned(NextMessageRow), pog.QueryError) {
  let decoder = {
    use sequence <- decode.field(0, decode.int)
    decode.success(NextMessageRow(sequence:))
  }

  "-- The caller holds the session lock. A running turn includes a pending stop.
select m.sequence
from sessions.message m
where m.session_id = $1 and m.delivery = 'next'
  and not exists (
    select 1 from sessions.turn active
    where active.session_id = m.session_id and active.state = 'running'
  )
  and not exists (
    select 1 from sessions.turn opened
    where opened.session_id = m.session_id and opened.message_sequence = m.sequence
  )
order by coalesce(m.position, m.sequence)
limit 1;
"
  |> pog.query
  |> pog.parameter(pog.text(m_session_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// The session and claim are locked from reading the inbox through this update.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn offer_corrections(
  db: pog.Connection,
  target_turn_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- The session and claim are locked from reading the inbox through this update.
update sessions.message set offered = true
where target_turn_id = $1 and journal_key is null and not offered;
"
  |> pog.query
  |> pog.parameter(pog.text(target_turn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `pending_corrections` query
/// defined in `./src/sessions/sql/pending_corrections.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type PendingCorrectionsRow {
  PendingCorrectionsRow(sequence: Int, body: String)
}

/// Caller holds a live claim. Reading does not take the messages out of the inbox.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn pending_corrections(
  db: pog.Connection,
  target_turn_id: String,
) -> Result(pog.Returned(PendingCorrectionsRow), pog.QueryError) {
  let decoder = {
    use sequence <- decode.field(0, decode.int)
    use body <- decode.field(1, decode.string)
    decode.success(PendingCorrectionsRow(sequence:, body:))
  }

  "-- Caller holds a live claim. Reading does not take the messages out of the inbox.
select sequence, body from sessions.message
where target_turn_id = $1 and journal_key is null
order by coalesce(position, sequence);
"
  |> pog.query
  |> pog.parameter(pog.text(target_turn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `previous_turn` query
/// defined in `./src/sessions/sql/previous_turn.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type PreviousTurnRow {
  PreviousTurnRow(turn_id: String)
}

/// The newest done turn of the session before the message of this one.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn previous_turn(
  db: pog.Connection,
  active_turn_id: String,
) -> Result(pog.Returned(PreviousTurnRow), pog.QueryError) {
  let decoder = {
    use turn_id <- decode.field(0, decode.string)
    decode.success(PreviousTurnRow(turn_id:))
  }

  "-- The newest done turn of the session before the message of this one.
select previous.turn_id
from sessions.turn active
join sessions.message here on here.session_id = active.session_id and here.sequence = active.message_sequence
join sessions.turn previous on previous.session_id = active.session_id
join sessions.message m on m.session_id = previous.session_id and m.sequence = previous.message_sequence
where active.turn_id = $1 and previous.state = 'done'
  and coalesce(m.position, m.sequence) < coalesce(here.position, here.sequence)
order by coalesce(m.position, m.sequence) desc
limit 1;
"
  |> pog.query
  |> pog.parameter(pog.text(active_turn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `read_turn` query
/// defined in `./src/sessions/sql/read_turn.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type ReadTurnRow {
  ReadTurnRow(
    turn_id: String,
    session_id: String,
    state: String,
    claim_key: Option(String),
    claim_number: Int,
    lease_live: Bool,
    stop_requested: Bool,
    may_interrupt: Bool,
    failure_code: Option(String),
    question: String,
    answer: Option(String),
    private_draft: Option(String),
  )
}

/// Every fact of a turn whose row lock the caller holds. It is a statement of
/// its own: a statement that waits for the lock may read the clock and the
/// answer before the wait.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn read_turn(
  db: pog.Connection,
  arg_1: String,
  arg_2: Int,
) -> Result(pog.Returned(ReadTurnRow), pog.QueryError) {
  let decoder = {
    use turn_id <- decode.field(0, decode.string)
    use session_id <- decode.field(1, decode.string)
    use state <- decode.field(2, decode.string)
    use claim_key <- decode.field(3, decode.optional(decode.string))
    use claim_number <- decode.field(4, decode.int)
    use lease_live <- decode.field(5, decode.bool)
    use stop_requested <- decode.field(6, decode.bool)
    use may_interrupt <- decode.field(7, decode.bool)
    use failure_code <- decode.field(8, decode.optional(decode.string))
    use question <- decode.field(9, decode.string)
    use answer <- decode.field(10, decode.optional(decode.string))
    use private_draft <- decode.field(11, decode.optional(decode.string))
    decode.success(ReadTurnRow(
      turn_id:,
      session_id:,
      state:,
      claim_key:,
      claim_number:,
      lease_live:,
      stop_requested:,
      may_interrupt:,
      failure_code:,
      question:,
      answer:,
      private_draft:,
    ))
  }

  "-- Every fact of a turn whose row lock the caller holds. It is a statement of
-- its own: a statement that waits for the lock may read the clock and the
-- answer before the wait.
select
  t.turn_id,
  t.session_id,
  t.state,
  t.claim_key,
  t.claim_number,
  coalesce(t.lease_expires_at > clock_timestamp(), false) as lease_live,
  t.stop_requested_at is not null as stop_requested,
  -- Never tell a late worker to interrupt a sandbox now used by another
  -- turn. The final silence window is for finishing an interruption only.
  (t.sandbox_name = '' or (t.state = 'running'
    and t.lease_expires_at > clock_timestamp() + make_interval(secs => $2::int)))
    is true as may_interrupt,
  t.failure_code,
  m.body as question,
  a.body as answer,
  a.private_draft
from sessions.turn t
join sessions.message m
  on m.session_id = t.session_id and m.sequence = t.message_sequence
left join sessions.answer a on a.turn_id = t.turn_id
where t.turn_id = $1;
"
  |> pog.query
  |> pog.parameter(pog.text(arg_1))
  |> pog.parameter(pog.int(arg_2))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `recorded_corrections` query
/// defined in `./src/sessions/sql/recorded_corrections.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type RecordedCorrectionsRow {
  RecordedCorrectionsRow(sequence: Int, body: String)
}

/// A replay must carry the original sequences even when texts are equal.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn recorded_corrections(
  db: pog.Connection,
  target_turn_id: String,
  journal_key: String,
) -> Result(pog.Returned(RecordedCorrectionsRow), pog.QueryError) {
  let decoder = {
    use sequence <- decode.field(0, decode.int)
    use body <- decode.field(1, decode.string)
    decode.success(RecordedCorrectionsRow(sequence:, body:))
  }

  "-- A replay must carry the original sequences even when texts are equal.
select sequence, body from sessions.message
where target_turn_id = $1 and journal_key = $2
order by coalesce(position, sequence);
"
  |> pog.query
  |> pog.parameter(pog.text(target_turn_id))
  |> pog.parameter(pog.text(journal_key))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// Called under the session and turn locks on Stop or failure.
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn reroute_corrections(
  db: pog.Connection,
  target_turn_id: String,
) -> Result(pog.Returned(Nil), pog.QueryError) {
  let decoder = decode.map(decode.dynamic, fn(_) { Nil })

  "-- Called under the session and turn locks on Stop or failure.
update sessions.message set delivery = 'next', target_turn_id = null, offered = false
where target_turn_id = $1 and journal_key is null;
"
  |> pog.query
  |> pog.parameter(pog.text(target_turn_id))
  |> pog.returning(decoder)
  |> pog.execute(db)
}

/// A row you get from running the `save_summary` query
/// defined in `./src/sessions/sql/save_summary.sql`.
///
/// > 🐿️ This type definition was generated automatically using v4.7.0 of the
/// > [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub type SaveSummaryRow {
  SaveSummaryRow(through_sequence: Int)
}

/// Keep the sequence on the receipt but advance strictly by position. The
/// caller holds the session and its live claim and has read the last cut ($5).
///
/// > 🐿️ This function was generated automatically using v4.7.0 of
/// > the [squirrel package](https://github.com/giacomocavalieri/squirrel).
///
pub fn save_summary(
  db: pog.Connection,
  active_turn_id: String,
  arg_2: String,
  previous_message_sequence: Int,
  arg_4: String,
  arg_5: Int,
) -> Result(pog.Returned(SaveSummaryRow), pog.QueryError) {
  let decoder = {
    use through_sequence <- decode.field(0, decode.int)
    decode.success(SaveSummaryRow(through_sequence:))
  }

  "-- Keep the sequence on the receipt but advance strictly by position. The
-- caller holds the session and its live claim and has read the last cut ($5).
insert into sessions.summary (writer_id, request_key, through_sequence, body, session_id)
select active.turn_id, $2, previous.message_sequence, $4, active.session_id
from sessions.turn active
join sessions.message here on here.session_id = active.session_id and here.sequence = active.message_sequence
join sessions.turn previous on previous.session_id = active.session_id
join sessions.message cut on cut.session_id = previous.session_id and cut.sequence = previous.message_sequence
where active.turn_id = $1 and active.state = 'running' and active.stop_requested_at is null
  and previous.message_sequence = $3 and previous.state = 'done'
  and coalesce(cut.position, cut.sequence) > $5
  and coalesce(cut.position, cut.sequence) < coalesce(here.position, here.sequence)
returning through_sequence;
"
  |> pog.query
  |> pog.parameter(pog.text(active_turn_id))
  |> pog.parameter(pog.text(arg_2))
  |> pog.parameter(pog.int(previous_message_sequence))
  |> pog.parameter(pog.text(arg_4))
  |> pog.parameter(pog.int(arg_5))
  |> pog.returning(decoder)
  |> pog.execute(db)
}
