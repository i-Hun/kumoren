-- Hold this exact personal revision until its dependent write commits.
select record_id from memory.record
where person = $1 and record_id = $2 and turn_id is null
  and updated_at = (nullif($3::text, '')::timestamp at time zone 'UTC')
for share;
