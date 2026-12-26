-- The messages of a session with their turns and answers, in message order.
select
  m.sequence,
  m.body as text,
  m.delivery,
  m.offered,
  m.journal_key is not null as recorded,
  t.turn_id,
  t.state,
  t.stop_requested_at is not null as stop_requested,
  t.claim_key,
  coalesce(t.waiting_until > clock_timestamp(), false) as waiting,
  t.failure_code,
  a.body as answer,
  a.private_draft
from sessions.message m
left join sessions.turn t
  on t.session_id = m.session_id and t.message_sequence = m.sequence
left join sessions.answer a on a.turn_id = t.turn_id
where m.session_id = $1
order by coalesce(m.position, m.sequence);
