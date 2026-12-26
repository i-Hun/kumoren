-- Keep the sequence on the receipt but advance strictly by position. The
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
