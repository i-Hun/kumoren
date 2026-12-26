-- The newest done turn of the session before the message of this one.
select previous.turn_id
from sessions.turn active
join sessions.turn previous on previous.session_id = active.session_id
where active.turn_id = $1 and previous.state = 'done'
  and previous.message_sequence < active.message_sequence
order by previous.message_sequence desc
limit 1;
