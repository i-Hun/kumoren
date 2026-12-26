-- Every turn of these sessions in the order of its message, with the mark of
-- what the person has seen. A session without a turn has no row.
select
  s.session_id,
  s.seen_mark,
  t.turn_id,
  t.state,
  t.stop_requested_at is not null as stop_requested,
  coalesce(t.waiting_until > clock_timestamp(), false) as waiting
from sessions.session s
join sessions.turn t on t.session_id = s.session_id
join sessions.message m
  on m.session_id = t.session_id and m.sequence = t.message_sequence
where s.session_id = any($1::text[])
order by s.session_id, coalesce(m.position, m.sequence);
