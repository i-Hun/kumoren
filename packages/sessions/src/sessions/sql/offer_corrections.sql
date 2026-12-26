-- The session and claim are locked from reading the inbox through this update.
update sessions.message set offered = true
where target_turn_id = $1 and journal_key is null and not offered;
