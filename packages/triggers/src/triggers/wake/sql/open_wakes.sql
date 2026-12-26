-- Include a wake with a message until its delivery has been settled.
select id, person_id, session_id, sandbox_name, process, line, message,
  floor(extract(epoch from clock_timestamp() - created_at))::bigint as age_seconds
from triggers.wake
where ended_at is null
order by checked_at nulls first, created_at, id
limit 200;
