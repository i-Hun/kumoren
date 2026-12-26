-- A run that has ended stays as it is. The delivery may be further already than
-- what the sender of the run says of it, so what is there stays.
update triggers.run
set state = $3, note = nullif($4, ''), conversation = nullif($5, ''), ended_at = now(),
  delivery = coalesce(delivery, nullif($6, '')),
  delivery_note = case when delivery is null then nullif($7, '') else delivery_note end
where trigger_id = $1 and slot = $2 and state = 'due';
