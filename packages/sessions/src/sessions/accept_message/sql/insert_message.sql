-- The parent is already locked. A stopping turn keeps the slot but cannot
-- accept more corrections, and neither does one that waits for a person: the
-- message is the next one. A lease change does not change the target.
insert into sessions.message (session_id, sequence, request_key, body, automated, delivery, target_turn_id)
select s.session_id, $2, $3, $4, $5,
       case when active.turn_id is null then 'next' else 'current' end, active.turn_id
from sessions.session s
left join lateral (
  select t.turn_id from sessions.turn t
  where t.session_id = s.session_id and t.state = 'running' and t.stop_requested_at is null
    and t.waiting_until is null
  for update
) active on true
where s.session_id = $1;
