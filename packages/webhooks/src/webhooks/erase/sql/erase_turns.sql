-- The notices of turns whose conversation is erased.
delete from webhooks.notice where turn_id = any($1);
