-- A person's Stop covers both watching and pending delivery in this conversation.
update triggers.wake
set ended_at = now(), outcome = 'stopped', message = null
where session_id = $1 and ended_at is null;
