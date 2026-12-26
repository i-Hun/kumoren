update sessions.message set delivery = 'cancelled', target_turn_id = null
where session_id = $1 and sequence = $2;
