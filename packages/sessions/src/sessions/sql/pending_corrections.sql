-- Caller holds a live claim. Reading does not take the messages out of the inbox.
select sequence, body from sessions.message
where target_turn_id = $1 and journal_key is null
order by coalesce(position, sequence);
