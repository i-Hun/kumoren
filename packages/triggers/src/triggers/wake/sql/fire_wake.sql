-- Every hub must send the same message, even when the command has moved on.
update triggers.wake
set message = coalesce(message, $2)
where id = $1 and ended_at is null
returning message;
