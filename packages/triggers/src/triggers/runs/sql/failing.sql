-- A send that did not work. Returns for how many seconds it has not.
update triggers.run
set delivery = 'waiting', delivery_note = $3,
  failing_since = coalesce(failing_since, now())
where trigger_id = $1 and slot = $2
returning extract(epoch from now() - failing_since)::bigint as seconds;
