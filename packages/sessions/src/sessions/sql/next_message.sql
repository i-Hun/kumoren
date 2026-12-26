-- The caller holds the session lock. A running turn includes a pending stop.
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
