insert into wiki.evidence(scope, session_id, sequence, source, body)
select scope, $2, $3, to_char(clock_timestamp() at time zone 'UTC', 'YYYY-MM-DD')
       || ' conversation:' || $4::text || ':' || $3::bigint::text, $5
from wiki.switch where scope = $1 and enabled
  and exists (select 1 from wiki.switch where scope = 'installation' and enabled)
on conflict (scope, session_id, sequence, record_id) do nothing;
