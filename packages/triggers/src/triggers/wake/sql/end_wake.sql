-- Keep the id for retries, but not the message.
update triggers.wake
set ended_at = now(), outcome = $2, message = null
where id = $1 and ended_at is null;
