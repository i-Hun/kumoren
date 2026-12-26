-- The request that opened the turn, independent of queue position.
select m.request_key, m.body
from sessions.turn t
join sessions.message m
  on m.session_id = t.session_id and m.sequence = t.message_sequence
where t.session_id = $1 and t.turn_id = $2;
