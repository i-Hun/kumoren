-- Called under the session and turn locks on Stop or failure.
update sessions.message set delivery = 'next', target_turn_id = null, offered = false
where target_turn_id = $1 and journal_key is null;
