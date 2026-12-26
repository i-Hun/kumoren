-- Only direct personal records, never agent/tool output or imported files.
select record_id, text,
       to_char(updated_at at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS.US') as revision
from memory.record
where person = $1 and turn_id is null and record_id !~ '^[0-9a-f]{32}$'
  and (updated_at, record_id) > (coalesce(nullif($2::text, '')::timestamp at time zone 'UTC', '-infinity'::timestamptz), $3::text)
order by updated_at, record_id limit 1 for share;
