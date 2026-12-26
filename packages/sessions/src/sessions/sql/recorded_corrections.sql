-- A replay must carry the original sequences even when texts are equal.
select sequence, body from sessions.message
where target_turn_id = $1 and journal_key = $2
order by coalesce(position, sequence);
