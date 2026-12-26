insert into wiki.evidence(scope, record_id, source, body, memory_revision)
values ($1, $2, left($3::text, 10) || ' memory:' || $2::text, $4, $3)
on conflict (scope, session_id, sequence, record_id) do nothing;
